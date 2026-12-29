import Foundation
import Synchronization
import Testing

@testable import AudioCore

private let perSecond = 1000.0
private let length = 600.0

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

/// Serves zeros of one file at once, and fails in the ways a test says.
private final class MoodyTransport: Transport {
  enum Mood: CaseIterable { case fine, silent, cut, refuses, busy }
  let mood = Mutex(Mood.fine)
  let validator = Mutex(1)

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let mailbox = Mailbox()
    let total = Int64(length * perSecond)
    let mine = "\(validator.withLock { $0 })"
    func head(_ status: Int, _ start: Int64) {
      let info = RemoteInfo(total: status < 300 ? total : 0, validator: mine, mimeType: "audio/mpeg", acceptsRanges: true)
      mailbox.push(.head(ResponseHead(status: status, info: info, rangeStart: start, finalURL: request.url)))
    }
    switch mood.withLock({ $0 }) {
    case .silent: break
    case .cut: mailbox.finish(throwing: URLError(.notConnectedToInternet))
    case .refuses:
      head(404, 0)
      mailbox.finish()
    case .busy:
      head(503, 0)
      mailbox.finish()
    case .fine:
      let isWhole = request.ifRange.map { $0 != mine } ?? false
      let range = isWhole ? 0..<total : (request.range ?? 0..<total).clamped(to: 0..<total)
      head(isWhole ? 200 : 206, range.lowerBound)
      // At most 40 s of sound in one answer, then the line breaks.
      let part = min(range.count, 40_000)
      mailbox.push(.data(Data(count: part)))
      mailbox.finish(throwing: part < range.count ? URLError(.networkConnectionLost) : nil)
    }
    return mailbox.stream()
  }
}

/// Random commands and faults, then everything is well again. The sound must come back by itself, the place must never move by
/// itself, and what is saved must be the place.
@MainActor private final class Storm {
  private let clock = ManualClock()
  private let ticks: TickClock
  private let engine: ScriptedEngine
  private let player: FilePlayer
  private let folder = FileManager.default.temporaryDirectory.appending(path: "Storm-\(UUID().uuidString)")
  private let library: EpisodeFiles
  private let store = MemoryStore()
  private let transport = MoodyTransport()
  private let network = TestNetwork()
  private let controller: PlayerController
  private let ids = ["a", "b", "c"].map { EpisodeID(rawValue: $0) }
  private var random: Seeded
  private let seed: UInt64

  private var steps: [String] = []
  private var problems: [String] = []
  private var pauses = 0, ends = 0
  /// The place may leap now.
  private var hasJumped = true
  private var last: (id: EpisodeID?, place: TimeInterval) = (nil, 0)

  init(seed: UInt64) {
    self.seed = seed
    random = Seeded(state: seed)
    engine = ScriptedEngine(clock)
    player = FilePlayer(engine, bytesPerSecond: perSecond, duration: length, stepBack: 2.5)
    ticks = TickClock(clock)
    library = EpisodeFiles(directory: folder)
    // On the clock of the test, so that trials of the normal mode come.
    let policy = HostPolicyStore(now: { [clock] in Date(timeIntervalSince1970: 1_000_000 + clock.time / .seconds(1)) })
    controller = PlayerController(
      engine: engine, library: library,
      makeFetcher: { [transport, network, clock] in
        clock.watch(Fetcher(file: $0, source: $1, transport: transport, policy: policy, network: network, clock: clock))
      }, listening: store, clock: ticks, policy: policy)
    controller.onEnded = { [weak self] _ in
      guard let self else { return }
      ends += 1
      hasJumped = true
      steps.append("ended")
      if self.controller.position < length - 1.5 { problems.append("ended at \(self.controller.position)") }
    }
  }

  deinit { try? FileManager.default.removeItem(at: folder) }

  private func pass(_ seconds: Double) async {
    for _ in 0..<Int(seconds * 4) {
      await ticks.advance(by: .milliseconds(250))
      player.step()
      check()
    }
  }

  private func check() {
    let place = controller.listening.position
    let tick = Double(controller.rate) * 0.25
    // A place in the last second, or sought behind the end before the length was known, is moved to one second before the end.
    let isLimited = last.place > length - 1 && place == length - 1
    // In a stall the player goes back to what surely sounded.
    let back = engine.snapshot.status == .waiting ? -2.6 : -0.3
    if controller.current == last.id, !hasJumped, !isLimited, !(back...tick + 1).contains(place - last.place) {
      problems.append("the place went from \(last.place) to \(place) by itself")
    }
    last = (controller.current, place)
    let now = engine.snapshot
    if now.status == .playing, !now.isSeeking, abs(now.time - place) > 0.3 + tick {
      problems.append("it sounds at \(now.time), the place is \(place)")
    }
    hasJumped = false
  }

  private func step() async {
    func pick<T>(_ values: [T]) -> T { values.randomElement(using: &random)! }
    switch Int.random(in: 0..<27, using: &random) {
    case 0...2:
      steps.append("play")
      controller.play()
    case 3:
      steps.append("pause")
      if controller.current != nil { pauses += 1 }
      controller.pause()
    case 4:
      steps.append("toggle")
      if controller.status != .paused, controller.current != nil { pauses += 1 }
      controller.toggle()
    case 5, 6:
      let place = Double.random(in: 0...620, using: &random)
      steps.append("seek \(Int(place))")
      hasJumped = true
      controller.seek(to: place)
    case 7:
      steps.append("skip")
      hasJumped = true
      controller.skip(pick([30, -15]))
    case 8...10:
      let id = pick(ids), plays = pick([true, true, true, false]), hint: TimeInterval? = pick([length, nil])
      steps.append("open \(id.rawValue), play \(plays)")
      hasJumped = true
      let source = FeedAudioSource(id: id, url: URL(string: "http://host/\(id.rawValue)")!)
      let opening = Task { await controller.open(source, durationHint: hint, play: plays) }
      if pick([true, false]) { await opening.value }
    case 11:
      steps.append("rebuild")
      controller.rebuild()
    case 12:
      steps.append("active")
      controller.appBecameActive()
    case 13:
      steps.append("background")
      controller.appEnteredBackground()
    case 14:
      controller.rate = pick([0.5, 1, 1.5, 3])
      steps.append("rate \(controller.rate)")
    case 15...17:
      let mood = pick(MoodyTransport.Mood.allCases)
      steps.append("server \(mood)")
      transport.mood.withLock { $0 = mood }
    case 18:
      let path = pick([TestNetwork.none, TestNetwork.home, TestNetwork.cellular])
      steps.append("network \(path.interfaces)")
      network.set(path)
    case 19:
      steps.append("file changed")
      transport.validator.withLock { $0 += 1 }
    case 20:
      let id = pick(ids)
      steps.append("remove \(id.rawValue)")
      try? await library.remove(id)
    case 21, 22:
      steps.append("stuck")
      player.getStuck(ahead: pick([0, 5]))
    case 23:
      steps.append("broken")
      engine.become { if $0.status != .idle { $0.status = .broken } }
    case 24:
      steps.append("paused by the system")
      engine.become { if $0.status == .playing || $0.status == .waiting { $0.status = .paused } }
    case 25:
      let isFull = pick([true, false])
      steps.append("store full \(isFull)")
      await store.fill(isFull)
    default:
      if controller.status != .playing, engine.snapshot.status != .playing {
        steps.append("slept")
        await clock.jump(by: .seconds(3600))
      }
    }
  }

  func run(rounds: Int) async {
    let source = FeedAudioSource(id: ids[0], url: URL(string: "http://host/a")!)
    await controller.open(source, durationHint: length, play: true)
    for round in 0..<rounds where problems.isEmpty {
      for _ in 0..<Int.random(in: 5...25, using: &random) {
        await step()
        await pass([0, 0.25, 1, 4].randomElement(using: &random)!)
      }
      steps.append("round \(round), all is well")
      transport.mood.withLock { $0 = .fine }
      network.set(TestNetwork.home)
      await store.fill(false)

      let isWanted = controller.status != .paused
      let (endsBefore, loadsBefore) = (ends, engine.loads)
      for _ in 0..<60 where controller.status != .playing && ends == endsBefore && isWanted { await pass(1) }
      if isWanted, controller.status != .playing, ends == endsBefore {
        problems.append("no sound after a minute: \(controller.status), \(controller.diagnostics), stuck \(player.isStuck)")
      }
      if engine.loads - loadsBefore > 8 { problems.append("\(engine.loads - loadsBefore) loads in that minute") }
      await pass(2)
      let place = controller.listening.position
      if let id = controller.current, !(await eventually(within: 3, { abs((await store.positions(id).last ?? 0) - place) < 1 })) {
        problems.append("saved \(await store.positions(id).last ?? -1), the place is \(place)")
      }
      let paused = engine.calls.count { $0 == .pause }
      if paused > pauses + ends { problems.append("\(paused) pauses of the engine, \(pauses) of the listener, \(ends) ends") }
    }
    print("storm seed \(seed): \(engine.loads) loads, \(ends) ends, \(problems.isEmpty ? "fine" : "\(problems.prefix(3))")")
    if !problems.isEmpty {
      Issue.record("storm seed \(seed): \(problems.prefix(3)), last steps: \(steps.suffix(45).joined(separator: ", "))")
    }
  }
}

/// `KOTCAST_STORM` is the number of seeds (each with five rounds when it is set), `KOTCAST_STORM_SEED` the first one.
@MainActor @Suite struct StormTests {
  @Test func whateverHappensTheSoundComesBackAndThePlaceStays() async throws {
    let count = environment("KOTCAST_STORM")
    let first = environment("KOTCAST_STORM_SEED") ?? 1
    let runs = (first..<first + (count ?? 8)).map { seed in
      Task { await Storm(seed: seed).run(rounds: count == nil ? 2 : 5) }
    }
    for run in runs { await run.value }
  }
}
