import Foundation
import Synchronization
import Testing

@testable import AudioCore

private func bytes(_ count: Int, seed: Int = 0) -> Data {
  Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8 &+ seed) })
}

private let host = "feeds.example.com"
private let url = URL(string: "https://feeds.example.com/show.xml")!

/// Against scripts, on a clock that the test moves.
@Suite(.timeLimit(.minutes(2))) struct BodyLoaderTests {
  private let clock = ManualClock()
  private let network = TestNetwork()
  private let policy: HostPolicyStore

  init() {
    policy = HostPolicyStore(now: { [clock] in Date(timeIntervalSince1970: 1_000_000 + clock.time / .seconds(1)) })
  }

  private func server(_ script: @escaping @Sendable (RangeRequest, Int) -> [ScriptedServer.Step]) -> ScriptedServer {
    ScriptedServer(clock, script)
  }

  private func loader(_ server: ScriptedServer) -> BodyLoader {
    BodyLoader(transport: server, policy: policy, network: network, clock: clock)
  }

  private func isTrialDue() -> Bool { policy.isTrialDue(for: host) }

  /// The host is known to need small pieces since `clock.time`.
  private func useSmallPieces() {
    for _ in 1...2 { policy.record(host: host, mode: .normal, outcome: .stalled, received: 14_000, sent: policy.date) }
    policy.record(host: host, mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: policy.date)
  }

  /// On a busy Mac work may be late, also after the clock has settled.
  private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 1...500 {
      await clock.settle()
      if condition() { return true }
    }
    return false
  }

  /// The result of a load and when it came, while the clock moves by `limit` at the most.
  private func result(
    of loader: BodyLoader, _ kind: BodyKind = .feed, _ validator: BodyValidator? = nil, within limit: Duration = .seconds(400)
  ) async -> (Result<Body, any Error>, Duration)? {
    let start = clock.time
    let done = Mutex<(Result<Body, any Error>, Duration)?>(nil)
    let load = Task { [clock] in
      let result: Result<Body, any Error>
      do { result = .success(try await loader.load(url, as: kind, validator: validator)) } catch { result = .failure(error) }
      done.withLock { $0 = (result, clock.time - start) }
    }
    await clock.settle()
    while done.withLock({ $0 == nil }), clock.time - start < limit { await clock.advance(by: .seconds(1)) }
    load.cancel()
    await load.value
    return done.withLock { $0 }
  }

  /// The feed of Завтракаст on a network that silences its host: 36 KB/s in small pieces, measured on both phones.
  @Test func aFeedOnASilencedHostLoadsWithinItsLimit() async throws {
    let feed = bytes(1_692_569)
    let server = server { request, _ in ScriptedServer.answer(request, feed, limit: 16_384, after: .milliseconds(900)) }
    let (result, time) = try #require(await result(of: loader(server)))
    #expect(try result.get().data == feed)
    #expect(time > .seconds(45) && time < .seconds(70), "\(time)")
    #expect(server.peak == 4)
    #expect(server.requests[0].range == nil && server.calls[1].time < .seconds(9), "small pieces after the first silence")
    #expect(server.requests.dropFirst().allSatisfy { $0.range!.count <= 8_192 && $0.isHostSuspected && $0.ifRange == "\"v1\"" })
    #expect(server.requests.compactMap(\.range?.lowerBound).min() == 16_384, "what came is kept")
    #expect(policy.currentMode(for: host) == .normal, "one stall is no verdict")
  }

  @Test func aHostKnownForSmallPiecesGetsThemAtOnce() async throws {
    useSmallPieces()
    let body = bytes(70_000)
    let server = server { request, _ in ScriptedServer.answer(request, body, limit: 16_384, after: .milliseconds(100)) }
    let (result, time) = try #require(await result(of: loader(server)))
    #expect(try result.get().data == body)
    #expect(time <= .seconds(1) && server.requests.allSatisfy { $0.range?.count ?? .max <= 8_192 })
  }

  /// Judged as a trial it would have failed, and the sound would stay in small pieces for ten more minutes.
  @Test func aSmallCoverWhileATrialIsDueChangesNothing() async throws {
    useSmallPieces()
    await clock.advance(by: .seconds(61))
    #expect(isTrialDue())
    let cover = bytes(70_000)
    let server = server { request, _ in ScriptedServer.answer(request, cover) }
    _ = try #require(await result(of: loader(server), .cover)).0.get()
    #expect(isTrialDue() && policy.currentMode(for: host) == .smallPieces)

    // It may also have begun before the verdict.
    policy.recordBody(host: host, mode: .normal, outcome: .succeeded, received: 70_000, sent: policy.date)
    #expect(isTrialDue())
    policy.record(host: host, mode: .normal, outcome: .succeeded, received: 70_000, sent: policy.date)
    #expect(!isTrialDue(), "that is what must not happen")
  }

  @Test(arguments: [false, true]) func aHangingFeedWithoutANetworkSaysNothingAboutItsHost(goesLater: Bool) async throws {
    if !goesLater { network.set(TestNetwork.none) }
    let server = server { _, _ in [] }
    let loader = loader(server)
    #expect(await eventually { loader.network.state.isSatisfied == goesLater })
    for _ in 1...4 {
      if goesLater {
        network.set(TestNetwork.home)
        let load = Task { try await loader.load(url, as: .feed) }
        await clock.advance(by: .seconds(3))
        network.set(TestNetwork.none)
        await clock.advance(by: .seconds(20))
        await #expect(throws: BodyError.offline) { try await load.value }
      } else {
        let (result, time) = try #require(await result(of: loader))
        #expect(throws: BodyError.offline) { try result.get() }
        #expect(time < .seconds(8))
      }
      #expect(policy.currentMode(for: host) == .normal)
    }
    // The same with a network, where only small pieces pass.
    network.set(TestNetwork.home)
    let body = bytes(50_000)
    let silencing = self.loader(self.server { request, _ in ScriptedServer.answer(request, body, limit: 16_384) })
    for _ in 1...2 { _ = try #require(await result(of: silencing)).0.get() }
    #expect(policy.currentMode(for: host) == .smallPieces)
  }

  /// No byte for 8 s is not a silenced host: the first request stays beside the piece, and its answer is taken.
  @Test func aServerThatIsSlowToBeginIsWaitedFor() async throws {
    let body = bytes(300_000)
    let server = server { ScriptedServer.answer($0, body, ranges: false, after: .seconds($1 == 1 ? 8 : 30)) }
    let (result, time) = try #require(await result(of: loader(server)))
    #expect(try result.get().data == body)
    #expect(time <= .seconds(9) && server.requests.count == 2)
  }

  @Test func aServerWithoutRangesIsNotAskedForEver() async throws {
    let body = bytes(100_000)
    let server = server { request, _ in ScriptedServer.answer(request, body, ranges: false, limit: 16_384) }
    let (result, time) = try #require(await result(of: loader(server)))
    #expect(throws: BodyError.timedOut) { try result.get() }
    #expect(time < .seconds(40) && server.requests.count <= 5)
  }

  @Test(arguments: [(BodyKind.feed, 180.0), (.search, 15), (.page, 30)])
  func anEndlessTrickleEndsAtTheLimit(kind: BodyKind, limit: Double) async throws {
    let body = bytes(100_000)
    let server = server { request, _ in
      Array(ScriptedServer.answer(request, body, limit: 1)) + (0..<500).flatMap { _ in [.wait(.seconds(1)), .data(Data([1]))] }
    }
    let (result, time) = try #require(await result(of: loader(server), kind))
    #expect(throws: BodyError.timedOut) { try result.get() }
    #expect(time >= .seconds(limit) && time <= .seconds(limit + 2), "\(time)")
    #expect(await eventually { server.running.isEmpty })
  }

  @Test func withoutAByteItIsGivenUpEarly() async throws {
    let (result, time) = try #require(await result(of: loader(server { _, _ in [] })))
    #expect(throws: BodyError.timedOut) { try result.get() }
    #expect(time >= .seconds(20) && time <= .seconds(22), "\(time)")
  }

  // MARK: Versions

  @Test(arguments: [true, false]) func aBodyThatChangesBetweenPiecesIsLoadedAnew(hasValidator: Bool) async throws {
    useSmallPieces()
    let (old, new) = (bytes(60_000), bytes(61_000, seed: 9))
    let server = server { request, number in
      ScriptedServer.answer(request, number <= 5 ? old : new, etag: hasValidator ? number <= 5 ? "\"1\"" : "\"2\"" : nil, limit: 16_384)
    }
    let (result, _) = try #require(await result(of: loader(server)))
    let body = try result.get()
    #expect(body.data == new && body.validator?.etag == (hasValidator ? "\"2\"" : nil))
  }

  @Test func aBodyThatChangesEveryTimeIsGivenUp() async throws {
    useSmallPieces()
    let body = bytes(60_000)
    let server = server { ScriptedServer.answer($0, body, etag: "\"\($1)\"", limit: 16_384) }
    let (result, time) = try #require(await result(of: loader(server)))
    #expect(throws: BodyError.failed) { try result.get() }
    #expect(time < .seconds(60))
  }

  /// Some answer every `If-Range` with the whole body.
  @Test func aServerThatRefusesIfRangeIsAskedWithoutIt() async throws {
    let body = bytes(60_000)
    let server = server { request, _ in
      var asked = request
      if asked.ifRange != nil { asked.range = nil }
      return ScriptedServer.answer(asked, body, limit: 16_384)
    }
    let (result, _) = try #require(await result(of: loader(server)))
    #expect(try result.get().data == body)
  }

  // MARK: Errors

  @Test func aDeadServerIsGivenUpSoon() async throws {
    let server = server { _, _ in [.fail(URLError(.cannotConnectToHost))] }
    let (result, time) = try #require(await result(of: loader(server)))
    #expect(throws: BodyError.failed) { try result.get() }
    #expect(time <= .seconds(3) && server.requests.count == 3)
    let offline = self.server { _, _ in [.fail(URLError(.notConnectedToInternet))] }
    let (second, _) = try #require(await self.result(of: loader(offline)))
    #expect(throws: BodyError.offline) { try second.get() }
  }

  /// The filter cuts at 8 to 24 KB, so this is only a weak line: small pieces would be hundreds of connections.
  @Test func aStallAfterMuchGoesOnWhereItWas() async throws {
    let body = bytes(4_000_000)
    let server = server { request, number in
      ScriptedServer.answer(request, body, limit: number == 1 ? 1_000_000 : .max, after: .milliseconds(200))
    }
    let (result, time) = try #require(await result(of: loader(server)))
    #expect(try result.get().data == body)
    #expect(server.requests.map(\.range) == [nil, 1_000_000..<4_000_000] && time < .seconds(9))
  }

  /// The host let a long request through before, so the policy does not suspect it. But many usual connections shut it out.
  @Test func smallPiecesNeverGreetInTheUsualWay() async throws {
    let body = bytes(200_000)
    policy.hasPassed(host)
    let server = server { request, number in
      ScriptedServer.answer(request, body, limit: number == 1 ? 20_000 : .max)
        + (number == 1 ? [.fail(URLError(.networkConnectionLost))] : [])
    }
    let (result, _) = try #require(await result(of: loader(server)))
    #expect(try result.get().data == body)
    #expect(server.requests.count > 20 && server.requests.filter { !$0.isHostSuspected }.count == 1)
  }

  @Test func aRedirectToAHostInSmallPiecesCostsNoStall() async throws {
    useSmallPieces()
    let body = bytes(60_000)
    let server = server { ScriptedServer.answer($0, body, limit: $1 == 1 ? 0 : .max, finalURL: url) }
    let source = URL(string: "https://redirect.example.com/show")!
    let load = Task { [loader = loader(server)] in try await loader.load(source, as: .feed) }
    await clock.advance(by: .seconds(1))
    #expect(try await load.value.data == body)
    #expect(server.requests.dropFirst().allSatisfy { $0.url == url && $0.range!.count <= 8_192 })
  }

  /// Unpacked, 16 KB on the line look like a long request that passed.
  @Test func aCompressedBodySaysNothingToThePolicy() async throws {
    let server = server { request, _ in
      var head = ResponseHead(
        status: 200, info: RemoteInfo(total: 0, validator: nil, mimeType: "text/xml", acceptsRanges: false), rangeStart: 0,
        finalURL: request.url)
      head.isCompressed = true
      return [.head(head), .data(Data(count: 100_000)), .end]
    }
    let loader = loader(server)
    for _ in 1...2 { #expect(try #require(await result(of: loader)).0.get().data.count == 100_000) }
    #expect(server.requests.map(\.isHostSuspected) == [false, true])
  }

  /// Not in 150 small pieces, and not from the start.
  @Test func aCutInAHealthyBodyGoesOnWhereItWas() async throws {
    let body = bytes(500_000)
    let server = server { request, number in
      number == 1
        ? ScriptedServer.answer(request, body, limit: 200_000) + [.fail(URLError(.networkConnectionLost))]
        : ScriptedServer.answer(request, body)
    }
    let (result, _) = try #require(await result(of: loader(server)))
    #expect(try result.get().data == body)
    #expect(server.requests.map(\.range) == [nil, 200_000..<500_000])
  }

  @Test func aStatusIsToldAtOnce() async throws {
    let (result, _) = try #require(await result(of: loader(server { request, _ in ScriptedServer.status(404, request) })))
    #expect(throws: BodyError.status(404)) { try result.get() }
  }

  /// Hundreds of small requests may be too many for a server for a moment.
  @Test func aBusyServerBetweenPiecesIsWaitedFor() async throws {
    useSmallPieces()
    let body = bytes(100_000)
    let server = server { request, number in
      (6...9).contains(number) ? ScriptedServer.status(503, request) : ScriptedServer.answer(request, body)
    }
    let (result, _) = try #require(await result(of: loader(server)))
    #expect(try result.get().data == body)
  }

  @Test(arguments: ["file:///etc/hosts", "feed", "ftp://example.com/a"]) func anotherSchemeIsRefused(text: String) async {
    let server = server { _, _ in [] }
    await #expect(throws: BodyError.badAddress) { try await loader(server).load(URL(string: text)!, as: .feed) }
    #expect(server.requests.isEmpty)
  }

  @Test func aCancelledLoadEndsItsRequestsAndGivesItsPlaceBack() async throws {
    let server = server { _, _ in [] }
    let loader = loader(server)
    let loads = (1...4).map { _ in Task { try await loader.load(url, as: .feed) } }
    #expect(await eventually { server.running.count == 3 })
    for load in loads { load.cancel() }
    for load in loads { await #expect(throws: CancellationError.self) { try await load.value } }
    #expect(await eventually { server.running.isEmpty })
    let next = (1...3).map { _ in Task { try await loader.load(url, as: .feed) } }
    #expect(await eventually { server.running.count == 3 })
    for load in next { load.cancel() }
  }

  // MARK: The network and the clock

  @Test func anotherNetworkSendsAnewAndBlamesNobody() async throws {
    let body = bytes(300_000)
    let server = server { request, number in ScriptedServer.answer(request, body, limit: number == 1 ? 100_000 : .max) }
    let load = Task { [loader = loader(server)] in try await loader.load(url, as: .feed) }
    await clock.advance(by: .seconds(3))
    network.set(TestNetwork.cellular)
    await clock.settle()
    #expect(try await load.value.data == body)
    #expect(clock.time == .seconds(3))
    #expect(server.requests.map(\.range) == [nil, 100_000..<300_000])
  }

  /// With no episode open nobody else tells the policy.
  @Test func aChangeOfNetworkIsReportedToThePolicy() async throws {
    let loader = loader(server { _, _ in [] })
    // It must have heard of the first network. A loss of that and its return forget nothing.
    network.set(TestNetwork.none)
    #expect(await eventually { !loader.network.state.isSatisfied })
    network.set(TestNetwork.home)
    #expect(await eventually { loader.network.state.isSatisfied })
    useSmallPieces()
    network.set(TestNetwork.cellular)
    #expect(await eventually { policy.currentMode(for: host) == .normal })
    withExtendedLifetime(loader) {}
  }

  @Test func aSleepOfTheAppIsNobodysFault() async throws {
    let body = bytes(50_000)
    let server = server { request, number in number <= 2 ? [] : ScriptedServer.answer(request, body) }
    let load = Task { [loader = loader(server)] in try await loader.load(url, as: .search) }
    await clock.advance(by: .seconds(2))
    await clock.jump(by: .seconds(3_600))
    #expect(await eventually { server.calls.count == 2 && server.running.count == 1 }, "a new one")
    await clock.jump(by: .seconds(3_600))
    #expect(try await load.value.data == body)
    // A stall would have counted.
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: policy.date)
    #expect(policy.currentMode(for: host) == .normal)
  }

  // MARK: The queue

  @Test func threeBodiesAtOnceAndCoversLast() async throws {
    let body = bytes(100)
    let server = server { request, _ in ScriptedServer.answer(request, body, after: .seconds(1)) }
    let loader = loader(server)
    let kinds: [BodyKind] = [.feed, .feed, .feed, .cover, .cover, .archive, .feed, .page]
    var loads: [Task<Body, any Error>] = []
    for (number, kind) in kinds.enumerated() {
      loads.append(Task { try await loader.load(URL(string: "https://host\(number).example.com/\(number)")!, as: kind) })
      await clock.settle()
    }
    #expect(server.running.count == 3)
    await clock.advance(by: .seconds(5))
    for load in loads { _ = try await load.value }
    let paths = server.requests.map(\.url.lastPathComponent)
    #expect(Set(paths[..<3]) == ["0", "1", "2"] && Set(paths[3..<6]) == ["7", "6", "5"] && Set(paths[6...]) == ["3", "4"])
    #expect(server.peak == 3)
  }

  /// At home a refresh or a picture may take a minute.
  @Test func slowBodiesLeaveAPlaceForAShowAndForSearches() async throws {
    let server = server { _, _ in [] }
    let loader = loader(server)
    let slow = [BodyKind.cover, .cover, .archive, .cover].enumerated().map { number, kind in
      Task { try await loader.load(URL(string: "https://\(number).example.com/")!, as: kind) }
    }
    #expect(await eventually { server.running.count == 2 })
    let feeds = (1...2).map { _ in Task { try await loader.load(url, as: .feed) } }
    #expect(await eventually { server.running.count == 3 })
    let searches = (1...4).map { _ in Task { try await loader.load(url, as: .search) } }
    #expect(await eventually { server.running.count == 6 })
    // The feed is ahead of the covers.
    slow[0].cancel()
    #expect(await eventually { server.running.count == 6 && server.calls.count == 7 })
    for load in slow + feeds + searches { load.cancel() }
    #expect(await eventually { server.running.isEmpty })
  }

  /// Radio-t.com held both places for six covers, and those of a healthy host never had their turn.
  @Test func coversOfASilencedHostGoOneByOneAndDoNotHoldUpTheOthers() async throws {
    useSmallPieces()
    let server = server { request, _ in request.url.host() == host ? [] : ScriptedServer.answer(request, Data(count: 70_000)) }
    let loader = loader(server)
    let slow = (1...6).map { number in
      Task { try await loader.load(URL(string: "https://\(host)/\(number)")!, as: .cover) }
    }
    #expect(await eventually { server.running.count == 1 })
    for number in 1...6 {
      _ = try await loader.load(URL(string: "https://healthy.example.com/\(number)")!, as: .cover)
    }
    #expect(Set(server.running.map(\.url)).count == 1)
    // The next one of the host has its turn when the first is over.
    let first = try #require(server.running.first?.url.lastPathComponent)
    slow[Int(first)! - 1].cancel()
    #expect(await eventually { server.running.count == 1 && server.running[0].url.lastPathComponent != first })
    for load in slow { load.cancel() }
  }

  @Test func coversOfAHealthyHostLoadTwoAtATime() async throws {
    policy.hasPassed(host)
    let server = server { _, _ in [] }
    let loader = loader(server)
    let loads = (1...3).map { number in Task { try await loader.load(URL(string: "https://\(host)/\(number)")!, as: .cover) } }
    #expect(await eventually { server.running.count == 2 })
    for load in loads { load.cancel() }
  }

  /// The store asks again after a minute, and all that came would be asked for anew, for ever.
  @Test(arguments: [false, true]) func aCoverThatWasGivenUpGoesOnWhereItWas(hasChanged: Bool) async throws {
    let (old, new) = (bytes(300_000), bytes(300_000, seed: 3))
    let isBack = Atomic(false)
    let server = server { request, number in
      number == 1
        ? ScriptedServer.answer(request, old, limit: 100_000)
        : !isBack.load(ordering: .relaxed) ? [] : ScriptedServer.answer(request, hasChanged ? new : old, etag: hasChanged ? "\"v2\"" : "\"v1\"")
    }
    let loader = loader(server)
    let (first, _) = try #require(await result(of: loader, .cover))
    #expect(throws: BodyError.timedOut) { try first.get() }
    let before = server.requests.count
    isBack.store(true, ordering: .relaxed)
    let (second, _) = try #require(await result(of: loader, .cover))
    #expect(try second.get().data == (hasChanged ? new : old))
    #expect(server.requests[before...].first?.range?.lowerBound == 100_000)
  }

  @Test func fourPiecesAtOnceForAllBodies() async throws {
    let body = bytes(200_000)
    let server = server { request, _ in ScriptedServer.answer(request, body, limit: 16_384, after: .milliseconds(500)) }
    let loader = loader(server)
    let loads = [BodyKind.feed, .feed, .cover].map { kind in Task { try await loader.load(url, as: kind) } }
    await clock.advance(by: .seconds(80))
    for load in loads { #expect(try await load.value.data == body) }
    #expect(server.requests.filter { $0.range != nil }.count >= 66)
    #expect(server.peak <= 4)
  }

  /// The feeds have all the places for a minute. That is not the cover's time.
  @Test func waitingForAPieceDoesNotCount() async throws {
    useSmallPieces()
    let (feed, picture) = (bytes(400_000), bytes(60_000))
    let server = server { request, _ in ScriptedServer.answer(request, request.url == url ? feed : picture, after: .seconds(3)) }
    let loader = loader(server)
    let feeds = (1...2).map { _ in Task { try await loader.load(url, as: .feed) } }
    await clock.settle()
    let cover = Task { try await loader.load(URL(string: "https://feeds.example.com/cover")!, as: .cover) }
    await clock.advance(by: .seconds(150))
    for feed in feeds { #expect(try await feed.value.data.count == 400_000) }
    #expect(try await cover.value.data.count == 60_000)
  }
}

/// Against a real server and the real transport.
@Suite(.serialized, .timeLimit(.minutes(2))) struct BodyLoaderServerTests {
  /// A new URLSession may take 2 to 3 s to open its connection on a busy Mac (measured), and 20 s without a byte end a load.
  private static let factor = 4.0

  private let policy = HostPolicyStore()

  private func loader(_ network: TestNetwork = TestNetwork(), factor: Double = 1) -> BodyLoader {
    BodyLoader(transport: URLSessionTransport(), policy: policy, network: network, clock: QuickClock(factor))
  }

  @Test(arguments: ["chunked", "close", "gzip", "no ranges"]) func everyFormOfABodyLoads(form: String) async throws {
    let plain = Data(String(repeating: "kotcast\n", count: 5_000).utf8)
    let server = try await LocalAudioServer(data: form == "gzip" ? TransportTests.packed : plain) {
      $0.contentType = "application/rss+xml; charset=utf-8"
      $0.chunked = form == "chunked"
      $0.ranges = form != "no ranges"
      $0.headers = form == "gzip" ? ["Content-Encoding": "gzip"] : form == "close" ? ["Content-Length": ""] : [:]
      $0.redirectFrom = "/old"
    }
    defer { server.stop() }
    let body = try await loader().load(server.url(path: "/old"), as: .feed)
    #expect(body.data == plain && body.finalURL == server.url && !body.isNotModified)
    #expect(body.mimeType == "application/rss+xml" && body.validator == BodyValidator(etag: "\"v1\""))

    let again = try await loader().load(server.url, as: .feed, validator: body.validator)
    #expect(again == Body(data: Data(), finalURL: server.url, mimeType: "application/rss+xml", validator: body.validator, isNotModified: true))
  }

  /// Its time at 36 KB/s is measured above, on a clock that no busy Mac can disturb.
  @Test(arguments: [false, true]) func aSilencedFeedComesWholeInSmallPieces(isChunked: Bool) async throws {
    let feed = bytes(isChunked ? 200_000 : 1_692_569)
    let server = try await LocalAudioServer(data: feed) {
      $0.stallAfter = 16_384
      $0.chunked = isChunked
    }
    defer { server.stop() }
    #expect(try await loader(factor: Self.factor).load(server.url, as: .feed).data == feed)
    #expect(server.requests.dropFirst().allSatisfy { $0.range != nil } && server.connections == server.requests.count)
  }

  @Test func aFeedThatChangesBetweenPiecesIsNeverGlued() async throws {
    let new = bytes(120_000, seed: 5)
    let server = try await LocalAudioServer(data: bytes(110_000)) {
      $0.stallAfter = 16_384
      $0.onRequest = { number, config in
        guard number == 6 else { return }
        (config.data, config.etag) = (new, "\"v2\"")
      }
    }
    defer { server.stop() }
    let body = try await loader(factor: Self.factor).load(server.url, as: .feed)
    #expect(body.data == new && body.validator?.etag == "\"v2\"")
  }

  /// Announced or not.
  @Test(arguments: [false, true]) func aBodyOverTheLimitIsRefused(isChunked: Bool) async throws {
    let server = try await LocalAudioServer(data: Data(count: Int(BodyKind.search.sizeLimit) + 1)) { $0.chunked = isChunked }
    defer { server.stop() }
    await #expect(throws: BodyError.tooLarge) { try await loader().load(server.url, as: .search) }
  }

  @Test func aTrickleOverARealConnectionEnds() async throws {
    let server = try await LocalAudioServer(data: bytes(100_000)) { $0.bytesPerSecond = 50 }
    defer { server.stop() }
    await #expect(throws: BodyError.timedOut) { try await loader(factor: 40).load(server.url, as: .search) }
  }

  @Test func aServerThatIsGoneFailsAndWithoutANetworkItIsOffline() async throws {
    let server = try await LocalAudioServer(data: bytes(10)) { $0.offline = true }
    defer { server.stop() }
    await #expect(throws: BodyError.failed) { try await loader(factor: Self.factor).load(server.url, as: .feed) }
    let offline = loader(TestNetwork(TestNetwork.none))
    // The path is known a moment after the start.
    var last: (any Error)?
    for _ in 1...3 where last as? BodyError != .offline {
      do { _ = try await offline.load(server.url, as: .feed) } catch { last = error }
    }
    #expect(last as? BodyError == .offline)
    #expect(policy.currentMode(for: "127.0.0.1") == .normal)
  }
}
