import Foundation
import Synchronization
import Testing

@testable import AudioCore

private let plain = URL(string: "http://old.example.com/show/1.mp3")!

@Suite(.timeLimit(.minutes(1))) struct SecureFirstTransportTests {
  enum Answer: Sendable, CustomTestStringConvertible {
    case status(Int), page, error(URLError.Code), silence
    var testDescription: String { "\(self)" }
  }

  private let clock = ManualClock()

  /// A host that answers `answer` on `https` and is well on `http`.
  private func server(_ answer: Answer, audio: Data = Data(count: 1_000)) -> ScriptedServer {
    ScriptedServer(clock) { request, _ in
      guard request.url.scheme == "https" else { return ScriptedServer.answer(request, audio, type: "audio/mpeg") }
      switch answer {
      case .status(200), .status(206): return ScriptedServer.answer(request, audio, type: "audio/mpeg")
      case .status(let status): return ScriptedServer.status(status, request)
      case .page:
        let info = RemoteInfo(total: 9, validator: nil, mimeType: "text/html", acceptsRanges: false)
        return [.head(ResponseHead(status: 200, info: info, rangeStart: 0, finalURL: request.url)), .data(Data("<p>Hello!".utf8)), .end]
      case .error(let code): return [.fail(URLError(code))]
      case .silence: return []
      }
    }
  }

  private struct Response {
    var head: ResponseHead?
    var body = 0
  }

  private func ask(_ transport: any Transport, _ request: RangeRequest) async throws -> Response {
    let ask = Task {
      var response = Response()
      for try await event in transport.send(request) {
        switch event {
        case .head(let head): response.head = head
        case .data(let data): response.body += data.count
        }
      }
      return response
    }
    await clock.advance(by: .seconds(5))
    return try await ask.value
  }

  @Test(arguments: [
    (Answer.status(200), ["https", "https"]),
    (.status(304), ["https", "https"]),
    (.status(416), ["https", "https"]),
    (.status(404), ["https", "http", "http"]),
    (.status(403), ["https", "http", "http"]),
    (.page, ["https", "http", "http"]),
    (.error(.cannotConnectToHost), ["https", "http", "http"]),
    (.error(.serverCertificateUntrusted), ["https", "http", "http"]),
    (.error(.secureConnectionFailed), ["https", "http", "http"]),
    // None of these says that the host has no `https`.
    (.status(503), ["https", "http", "https", "http"]),
    (.error(.networkConnectionLost), ["https", "http", "https", "http"]),
    (.silence, ["https", "http", "https", "http"]),
  ]) func httpIsAskedOnlyAfterHttpsAndOnlyARefusalIsRemembered(answer: Answer, schemes: [String]) async throws {
    let server = server(answer)
    let transport = SecureFirstTransport(server, clock: clock)
    for _ in 1...2 {
      let response = try await ask(transport, RangeRequest(url: plain, range: 0..<1_000))
      if schemes.count > 2 { #expect(response.head?.finalURL == plain && response.body == 1_000) }
    }
    #expect(server.requests.compactMap(\.url.scheme) == schemes)
    if case .silence = answer { #expect(server.calls[1].time == .seconds(4)) }
    #expect(server.running.isEmpty, "the request that was given up ends")
  }

  /// The body of the first answer is not lost.
  @Test func theAnswerOverHttpsComesWhole() async throws {
    let server = server(.status(200))
    let response = try await ask(SecureFirstTransport(server, clock: clock), RangeRequest(url: plain))
    #expect(response.body == 1_000 && response.head?.finalURL.absoluteString == "https://old.example.com/show/1.mp3")
  }

  @Test func anHttpsAddressNeverFallsBack() async throws {
    let server = server(.status(404))
    let url = URL(string: "https://old.example.com/1.mp3")!
    #expect(try await ask(SecureFirstTransport(server, clock: clock), RangeRequest(url: url)).head?.status == 404)
    #expect(server.requests.map(\.url) == [url])
  }

  @Test func aPageIsAnAnswerForAWholeBody() async throws {
    let server = server(.page)
    _ = try await ask(SecureFirstTransport(server, clock: clock), RangeRequest(url: plain, isWholeBody: true))
    #expect(server.requests.map(\.url.scheme) == ["https"])
  }

  /// A file that is gone, on a host that has long moved to `https`: its `http` only sends there.
  @Test func aHostThatSendsToHttpsIsNotRemembered() async throws {
    let server = ScriptedServer(clock) { request, number in
      number == 1
        ? ScriptedServer.status(404, request)
        : ScriptedServer.answer(request, Data(count: 10), finalURL: URL(string: "https://old.example.com/new.mp3")!)
    }
    let transport = SecureFirstTransport(server, clock: clock)
    for _ in 1...2 { _ = try await ask(transport, RangeRequest(url: plain)) }
    #expect(server.requests.compactMap(\.url.scheme) == ["https", "http", "https"])
    #expect(server.requests.map(\.isHostSuspected) == [false, true, false], "one connection of the usual kind for each asked")
  }

  @Test func theStandardPortIsNotTakenAlongAndAnyOtherIs() async throws {
    let server = server(.status(200))
    let transport = SecureFirstTransport(server, clock: clock)
    for address in ["http://a.example.com:80/x", "HTTP://a.example.com:8080/x?y=1"] {
      _ = try await ask(transport, RangeRequest(url: URL(string: address)!))
    }
    #expect(server.requests.map(\.url.absoluteString) == ["https://a.example.com/x", "https://a.example.com:8080/x?y=1"])
  }

  @Test(arguments: [false, true]) func aConsumerThatLeavesEndsTheRequest(isWaitingForHead: Bool) async throws {
    let server = ScriptedServer(clock) { request, _ in
      isWaitingForHead ? [] : ScriptedServer.answer(request, Data(count: 1_000), limit: 10)
    }
    let transport = SecureFirstTransport(server, clock: clock)
    let consumer = Task { for try await _ in transport.send(RangeRequest(url: plain)) {} }
    await clock.settle()
    #expect(server.running.count == 1)
    consumer.cancel()
    _ = await consumer.result
    await clock.advance(by: .seconds(10))
    #expect(server.running.isEmpty && server.calls.count == 1)
  }

  /// The fetcher needs no rule of its own: with a 404 on `https` it would call the episode gone, and silence comes before its stall.
  @Test(arguments: [Answer.status(404), .page, .silence, .error(.cannotConnectToHost)])
  func anEpisodeThatExistsOnlyOnHttpLoads(answer: Answer) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "SecureFirstTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let audio = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    let id = EpisodeID(rawValue: "episode")
    let file = try EpisodeFile(directory: folder, id: id)
    let policy = HostPolicyStore()
    let fetcher = clock.watch(
      Fetcher(
        file: file, source: FeedAudioSource(id: id, url: plain),
        transport: SecureFirstTransport(server(answer, audio: audio), clock: clock), policy: policy, network: TestNetwork(),
        clock: clock))
    await fetcher.start()
    await clock.advance(by: .seconds(10))
    #expect(fetcher.state == .complete)
    #expect(try file.read(at: 0, count: audio.count, version: file.version) == audio)
    #expect(await policy.mode(for: "old.example.com") == .normal)
    // The connection of the usual kind was the first one, and plain `http` has proven nothing since.
    _ = policy.isSuspected("old.example.com")
    #expect(policy.isSuspected("old.example.com"))
    await fetcher.stop()
  }

  /// A web server on port 80 answers the first message of TLS in plain HTTP.
  @Test func aRealServerWithoutHttpsIsAskedOnce() async throws {
    let server = try await LocalAudioServer(data: Data(count: 1_000))
    defer { server.stop() }
    let transport = SecureFirstTransport(URLSessionTransport(), clock: ContinuousClock())
    var hellos: [Int] = []
    for _ in 1...3 {
      var count = 0
      for try await event in transport.send(RangeRequest(url: server.url)) { if case .data(let data) = event { count += data.count } }
      #expect(count == 1_000)
      hellos.append(server.tlsHellos)
    }
    #expect(hellos[0] > 0 && hellos[2] == hellos[0], "\(hellos)")
  }
}
