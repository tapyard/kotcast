import Foundation
import Network
import Synchronization
import Testing
@testable import AudioCore

/// Bytes that differ at every offset a test could confuse.
private func bytes(_ count: Int, seed: Int = 0) -> Data {
  Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8 &+ seed) })
}

private typealias Events = AsyncThrowingStream<TransportEvent, any Error>.AsyncIterator

/// The head (nil if none came), the body and the error that ended the stream.
private struct Response {
  var head: ResponseHead?
  var body = Data()
  var error: (any Error)?
  var urlErrorCode: URLError.Code? { (error as? URLError)?.code }
}

private func collect(_ stream: AsyncThrowingStream<TransportEvent, any Error>) async -> Response {
  var response = Response()
  do {
    for try await event in stream {
      switch event {
      case .head(let head):
        #expect(response.head == nil && response.body.isEmpty, "the head comes first and once")
        response.head = head
      case .data(let data):
        #expect(response.head != nil, "no body before the head")
        response.body.append(data)
      }
    }
  } catch {
    response.error = error
  }
  return response
}

private func readHead(_ events: inout Events) async throws -> ResponseHead {
  guard case .head(let head)? = try await events.next() else { throw URLError(.badServerResponse) }
  return head
}

private func remainingBytes(_ events: inout Events) async throws -> Int {
  var count = 0
  while let event = try await events.next() {
    if case .data(let data) = event { count += data.count }
  }
  return count
}

private func eventually(
  _ what: Comment, within limit: Duration = .seconds(10), _ condition: () -> Bool
) async throws {
  let deadline = ContinuousClock.now + limit
  while !condition() {
    guard ContinuousClock.now < deadline else {
      Issue.record(what)
      throw CancellationError()
    }
    try await Task.sleep(for: .milliseconds(10))
  }
}

/// What the server has sent once it stopped sending, because nobody takes the bytes.
private func servedWhenStill(_ server: LocalAudioServer) async throws -> Int {
  var served = -1
  var still = 0
  while still < 25 {
    let now = server.bytesServed
    still = now == served && now > 0 ? still + 1 : 0
    served = now
    try await Task.sleep(for: .milliseconds(20))
  }
  return served
}

@Suite(.serialized, .timeLimit(.minutes(2))) struct TransportTests {
  let transport = URLSessionTransport()

  @Test func rangeGives206WithTheExactBytes() async throws {
    let data = bytes(100_000)
    let server = try await LocalAudioServer(data: data)
    defer { server.stop() }

    let response = await collect(transport.send(RangeRequest(url: server.url, range: 1000..<5000)))

    #expect(response.error == nil)
    #expect(response.body == data[1000..<5000])
    let head = try #require(response.head)
    #expect(head.status == 206)
    #expect(head.rangeStart == 1000)
    #expect(head.info == RemoteInfo(total: 100_000, validator: "\"v1\"", mimeType: "audio/mpeg", acceptsRanges: true))
    #expect(head.finalURL == server.url)
    #expect(head.retryAfter == nil)
    let request = try #require(server.requests.first)
    #expect(request.range == "bytes=1000-4999")
    #expect(request.headers["accept-encoding"] == "identity")
    #expect(request.headers["if-range"] == nil)
  }

  @Test func serverWithoutRangesGives200FromZero() async throws {
    let data = bytes(10_000)
    let server = try await LocalAudioServer(data: data) { $0.ranges = false }
    defer { server.stop() }

    let response = await collect(transport.send(RangeRequest(url: server.url, range: 4000..<5000)))

    let head = try #require(response.head)
    #expect(head.status == 200)
    #expect(head.rangeStart == 0)
    #expect(head.info.total == 10_000)
    #expect(!head.info.acceptsRanges)
    #expect(response.body == data)
  }

  @Test func aChangedFileAnswersIfRangeWithTheWholeNewOne() async throws {
    let server = try await LocalAudioServer(data: bytes(10_000))
    defer { server.stop() }
    let request = RangeRequest(url: server.url, range: 100..<200, ifRange: "\"v1\"")
    #expect(await collect(transport.send(request)).head?.status == 206)

    let new = bytes(12_000, seed: 7)
    server.update {
      $0.data = new
      $0.etag = "\"v2\""
    }
    let response = await collect(transport.send(request))

    #expect(response.head?.status == 200)
    #expect(response.head?.info.total == 12_000)
    #expect(response.head?.info.validator == "\"v2\"")
    #expect(response.body == new)
  }

  @Test func everyStatusComesAsAHead() async throws {
    let server = try await LocalAudioServer(data: bytes(1000)) {
      $0.replies = [.status(503, retryAfter: 7), .status(404), .html]
    }
    defer { server.stop() }
    let request = RangeRequest(url: server.url, range: 0..<10)

    let busy = await collect(transport.send(request))
    #expect(busy.error == nil)
    #expect(busy.head?.status == 503)
    #expect(busy.head?.retryAfter == 7)
    #expect(busy.head?.rangeStart == 0)

    #expect(await collect(transport.send(request)).head?.status == 404)

    let page = await collect(transport.send(request))
    #expect(page.head?.status == 200)
    #expect(page.head?.info.mimeType == "text/html")

    let beyond = await collect(transport.send(RangeRequest(url: server.url, range: 5000..<6000)))
    #expect(beyond.head?.status == 416)
    #expect(beyond.head?.info.total == 1000)
  }

  @Test func retryAfterIsSecondsOrADate() {
    let now = Date(timeIntervalSince1970: 1_445_412_450)  // Wed, 21 Oct 2015 07:27:30 GMT
    #expect(ResponseHead.retryAfter("120", now: now) == 120)
    #expect(ResponseHead.retryAfter("Wed, 21 Oct 2015 07:28:00 GMT", now: now) == 30)
    #expect(ResponseHead.retryAfter("Wed, 21 Oct 2015 07:00:00 GMT", now: now) == 0)
    #expect(ResponseHead.retryAfter("soon", now: now) == nil)
    #expect(ResponseHead.retryAfter("-5", now: now) == nil)
    #expect(ResponseHead.retryAfter(nil, now: now) == nil)
  }

  @Test func validatorIsAStrongETagElseLastModified() async throws {
    let date = "Wed, 21 Oct 2015 07:28:00 GMT"
    let server = try await LocalAudioServer(data: bytes(1000)) {
      $0.weakETag = true
      $0.lastModified = date
    }
    defer { server.stop() }
    let request = RangeRequest(url: server.url, range: 0..<10)
    func validator() async -> String? { await collect(transport.send(request)).head?.info.validator }

    #expect(await validator() == date)
    server.update { $0.lastModified = nil }
    #expect(await validator() == nil)
    server.update { $0.weakETag = false }
    #expect(await validator() == "\"v1\"")
    server.update { $0.omitsValidatorIn206 = true }
    #expect(await validator() == nil)
  }

  @Test(arguments: [
    (["Content-Range": ""], TransportError.invalidContentRange),
    (["Content-Range": "bytes */1000"], .invalidContentRange),
    (["Content-Range": "bytes 0-/1000"], .invalidContentRange),
    (["Content-Range": "bytes 9-1/1000"], .invalidContentRange),
    (["Content-Range": "bytes 0-9/5"], .invalidContentRange),
    (["Content-Range": "items 0-9/1000"], .invalidContentRange),
    (["Content-Range": "bytes 0-9/*"], .unknownLength),
    (["Content-Range": "bytes 5-14/1000"], .invalidContentRange),  // another start
    (["Content-Range": "bytes 0-10/1000", "Content-Length": ""], .invalidContentRange),  // past the asked end
    (["Content-Range": "bytes 0-4/1000"], .invalidContentRange),  // ten bytes announced for five
    (["Content-Encoding": "gzip"], .encodedBody),
  ]) func aBroken206FailsWithoutAHead(headers: [String: String], expected: TransportError) async throws {
    let server = try await LocalAudioServer(data: bytes(1000)) { $0.headers = headers }
    defer { server.stop() }

    let response = await collect(transport.send(RangeRequest(url: server.url, range: 0..<10)))

    #expect(response.head == nil)
    #expect(response.error as? TransportError == expected)
  }

  @Test func a206NobodyAskedForFails() async throws {
    let server = try await LocalAudioServer(data: bytes(1000)) {
      $0.replies = [.status(206)]
      // No length, so that nothing but the missing `Range` speaks against it; the close ends the empty body.
      $0.headers = ["Content-Range": "bytes 0-9/1000", "Content-Length": ""]
    }
    defer { server.stop() }

    let response = await collect(transport.send(RangeRequest(url: server.url)))

    #expect(response.head == nil)
    #expect(response.error as? TransportError == .invalidContentRange)
  }

  @Test func a206ShorterThanAskedIsTaken() async throws {
    let data = bytes(1000)
    let server = try await LocalAudioServer(data: data)
    defer { server.stop() }

    let response = await collect(transport.send(RangeRequest(url: server.url, range: 900..<5000)))

    #expect(response.error == nil)
    #expect(response.body == data[900...])
  }

  // Without a `Content-Length` the close ends the body, and only the count can tell whether it is whole.
  @Test func a206BodyLongerThanItsRangeFailsAndStaysInsideIt() async throws {
    let data = bytes(10_000)
    let server = try await LocalAudioServer(data: data) {
      $0.headers = ["Content-Range": "bytes 0-999/100000", "Content-Length": ""]
    }
    defer { server.stop() }

    let response = await collect(transport.send(RangeRequest(url: server.url, range: 0..<10_000)))

    #expect(response.head?.status == 206)
    #expect(response.body.count <= 1000)
    #expect(response.error as? TransportError == .invalidContentRange)
  }

  @Test func a206BodyShorterThanItsRangeIsALostConnection() async throws {
    let data = bytes(5000)
    let server = try await LocalAudioServer(data: data) {
      $0.headers = ["Content-Range": "bytes 0-9999/100000", "Content-Length": ""]
    }
    defer { server.stop() }

    let response = await collect(transport.send(RangeRequest(url: server.url, range: 0..<10_000)))

    #expect(response.head?.status == 206)
    #expect(response.body == data)
    #expect(response.urlErrorCode == .networkConnectionLost)
  }

  @Test(arguments: [true, false]) func aBodyCutShortOfItsLengthIsALostConnection(ranges: Bool) async throws {
    let server = try await LocalAudioServer(data: bytes(100_000)) {
      $0.ranges = ranges
      $0.stallAfter = 1000
    }
    defer { server.stop() }
    var events = transport.send(RangeRequest(url: server.url, range: 0..<50_000)).makeAsyncIterator()
    #expect(try await readHead(&events).status == (ranges ? 206 : 200))

    server.update { $0.offline = true }

    do {
      _ = try await remainingBytes(&events)
      Issue.record("a cut body ended as a whole one")
    } catch {
      #expect((error as? URLError)?.code == .networkConnectionLost)
    }
  }

  // R1-3: the queue answers for the file, not for whatever comes first.
  @Test func queuedRepliesWaitForTheFile() async throws {
    let server = try await LocalAudioServer(data: bytes(1000)) {
      $0.redirectFrom = "/old"
      $0.replies = [.status(403)]
    }
    defer { server.stop() }

    #expect(await collect(transport.send(RangeRequest(url: server.url(path: "/nope")))).head?.status == 404)
    let response = await collect(transport.send(RangeRequest(url: server.url(path: "/old"), range: 0..<10)))

    #expect(response.head?.status == 403)
    #expect(response.head?.finalURL == server.url)
  }

  @Test func a200WithoutALengthFails() async throws {
    let server = try await LocalAudioServer(data: bytes(1000)) { $0.headers = ["Content-Length": ""] }
    defer { server.stop() }

    let response = await collect(transport.send(RangeRequest(url: server.url)))

    #expect(response.head == nil)
    #expect(response.error as? TransportError == .unknownLength)
    #expect(server.requests.first?.range == nil)
  }

  // MARK: Whole bodies

  /// 40,000 bytes, "kotcast" on every line.
  static let packed = Data(
    base64Encoded: "H4sIAAAAAAAC/+3FoQ0AAAgAoO6Xzmgw6P/zESj0XOVetG3btm3btm3btm3btm3btm3btm3btm3btm3btm3btm3btm3btm3btm3btm3btm3btm3btm3btm3btu14pEaCs0CcAAA=")!

  @Test(arguments: [("chunked", nil), ("close", nil), ("gzip", nil), ("length", Int64(40_000))])
  func aWholeBodyMayLackItsLengthOrBeCompressed(form: String, length: Int64?) async throws {
    let plain = Data(String(repeating: "kotcast\n", count: 5_000).utf8)
    let server = try await LocalAudioServer(data: form == "gzip" ? Self.packed : plain) {
      $0.chunked = form == "chunked"
      $0.headers = form == "gzip" ? ["Content-Encoding": "gzip"] : form == "close" ? ["Content-Length": ""] : [:]
      $0.weakETag = true
      $0.lastModified = "Wed, 21 Oct 2015 07:28:00 GMT"
    }
    defer { server.stop() }

    let response = await collect(transport.send(RangeRequest(url: server.url, isWholeBody: true)))
    #expect(response.error == nil)
    #expect(response.body == plain)
    #expect(response.head?.length == length)
    #expect(response.head?.validators == BodyValidator(etag: "W/\"v1\"", lastModified: "Wed, 21 Oct 2015 07:28:00 GMT"))
    if form != "length" {
      let audio = await collect(transport.send(RangeRequest(url: server.url)))
      #expect(audio.error as? TransportError == (form == "gzip" ? .encodedBody : .unknownLength))
    }
  }

  /// Its offsets are those of the packed file.
  @Test func aCompressedPieceOfAWholeBodyFails() async throws {
    let server = try await LocalAudioServer(data: Self.packed) { $0.headers = ["Content-Encoding": "gzip"] }
    defer { server.stop() }
    let response = await collect(transport.send(RangeRequest(url: server.url, range: 0..<50, isWholeBody: true)))
    #expect(response.error as? TransportError == .encodedBody)
  }

  @Test func aConditionalRequestGives304AlsoBehindARedirect() async throws {
    let date = "Wed, 21 Oct 2015 07:28:00 GMT"
    let server = try await LocalAudioServer(data: bytes(1000)) {
      $0.redirectFrom = "/old"
      $0.lastModified = date
    }
    defer { server.stop() }
    for request in [
      RangeRequest(url: server.url(path: "/old"), isWholeBody: true, ifNoneMatch: "\"v1\"", ifModifiedSince: date),
      RangeRequest(url: server.url, isWholeBody: true, ifModifiedSince: date),
      RangeRequest(url: server.url, range: 0..<100, isWholeBody: true, ifNoneMatch: "\"v1\""),
    ] {
      let response = await collect(transport.send(request))
      #expect(response.error == nil && response.body.isEmpty)
      #expect(response.head?.status == 304)
      #expect(response.head?.finalURL == server.url)
    }
    #expect(server.requests[1].headers["if-none-match"] == "\"v1\"" && server.requests[1].headers["if-modified-since"] == date)
  }

  @Test func redirectKeepsTheHeaders() async throws {
    let data = bytes(10_000)
    let server = try await LocalAudioServer(data: data) { $0.redirectFrom = "/old" }
    defer { server.stop() }

    let response = await collect(
      transport.send(RangeRequest(url: server.url(path: "/old"), range: 100..<200, ifRange: "\"v1\"")))

    #expect(response.head?.finalURL == server.url)
    #expect(response.head?.status == 206)
    #expect(response.body == data[100..<200])
    #expect(server.requests.map(\.path) == ["/old", LocalAudioServer.path])
    let followed = try #require(server.requests.last)
    #expect(followed.range == "bytes=100-199")
    #expect(followed.headers["if-range"] == "\"v1\"")
    #expect(followed.headers["accept-encoding"] == "identity")
  }

  @Test func everyRequestOpensItsOwnConnection() async throws {
    let server = try await LocalAudioServer(data: bytes(1000))
    defer { server.stop() }
    let request = RangeRequest(url: server.url, range: 0..<10)

    for _ in 0..<10 {
      #expect(await collect(transport.send(request)).body.count == 10)
    }
    #expect(server.connections == 10)

    await withTaskGroup(of: Int.self) { group in
      for _ in 0..<10 {
        let stream = transport.send(request)
        group.addTask { await collect(stream).body.count }
      }
      for await count in group { #expect(count == 10) }
    }
    #expect(server.connections == 20)
  }

  @Test func requestsLeakNeitherSessionsNorDelegatesNorSockets() async throws {
    struct Made {
      weak var session: URLSession?
      weak var delegate: (any AnyObject & Sendable)?
    }
    let made = Mutex<[Made]>([])
    var transport = URLSessionTransport()
    transport.onSession = { session, delegate in
      made.withLock { $0.append(Made(session: session, delegate: delegate)) }
    }
    let server = try await LocalAudioServer(data: bytes(100_000))
    defer { server.stop() }

    for batch in 0..<75 {
      await withTaskGroup(of: Int.self) { group in
        for piece in 0..<4 {
          let start = Int64((batch * 4 + piece) * 300)
          let stream = transport.send(RangeRequest(url: server.url, range: start..<start + 300))
          group.addTask { await collect(stream).body.count }
        }
        for await count in group { #expect(count == 300) }
      }
    }

    #expect(server.connections == 300)
    #expect(made.withLock { $0.count } == 300)
    // URLSession lets an invalidated session go only some seconds later.
    try await eventually("sessions stay alive", within: .seconds(60)) {
      made.withLock { $0.allSatisfy { $0.session == nil } }
    }
    try await eventually("delegates stay alive") { made.withLock { $0.allSatisfy { $0.delegate == nil } } }
    try await eventually("sockets stay open") { server.openConnections == 0 }
  }

  @Test(arguments: [false, true]) func aSlowConsumerStopsTheNetwork(throughOutage: Bool) async throws {
    let total = 64 << 20
    let server = try await LocalAudioServer(data: Data(count: total))
    defer { server.stop() }
    let transport: any Transport = throughOutage ? OutageTransport(self.transport) : self.transport

    var events = transport.send(RangeRequest(url: server.url, range: 0..<Int64(total))).makeAsyncIterator()
    _ = try await readHead(&events)
    let served = try await servedWhenStill(server)
    #expect(served < 16 << 20, "\(served) bytes were taken off the network for a consumer that reads none")

    #expect(try await remainingBytes(&events) == total)
  }

  @Test func aSlowButSteadyConsumerOutlivesTheRequestTimeout() async throws {
    let total = 64 << 20
    let server = try await LocalAudioServer(data: Data(count: total))
    defer { server.stop() }
    let transport = URLSessionTransport(requestTimeout: 2)
    // The first request of a process may take 3 s to start on macOS (2 of 300 processes), whoever made it.
    _ = await collect(self.transport.send(RangeRequest(url: server.url, range: 0..<1)))

    var events = transport.send(RangeRequest(url: server.url, range: 0..<Int64(total))).makeAsyncIterator()
    _ = try await readHead(&events)
    let start = ContinuousClock.now
    var count = 0
    while let event = try await events.next() {
      guard case .data(let data) = event else { continue }
      let megabytes = count >> 20
      count += data.count
      // The sleeps are the subject: together far longer than the timeout.
      for _ in megabytes..<(count >> 20) { try await Task.sleep(for: .milliseconds(100)) }
    }

    #expect(count == total)
    #expect(ContinuousClock.now - start > .seconds(4))
  }

  // MARK: TLS

  /// The first message of current Apple systems is known to some networks, which then shut the host out. A server that cannot do
  /// without it says so in many ways: 40 and 70 are the usual alerts, 0 is what Podtrac and Podscribe send.
  @Test(arguments: [UInt8(0), 40, 47, 70, 71, 80, 86, 109, 112]) func aServerWithoutTLS13GetsTheSettingsOfTheSystem(
    alert: UInt8
  ) async throws {
    let server = try await HelloServer { $0.offersTLS12 ? .close : .alert(alert) }
    defer { server.stop() }
    var transport = URLSessionTransport()
    let seen = Seen()
    transport.onFinished = { seen.add($0.requiresTLS13) }

    let first = await collect(transport.send(RangeRequest(url: server.url, isHostSuspected: true)))
    #expect(first.error != nil)
    // URLSession tries once more by itself when a connection is closed.
    #expect(server.hellos.first?.offersTLS12 == false)
    #expect(server.hellos.count > 1 && server.hellos.dropFirst().allSatisfy { $0.offersTLS12 })
    #expect(server.hellos.allSatisfy { $0.offersTLS13 })
    #expect(seen.all == [true, false])
    // It is remembered.
    _ = await collect(transport.send(RangeRequest(url: server.url, isHostSuspected: true)))
    #expect(seen.all == [true, false, false])
  }

  @Test func anyOtherHostGetsTheSettingsOfTheSystem() async throws {
    let server = try await HelloServer { _ in .alert(40) }
    defer { server.stop() }
    _ = await collect(URLSessionTransport().send(RangeRequest(url: server.url)))
    #expect(!server.hellos.isEmpty && server.hellos.allSatisfy { $0.offersTLS12 && $0.offersTLS13 })
  }

  /// A network that cuts or silences the handshake must not get the message it knows.
  @Test func aCutHandshakeIsNoRefusal() async throws {
    let server = try await HelloServer { _ in .close }
    defer { server.stop() }
    let transport = URLSessionTransport()
    for _ in 0..<3 {
      let result = await collect(transport.send(RangeRequest(url: server.url, isHostSuspected: true)))
      #expect(result.error != nil)
    }
    #expect(server.hellos.count >= 3 && server.hellos.allSatisfy { !$0.offersTLS12 })
  }

  /// Not every server refuses: some only close. But the first connection has shown what they speak.
  @Test func theVersionOfAnEarlierConnectionIsRemembered() async throws {
    let old = try await TLSServer(maximum: .TLSv12), new = try await TLSServer(maximum: .TLSv13, host: "localhost")
    var transport = URLSessionTransport()
    let seen = Seen()
    transport.onFinished = { seen.add($0.requiresTLS13) }
    for server in [old, new] {
      for isSuspected in [false, true] {
        _ = await collect(transport.send(RangeRequest(url: server.url, isHostSuspected: isSuspected)))
      }
    }
    #expect(seen.all == [false, false, false, true])
  }

  /// A network may answer in the server's name, a filter in a hotel for one. That must not outlast the network.
  @Test func aFalseRefusalIsForgottenWithTheNextTrueAnswer() async throws {
    let filter = try await HelloServer { $0.offersTLS12 ? .close : .alert(40) }
    defer { filter.stop() }
    let server = try await TLSServer(maximum: .TLSv13)  // the same host name
    var transport = URLSessionTransport()
    let seen = Seen()
    transport.onFinished = { seen.add($0.requiresTLS13) }
    _ = await collect(transport.send(RangeRequest(url: filter.url, isHostSuspected: true)))
    for _ in 0..<3 { _ = await collect(transport.send(RangeRequest(url: server.url, isHostSuspected: true))) }
    #expect(seen.all == [true, false, false, true, true])
  }

  /// The feed names one host, and only the one behind it cannot do TLS 1.3. Asked again, the way costs no refusal any more.
  @Test func aRefusalBehindARedirectIsRememberedForTheWholeWay() async throws {
    let last = try await HelloServer { $0.offersTLS12 ? .close : .alert(0) }
    defer { last.stop() }
    let target = last.url(host: "localhost").absoluteString
    let first = try await LocalAudioServer(data: bytes(10)) {
      $0.redirectFrom = "/feed.mp3"
      $0.headers = ["Location": target]
    }
    defer { first.stop() }
    var transport = URLSessionTransport()
    let seen = Seen()
    transport.onFinished = { seen.add($0.requiresTLS13) }
    let request = RangeRequest(url: first.url(path: "/feed.mp3"), isHostSuspected: true)
    _ = await collect(transport.send(request))
    #expect(last.hellos.first?.offersTLS12 == false)
    #expect(last.hellos.count > 1 && last.hellos.dropFirst().allSatisfy { $0.offersTLS12 })
    _ = await collect(transport.send(request))
    #expect(seen.all == [true, false, false])
  }

  @Test func aRequestEndedBetweenTheAttemptsStaysEnded() async throws {
    let server = try await HelloServer { $0.offersTLS12 ? .silence : .alert(70) }
    defer { server.stop() }
    let stream = URLSessionTransport().send(RangeRequest(url: server.url, isHostSuspected: true))
    let consumer = Task { for try await _ in stream {} }
    try await eventually("no second attempt") { server.hellos.count == 2 }
    consumer.cancel()
    _ = await consumer.result
    try await eventually("the second connection stays open") { server.openConnections == 0 }
  }

  /// The record of the host in the DNS offers HTTP/3, as that of radio-t.com does. It is known on this Mac only.
  @Test func noPacketOfHTTP3IsEverSent() async throws {
    let server = try await HelloServer { _ in .close }
    defer { server.stop() }
    let port = UInt16(server.url.port!)
    let name = "kotcast-\(UUID().uuidString.prefix(8).lowercased()).local"
    let record = try await LocalRecord(name: name, port: port)
    let packets = Mutex(0)
    let parameters = NWParameters.udp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .init(rawValue: port)!)
    let quic = try NWListener(using: parameters)
    quic.newConnectionHandler = { connection in
      packets.withLock { $0 += 1 }
      connection.cancel()
    }
    quic.start(queue: .global())
    defer { quic.cancel() }

    for isSuspected in [false, true] {
      _ = await collect(transport.send(RangeRequest(url: server.url(host: name), isHostSuspected: isSuspected)))
    }
    #expect(server.hellos.count >= 2 && packets.withLock { $0 } == 0)

    // The usual session does send them, so the test sees what it should.
    let session = URLSession(configuration: .ephemeral)
    session.dataTask(with: server.url(host: name)).resume()
    defer { session.invalidateAndCancel() }
    try await eventually("the record has no effect") { packets.withLock { $0 } > 0 }
    withExtendedLifetime(record) {}
  }

  private final class Seen: Sendable {
    private let list = Mutex<[Bool]>([])
    var all: [Bool] { list.withLock { $0 } }
    func add(_ value: Bool) { list.withLock { $0.append(value) } }
  }

  @Test func timeoutsSuitAFetcherWithASixSecondStallRule() {
    let configuration = URLSessionTransport.configuration(
      requestTimeout: URLSessionTransport.requestTimeout, requiresTLS13: false)
    #expect(configuration.timeoutIntervalForRequest > 6 && configuration.timeoutIntervalForRequest < 60)
    #expect(!configuration.waitsForConnectivity)
    #expect(configuration.urlCache == nil)
  }

  @Test(arguments: [false, true]) func stallAfterSendsThatManyBytesThenNothing(head: Bool) async throws {
    let server = try await LocalAudioServer(data: bytes(100_000)) {
      $0.stallAfter = 16_384
      $0.headBeforeStall = head
    }
    defer { server.stop() }
    // Requests of a young process may take 3 s to start on macOS.
    let transport = URLSessionTransport(requestTimeout: 5)

    let response = await collect(transport.send(RangeRequest(url: server.url, range: 0..<50_000)))

    #expect(response.urlErrorCode == .timedOut)
    #expect((response.head != nil) == head)
    #expect(response.body.count == (head ? 16_384 : 0))
    // Small pieces, each on its own connection, stay under the limit.
    let piece = await collect(transport.send(RangeRequest(url: server.url, range: 16_384..<24_576)))
    #expect(piece.error == nil)
    #expect(piece.body.count == 8192)
  }

  @Test func theServerKeepsToItsSpeed() async throws {
    let server = try await LocalAudioServer(data: bytes(200_000)) { $0.bytesPerSecond = 100_000 }
    defer { server.stop() }
    var events = transport.send(RangeRequest(url: server.url)).makeAsyncIterator()
    _ = try await readHead(&events)

    let start = ContinuousClock.now
    #expect(try await remainingBytes(&events) == 200_000)

    let took = ContinuousClock.now - start
    #expect(took > .seconds(1.8) && took < .seconds(3), "\(took)")
  }

  @Test func anOfflineServerCutsAndRefuses() async throws {
    let server = try await LocalAudioServer(data: bytes(100_000)) { $0.stallAfter = 1000 }
    defer { server.stop() }
    var events = transport.send(RangeRequest(url: server.url)).makeAsyncIterator()
    _ = try await readHead(&events)

    server.update { $0.offline = true }

    await #expect(throws: URLError.self) { while try await events.next() != nil {} }
    let refused = await collect(transport.send(RangeRequest(url: server.url)))
    #expect(refused.head == nil && refused.error is URLError)
  }

  @Test func breakingOffCancelsTheRequest() async throws {
    let server = try await LocalAudioServer(data: bytes(100_000)) { $0.stallAfter = 1000 }
    defer { server.stop() }

    do {
      for try await event in transport.send(RangeRequest(url: server.url)) {
        if case .data = event { break }
      }
    }

    try await eventually("the connection stays open") { server.openConnections == 0 }
  }

  @Test func cancellingTheWaitingConsumerCancelsTheRequest() async throws {
    let server = try await LocalAudioServer(data: bytes(100_000)) { $0.stallAfter = 1000 }
    defer { server.stop() }
    let stream = transport.send(RangeRequest(url: server.url))
    let got = Mutex(0)
    let consumer = Task {
      for try await event in stream {
        if case .data(let data) = event { got.withLock { $0 += data.count } }
      }
    }
    try await eventually("no bytes") { got.withLock { $0 } == 1000 }

    consumer.cancel()

    _ = await consumer.result
    // `stream` is still alive: cancelling alone must do it.
    try await eventually("the connection stays open") { server.openConnections == 0 }
    withExtendedLifetime(stream) {}
  }

  @Test func droppingASuspendedDownloadCancelsIt() async throws {
    let server = try await LocalAudioServer(data: Data(count: 32 << 20))
    defer { server.stop() }

    do {
      var events = transport.send(RangeRequest(url: server.url)).makeAsyncIterator()
      _ = try await readHead(&events)
      _ = try await servedWhenStill(server)
    }

    try await eventually("the connection stays open") { server.openConnections == 0 }
  }

  @Test(arguments: [false, true]) func anOutageCutsARunningStreamAndRefusesNewOnes(silent: Bool) async throws {
    let data = bytes(100_000)
    let server = try await LocalAudioServer(data: data) {
      if silent { $0.stallAfter = 1000 } else { $0.bytesPerSecond = 20_000 }
    }
    defer { server.stop() }
    let outage = OutageTransport(transport)
    let stream = outage.send(RangeRequest(url: server.url))
    let got = Mutex(0)
    let consumer = Task {
      for try await event in stream {
        if case .data(let data) = event { got.withLock { $0 += data.count } }
      }
    }
    try await eventually("no bytes") { got.withLock { $0 } >= (silent ? 1000 : 1) }

    outage.setOffline(true)

    let ended = await consumer.result
    #expect(throws: URLError(.networkConnectionLost)) { try ended.get() }
    try await eventually("the connection stays open") { server.openConnections == 0 }

    let refused = await collect(outage.send(RangeRequest(url: server.url)))
    #expect(refused.head == nil)
    #expect(refused.urlErrorCode == .notConnectedToInternet)
    #expect(server.requests.count == 1)

    outage.setOffline(false)
    server.update {
      $0.stallAfter = nil
      $0.bytesPerSecond = nil
    }
    let again = await collect(outage.send(RangeRequest(url: server.url)))
    #expect(again.error == nil)
    #expect(again.body == data)
  }

  /// As in a lift: no byte, no error, and what hung stays dead.
  @Test func aSilentOutageHangsWhatRunsAndWhatIsNew() async throws {
    let data = bytes(100_000)
    let server = try await LocalAudioServer(data: data) { $0.bytesPerSecond = 20_000 }
    defer { server.stop() }
    let outage = OutageTransport(transport)
    final class Seen: Sendable {
      let bytes = Mutex(0), ends = Mutex(0)
    }
    let seen = Seen()
    func consume() -> Task<Void, Never> {
      let stream = outage.send(RangeRequest(url: server.url))
      return Task { [seen] in
        do {
          for try await event in stream { if case .data(let data) = event { seen.bytes.withLock { $0 += data.count } } }
        } catch {}
        seen.ends.withLock { $0 += 1 }
      }
    }
    let old = consume()
    try await eventually("no bytes") { seen.bytes.withLock { $0 } > 0 }
    outage.setOutage(.silent)
    try await eventually("the connection stays open") { server.openConnections == 0 }
    let new = consume()
    let before = seen.bytes.withLock { $0 }
    try await Task.sleep(for: .milliseconds(300))  // nothing is to happen, so there is nothing to wait for

    outage.setOutage(nil)
    server.update { $0.bytesPerSecond = nil }
    let again = await collect(outage.send(RangeRequest(url: server.url)))
    #expect(again.error == nil)
    #expect(again.body == data)
    #expect(seen.bytes.withLock { $0 } == before)
    #expect(seen.ends.withLock { $0 } == 0)
    #expect(outage.runningCount == 2)
    #expect(server.requests.count == 2, "the new one never reached the server")

    old.cancel()
    new.cancel()
    await old.value
    await new.value
    #expect(outage.runningCount == 0)
  }

  @Test func anOutageForgetsFinishedStreams() async throws {
    let server = try await LocalAudioServer(data: bytes(1000))
    defer { server.stop() }
    let outage = OutageTransport(transport)

    for _ in 0..<20 {
      #expect(await collect(outage.send(RangeRequest(url: server.url))).body.count == 1000)
    }
    do { _ = outage.send(RangeRequest(url: server.url)) }

    try await eventually("finished streams are kept") { outage.runningCount == 0 }
  }
}
