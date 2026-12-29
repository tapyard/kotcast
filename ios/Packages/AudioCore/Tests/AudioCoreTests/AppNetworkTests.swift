import Foundation
import Testing

@testable import AudioCore

private let id = EpisodeID(rawValue: "episode")

private func eventually(_ what: Comment, _ condition: () async -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(20)
  while !(await condition()) {
    guard ContinuousClock.now < deadline else {
      Issue.record(what)
      throw CancellationError()
    }
    try await Task.sleep(for: .milliseconds(5))
  }
}

/// The switch for mobile data, with a real fetcher, transport and server. The clock of the fetcher moves only when a test says so.
@Suite(.serialized, .timeLimit(.minutes(2))) final class AppNetworkTests {
  enum Way: CaseIterable { case wifi, allowed }

  private static let vpn = NetworkPath(isSatisfied: true, interfaces: ["cellular", "other"], gateways: ["10.0.0.1"])

  private let folder = FileManager.default.temporaryDirectory.appending(path: "AppNetworkTests-\(UUID().uuidString)")
  private let clock = ManualClock()
  private let audio = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })

  deinit { try? FileManager.default.removeItem(at: folder) }

  private func make(_ path: NetworkPath) async throws -> (LocalAudioServer, TestNetwork, AppNetwork) {
    let system = TestNetwork(path)
    let network = AppNetwork(transport: URLSessionTransport(), status: system, policy: HostPolicyStore(), clock: clock)
    return (try await LocalAudioServer(data: audio), system, network)
  }

  private func fetcher(_ server: LocalAudioServer, _ network: AppNetwork) throws -> (Fetcher, EpisodeFile) {
    let file = try EpisodeFile(directory: folder, id: id)
    let fetcher = Fetcher(
      file: file, source: FeedAudioSource(id: id, url: server.url), transport: network.episodes, policy: HostPolicyStore(),
      network: network.episodesStatus, clock: clock)
    return (clock.watch(fetcher), file)
  }

  private func state(_ network: AppNetwork) async -> AppNetwork.State {
    for await state in network.states() { return state }
    return AppNetwork.State()
  }

  private func open(_ way: Way, _ system: TestNetwork, _ network: AppNetwork) {
    switch way {
    case .wifi: system.set(TestNetwork.home)
    case .allowed: network.setMobileData(allowed: true)
    }
  }

  /// Without the gate the fetcher loads all of it, whatever the path says.
  @Test(arguments: Way.allCases) func notAByteGoesOverTheMobileNetworkAndThenItGoesOnByItself(way: Way) async throws {
    let (server, system, network) = try await make(Self.vpn)
    defer { server.stop() }
    network.setMobileData(allowed: false)
    let (fetcher, file) = try fetcher(server, network)
    await fetcher.start()
    await clock.advance(by: .seconds(60))
    #expect(server.connections == 0 && file.ranges.byteCount == 0)
    #expect(fetcher.state == .waitingForNetwork)
    #expect(await state(network).isHeldForWiFi)

    open(way, system, network)
    // The clock stands still: no pause has to run out.
    try await eventually("it does not go on") { fetcher.state == .complete }
    #expect(try file.read(at: 0, count: audio.count, version: file.version) == audio)
    #expect(await !state(network).isHeldForWiFi)
    await fetcher.stop()
  }

  @Test(arguments: Way.allCases) func theSwitchEndsARunningRequest(way: Way) async throws {
    let (server, system, network) = try await make(TestNetwork.cellular)
    defer { server.stop() }
    server.update { $0.bytesPerSecond = 200_000 }
    let (fetcher, file) = try fetcher(server, network)
    await fetcher.start()
    try await eventually("no bytes") { file.ranges.byteCount > 100_000 }

    network.setMobileData(allowed: false)
    try await eventually("it is not told") { fetcher.state == .waitingForNetwork }
    try await eventually("the connection stays open") { server.openConnections == 0 }
    let (loaded, connections) = (file.ranges.byteCount, server.connections)
    #expect(loaded < audio.count)
    await clock.advance(by: .seconds(60))
    #expect(file.ranges.byteCount == loaded && server.connections == connections)

    server.update { $0.bytesPerSecond = nil }
    open(way, system, network)
    try await eventually("it does not go on") { fetcher.state == .complete }
    #expect(server.requests.last?.range == "bytes=\(loaded)-599999", "from where it was")
    await fetcher.stop()
  }

  /// «Офлайн-режим», on Wi-Fi too: for episodes and for small files.
  @Test func switchedOffNothingLeavesTheApp() async throws {
    let (server, system, network) = try await make(TestNetwork.home)
    defer { server.stop() }
    server.update { $0.bytesPerSecond = 200_000 }
    let (fetcher, file) = try fetcher(server, network)
    await fetcher.start()
    try await eventually("no bytes") { file.ranges.byteCount > 100_000 }

    network.setOff(true)
    try await eventually("it is not told") { fetcher.state == .waitingForNetwork }
    try await eventually("the connection stays open") { server.openConnections == 0 }
    let (loaded, connections) = (file.ranges.byteCount, server.connections)
    var now = await state(network)
    #expect(now.isOff && !now.isOnline && !now.isHeldForWiFi)
    await #expect(throws: BodyError.offline) { try await network.bodies.load(server.url, as: .feed) }
    // Another network changes nothing.
    system.set(TestNetwork.cellular)
    system.set(TestNetwork.home)
    await clock.advance(by: .seconds(60))
    #expect(file.ranges.byteCount == loaded && server.connections == connections)

    server.update { $0.bytesPerSecond = nil }
    network.setOff(false)
    try await eventually("it does not go on") { fetcher.state == .complete }
    #expect(server.requests.last?.range == "bytes=\(loaded)-599999", "from where it was")
    now = await state(network)
    #expect(!now.isOff && now.isOnline)
    await fetcher.stop()
  }

  /// A feed on its way is given up at once, and its caller hears that there is no network, not that it was cancelled.
  @Test func switchedOffASmallFileEndsAtOnce() async throws {
    let (server, _, network) = try await make(TestNetwork.home)
    defer { server.stop() }
    server.update { $0.bytesPerSecond = 20_000 }
    let load = Task { try await network.bodies.load(server.url, as: .feed) }
    try await eventually("not asked") { server.openConnections == 1 }
    network.setOff(true)
    await #expect(throws: BodyError.offline) { try await load.value }
    try await eventually("the connection stays open") { server.openConnections == 0 }
    server.update { $0.bytesPerSecond = nil }
    network.setOff(false)
    try await eventually("it stays off") { (try? await network.bodies.load(server.url, as: .feed).data.count) == audio.count }
    // One that its caller gives up is still cancelled.
    server.update { $0.bytesPerSecond = 20_000 }
    let other = Task { try await network.bodies.load(server.url, as: .feed) }
    try await eventually("not asked") { server.openConnections == 1 }
    other.cancel()
    await #expect(throws: CancellationError.self) { try await other.value }
  }

  @Test func leavingWiFiEndsARunningRequest() async throws {
    let (server, system, network) = try await make(TestNetwork.home)
    defer { server.stop() }
    network.setMobileData(allowed: false)
    server.update { $0.bytesPerSecond = 200_000 }
    let (fetcher, file) = try fetcher(server, network)
    await fetcher.start()
    try await eventually("no bytes") { file.ranges.byteCount > 100_000 }
    #expect(await !state(network).isHeldForWiFi)
    system.set(TestNetwork.cellular)
    try await eventually("it goes on") { fetcher.state == .waitingForNetwork && server.openConnections == 0 }
    let connections = server.connections
    await clock.advance(by: .seconds(60))
    #expect(server.connections == connections)
    await fetcher.stop()
  }

  @Test func onWiFiTheSwitchTouchesNothing() async throws {
    let (server, _, network) = try await make(NetworkPath(isSatisfied: true, interfaces: ["wifi", "cellular", "other"]))
    defer { server.stop() }
    server.update { $0.bytesPerSecond = 400_000 }
    let (fetcher, file) = try fetcher(server, network)
    await fetcher.start()
    try await eventually("no bytes") { file.ranges.byteCount > 0 }
    network.setMobileData(allowed: false)
    network.setMobileData(allowed: true)
    network.setMobileData(allowed: false)
    try await eventually("it stops") { fetcher.state == .complete }
    #expect(server.requests.map(\.range) == ["bytes=0-65535", "bytes=65536-599999"], "one to learn the size, one for the rest")
    await fetcher.stop()
  }

  /// A start on the mobile network: the fetcher may be quicker than the first report of the system.
  @Test func beforeThePathIsKnownNothingIsLoaded() async throws {
    final class Unknown: NetworkStatus { func paths() -> AsyncStream<NetworkPath> { AsyncStream { _ in } } }
    let server = try await LocalAudioServer(data: audio)
    defer { server.stop() }
    let network = AppNetwork(transport: URLSessionTransport(), status: Unknown(), policy: HostPolicyStore(), clock: clock)
    network.setMobileData(allowed: false)
    let (fetcher, _) = try fetcher(server, network)
    await fetcher.start()
    await clock.advance(by: .seconds(5))
    #expect(server.connections == 0)
    #expect(await !state(network).isHeldForWiFi, "that is not known")
    network.setMobileData(allowed: true)
    try await eventually("it does not go on") { fetcher.state == .complete }
    await fetcher.stop()
  }

  @Test func feedsAndCoversLoadWhileTheEpisodesWait() async throws {
    let (server, _, network) = try await make(TestNetwork.cellular)
    defer { server.stop() }
    network.setMobileData(allowed: false)
    try await eventually("not held") { await self.state(network).isHeldForWiFi }
    let body = try await network.bodies.load(server.url, as: .cover)
    #expect(body.data == audio && body.finalURL == server.url)
  }

  @Test func theStateFollowsTheNetwork() async throws {
    let (server, system, network) = try await make(TestNetwork.home)
    server.stop()
    var states = network.states().makeAsyncIterator()
    var expected = AppNetwork.State()
    expected.path = TestNetwork.home
    #expect(await states.next() == expected)
    system.set(TestNetwork.none)
    #expect(await states.next()?.isOnline == false)
    network.setMobileData(allowed: false)
    system.set(TestNetwork.home)
    #expect(await states.next() == expected, "the switch alone changed nothing to tell")
    system.set(TestNetwork.cellular)
    expected.path = TestNetwork.cellular
    (expected.isHeldForWiFi, expected.isMobileOnly) = (true, true)
    #expect(await states.next() == expected)
  }
}
