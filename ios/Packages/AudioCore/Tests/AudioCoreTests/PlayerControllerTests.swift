import Foundation
import Synchronization
import Testing

@testable import AudioCore

private let total = 600_000
private let perSecond = 1000  // 600 s

/// Never answers, or refuses everything, or has no network.
private final class DeadTransport: Transport {
  let requests = Mutex<[RangeRequest]>([])
  let refuses = Atomic(false)
  let fails = Atomic(false)
  let running = Atomic(0)
  /// The fetchers made with it.
  let made = Mutex<[EpisodeID]>([])

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    requests.withLock { $0.append(request) }
    running.add(1, ordering: .relaxed)
    let mailbox = Mailbox()
    mailbox.attach(Mailbox.Hooks(end: { self.running.subtract(1, ordering: .relaxed) }))
    if fails.load(ordering: .relaxed) { mailbox.finish(throwing: URLError(.notConnectedToInternet)) }
    if refuses.load(ordering: .relaxed) {
      let info = RemoteInfo(total: 0, validator: nil, mimeType: nil, acceptsRanges: false)
      mailbox.push(.head(ResponseHead(status: 404, info: info, rangeStart: 0, finalURL: request.url)))
      mailbox.finish()
    }
    return mailbox.stream()
  }

  var last: Int64? { requests.withLock { $0.last?.range?.lowerBound } }
  func count(_ id: EpisodeID) -> Int { requests.withLock { $0.count { $0.url.lastPathComponent == id.rawValue } } }
}

@MainActor private final class Bench {
  let clock = ManualClock()
  let ticks: TickClock
  let engine: ScriptedEngine
  let folder = FileManager.default.temporaryDirectory.appending(path: "PlayerController-\(UUID().uuidString)")
  let library: EpisodeFiles
  let store = MemoryStore()
  let transport = DeadTransport()
  let network = TestNetwork()
  let controller: PlayerController
  let a = EpisodeID(rawValue: "a"), b = EpisodeID(rawValue: "b"), c = EpisodeID(rawValue: "c")

  init() {
    engine = ScriptedEngine(clock)
    ticks = TickClock(clock)
    library = EpisodeFiles(directory: folder)
    let policy = HostPolicyStore()
    controller = PlayerController(
      engine: engine, library: library,
      makeFetcher: { [transport, network, clock] file, source in
        transport.made.withLock { $0.append(source.id) }
        return clock.watch(
          Fetcher(file: file, source: source, transport: transport, policy: policy, network: network, clock: clock))
      }, listening: store, clock: ticks, policy: policy)
  }

  deinit { try? FileManager.default.removeItem(at: folder) }

  /// A file with these seconds of sound on disk.
  @discardableResult func fill(_ id: EpisodeID, _ seconds: Range<Int>, total: Int = total) async throws -> EpisodeFile {
    let file = try await library.file(for: id)
    if file.info == nil {
      try file.begin(RemoteInfo(total: Int64(total), validator: "1", mimeType: "audio/mpeg", acceptsRanges: true))
    }
    try write(file, seconds.lowerBound * perSecond..<seconds.upperBound * perSecond)
    return file
  }

  func write(_ file: EpisodeFile, _ range: Range<Int>) throws {
    try file.write(Data(count: range.count), at: Int64(range.lowerBound), version: file.version)
  }

  func open(_ id: EpisodeID, play: Bool = true, hint: TimeInterval? = 600) async {
    let source = FeedAudioSource(id: id, url: URL(string: "http://host/\(id.rawValue)")!)
    await controller.open(source, durationHint: hint, play: play)
  }

  func pass(_ seconds: Double) async { await ticks.advance(by: .seconds(seconds)) }

  /// Playing `a` at 100 s, which is on disk up to `end`.
  func playing(at place: TimeInterval = 100, upTo end: Int = 200) async throws -> EpisodeFile {
    let file = try await fill(a, 0..<end)
    await store.set(ListeningState(position: place), a)
    await open(a)
    engine.sound()
    engine.forgetCalls()
    return file
  }

  var loads: [ScriptedEngine.Call] {
    engine.calls.filter { if case .load = $0 { true } else { false } }
  }
}

@MainActor @Suite(.timeLimit(.minutes(2))) struct PlayerControllerTests {
  private let bench = Bench()
  private var engine: ScriptedEngine { bench.engine }
  private var controller: PlayerController { bench.controller }
  private var a: EpisodeID { bench.a }
  private var b: EpisodeID { bench.b }

  // MARK: waiting

  @Test func playWhileNothingIsThereWaitsAndTouchesNothing() async throws {
    #expect(controller.status == .empty)
    await bench.open(a)
    #expect(controller.status == .starting)
    #expect(engine.calls == [.unload, .load(at: 0, playing: true, rate: 1)])
    engine.become { $0.needFrom = 0 }
    await bench.pass(1)
    #expect(controller.status == .waitingForNetwork)
    await bench.pass(60)
    #expect(engine.calls.count == 2)
    #expect(controller.fetchState == .waitingForNetwork)

    // The data comes, and the player does not notice.
    controller.rate = 1.5
    try await bench.fill(a, 0..<30)
    engine.become {
      $0.isSeeking = false
      $0.loadedAhead = 5
    }
    await bench.pass(0.5)
    #expect(engine.calls.dropFirst(2) == [.playNow])
    #expect(engine.rate == 1.5)
    #expect(controller.status == .starting)
    engine.sound()
    #expect(controller.status == .playing)
  }

  @Test func aStallIsNotTouchedAndADeadPlayerIsRebuiltAtTheSameSecond() async throws {
    let file = try await bench.playing(at: 190)
    controller.rate = 2
    await bench.pass(4.9)
    engine.stall(needFrom: 200_000)
    let place = engine.snapshot.time
    #expect(abs(place - 199.8) < 0.01)
    #expect(controller.status == .playing)
    await bench.pass(0.25)
    #expect(controller.status == .playing)
    await bench.pass(0.5)
    #expect(controller.status == .waitingForNetwork)
    await bench.pass(60)
    #expect(engine.calls == [])
    #expect(controller.position == place)

    // The bytes are there, the buffer stays empty.
    try bench.write(file, 200_000..<230_000)
    await bench.pass(0.25)
    #expect(controller.status == .starting)
    await bench.pass(3.25)
    #expect(engine.calls == [.load(at: place, playing: true, rate: 2)])
    #expect(controller.diagnostics.rebuilds == 1)
    #expect(controller.diagnostics.nudges == 0)
    #expect(controller.diagnostics.lastAction == .rebuild)
    #expect(controller.position == place)
  }

  /// As AVPlayer does behind a silent server, every 9 s: `playing` for a second, and nothing to play.
  @Test func aPlayerThatOnlyClaimsToPlayInAHoleIsStillWaiting() async throws {
    let file = try await bench.playing()
    controller.seek(to: 400)
    engine.become {
      $0.isSeeking = false
      $0.needFrom = 400_000
    }
    await bench.pass(1)
    #expect(controller.status == .waitingForNetwork)
    let shown = Mutex<[PlayerController.Status]>([])
    let ticker = Task {
      while !Task.isCancelled {
        shown.withLock { $0.append(controller.status) }
        await Task.yield()
      }
    }
    for _ in 0..<4 {
      engine.become { $0.status = .playing }
      await bench.pass(1.25)
      engine.become { $0.status = .waiting }
      await bench.pass(8)
    }
    ticker.cancel()
    #expect(Set(shown.withLock { $0 }) == [.waitingForNetwork])
    #expect(engine.calls == [.seek(400)])
    #expect(controller.diagnostics.rebuilds == 0 && controller.diagnostics.nudges == 0)
    // The clock went on for 5 s in all, and nothing sounded.
    #expect(engine.snapshot.time > 404 && controller.position == 400)
    #expect(controller.listening.position == 400 && !controller.listening.heard.contains { $0.to > 399 })

    // Sound is shown at once, also while there is little of it.
    try bench.write(file, 400_000..<450_000)
    let there = engine.snapshot.time
    engine.sound(ahead: 1)
    #expect(controller.status == .playing)
    await bench.pass(2)
    let last = try #require(controller.listening.heard.last)
    #expect(abs(controller.position - there - 2) < 0.3)
    #expect(last.from >= there && abs(last.to - there - 2) < 0.3)
  }

  @Test func aStallIsSavedAtOnce() async throws {
    _ = try await bench.playing()
    await bench.pass(1)
    #expect(await eventually { await bench.store.positions(a).last == 101 })
    await bench.pass(0.24)
    #expect(await bench.store.positions(a).last == 101)
    await bench.pass(0.02)  // a tick at 101.25 records it
    engine.stall(needFrom: 101_250)
    #expect(await eventually { await bench.store.positions(a).last == 101.25 })
  }

  @Test func aCoverPictureIsNotSoundOnDisk() async throws {
    let tag = 1_000_000, size = tag + total
    let file = try await bench.library.file(for: a)
    try file.begin(RemoteInfo(total: Int64(size), validator: "1", mimeType: nil, acceptsRanges: true))
    try file.write(AudioFixtures.id3Tag(size: tag), at: 0, version: 0)
    try bench.write(file, tag..<tag + 100 * perSecond)
    await bench.open(a)
    engine.become { $0.needFrom = 0 }
    #expect(abs(controller.diagnostics.secondsOnDisk - 100) < 0.01)
    engine.sound()
    engine.become { $0.time = 100 }
    // Without a read of the player the place is worked out from the time.
    engine.stall(needFrom: Int64(tag + 100 * perSecond))
    engine.become { $0.needFrom = nil }
    #expect(controller.diagnostics.secondsOnDisk < 0.5)
    engine.forgetCalls()
    await bench.pass(60)
    #expect(engine.calls == [])
    #expect(controller.downloaded.count == 1)
    #expect(abs(controller.downloaded[0].upperBound - 1.0 / 6) < 0.001)
    #expect(controller.downloaded[0].lowerBound == 0)
  }

  @Test func aGrowingBodyWithoutTheIndexIsNothingToPlay() async throws {
    let file = try await bench.fill(a, 0..<10)
    await bench.open(a)
    engine.become { $0.needFrom = 590_000 }
    engine.forgetCalls()
    for second in 10..<50 {
      try bench.write(file, second * perSecond..<(second + 1) * perSecond)
      await bench.pass(1)
    }
    #expect(controller.diagnostics.secondsOnDisk == 0)
    #expect(engine.calls == [])
    #expect(controller.status == .waitingForNetwork)
  }

  /// In a file with a changing bit rate the estimate may point into a hole while the buffer is full.
  @Test func theBufferCountsAsOnDisk() async throws {
    _ = try await bench.playing(at: 100, upTo: 50)
    engine.become {
      $0.status = .waiting
      $0.loadedAhead = 20
    }
    #expect(controller.diagnostics.secondsOnDisk == 20)
    await bench.pass(0.5)
    #expect(engine.calls == [.playNow])
  }

  @Test func shortSilencesDoNotFlicker() async throws {
    _ = try await bench.playing()
    for place in [150.0, 50, 170] {
      controller.seek(to: place)
      #expect(controller.status == .playing)
      await bench.pass(0.3)
      #expect(controller.status == .playing)
      engine.sound()
      #expect(controller.status == .playing)
      await bench.pass(1)
    }
    controller.pause()
    #expect(controller.status == .paused)
    controller.play()
    #expect(controller.status == .starting)
    await bench.pass(0.3)
    #expect(controller.status == .starting)
    engine.sound()
    #expect(controller.status == .playing)
    // A hole is shown, but not at once either.
    controller.seek(to: 400)
    engine.become { $0.needFrom = 400_000 }
    #expect(controller.status == .playing)
    await bench.pass(1)
    #expect(controller.status == .waitingForNetwork)
    // The player may say this for a moment at the edge of a slow download.
    controller.seek(to: 100)
    #expect(controller.status == .starting)
  }

  /// The system paused the player, or it cannot decode what it has.
  @Test func anEngineThatPausesByItselfIsRevivedWithoutAHotLoop() async throws {
    _ = try await bench.playing()
    engine.become { $0.status = .paused }
    engine.become { $0.loadedAhead = 0 }
    await bench.pass(3.5)
    #expect(bench.loads.count == 1)
    for _ in 0..<60 {
      await bench.pass(1)
      engine.become {
        $0.status = .paused
        $0.isSeeking = false
      }
    }
    #expect(bench.loads.count >= 5 && bench.loads.count <= 7)
    #expect(engine.calls.count == bench.loads.count)
  }

  /// A call or pulled headphones: the news comes a moment after the pause.
  @Test func aPauseOfTheSystemIsNotFoughtAtOnce() async throws {
    _ = try await bench.playing()
    var activations = 0
    controller.activateSession = { activations += 1 }
    await bench.pass(0.25)
    engine.become { $0.status = .paused }
    await bench.pass(0.5)
    #expect(engine.calls == [] && activations == 0)
    controller.pause()
    await bench.pass(5)
    #expect(engine.calls == [.pause] && activations == 0)
    #expect(controller.status == .paused)
  }

  /// In a stall the engine goes back to what surely sounded, and later begins there.
  @Test func aStepBackOfTheEngineIsFollowed() async throws {
    _ = try await bench.playing()
    await bench.pass(80)
    let heard = controller.listening.heard
    engine.become {
      $0.status = .waiting
      $0.time = 177.5
      $0.loadedAhead = 0
      $0.needFrom = 200_000
    }
    #expect(controller.position == 177.5)
    #expect(await eventually { await bench.store.positions(a).last == 177.5 })
    #expect(controller.listening.heard == heard)
    #expect(controller.listening.flag == nil && controller.listening.furthest == nil)
    #expect(controller.listening.segments.count == 1)
    engine.sound()
    await bench.pass(5)
    #expect(controller.listening.position == 182.5)
    #expect(controller.listening.segments.count == 1)
    #expect(engine.calls == [])
  }

  /// No hint, and the player is dead before it knew the length.
  @Test func withAnUnknownLengthAStuckPlayerIsRebuilt() async throws {
    try await bench.fill(a, 0..<500)
    await bench.open(a, hint: nil)
    engine.become { $0.needFrom = 0 }
    await bench.pass(4)
    #expect(bench.loads.count == 2)
    #expect(controller.status == .starting)
  }

  /// Nobody touches the phone.
  @Test func aServerThatRefusedIsAskedAgainWhileSoundIsWanted() async throws {
    bench.transport.refuses.store(true, ordering: .relaxed)
    _ = try await bench.playing(at: 100, upTo: 103)
    #expect(await eventually { controller.fetchState == .gone })
    await bench.pass(3)
    engine.stall(needFrom: 103_000)
    let before = bench.transport.count(a)
    await bench.pass(120)
    let asked = bench.transport.count(a) - before
    #expect((4...12).contains(asked), "\(asked)")
    bench.transport.refuses.store(false, ordering: .relaxed)
    await bench.pass(31)
    #expect(controller.fetchState != .gone)
  }

  @Test func aDiskThatWasFullIsTriedAgainWhileSoundIsWanted() async throws {
    // The library makes real files; the fetcher gets one with a disk that a test fills.
    let isFull = Mutex(true)
    var ops = FileOps()
    ops.freeSpace = { _ in isFull.withLock { $0 } ? 0 : .max }
    let file = try EpisodeFile(directory: bench.folder.appending(path: "full"), id: a, ops: ops, flushDelay: 1)
    let line = LineTransport(total: Int64(total), latency: .milliseconds(100), bytesPerSecond: 100_000, clock: bench.clock)
    let (clock, network) = (bench.clock, bench.network)
    let controller = PlayerController(
      engine: engine, library: bench.library,
      makeFetcher: {
        clock.watch(
          Fetcher(file: file, source: $1, transport: line, policy: HostPolicyStore(), network: network, clock: clock))
      },
      listening: bench.store, clock: bench.ticks)
    await controller.open(
      FeedAudioSource(id: a, url: URL(string: "http://host/a")!), durationHint: 600, play: true)
    engine.become { $0.needFrom = 0 }
    await bench.pass(3)
    #expect(controller.fetchState == .noSpace)
    await bench.pass(60)
    #expect(controller.fetchState == .noSpace && file.ranges.ranges.isEmpty)
    isFull.withLock { $0 = false }
    await bench.pass(31)
    #expect(!file.ranges.ranges.isEmpty)
  }

  @Test func aBrokenPlayerIsRebuiltAtOnce() async throws {
    _ = try await bench.playing()
    engine.become { $0.status = .broken }
    await bench.pass(0.5)
    #expect(bench.loads == [.load(at: 100, playing: true, rate: 1)])
  }

  @Test(arguments: [false, true]) func openingTheAppRevivesAStuckPlayer(slept: Bool) async throws {
    _ = try await bench.playing()
    controller.pause()
    controller.play()
    if slept { await bench.clock.jump(by: .seconds(3600)) }
    controller.appBecameActive()
    engine.forgetCalls()
    await bench.pass(3.5)
    #expect(bench.loads == [.load(at: 100, playing: true, rate: 1)])
  }

  // MARK: the saved place

  @Test(arguments: [Float(0.5), 1, 1.2, 1.5, 1.9, 2.5, 3]) func thePlaceIsSavedEverySecondOfTheEpisode(rate: Float) async throws {
    _ = try await bench.playing()
    controller.rate = rate
    for _ in 0..<40 {
      await bench.pass(0.25)
      let place = engine.snapshot.time
      #expect(await eventually(within: 2) { place - (await bench.store.positions(a).last ?? 100) < 0.76 })
    }
    let saved = [100] + (await bench.store.positions(a))
    #expect(zip(saved, saved.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 0.76 }, "\(saved)")
    #expect(saved.last! >= 100 + 10 * Double(rate) - 0.76)
  }

  @Test func pauseSeekRateBackgroundAndLeavingSaveAtOnce() async throws {
    _ = try await bench.playing()
    let store = bench.store
    await bench.pass(0.1)
    controller.appEnteredBackground()
    #expect(await eventually { await store.positions(a).last == 100.1 })
    await bench.pass(0.1)
    controller.pause()
    #expect(await eventually { await store.positions(a).last == 100.2 })
    controller.seek(to: 300)
    #expect(await eventually { await store.positions(a).last == 300 })
    controller.play()
    engine.sound()
    await bench.pass(0.2)
    await bench.open(b)
    #expect(await eventually { await store.positions(a).last == 300.2 })
  }

  @Test func aSlowSaveIsFollowedByTheNewestStateOnly() async throws {
    _ = try await bench.playing()
    await bench.store.hold()
    await bench.pass(5)
    #expect(await bench.store.saving == 1)
    await bench.store.releaseOne()
    #expect(await eventually { await bench.store.saves.count == 1 })
    #expect(await eventually { await bench.store.saving == 1 })
    await bench.store.release()
    #expect(await eventually { await bench.store.positions(a).count == 2 })
    #expect(await bench.store.positions(a) == [100.5, 105])
  }

  /// At speed 3 a tick is 0.75 s of the episode: with a slow disk there is no time to wait for the next one.
  @Test func aSaveThatEndsLateIsFollowedAtOnce() async throws {
    _ = try await bench.playing()
    controller.rate = 3
    await bench.store.hold()
    await bench.pass(0.25)
    #expect(await eventually { await bench.store.saving == 1 })
    await bench.pass(0.2)
    await bench.store.release()
    #expect(await eventually { await bench.store.positions(a).count == 2 })
    #expect(abs(await bench.store.positions(a).last! - 101.35) < 0.001)
  }

  @Test func aFailedSaveIsRepeated() async throws {
    _ = try await bench.playing()
    await bench.store.fill(true)
    controller.pause()
    controller.seek(to: 300)
    await bench.pass(2)
    #expect(await bench.store.saves.isEmpty)
    await bench.store.fill(false)
    await bench.pass(0.5)
    #expect(await eventually { await bench.store.positions(a) == [300] })
  }

  /// The place of the first episode is still on its way to a slow disk when it is opened again.
  @Test func theNewestPlaceSurvivesQuickChangesOfEpisode() async throws {
    _ = try await bench.playing()
    await bench.pass(0.4)
    await bench.store.fill(true)
    await bench.open(b)
    engine.sound()
    await bench.pass(3)
    await bench.open(a)
    #expect(bench.loads.last == .load(at: 100.4, playing: true, rate: 1))
    await bench.store.fill(false)
    await bench.pass(1)
    #expect(await eventually { await bench.store.positions(b).last == 3 })
    #expect(await eventually { await bench.store.positions(a).last == 100.4 })
  }

  @Test func aStoreThatCannotBeReadIsNotOverwritten() async throws {
    try await bench.fill(a, 0..<600)
    await bench.store.damage()
    await bench.open(a)
    #expect(bench.loads == [.load(at: 0, playing: true, rate: 1)])
    engine.sound()
    await bench.pass(4.9)
    controller.pause()
    controller.appEnteredBackground()
    await bench.pass(1)
    #expect(await bench.store.saves.isEmpty)
    controller.play()
    engine.sound()
    await bench.pass(1)
    #expect(await eventually { await bench.store.positions(a).first.map { $0 > 5 && $0 < 6 } ?? false })

    await bench.open(b)
    controller.seek(to: 2)
    #expect(await eventually { await bench.store.positions(b) == [2] })
  }

  // MARK: seeks

  @Test func ofTwoQuickSeeksIntoHolesOnlyTheLastCounts() async throws {
    _ = try await bench.playing()
    #expect(await eventually { bench.transport.last == 200_000 })
    controller.seek(to: 300)
    controller.seek(to: 500)
    engine.demand([500_000])
    #expect(controller.position == 500)
    #expect(engine.calls == [.seek(300), .seek(500)])
    #expect(await eventually { bench.transport.last == 500_000 })
    engine.become { $0.needFrom = 500_000 }
    await bench.pass(20)
    let asked = bench.transport.requests.withLock { $0.compactMap(\.range?.lowerBound) }
    #expect(asked.count > 2)
    #expect(asked.dropFirst().allSatisfy { $0 >= 500_000 })
    #expect(await eventually { await bench.store.positions(a).last == 500 })
    #expect(controller.listening.heard == [])
    #expect(engine.calls.count == 2)
  }

  /// The planner falls back to the playhead when the player asks for nothing.
  @Test func theFetcherKnowsWhereTheSoundIs() async throws {
    let file = try await bench.playing(at: 100, upTo: 50)
    #expect(await eventually { bench.transport.last == 100_000 })
    controller.seek(to: 300)
    await bench.pass(7)
    #expect(await eventually { bench.transport.last == 300_000 })
    try bench.write(file, 300_000..<310_000)
    engine.sound()
    await bench.pass(12)
    #expect(await eventually { bench.transport.last ?? 0 >= 310_000 })
  }

  @Test func theFetcherFollowsTheSound() async throws {
    let file = try await bench.playing(at: 140, upTo: 150)
    try bench.write(file, 160_000..<200_000)
    await bench.pass(7)
    #expect(await eventually { bench.transport.last == 150_000 })
    engine.become { $0.time = 165 }
    await bench.pass(7)
    let before = bench.transport.count(a)
    await bench.pass(20)
    // The hole behind the sound can wait.
    let asked = bench.transport.requests.withLock { $0.compactMap(\.range?.lowerBound) }.dropFirst(before)
    #expect(asked.count > 0 && asked.allSatisfy { $0 >= 200_000 }, "\(asked)")
  }

  /// An outage shorter than what was on disk must not be heard.
  @Test func theFetcherHurriesOnlyWhenTheSoundIsAboutToRunOut() async throws {
    bench.transport.fails.store(true, ordering: .relaxed)
    _ = try await bench.playing(at: 100, upTo: 130)
    engine.sound(ahead: 0.5)
    func attempts(in seconds: Double) async -> Int {
      let before = bench.transport.count(a)
      await bench.pass(seconds)
      await bench.clock.settle()  // the last attempt is on its way
      return bench.transport.count(a) - before
    }
    await bench.pass(1)
    #expect(await attempts(in: 23.5) == 4)  // at 1.5, 3.5, 7.5 and 15.5 s, and 5.5 s of sound are left
    #expect(await attempts(in: 3.5) >= 3)
    #expect(await attempts(in: 1.1) >= 4)  // under 2 s are left
    controller.pause()
    #expect(await attempts(in: 20) <= 5)
    controller.play()
    engine.stall(needFrom: 130_000)
    // Not silent for 15 s, and not in quick series either.
    #expect((8...9).contains(await attempts(in: 40)))
  }

  /// A silent request gets another one beside it only when sound is wanted and short.
  @Test(arguments: [(104, true, 2), (130, true, 1), (104, false, 1)])
  func aSecondRequestIsForAShortStock(end: Int, plays: Bool, requests: Int) async throws {
    _ = try await bench.playing(at: 100, upTo: end)
    engine.sound(ahead: 0.5)
    if !plays { controller.pause() }
    await bench.pass(3.5)
    await bench.clock.settle()
    #expect(bench.transport.count(a) == requests)
  }

  @Test func noSecondRequestWhenTheRestIsOnDisk() async throws {
    try await bench.fill(a, 590..<600)
    _ = try await bench.playing(at: 596, upTo: 10)
    engine.sound(ahead: 0.5)
    await bench.pass(3.5)
    await bench.clock.settle()
    #expect(bench.transport.count(a) == 1)
  }

  /// Seven tenths of real time is bearable at speed 1, and far too slow at speed 2.
  @Test(arguments: [(Float(1), 1), (2, 2)]) func whatIsSlowDependsOnTheSpeed(rate: Float, requests: Int) async throws {
    let line = LineTransport(
      total: Int64(total), latency: .milliseconds(100), bytesPerSecond: 0.7 * Double(perSecond), clock: bench.clock)
    let (clock, network) = (bench.clock, bench.network)
    let controller = PlayerController(
      engine: engine, library: bench.library,
      makeFetcher: {
        clock.watch(
          Fetcher(file: $0, source: $1, transport: line, policy: HostPolicyStore(), network: network, clock: clock))
      }, listening: bench.store, clock: bench.ticks)
    try await bench.fill(a, 0..<2)
    controller.rate = rate
    await controller.open(
      FeedAudioSource(id: a, url: URL(string: "http://host/a")!), durationHint: 600, play: true)
    engine.become { $0.needFrom = 2_000 }
    await bench.pass(8)
    #expect(line.sent.count == requests)
  }

  /// The length comes from the player, which cannot read it as long as the bytes crawl. The controller goes on saying that it knows
  /// neither the length nor the speed: nothing but the second request comes of it.
  @Test(arguments: [(2_000.0, 2), (5_000, 1)]) func aCrawlIsNoticedBeforeTheLengthIsKnown(
    bytesPerSecond: Double, requests: Int
  ) async throws {
    let line = LineTransport(
      total: Int64(total), latency: .milliseconds(100), bytesPerSecond: bytesPerSecond, clock: bench.clock)
    let (clock, network) = (bench.clock, bench.network)
    let controller = PlayerController(
      engine: engine, library: bench.library,
      makeFetcher: {
        clock.watch(
          Fetcher(file: $0, source: $1, transport: line, policy: HostPolicyStore(), network: network, clock: clock))
      }, listening: bench.store, clock: bench.ticks)
    await controller.open(FeedAudioSource(id: a, url: URL(string: "http://host/a")!), durationHint: nil, play: true)
    engine.become { $0.needFrom = 0 }
    await bench.pass(8)
    #expect(line.sent.count == requests)
    #expect(controller.duration == nil && controller.position == 0)
  }

  /// A trial needs 10 s of sound, or 1 MB while nobody knows how much that is. What is assumed for a crawl must not pass for known.
  @Test func anUnknownLengthBringsNoEarlyTrial() async throws {
    let line = LineTransport(total: Int64(total), latency: .milliseconds(100), bytesPerSecond: 5_000, clock: bench.clock)
    let date = Date(timeIntervalSince1970: 1_000_000)
    let (clock, network) = (bench.clock, bench.network)
    let policy = HostPolicyStore(now: { date + clock.time / .seconds(1) })
    for _ in 0..<2 { policy.record(host: "host", mode: .normal, outcome: .stalled, received: 0, sent: date) }
    policy.record(host: "host", mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: date)
    await clock.advance(by: .seconds(11))
    #expect(policy.isTrialDue(for: "host"))
    let controller = PlayerController(
      engine: engine, library: bench.library,
      makeFetcher: {
        clock.watch(Fetcher(file: $0, source: $1, transport: line, policy: policy, network: network, clock: clock))
      }, listening: bench.store, clock: bench.ticks)
    try await bench.fill(a, 0..<200)
    await controller.open(FeedAudioSource(id: a, url: URL(string: "http://host/a")!), durationHint: nil, play: true)
    await bench.pass(1.5)
    #expect(line.sent.count == 4, "small pieces, and no trial alone")
  }

  @Test func theFetcherDoesNotHurryWhenTheRestIsOnDisk() async throws {
    bench.transport.fails.store(true, ordering: .relaxed)
    try await bench.fill(a, 590..<600)
    _ = try await bench.playing(at: 596, upTo: 10)
    engine.sound(ahead: 2)
    await bench.pass(3.4)
    #expect(bench.transport.count(a) == 3)  // at 0, 0.5 and 1.5 s
  }

  @Test func whatWasHeardBeforeAJumpIsRecorded() async throws {
    _ = try await bench.playing()
    await bench.pass(80.2)
    controller.seek(to: 20)
    #expect(controller.listening.flag == 180.2)
    #expect(controller.listening.heard == [HeardRange(from: 100, to: 180.2)])
    // Until it arrives nothing is heard.
    await bench.pass(5)
    #expect(controller.listening.position == 20)
    engine.sound()
    controller.skip(-15)
    controller.skip(-15)
    #expect(controller.position == 0)
    controller.skip(30)
    #expect(controller.position == 30)
    controller.returnToFlag()
    #expect(controller.position == 180.2)
    #expect(controller.listening.flag == nil)
    controller.seek(to: 170, showFlag: .always)
    #expect(controller.listening.flag == 180.2)
  }

  @Test func aSeekStopsJustBeforeTheEnd() async throws {
    _ = try await bench.playing()
    controller.seek(to: 5000)
    #expect(engine.calls == [.seek(599)])
    controller.seek(to: -3)
    #expect(engine.calls.last == .seek(0))
    controller.seek(to: .nan)
    #expect(engine.calls.count == 2)
    // The last second plays out; a skip must not throw the listener back.
    controller.seek(to: 599)
    engine.sound()
    await bench.pass(0.5)
    controller.skip(30)
    #expect(engine.calls.count == 3)
    #expect(controller.position == 599.5)
  }

  // MARK: the end

  @Test func theEndIsReportedOnceAndPlayStartsAnew() async throws {
    _ = try await bench.playing(at: 598, upTo: 600)
    var ended: [EpisodeID] = []
    controller.onEnded = { ended.append($0) }
    await bench.pass(2)
    engine.become { $0.status = .ended }
    engine.become { $0.duration = 600.1 }
    await bench.pass(5)
    #expect(ended == [a])
    #expect(controller.status == .paused)
    #expect(controller.position == 600)
    #expect(controller.listening.finished)
    #expect(controller.listening.position == 0)
    #expect(engine.calls == [])
    #expect(await eventually { await bench.store.saves.last?.state.finished == true })

    controller.play()
    #expect(engine.calls == [.seek(0), .play])
    engine.sound()
    await bench.pass(1)
    #expect(controller.status == .playing)
    #expect(controller.listening.flag == nil)
    controller.seek(to: 599)
    engine.sound()
    await bench.pass(1)
    engine.become { $0.status = .ended }
    #expect(ended == [a, a])
  }

  @Test(arguments: [EngineStatus.waiting, .paused]) func aPlayerThatStandsAtTheEndHasEnded(status: EngineStatus) async throws {
    _ = try await bench.playing(at: 599, upTo: 600)
    var ended = 0
    controller.onEnded = { _ in ended += 1 }
    for _ in 0..<60 {
      await bench.pass(1)
      engine.become {
        guard $0.status != .paused || controller.status != .paused else { return }
        $0 = EngineSnapshot(status: status, time: 600, duration: 600)
      }
    }
    #expect(bench.loads == [.load(at: 599, playing: true, rate: 1)])
    #expect(ended == 1)
    #expect(controller.status == .paused)
    #expect(controller.listening.finished)
  }

  /// The pause came first: the listener wants no next episode now.
  @Test func anEndAfterThePauseWaitsForPlay() async throws {
    _ = try await bench.playing(at: 598, upTo: 600)
    var ended = 0
    controller.onEnded = { _ in ended += 1 }
    controller.pause()
    engine.become { $0.status = .ended }
    await bench.pass(1)
    #expect(ended == 0)
    controller.play()
    #expect(ended == 1)
  }

  // MARK: the mark of the listener

  @Test(arguments: [false, true]) func markingTheOpenEpisodeIsItsEnd(paused: Bool) async throws {
    _ = try await bench.playing()
    var ended: [EpisodeID] = []
    controller.onEnded = { ended.append($0) }
    await bench.pass(3)
    if paused { controller.pause() }
    engine.forgetCalls()
    controller.setFinished(true)
    #expect(ended == [a])
    #expect(controller.status == .paused)
    #expect(engine.calls == [.pause, .seek(0)])
    #expect(controller.position == 0)
    #expect(controller.listening.finished && controller.listening.position == 0)
    #expect(controller.listening.heard == [HeardRange(from: 100, to: 103)])
    controller.setFinished(true)
    await bench.pass(5)
    #expect(ended == [a])
    #expect(await eventually { await bench.store.saves.last?.state.finished == true })
    #expect(await bench.store.positions(a).last == 0)

    controller.play()
    engine.sound()
    await bench.pass(2)
    #expect(controller.position == 2)
    controller.setFinished(true)
    #expect(ended == [a, a])
  }

  @Test func aMarkDuringASlowSaveIsSavedAfterIt() async throws {
    _ = try await bench.playing()
    await bench.store.hold()
    await bench.pass(1)
    #expect(await eventually { await bench.store.saving == 1 })
    controller.setFinished(true)
    await bench.store.release()
    #expect(await eventually { await bench.store.saves.last?.state.finished == true })
    #expect(await bench.store.positions(a) == [100.5, 0])
  }

  @Test func aMarkTakenBackStaysAway() async throws {
    _ = try await bench.playing()
    controller.setFinished(true)
    controller.setFinished(false)
    #expect(!controller.listening.finished)
    controller.play()
    engine.sound()
    await bench.pass(5)
    controller.setFinished(true)
    controller.setFinished(false)
    controller.seek(to: 50)
    await bench.open(b)
    await bench.open(a)
    #expect(!controller.listening.finished)
    #expect(controller.position == 50)
    #expect(await eventually { await bench.store.saves.last { $0.id == a }?.state.finished == false })
  }

  /// Heard to the end long ago, and now again.
  @Test func takingTheMarkBackDoesNotStopTheSound() async throws {
    try await bench.fill(a, 0..<600)
    await bench.store.set(ListeningState(position: 100, finished: true), a)
    await bench.open(a)
    engine.sound()
    engine.forgetCalls()
    controller.setFinished(false)
    #expect(await eventually { await bench.store.saves.last?.state.finished == false })
    #expect(await bench.store.positions(a) == [100])
    #expect(engine.calls == [] && controller.status == .playing)
  }

  @Test func aMarkWhileTheEpisodeOpensWaits() async throws {
    await bench.store.set(ListeningState(position: 50), a)
    await bench.store.hold()
    var ended = 0
    controller.onEnded = { _ in ended += 1 }
    let opening = Task { await bench.open(a) }
    #expect(await eventually { controller.current == a })
    controller.setFinished(true)
    #expect(ended == 0)
    await bench.store.release()
    await opening.value
    #expect(ended == 1)
    #expect(controller.status == .paused)
    #expect(await eventually { await bench.store.saves.last?.state.finished == true })
  }

  /// The player takes the file for shorter than it is, and the true place is only in the store.
  @Test func aMarkIsSavedAlsoOverAKeptPlace() async throws {
    try await bench.fill(a, 0..<600)
    await bench.store.set(ListeningState(position: 500, finished: true, heard: [HeardRange(from: 0, to: 500)]), a)
    await bench.open(a)
    engine.sound(duration: 222)
    controller.setFinished(false)
    #expect(await eventually { await bench.store.saves.count == 1 })
    #expect(await bench.store.saves.last?.state.finished == false)
    #expect(await bench.store.saves.last?.state.position == 500)
    controller.setFinished(true)
    #expect(await eventually { await bench.store.saves.last?.state.finished == true })
    #expect(await bench.store.saves.last?.state.position == 0)
  }

  @Test func aMarkWithoutTheFileIsSavedToo() async throws {
    _ = try await bench.playing()
    controller.pause()
    try await bench.library.remove(a)
    #expect(await eventually { engine.calls.last == .unload })
    controller.setFinished(true)
    #expect(await eventually { await bench.store.saves.last?.state.finished == true })
    controller.play()
    #expect(await eventually { bench.loads == [.load(at: 0, playing: true, rate: 1)] })
    engine.sound()
    await bench.pass(5)
    #expect(controller.listening.position == 5)
  }

  // MARK: downloads

  @Test func theUnfinishedDownloadsAreNamedAndGivenBackWhenTheyHaveStopped() async throws {
    var released: [EpisodeID] = []
    controller.onReleased = { [controller = bench.controller] in
      #expect(!controller.downloading.contains($0))
      released.append($0)
    }
    let file = try await bench.fill(a, 0..<100)
    await bench.open(a)
    #expect(controller.downloading == [a])
    await bench.open(b)
    #expect(controller.downloading == [a, b])
    #expect(await eventually { bench.transport.count(a) > 0 && bench.transport.count(b) > 0 })
    await bench.open(bench.c)
    #expect(await eventually { released == [a] })
    #expect(controller.downloading == [b, bench.c])
    // Another fetcher may write now: this one does not, and asks for nothing.
    let asked = bench.transport.count(a)
    await bench.pass(30)
    #expect(bench.transport.count(a) == asked && file.ranges.byteCount == 100_000)

    controller.stopLoading(bench.c)  // the open one goes on
    controller.stopLoading(b)
    #expect(await eventually { released == [a, b] })
    #expect(controller.downloading == [bench.c])
  }

  @Test func aCompleteEpisodeIsNotNamedAndNotGivenBack() async throws {
    var released: [EpisodeID] = []
    controller.onReleased = { released.append($0) }
    let file = try await bench.playing()
    await bench.open(b)
    try bench.write(file, 0..<total)
    await bench.pass(1)  // these bytes are not the fetcher's own: it sees them at its next look
    #expect(await eventually { controller.downloading == [b] })
    try await bench.fill(b, 0..<600)
    await bench.pass(1)
    #expect(await eventually { controller.downloading == [] })
    #expect(controller.fetchState == .complete && controller.current == b)
    #expect(released == [])
  }

  /// Opened again while its fetcher stops: a second one beside it would write to the same file. Either it goes on, or the new one
  /// comes after the news that it has stopped.
  @Test func anEpisodeOpenedAgainWhileItIsLetGoHasOneFetcher() async throws {
    var released = 0
    controller.onReleased = { [a] in if $0 == a { released += 1 } }
    for id in [a, b] { try await bench.fill(id, 0..<10) }
    await bench.open(a)
    for _ in 0..<30 {
      await bench.open(b)
      controller.stopLoading(a)
      #expect(controller.downloading == [a, b])
      await bench.open(a)
      #expect(bench.transport.made.withLock { $0.count { $0 == a } } == 1 + released)
    }
    #expect(controller.downloading == [a, b])
    #expect(await eventually { controller.fetchState == .running })
    let before = bench.transport.count(a)
    await bench.pass(20)
    #expect(bench.transport.count(a) > before)
  }

  // MARK: episodes

  @Test func backAndForthKeepsOneFetcherAndOneFile() async throws {
    let file = try await bench.playing()
    await bench.open(b)
    #expect(engine.id == b)
    #expect(await eventually { bench.transport.count(b) > 0 })
    let before = bench.transport.count(a)
    await bench.pass(20)
    #expect(bench.transport.count(a) > before)  // goes on in the background
    await bench.open(a)
    #expect(engine.file === file)
    #expect(bench.transport.made.withLock { $0 } == [a, b])
    engine.forgetCalls()
    await bench.open(a, play: false)
    #expect(engine.calls == [])
    await bench.open(a)
    #expect(engine.calls == [.play])
  }

  @Test func ofTwoOpensAtOnceTheLastWins() async throws {
    try await bench.fill(a, 0..<600)
    try await bench.fill(b, 0..<600)
    await bench.store.hold()
    let first = Task { await bench.open(a) }
    #expect(await eventually { controller.current == a })
    let second = Task { await bench.open(b, play: false) }
    #expect(await eventually { controller.current == b })
    await bench.store.release()
    await first.value
    await second.value
    #expect(bench.loads == [.load(at: 0, playing: false, rate: 1)])
    #expect(engine.id == b)
    #expect(controller.status == .paused)
  }

  @Test func commandsWhileAnEpisodeOpensAreKept() async throws {
    await bench.store.set(ListeningState(position: 50), a)
    await bench.store.hold()
    let opening = Task { await bench.open(a, play: false) }
    #expect(await eventually { controller.current == a })
    controller.skip(30)
    controller.play()
    #expect(controller.status == .starting)
    await bench.store.release()
    await opening.value
    #expect(engine.calls.suffix(2) == [.load(at: 50, playing: true, rate: 1), .seek(80)])
  }

  @Test func tenEpisodesInARowLeaveTwoDownloads() async throws {
    let ids = (0..<10).map { EpisodeID(rawValue: "e\($0)") }
    for id in ids { await bench.open(id) }
    await bench.pass(8)
    // Up to three for the one that should sound, one for the one before, and for each a patient one.
    #expect(await eventually { bench.transport.running.load(ordering: .relaxed) <= 6 })
    let before = ids.map(bench.transport.count)
    await bench.pass(60)
    let after = ids.map(bench.transport.count)
    #expect(zip(before, after).map { $0 < $1 } == Array(repeating: false, count: 8) + [true, true])
  }

  @Test func aCompleteDownloadIsLetGo() async throws {
    let file = try await bench.playing()
    await bench.open(b)
    try bench.write(file, 0..<total)
    weak let download = file
    #expect(await eventually { bench.transport.made.withLock { $0.count } == 2 && file.isComplete })
    await bench.pass(1)
    // A new fetcher, because the old one is gone.
    await bench.open(a)
    #expect(bench.transport.made.withLock { $0 } == [a, b, a])
    #expect(download != nil)
    #expect(await eventually { controller.fetchState == .complete })
  }

  @Test func aNewVersionIsLoadedOnceAtTheSameSecond() async throws {
    let file = try await bench.playing()
    await bench.pass(2.1)
    try file.begin(RemoteInfo(total: 500_000, validator: "2", mimeType: nil, acceptsRanges: true))
    #expect(await eventually { bench.loads.count == 1 })
    try bench.write(file, 0..<200_000)
    await bench.pass(2)
    #expect(bench.loads == [.load(at: 102.1, playing: true, rate: 1)])
    engine.forgetCalls()
    // Shorter than the place.
    engine.sound(duration: 90)
    #expect(engine.calls == [.seek(89)])
    #expect(controller.position == 89)
    #expect(controller.duration == 90)
  }

  /// The rebuild takes the new version over before its news arrives.
  @Test func aRebuildRightAfterAChangeForgetsTheOldFile() async throws {
    let tag = 200_000
    let file = try await bench.library.file(for: a)
    try file.begin(RemoteInfo(total: Int64(tag + total), validator: "1", mimeType: nil, acceptsRanges: true))
    try file.write(AudioFixtures.id3Tag(size: tag), at: 0, version: 0)
    try bench.write(file, tag..<tag + 100 * perSecond)
    await bench.open(a)
    engine.become { $0.needFrom = 0 }
    #expect(abs(controller.diagnostics.secondsOnDisk - 100) < 1)
    try file.begin(RemoteInfo(total: Int64(total), validator: "2", mimeType: nil, acceptsRanges: true))
    controller.rebuild()  // in the same turn of the main thread
    try bench.write(file, 0..<50 * perSecond)
    engine.become { $0.needFrom = 0 }
    #expect(abs(controller.diagnostics.secondsOnDisk - 50) < 1)
  }

  // MARK: a length that is too short

  /// For some MP3 files the player only guesses the length, and cannot go behind its guess.
  @Test func aPlaceBehindTheEndIsKept() async throws {
    try await bench.fill(a, 0..<600)
    await bench.store.set(ListeningState(position: 500, heard: [HeardRange(from: 0, to: 500)]), a)
    await bench.open(a)
    engine.sound(duration: 222)
    #expect(engine.calls.last == .seek(221))
    engine.sound(duration: 222)
    #expect(controller.position == 221)
    #expect(controller.listening.flag == 500)
    await bench.pass(4)
    controller.pause()
    controller.appEnteredBackground()
    controller.rebuild()
    await bench.pass(1)
    #expect(await bench.store.saves.isEmpty)

    // The listener stays here.
    controller.play()
    engine.sound(duration: 222)
    engine.sound(duration: 222)
    await bench.pass(6)
    #expect(await eventually { await bench.store.saves.last?.state.position ?? 0 > 225 })
    #expect(await bench.store.saves.last?.state.flag == 500)
  }

  /// The length was not known yet. There is nothing to keep, and the end counts.
  @Test func aSeekPastAnUnknownEndIsLimitedLater() async throws {
    try await bench.fill(a, 0..<600)
    await bench.open(a, hint: nil)
    controller.seek(to: 640)
    engine.sound()
    #expect(engine.calls.last == .seek(599))
    #expect(controller.listening.flag == nil)
    engine.sound()
    await bench.pass(1)
    engine.become { $0.status = .ended }
    #expect(controller.listening.finished)
    #expect(await eventually { await bench.store.saves.last?.state.finished == true })
  }

  /// Chosen before the app was closed, and never heard.
  @Test func aPlaceFromTheStoreIsKeptAlsoWhenItNeverSounded() async throws {
    try await bench.fill(a, 0..<600)
    await bench.store.set(ListeningState(position: 500, heard: [HeardRange(from: 0, to: 20)]), a)
    await bench.open(a, play: false)
    engine.become {
      $0.isSeeking = false
      $0.duration = 222
    }
    #expect(engine.calls.last == .seek(221))
    #expect(controller.listening.flag == 500)
    controller.appEnteredBackground()
    await bench.open(b)
    await bench.pass(1)
    #expect(await bench.store.positions(a).isEmpty)
  }

  @Test func aSeekSavesOverAKeptPlaceButTheFlagStays() async throws {
    try await bench.fill(a, 0..<600)
    await bench.store.set(ListeningState(position: 500, heard: [HeardRange(from: 0, to: 500)]), a)
    await bench.open(a)
    engine.sound(duration: 222)
    controller.seek(to: 100)
    #expect(await eventually { await bench.store.saves.last?.state.position == 100 })
    #expect(await bench.store.saves.last?.state.flag == 500)
  }

  /// The player is sent to its end and ends at once. The episode was not heard.
  @Test func anEndRightAfterAKeptPlaceIsNotHeard() async throws {
    try await bench.fill(a, 0..<600)
    await bench.store.set(ListeningState(position: 500, heard: [HeardRange(from: 0, to: 500)]), a)
    await bench.open(a)
    var ended = 0
    controller.onEnded = { _ in ended += 1 }
    engine.sound(duration: 30)
    engine.sound(duration: 30)
    await bench.pass(1)
    engine.become { $0.status = .ended }
    await bench.pass(5)
    #expect(controller.status == .paused)
    #expect(ended == 0, "a queue would go on")
    #expect(!controller.listening.finished)
    #expect(await bench.store.saves.isEmpty)
    // From the start, and that counts.
    controller.play()
    #expect(engine.calls.suffix(2) == [.seek(0), .play])
    engine.sound(duration: 30)
    await bench.pass(8)
    #expect(await eventually { await bench.store.saves.last?.state.position ?? 0 > 5 })
    engine.become { $0.status = .ended }
    #expect(ended == 1)
  }

  /// It plays on past its own estimate; a rebuild or a skip back must not lose how far that was.
  @Test func whatWasHeardBehindTheEstimateBecomesTheFlag() async throws {
    try await bench.fill(a, 0..<600)
    await bench.open(a)
    engine.sound(duration: 30)
    await bench.pass(51)
    controller.skip(-5)
    #expect(controller.position == 29)
    #expect(controller.listening.flag == 51)
    engine.sound(duration: 30)
    await bench.pass(31)
    #expect(controller.listening.flag == nil)
    controller.rebuild()
    #expect(bench.loads.last == .load(at: 60, playing: true, rate: 1))
    engine.sound(duration: 30)
    #expect(controller.position == 29)
    #expect(controller.listening.flag == 60)
  }

  /// Two estimates of one length differ a little.
  @Test func aPlaceInTheLastMomentIsNoLostPlace() async throws {
    try await bench.fill(a, 0..<600)
    await bench.store.set(ListeningState(position: 599.8), a)
    await bench.open(a)
    engine.sound(duration: 599.3)
    #expect(controller.position == 598.3)
    #expect(controller.listening.flag == nil)
  }

  @Test func aRebuildAfterTheEndKeepsTheStart() async throws {
    _ = try await bench.playing(at: 599, upTo: 600)
    engine.become { $0.status = .ended }
    controller.rebuild()  // the media services were reset
    engine.become {
      $0.isSeeking = false
      $0.duration = 598
    }
    await bench.pass(1)
    #expect(controller.listening.position == 0)
    #expect(await eventually { await bench.store.positions(a).last == 0 })
  }

  @Test func anEpisodeRemovedWhilePlayingGoesOnFromTheNetwork() async throws {
    let old = try await bench.playing()
    await bench.pass(3)
    try await bench.library.remove(a)
    #expect(await eventually { bench.loads.count == 1 })
    #expect(bench.loads == [.load(at: 103, playing: true, rate: 1)])
    #expect(engine.file !== old)
    #expect(try await bench.library.file(for: a) === engine.file)
    #expect(bench.transport.made.withLock { $0 } == [a, a])
    #expect(controller.position == 103)
    #expect(await eventually { controller.fetchState == .running })
  }

  @Test func anEpisodeRemovedWhilePausedIsNotDownloadedAgainBeforePlay() async throws {
    _ = try await bench.playing()
    controller.pause()
    engine.forgetCalls()
    #expect(await eventually { bench.transport.count(a) > 0 })
    try await bench.library.remove(a)
    #expect(await eventually { engine.calls == [.unload] })
    let requests = bench.transport.count(a)
    await bench.pass(20)
    #expect(engine.calls == [.unload])
    #expect(bench.transport.count(a) == requests)
    #expect(await bench.library.usedBytes() == 0)
    #expect(controller.status == .paused)
    #expect(controller.position == 100)
    controller.skip(-10)
    #expect(controller.position == 90)
    controller.play()
    #expect(await eventually { bench.loads == [.load(at: 90, playing: true, rate: 1)] })
  }

  /// The listener freed the space; coming back to the app must not fill it again.
  @Test(arguments: [false, true]) func openingTheAppDoesNotDownloadARemovedEpisode(ended: Bool) async throws {
    _ = try await bench.playing(at: 598, upTo: 600)
    if ended { engine.become { $0.status = .ended } } else { controller.pause() }
    try await bench.library.remove(a)
    #expect(await eventually { engine.calls.last == .unload })
    let made = bench.transport.made.withLock { $0.count }
    controller.appBecameActive()
    await bench.pass(5)
    #expect(bench.transport.made.withLock { $0.count } == made)
    #expect(bench.loads == [])
  }

  /// Heard to the end, deleted, and wanted once more.
  @Test func anEpisodeRemovedAfterItsEndIsSavedWhenItPlaysAgain() async throws {
    _ = try await bench.playing(at: 599, upTo: 600)
    engine.become { $0.status = .ended }
    try await bench.library.remove(a)
    #expect(await eventually { engine.calls.last == .unload })
    controller.play()
    #expect(await eventually { bench.loads == [.load(at: 0, playing: true, rate: 1)] })
    engine.sound()
    await bench.pass(60)
    #expect(controller.listening.position == 60)
    #expect(await eventually { await bench.store.positions(a).last == 60 })
    controller.pause()
    controller.play()
    #expect(controller.position == 60)
    #expect(engine.calls.last == .play)
  }

  @Test func aPauseWhileAnEpisodeOpensShowsAtOnce() async throws {
    await bench.store.hold()
    let opening = Task { await bench.open(a) }
    #expect(await eventually { controller.current == a })
    #expect(controller.status == .starting)
    controller.pause()
    #expect(controller.status == .paused)
    controller.play()
    #expect(controller.status == .starting)
    controller.toggle()
    #expect(controller.status == .paused)
    await bench.store.release()
    await opening.value
    #expect(bench.loads == [.load(at: 0, playing: false, rate: 1)])
  }

  /// A retry of the old episode was on its way in the same turn.
  @Test func openReturnsWithTheEpisodeLoaded() async throws {
    try Data().write(to: bench.folder)
    await bench.open(a)
    controller.play()
    try FileManager.default.removeItem(at: bench.folder)
    await bench.open(b)
    #expect(bench.loads.count == 1 && engine.id == b)
  }

  @Test func aFileThatCannotBeMadeIsTriedAgain() async throws {
    try Data().write(to: bench.folder)  // a file where the folder should be
    await bench.open(a)
    #expect(bench.loads == [])
    #expect(controller.status == .starting)
    try FileManager.default.removeItem(at: bench.folder)
    await bench.pass(2.5)
    #expect(await eventually { bench.loads.count == 1 })
  }

  @Test func playAsksARefusingServerAgain() async throws {
    bench.transport.refuses.store(true, ordering: .relaxed)
    await bench.open(a)
    #expect(await eventually { controller.fetchState == .gone })
    bench.transport.refuses.store(false, ordering: .relaxed)
    controller.play()
    #expect(await eventually { controller.fetchState == .running })
  }

  @Test func theSessionIsActivatedBeforeEveryStart() async throws {
    struct Refused: Error {}
    var before: [Int] = []
    controller.activateSession = {
      before.append(engine.calls.count)
      throw Refused()
    }
    try await bench.fill(a, 0..<600)
    await bench.open(a, play: false)
    #expect(before == [])
    controller.toggle()
    controller.rebuild()
    controller.toggle()
    controller.rebuild()
    #expect(before == [2, 3])
    #expect(engine.calls.dropFirst(2) == [
      .play, .load(at: 0, playing: true, rate: 1), .pause, .load(at: 0, playing: false, rate: 1),
    ])
    #expect(controller.diagnostics.rebuilds == 0)
  }
}
