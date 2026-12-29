import Foundation
import Synchronization
import Testing

@testable import AudioCore

private func eventually(_ what: Comment, _ condition: () async -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(30)
  while !(await condition()) {
    guard ContinuousClock.now < deadline else {
      Issue.record(what)
      throw CancellationError()
    }
    try await Task.sleep(for: .milliseconds(5))
  }
}

@Suite struct ProxySettingsTests {
  struct Pasted: Sendable {
    var text: String
    var kind = ProxySettings.Kind.http
    var host = "proxy.example.com"
    var port = 8080
    var login: String? = "user"
    var password: String? = "secret"
  }

  @Test(arguments: [
    Pasted(text: "http://user:secret@proxy.example.com:8080"),
    Pasted(text: "  HTTPS://user:secret@proxy.example.com:8080/\n", kind: .https),
    Pasted(text: "http://proxy.example.com:8080", login: nil, password: nil),
    Pasted(text: "http://user@proxy.example.com:8080", password: nil),
    Pasted(text: "http://user:@proxy.example.com:8080", password: nil),
    Pasted(text: "http://us%40er:s%3Ae%2Fc%25@proxy.example.com:8080", login: "us@er", password: "s:e/c%"),
    Pasted(text: "http://user:a/b#c@d:e?%zz@proxy.example.com:8080", password: "a/b#c@d:e?%zz"),
    Pasted(text: "https://user:secret@[2001:db8::1]:8080", kind: .https, host: "2001:db8::1"),
    Pasted(text: "https://user:secret@192.0.2.1", kind: .https, host: "192.0.2.1", port: 443),
    Pasted(text: "http://user:secret@192.0.2.1/", host: "192.0.2.1", port: 80),
  ]) func aPastedAddressIsRead(pasted: Pasted) throws {
    let (settings, password) = try #require(ProxySettings.parse(pasted.text))
    #expect(settings == ProxySettings(isOn: true, kind: pasted.kind, host: pasted.host, port: pasted.port, login: pasted.login))
    #expect(password == pasted.password)
  }

  @Test(arguments: [
    "", "proxy.example.com:8080", "ftp://proxy.example.com:1", "http://", "http://:8080", "http://user:secret@", "http://@proxy.example.com:1",
    "http://proxy.example.com:0", "http://proxy.example.com:65536", "http://proxy.example.com:x", "http://proxy.example.com:",
    "http://a b:1", "http://proxy.example.com:1/path", "http://proxy.example.com/path", "http://[::1", "http://[nonsense]:1", "http://2001:db8::1:8080",
  ]) func anythingElseIsRefused(text: String) {
    #expect(ProxySettings.parse(text) == nil)
  }

  @Test func thePasswordShowsNowhere() throws {
    let server = try #require(ProxyServer(ProxySettings(isOn: true, host: "192.0.2.1", port: 1, login: "listener7"), password: "secret"))
    var request = RangeRequest(url: URL(string: "https://example.com/")!)
    request.proxy = server
    var dumped = ""
    dump(request, to: &dumped)
    dump(server, to: &dumped)
    for text in ["\(server)", String(reflecting: server), "\(request)", String(reflecting: request), dumped] {
      #expect(!text.contains("secret") && !text.contains("listener7") && !text.contains("192.0.2.1"), "\(text)")
    }
    #expect(String(decoding: server.connect(to: "a:1"), as: UTF8.self).contains(Data("listener7:secret".utf8).base64EncodedString()))
  }

  @Test(arguments: [
    ("127.0.0.1", true), ("localhost", true), ("::1", true), ("[::1]", true), ("10.1.2.3", true), ("172.16.0.1", true), ("172.31.0.1", true),
    ("192.168.1.10", true), ("169.254.1.1", true), ("fe80::1", true), ("fd00::1", true), ("::ffff:192.168.1.1", true), ("NAS.local", true),
    ("nas.local.", true), ("router", true), ("172.32.0.1", false), ("192.0.2.1", false), ("2001:db8::1", false), ("example.com", false),
    ("mylocal", true), ("local.example.com", false), ("10.example.com", false),
  ]) func hostsOfTheHomeNeedNoProxy(host: String, isLocal: Bool) {
    #expect(ProxyServer.isLocal(host) == isLocal)
  }
}

/// Real proxies on this Mac.
@Suite(.serialized, .timeLimit(.minutes(1))) struct ProxyProbeTests {
  private func ask(
    _ settings: ProxySettings, _ password: String? = "secret", target: LocalAudioServer, clock: any Clock<Duration> = ContinuousClock()
  ) async throws -> ProxyProbe.Answer {
    let port = UInt16(target.url.port!)
    return await ProxyProbe(host: "127.0.0.1", port: port, clock: clock).ask(try #require(ProxyServer(settings, password: password)))
  }

  @Test func itTellsAGoodProxyFromAWrongPassword() async throws {
    let target = try await LocalAudioServer(data: Data(count: 10)), proxy = try await LocalProxy()
    let open = try await LocalProxy(login: nil), noPassword = try await LocalProxy(login: "user:")
    let six = try await LocalProxy(isIPv6: true)
    #expect(try await ask(proxy.settings(), target: target) == .works)
    #expect(try await ask(proxy.settings(host: "proxy.localhost"), target: target) == .works)
    #expect(try await ask(six.settings(), target: target) == .works)
    #expect(try await ask(six.settings(host: "[::1]"), target: target) == .works)
    #expect(try await ask(open.settings(login: nil), nil, target: target) == .works)
    #expect(try await ask(noPassword.settings(), nil, target: target) == .works)
    #expect(try await ask(proxy.settings(), "wrong", target: target) == .wrongPassword)
    #expect(try await ask(proxy.settings(), nil, target: target) == .wrongPassword)
    #expect(try await ask(proxy.settings(login: nil), nil, target: target) == .wrongPassword)
  }

  @Test func whateverElseItSaysOrDoesNotSayIsNoAnswer() async throws {
    let target = try await LocalAudioServer(data: Data(count: 10))
    for mode in [LocalProxy.Mode.answers(403), .answers(502), .breaks, .dead] {
      #expect(try await ask(try await LocalProxy(mode).settings(), target: target) == .notAnswering, "\(mode)")
    }
    let stopped = try await LocalProxy()
    let settings = stopped.settings()
    stopped.stop()
    #expect(try await ask(settings, target: target) == .notAnswering)
    // Its certificate is nobody's.
    #expect(try await ask(try await LocalProxy(isTLS: true).settings(), target: target) == .notAnswering)
  }

  /// The proxy hears one greeting for every request, and the usual one would soon shut it out where hosts are silenced.
  @Test func anHTTPSProxyIsNeverGreetedInTheUsualWay() async throws {
    let proxy = try await HelloServer { _ in .close }
    defer { proxy.stop() }
    let settings = ProxySettings(isOn: true, kind: .https, host: "127.0.0.1", port: proxy.url.port!)
    let server = try #require(ProxyServer(settings, password: nil))
    _ = await ProxyProbe(host: "127.0.0.1", port: UInt16(proxy.url.port!), clock: ContinuousClock()).ask(server)
    var request = RangeRequest(url: URL(string: "http://show.localhost:1/")!)
    request.proxy = server
    let probed = proxy.hellos.count
    do { for try await _ in URLSessionTransport().send(request) {} } catch {}
    #expect(probed > 0 && proxy.hellos.count > probed)
    #expect(proxy.hellos.allSatisfy { $0.offersTLS13 && !$0.offersTLS12 })
  }

  @Test func silenceHasALimitAndAnOutageIsNotTheFaultOfTheProxy() async throws {
    let target = try await LocalAudioServer(data: Data(count: 10)), proxy = try await LocalProxy(.silent)
    let start = ContinuousClock.now
    #expect(try await ask(proxy.settings(), target: target) == .notAnswering)
    #expect(ContinuousClock.now - start < .seconds(4))
    target.stop()
    #expect(try await ask(proxy.settings(), target: target, clock: QuickClock(4)) == .noNetwork)
  }
}

/// The rules, on a clock that the test moves, with a proxy that answers as the test says.
@Suite(.timeLimit(.minutes(1))) final class ProxyWayTests {
  private final class Probe: Sendable {
    let answers = Mutex<(next: ProxyProbe.Answer?, asked: [Duration])>((.works, []))
    var asked: [Duration] { answers.withLock { $0.asked } }
    func set(_ answer: ProxyProbe.Answer?) { answers.withLock { $0.next = answer } }
  }

  private static let url = URL(string: "https://cdn.example.com/a.mp3")!
  private static let settings = ProxySettings(isOn: true, host: "192.0.2.1", port: 8080, login: "user")

  private let clock = ManualClock()
  private let network = TestNetwork()
  private let probe = Probe()
  private let states = Mutex<[ProxyWay.Shown]>([])
  private let paths = Mutex<[NetworkPath]>([])
  private let server: ScriptedServer
  private let way: ProxyWay

  init() {
    let clock = clock
    let script = Current()
    server = ScriptedServer(clock) { request, _ in script.value.withLock { $0 }(request) }
    current = script
    let seen = Seen()
    way = ProxyWay(
      server, network, clock: clock,
      probe: { [probe] _ in
        probe.answers.withLock { $0.asked.append(clock.time) }
        while true {
          if let answer = probe.answers.withLock({ $0.next }) { return answer }
          try? await clock.sleep(for: .milliseconds(100))
        }
      }, onChange: { seen.add($0) })
    self.seen = seen
    // What was saved when the app started: nothing.
    way.setProxy(nil, password: nil)
  }

  private final class Current: Sendable {
    let value = Mutex<@Sendable (RangeRequest) -> [ScriptedServer.Step]>({ _ in [] })
  }
  private let current: Current
  /// Without it no request is ever answered.
  private func answer(_ script: @escaping @Sendable (RangeRequest) -> [ScriptedServer.Step]) {
    current.value.withLock { $0 = script }
  }

  private final class Seen: Sendable {
    private let list = Mutex<[ProxyWay.Shown]>([])
    var last: ProxyWay.Shown? { list.withLock { $0.last } }
    func add(_ state: ProxyWay.Shown) { list.withLock { $0.append(state) } }
  }
  private let seen: Seen

  private func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 1...500 {
      await clock.settle()
      if await condition() { return true }
    }
    return false
  }

  private var path: NetworkPath? {
    get async { for await path in way.paths() { return path }; return nil }
  }

  private func isMarked() async -> Bool { await path?.interfaces.contains { $0.hasPrefix("proxy") } ?? false }

  /// A request that is never answered.
  private func ask(_ url: URL = ProxyWayTests.url) -> Task<Void, any Error> {
    let stream = way.send(RangeRequest(url: url))
    return Task { for try await _ in stream {} }
  }

  private func enter(_ answer: ProxyProbe.Answer) async {
    probe.set(answer)
    way.setProxy(Self.settings, password: "secret")
    _ = await eventually { answer == .works ? await isMarked() : seen.last != .off }
  }

  @Test func withoutAProxyNothingIsAskedAndNothingChanges() async {
    way.setProxy(nil, password: nil)
    way.setProxy(ProxySettings(isOn: false, host: "192.0.2.1", port: 1), password: "secret")
    let load = ask()
    await clock.advance(by: .seconds(600))
    #expect(probe.asked.isEmpty && server.requests.map { $0.proxy == nil } == [true])
    #expect(await path == TestNetwork.home && seen.last == .off)
    load.cancel()
  }

  @Test func aProxyIsUsedOnlyWhenItHasProvenItself() async {
    #expect(await eventually { await path == TestNetwork.home })
    probe.set(nil)
    way.setProxy(Self.settings, password: "secret")
    let first = ask()
    #expect(await eventually { server.requests.count == 1 && probe.asked.count == 1 })
    #expect(seen.last == .off, "no answer yet")
    #expect(await !isMarked() && server.requests[0].proxy == nil)
    probe.set(.works)
    await clock.advance(by: .seconds(1))
    #expect(seen.last == .works)
    #expect(await isMarked(), "told as another network")
    let second = ask()
    let local = ask(URL(string: "http://192.168.1.10/a.mp3")!)
    #expect(await eventually { server.requests.count == 3 })
    #expect(server.requests.first { $0.url == Self.url && $0.proxy != nil } != nil)
    #expect(server.requests.first { $0.url != Self.url }?.proxy == nil)

    way.setProxy(nil, password: nil)
    #expect(await path == TestNetwork.home && seen.last == .off)
    for load in [first, second, local] { load.cancel() }
  }

  @Test(arguments: [ProxyProbe.Answer.wrongPassword, .notAnswering]) func aClearAnswerComesWithoutALoad(answer: ProxyProbe.Answer) async {
    await enter(answer)
    #expect(seen.last == (answer == .wrongPassword ? .wrongPassword : .notAnswering))
    #expect(await !isMarked())
    // Saved once more, it is asked once more.
    probe.set(.works)
    way.setProxy(Self.settings, password: "secret")
    #expect(await eventually { seen.last == .works })
  }

  @Test func anAddressThatCannotBeOneGetsItsAnswerToo() {
    way.setProxy(ProxySettings(isOn: true, host: "", port: 0), password: nil)
    #expect(seen.last == .notAnswering && probe.asked.isEmpty)
  }

  /// `URLSession` says nothing about it for 20 s.
  @Test func silenceIsNoticedInThreeSecondsAndTheDirectWayTakesOver() async {
    await enter(.works)
    probe.set(.notAnswering)
    await clock.advance(by: .seconds(100))
    let load = ask()  // the minute is over, so it asks at once
    #expect(await eventually { probe.asked.count == 2 })
    #expect(await eventually { seen.last == .notAnswering })
    load.cancel()

    probe.set(.works)
    way.setProxy(Self.settings, password: "secret")
    #expect(await eventually { seen.last == .works })
    await clock.advance(by: .seconds(30))
    let start = clock.time
    probe.set(.notAnswering)
    let silent = ask()
    await clock.advance(by: .seconds(4))
    #expect(probe.asked.last == start + .seconds(3))
    #expect(await !isMarked() && seen.last == .notAnswering)
    silent.cancel()
  }

  @Test func aDeadProxyCostsOneProbeAMinuteAndOnlyWhileSomethingLoads() async {
    await enter(.notAnswering)
    let loads = (1...20).map { _ in ask() }
    await clock.advance(by: .seconds(185))
    #expect(probe.asked.count == 4, "\(probe.asked)")
    #expect(server.requests.count == 20 && server.requests.allSatisfy { $0.proxy == nil })
    for load in loads { load.cancel() }
    for load in loads { _ = await load.result }
    await clock.advance(by: .seconds(3_600))
    #expect(probe.asked.count == 4)

    // It comes back.
    probe.set(.works)
    let next = ask()
    #expect(await eventually { await isMarked() })
    next.cancel()
  }

  /// In a lift nothing passes. That is no reason to go over to another way, where the hosts must be learned anew.
  @Test func anOutageLeavesTheWayAlone() async {
    await enter(.works)
    probe.set(.noNetwork)
    let load = ask()
    await clock.advance(by: .seconds(30))
    #expect(probe.asked.count >= 3)
    #expect(await isMarked() && seen.last == .works)
    load.cancel()
  }

  @Test func withoutANetworkNobodyIsAskedAndTheReturnAsks() async {
    network.set(TestNetwork.none)
    #expect(await eventually { await path == TestNetwork.none })
    way.setProxy(Self.settings, password: "secret")
    await clock.settle()
    #expect(probe.asked.isEmpty && seen.last == .off)
    network.set(TestNetwork.cellular)
    #expect(await eventually { seen.last == .works })
  }

  @Test func anAnswerThatComesTooLateIsNotBelieved() async {
    #expect(await eventually { await path == TestNetwork.home })
    probe.set(nil)
    way.setProxy(Self.settings, password: "secret")
    #expect(await eventually { probe.asked.count == 1 })
    way.setProxy(nil, password: nil)
    probe.set(.works)
    await clock.advance(by: .seconds(1))
    #expect(await !isMarked() && seen.last == .off)
  }

  /// iOS may have started the app in the background.
  @Test func aSavedProxyIsAskedOnlyWhenSomethingLoads() async {
    let way = ProxyWay(server, network, clock: clock, probe: { [probe, clock] _ in
      probe.answers.withLock { $0.asked.append(clock.time) }
      return .works
    })
    way.setProxy(Self.settings, password: "secret")
    network.set(TestNetwork.none)
    network.set(TestNetwork.cellular)
    await clock.advance(by: .seconds(120))
    #expect(probe.asked.isEmpty)
    let stream = way.send(RangeRequest(url: Self.url))
    #expect(await eventually { probe.asked.count == 1 })
    withExtendedLifetime(stream) {}
  }

  /// Our own download may fill the line, and the probe is late then.
  @Test func aFailedProbeWhileBytesComeThroughTheProxyChangesNothing() async {
    await enter(.works)
    answer { request in
      Array(ScriptedServer.answer(request, Data(count: 1_000_000), limit: 1))
        + (0..<400).flatMap { _ in [.wait(.milliseconds(500)), .data(Data(count: 10))] }
    }
    probe.set(nil)
    let load = ask()
    await clock.advance(by: .seconds(62))
    #expect(await eventually { probe.asked.count == 2 })
    // Bytes come while it waits for the answer.
    await clock.advance(by: .seconds(1))
    probe.set(.notAnswering)
    await clock.advance(by: .seconds(2))
    #expect(await isMarked() && seen.last == .works)
    load.cancel()
  }

  enum Fault: Sendable, CaseIterable { case silent, cut, forbidden, unavailable }

  private static func fail(_ fault: Fault, _ request: RangeRequest) -> [ScriptedServer.Step] {
    switch fault {
    case .silent: []
    case .cut: [.fail(URLError(.networkConnectionLost))]
    case .forbidden: ScriptedServer.status(403, request)
    case .unavailable: ScriptedServer.status(451, request)
    }
  }

  /// Some hosts shut out data centres, and the proxy is in one.
  @Test(arguments: Fault.allCases) func anEpisodeWhoseHostDoesNotTakeTheProxyLoadsDirectly(fault: Fault) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ProxyWayTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    await enter(.works)
    let audio = Data((0..<900_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    answer { $0.proxy == nil ? ScriptedServer.answer($0, audio, type: "audio/mpeg") : Self.fail(fault, $0) }
    let clock = clock, id = EpisodeID(rawValue: "episode")
    let policy = HostPolicyStore(now: { Date(timeIntervalSince1970: 1_000_000 + clock.time / .seconds(1)) })
    let file = try EpisodeFile(directory: folder, id: id)
    let fetcher = clock.watch(
      Fetcher(
        file: file, source: FeedAudioSource(id: id, url: Self.url), transport: way, policy: policy, network: way, clock: clock))
    await fetcher.start()
    let start = clock.time
    while file.ranges.byteCount == 0, clock.time - start < .seconds(60) { await clock.advance(by: .seconds(1)) }
    #expect(clock.time - start <= .seconds(fault == .silent ? 30 : 1), "\(clock.time - start)")
    await clock.advance(by: .seconds(120))
    #expect(fetcher.state == .complete)
    #expect(await isMarked() && seen.last == .works, "it is the host, not the proxy")
    await fetcher.stop()
  }

  @Test(arguments: Fault.allCases) func fromTheSecondTimeOnTheHostGoesDirectlyUntilTheNetworkChanges(fault: Fault) async {
    await enter(.works)
    let audio = Data(count: 1_000)
    answer { $0.proxy == nil ? ScriptedServer.answer($0, audio) : Self.fail(fault, $0) }
    func isProxied(_ url: URL = ProxyWayTests.url) async -> Bool {
      let before = server.requests.count
      let load = ask(url)
      await clock.advance(by: .seconds(10))
      load.cancel()
      return server.requests[before].proxy != nil
    }
    var ways: [Bool] = []
    for _ in 1...4 { ways.append(await isProxied()) }
    // A cut costs no time, and the word of the probe about it may come only with the next request.
    #expect(ways == [true, true, fault == .cut ? ways[2] : false, false])
    #expect(await isProxied(URL(string: "https://other.example.com/a.mp3")!), "every host for itself")
    // One that takes over from the proxy never greets in the usual way.
    #expect(server.requests.first { $0.proxy == nil }?.isHostSuspected == (fault != .silent))
    network.set(TestNetwork.cellular)
    #expect(await eventually { await path?.interfaces.contains("cellular") == true })
    #expect(await isProxied())
  }

  /// Then it is no fault of the proxy, and the fetcher has to hear of it.
  @Test func whatIsForbiddenOnBothWaysIsForbidden() async {
    await enter(.works)
    answer { ScriptedServer.status(403, $0) }
    for _ in 1...4 {
      var status: Int?
      do { for try await case .head(let head) in way.send(RangeRequest(url: Self.url)) { status = head.status } } catch {}
      #expect(status == 403)
    }
    #expect(server.requests.filter { $0.proxy != nil }.count == 4, "the host stays on the proxy")
  }

  /// Two proxies are two ways.
  @Test func anotherProxyIsAnotherNetwork() async {
    await enter(.works)
    let one = await path
    var other = Self.settings
    other.port = 9090
    way.setProxy(other, password: "secret")
    #expect(await eventually { seen.last == .works })
    let two = await path
    #expect(one != two && one?.isSatisfied == true && one.map { !$0.isSameNetwork(as: two!) } == true)
  }
}

/// All of it together: a real fetcher, transport, server and proxy. The name leads to this Mac, but not for URLSession.
@Suite(.serialized, .timeLimit(.minutes(2))) final class ProxyNetworkTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: "ProxyTests-\(UUID().uuidString)")
  private let audio = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
  private let policy = HostPolicyStore()

  deinit { try? FileManager.default.removeItem(at: folder) }

  private struct Setup {
    var server: LocalAudioServer
    var proxy: LocalProxy
    var network: AppNetwork
    var fetcher: Fetcher
    var file: EpisodeFile

    func stop() async {
      await fetcher.stop()
      server.stop()
      proxy.stop()
    }
  }

  private func make(_ mode: LocalProxy.Mode = .works, bytesPerSecond: Int? = nil) async throws -> Setup {
    let server = try await LocalAudioServer(data: audio) { $0.bytesPerSecond = bytesPerSecond }
    let proxy = try await LocalProxy(mode)
    let clock = QuickClock(2)
    let network = AppNetwork(
      transport: URLSessionTransport(), status: TestNetwork(), policy: policy, clock: clock,
      probe: ProxyProbe(host: "127.0.0.1", port: UInt16(server.url.port!), clock: clock))
    network.setProxy(nil, password: nil)
    let id = EpisodeID(rawValue: "episode")
    let file = try EpisodeFile(directory: folder, id: id)
    let url = URL(string: "http://show.localhost:\(server.url.port!)\(LocalAudioServer.path)")!
    let fetcher = Fetcher(
      file: file, source: FeedAudioSource(id: id, url: url), transport: network.episodes, policy: policy,
      network: network.episodesStatus, clock: ContinuousClock())
    return Setup(server: server, proxy: proxy, network: network, fetcher: fetcher, file: file)
  }

  private func state(_ network: AppNetwork) async -> AppNetwork.State.Proxy? {
    for await state in network.states() { return state.proxy }
    return nil
  }

  private func check(_ setup: Setup) async throws {
    try await eventually("it does not come whole") { setup.fetcher.state == .complete }
    #expect(try setup.file.read(at: 0, count: audio.count, version: setup.file.version) == audio)
  }

  /// Loaded through the proxy, on the way it begins to misbehave.
  @Test(arguments: [LocalProxy.Mode.dead, .silent, .answers(403), .answers(407)])
  func aProxyThatFailsInTheMiddleGivesWayToTheDirectWay(mode: LocalProxy.Mode) async throws {
    let setup = try await make(bytesPerSecond: 150_000)
    setup.network.setProxy(setup.proxy.settings(), password: "secret")
    try await eventually("it does not work") { await state(setup.network) == .works }
    await setup.fetcher.start()
    try await eventually("no bytes") { setup.file.ranges.byteCount > 100_000 }
    #expect(setup.proxy.connects.contains { $0.hasPrefix("show.localhost") })

    setup.proxy.set(mode)
    if case .answers = mode {
      // The running request stays as it is. The next one is refused.
      setup.network.setProxy(setup.proxy.settings(), password: "secret")
    }
    // With a 403 for new connections the running one still brings bytes, and that is enough for a proxy that works.
    if case .answers(403) = mode {} else {
      try await eventually("not noticed") { await state(setup.network) != .works }
    }
    setup.server.update { $0.bytesPerSecond = nil }
    try await check(setup)
    if case .answers(407) = mode { #expect(await state(setup.network) == .wrongPassword) }
    await setup.stop()
  }

  @Test(arguments: [LocalProxy.Mode.dead, .silent, .answers(403), .answers(407), .breaks])
  func aBadProxyFromTheStartIsNoObstacle(mode: LocalProxy.Mode) async throws {
    let setup = try await make(mode)
    setup.network.setProxy(setup.proxy.settings(), password: "secret")
    await setup.fetcher.start()
    try await check(setup)
    #expect(setup.proxy.tunnels == 0)
    await setup.stop()
  }

  @Test func onAndOffWhileItLoads() async throws {
    let setup = try await make(bytesPerSecond: 100_000)
    await setup.fetcher.start()
    try await eventually("no bytes") { setup.file.ranges.byteCount > 80_000 }
    // A verdict of the direct way.
    for _ in 1...2 { policy.record(host: "other.localhost", mode: .normal, outcome: .stalled, received: 14_000, sent: policy.date) }
    setup.network.setProxy(setup.proxy.settings(), password: "secret")
    try await eventually("not through the proxy") { setup.proxy.connects.contains { $0.hasPrefix("show.localhost") } }
    #expect(await policy.mode(for: "other.localhost") == .normal)
    let before = setup.file.ranges.byteCount
    try await eventually("it stops") { setup.file.ranges.byteCount > before + 50_000 }

    let requests = setup.server.requests.count
    setup.network.setProxy(nil, password: nil)
    try await eventually("not directly") { setup.server.requests.count > requests }
    let connects = setup.proxy.connects.count
    setup.server.update { $0.bytesPerSecond = nil }
    try await check(setup)
    #expect(setup.proxy.connects.count == connects)
    #expect(setup.server.requests.allSatisfy { $0.headers["proxy-authorization"] == nil })
    await setup.stop()
  }

  @Test func feedsGoThroughTheProxyToo() async throws {
    let setup = try await make()
    setup.network.setProxy(setup.proxy.settings(host: "proxy.localhost"), password: "secret")
    try await eventually("it does not work") { await state(setup.network) == .works }
    let before = setup.proxy.tunnels
    let url = URL(string: "http://feeds.localhost:\(setup.server.url.port!)\(LocalAudioServer.path)")!
    #expect(try await setup.network.bodies.load(url, as: .feed).data == audio)
    #expect(setup.proxy.tunnels > before)
    await setup.stop()
  }

  /// `KOTCAST_PROXY_URL` in the environment: 16 MB of a real episode through a real proxy. Neither is ever printed.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KOTCAST_PROXY_URL"] != nil)) func aRealProxy() async throws {
    let parsed = ProcessInfo.processInfo.environment["KOTCAST_PROXY_URL"].flatMap(ProxySettings.parse)
    let isUsable = parsed != nil
    try #require(isUsable)
    let clock = ContinuousClock(), policy = HostPolicyStore()
    let ways = Mutex<[Bool]>([])
    var transport = URLSessionTransport()
    transport.onFinished = { finished in
      ways.withLock { $0.append(finished.metrics?.transactionMetrics.last?.isProxyConnection ?? false) }
    }
    let network = AppNetwork(transport: transport, status: TestNetwork(), policy: policy, clock: clock)
    let start = clock.now
    network.setProxy(nil, password: nil)
    network.setProxy(parsed!.settings, password: parsed!.password)
    try await eventually("no answer") { await state(network) != .off }
    let answered = clock.now - start
    #expect(await state(network) == .works)
    let url = URL(string: "https://cdn.radio-t.com/rt_podcast1043.mp3")!
    var (bytes, first, begin) = (0, Duration.zero, clock.now)
    for try await event in network.episodes.send(RangeRequest(url: url, range: 0..<(16 << 20))) {
      guard case .data(let data) = event else { continue }
      if bytes == 0 { (first, begin) = (clock.now - begin, clock.now) }
      bytes += data.count
    }
    let seconds = (clock.now - begin) / .seconds(1)
    #expect(bytes == 16 << 20)
    try await eventually("no metrics") { ways.withLock { !$0.isEmpty } }
    #expect(ways.withLock { $0 } == [true])
    print(
      "real proxy (\(parsed!.settings.kind)): answered in \(answered), first byte after \(first),",
      "16 MB in \(seconds) s, \(Double(bytes) / seconds / 1e6) MB/s")
  }
}
