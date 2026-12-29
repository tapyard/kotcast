import Foundation
import Testing

@testable import AudioCore

private let perSecond = Double(AudioFixtures.toneBytesPerSecond)

private struct Seeded: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
    return z ^ z >> 31
  }
}

private func environment(_ name: String) -> UInt64? { ProcessInfo.processInfo.environment[name].flatMap(UInt64.init) }

/// The whole player in a lift: a real server and a network that goes away inside the transport. The judge is `Lift`.
@MainActor private struct SimulatedLift {
  let server: LocalAudioServer
  let transport = OutageTransport(URLSessionTransport())
  let network = TestNetwork()
  let judge: Lift
  private let app: AppNetwork?

  /// `proxy`: everything goes through it, and through all that `AppNetwork` puts in between.
  init(seconds: Double, seed: UInt64, speed: Double, proxy: LocalProxy? = nil) async throws {
    let times = Int((seconds / 600).rounded(.up))
    server = try await LocalAudioServer(data: AudioFixtures.longTone(times)) { @Sendable in $0.bytesPerSecond = Int(speed * perSecond) }
    var url = server.url
    if let proxy {
      let clock = ContinuousClock()
      let app = AppNetwork(
        transport: transport, status: network, policy: HostPolicyStore(), clock: clock,
        probe: ProxyProbe(host: "127.0.0.1", port: UInt16(url.port!), clock: clock))
      app.setProxy(nil, password: nil)
      app.setProxy(proxy.settings(), password: "secret")
      for await state in app.states() where state.proxy == .works { break }
      url = URL(string: "http://show.localhost:\(url.port!)\(LocalAudioServer.path)")!
      self.app = app
    } else {
      app = nil
    }
    judge = try await Lift(
      url: url, length: Double(times) * 600, seed: seed, transport: app?.episodes ?? transport,
      network: app?.episodesStatus ?? network)
  }

  /// One outage. From its end on data comes at `speed` times real time.
  func outage(
    after playing: TimeInterval, _ length: Lift.Length, _ kind: OutageTransport.Outage = .cut, speed: Double,
    isReported: Bool, soundAfter: TimeInterval? = nil, jumpLimit: TimeInterval = Lift.planJumpLimit
  ) async throws {
    func set(_ outage: OutageTransport.Outage?) {
      transport.setOutage(outage)
      if isReported { network.set(outage == nil ? TestNetwork.home : TestNetwork.none) }
    }
    let name =
      "\(kind == .silent ? " silent" : "")\(isReported ? " reported" : ""), then \(String(format: "%.2f", speed))x"
    try await judge.outage(
      after: playing, length,
      Lift.Fault(
        name: name, begin: { set(kind) },
        end: {
          server.update { $0.bytesPerSecond = Int(speed * perSecond) }
          set(nil)
        }),
      soundAfter: soundAfter, jumpLimit: jumpLimit)
  }
}

/// `KOTCAST_LIFT` is the number of outages, `KOTCAST_LIFT_SEED` repeats a run.
@MainActor @Suite(.serialized) struct LiftTests {
  /// A jump of up to 0.25 s passes only if nothing was unheard and nothing rebuilt: look at the lines "jump over 0.10".
  @Test func theSoundComesBackAfterEveryOutage() async throws {
    try await outages(Int(environment("KOTCAST_LIFT") ?? 5))
  }

  private func outages(_ count: Int, proxy: LocalProxy? = nil) async throws {
    let seed = environment("KOTCAST_LIFT_SEED") ?? 1
    var random = Seeded(state: seed)
    // An outage and what sounds around it take 37 s of the episode on average; with 30 s it ended at the 96th of 100.
    let lift = try await SimulatedLift(seconds: 60 + Double(count) * 45, seed: seed, speed: 3, proxy: proxy)
    defer { lift.judge.sayTotal() }
    var short = 0
    for number in 0..<count {
      if number.isMultiple(of: 10) { short = number + Int.random(in: 0..<min(10, count - number), using: &random) }
      let more = Double.random(in: 1...6, using: &random)
      let kind: OutageTransport.Outage = [.cut, .cut, .silent].randomElement(using: &random)!
      // Packets that vanish without a word are noticed only after some seconds without a byte, so that may be heard.
      let isReported = Bool.random(using: &random) || kind == .silent && number == short
      try await lift.outage(
        after: .random(in: 0.5...6, using: &random), number == short ? .share(0.5) : .beyond(more), kind,
        speed: [1.3, 2, 3].randomElement(using: &random)!, isReported: isReported, jumpLimit: 0.25)
    }
    try await lift.judge.checkSavedPlace()
  }

  /// The same through a proxy, with all of `AppNetwork` in between. Long, so only with `KOTCAST_PROXY_LIFT`, the number of outages.
  @Test(.enabled(if: environment("KOTCAST_PROXY_LIFT") != nil)) func theSoundComesBackThroughAProxy() async throws {
    let proxy = try await LocalProxy()
    try await outages(Int(environment("KOTCAST_PROXY_LIFT") ?? 10), proxy: proxy)
    #expect(proxy.tunnels > 10)
  }

  /// On a slow line AVPlayer starts by itself with almost nothing in its buffer, and after a few such starts its clock used to
  /// run on through silence, mostly when several play at once: with eight it always came, with one
  /// or four it did not. The seed is the number of the player.
  ///
  /// The limit of the jump is wider here than the plan's 0.1 s. When AVPlayer starts by itself, the timebase of its item moves on
  /// in one step, by up to 0.19 s with eight players at once and hardly at all with one (measured); lines above 0.1 s say so.
  @Test func quickOutagesOnASlowLine() async throws {
    let players = (UInt64(1)...8).map { player in
      Task {
        let lift = try await SimulatedLift(seconds: 600, seed: player, speed: 1.3)
        for number in 0..<6 {
          // Not all back at the same moment: of 14 that were, AVPlayer left 1 in 9 dead until the rebuild, of 8 1 in 40, and of 8
          // that come half a second apart 1 in 320 (measured). A phone has one.
          let playing = number == 0 ? Double(player) * 0.5 : 0
          try await lift.outage(after: playing, .beyond(4), speed: 1.3, isReported: false, soundAfter: 0.5, jumpLimit: 0.25)
        }
        try await lift.judge.checkSavedPlace()
      }
    }
    for player in players { try await player.value }
  }

  /// The same judge with real trouble on the wire (`HostileServerTests.swift`). Declared last: placed before them, it made the
  /// eight players above start while another test starts eight of its own, and their first second was then not all heard.
  @Test func theSoundComesBackFromAHostileServer() async throws {
    try await hostileServerFaultsInARow()
  }
}
