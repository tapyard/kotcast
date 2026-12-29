import Foundation
import Synchronization
import Testing

@testable import AudioCore

private let total: Int64 = 1_000_000

/// Healthy files of 1 MB at a speed that a test sets.
private final class Line: Transport {
  let bytesPerStep = Mutex(50_000)
  let refused = Mutex<Set<EpisodeID>>([])
  /// Takes requests and does not answer.
  let isSilent = Mutex(false)
  /// The same for these alone.
  let silent = Mutex<Set<EpisodeID>>([])
  private let state = Mutex((asked: [EpisodeID](), running: [EpisodeID: Int]()))

  var asked: Set<EpisodeID> { state.withLock { Set($0.asked) } }
  func running(_ id: EpisodeID) -> Int { state.withLock { $0.running[id] ?? 0 } }

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let id = EpisodeID(rawValue: request.url.lastPathComponent)
    state.withLock { state in
      state.asked.append(id)
      state.running[id, default: 0] += 1
    }
    let mailbox = Mailbox()
    let range = (request.range ?? 0..<total).clamped(to: 0..<total)
    let info = RemoteInfo(total: total, validator: "1", mimeType: "audio/mpeg", acceptsRanges: true)
    if isSilent.withLock({ $0 }) || silent.withLock({ $0.contains(id) }) {
      mailbox.attach(Mailbox.Hooks(end: { self.state.withLock { $0.running[id]! -= 1 } }))
      return mailbox.stream()
    }
    if refused.withLock({ $0.contains(id) }) {
      let none = RemoteInfo(total: 0, validator: nil, mimeType: nil, acceptsRanges: false)
      mailbox.push(.head(ResponseHead(status: 404, info: none, rangeStart: 0, finalURL: request.url)))
      mailbox.finish()
    }
    mailbox.push(.head(ResponseHead(status: 206, info: info, rangeStart: range.lowerBound, finalURL: request.url)))
    let work = Task {
      var left = Int(range.count)
      while left > 0 {
        try await Task.sleep(for: .milliseconds(20))
        let part = min(left, bytesPerStep.withLock { $0 })
        mailbox.push(.data(Data(count: part)))
        left -= part
      }
      mailbox.finish()
    }
    mailbox.attach(
      Mailbox.Hooks(end: {
        work.cancel()
        self.state.withLock { $0.running[id]! -= 1 }
      }))
    return mailbox.stream()
  }
}

/// The class with a real player controller, real fetchers and files.
@MainActor @Suite(.timeLimit(.minutes(2))) struct DownloadsTests {
  private let line = Line()
  private let engine = ScriptedEngine(ManualClock())
  private let controller: PlayerController
  private let downloads: Downloads
  private let a = EpisodeID(rawValue: "a"), b = EpisodeID(rawValue: "b"), c = EpisodeID(rawValue: "c")

  init() {
    let files = EpisodeFiles(
      directory: FileManager.default.temporaryDirectory.appending(path: "Downloads-\(UUID().uuidString)"))
    let (line, policy, network) = (line, HostPolicyStore(), TestNetwork())
    let makeFetcher: @Sendable (EpisodeFile, any AudioSource) -> Fetcher = {
      Fetcher(file: $0, source: $1, transport: line, policy: policy, network: network, clock: ContinuousClock())
    }
    controller = PlayerController(
      engine: engine, library: files, makeFetcher: makeFetcher, listening: MemoryStore(), clock: ContinuousClock())
    downloads = Downloads(
      files: files, controller: controller, makeFetcher: makeFetcher, source: Self.source, clock: QuickClock(10))
  }

  private static func source(_ id: EpisodeID) -> any AudioSource {
    FeedAudioSource(id: id, url: URL(string: "http://host/\(id.rawValue)")!)
  }

  @discardableResult private func open(_ id: EpisodeID, play: Bool = false) async -> Bool {
    guard await downloads.handOver(id) else { return false }
    #expect(line.running(id) == 0 || controller.downloading.contains(id))
    await controller.open(Self.source(id), durationHint: 100, play: play)
    return true
  }

  private func slow() { line.bytesPerStep.withLock { $0 = 1000 } }
  private func fast() { line.bytesPerStep.withLock { $0 = 200_000 } }
  private func isComplete(_ id: EpisodeID) -> Bool { downloads.stored[id]?.isComplete == true }

  @Test func oneAfterAnotherAndDeleted() async {
    downloads.load(a)
    downloads.load(b)
    #expect(downloads.state(of: b, hasNetwork: true) == .loading(0))
    #expect(await eventually { isComplete(a) })
    #expect(await eventually { isComplete(b) })
    #expect(await eventually { downloads.queue.loading == nil })
    #expect(downloads.queue.wishes == [])
    downloads.delete(a)
    #expect(await eventually { downloads.stored[a] == nil })
    #expect(downloads.state(of: a, hasNetwork: true) == .none && downloads.state(of: b, hasNetwork: true) == .complete)
  }

  /// A press is kept by the caller beyond the end of the app; a load for the player or a transcript is not.
  @Test func onlyAPressIsKept() async {
    var asked: [EpisodeID] = []
    var wanted: [EpisodeID] = []
    downloads.onAsked = { asked.append($0) }
    downloads.onWanted = { wanted.append($0) }
    downloads.load(a)
    downloads.ask(b)
    #expect(asked == [b] && wanted == [a, b])
    #expect(downloads.queue.wishes == [a, b])
  }

  /// The server at home is off, and a whole book of it waits before the podcasts.
  @Test func whatGetsNothingLetsTheOthersGoFirst() async {
    line.silent.withLock { $0 = [a, b] }
    downloads.sameServer = { [a, b] id, ids in [a, b].contains(id) ? Set(ids).intersection([a, b]) : [] }
    downloads.loadMany([a, b])
    downloads.load(EpisodeID(rawValue: "x"))
    #expect(await eventually { isComplete(EpisodeID(rawValue: "x")) })
    downloads.loadMany([c])
    #expect(await eventually(within: 40) { isComplete(c) })
    // Not one after the other: they come from the same place.
    #expect(line.asked.contains(a) && !line.asked.contains(b))
    #expect(await eventually { downloads.queue.loading == a || downloads.queue.loading == b })
    line.silent.withLock { $0 = [] }
    downloads.networkChanged(isOnline: true)
    #expect(await eventually(within: 40) { isComplete(a) && isComplete(b) })
  }

  @Test func thePlayerTakesAnEpisodeAndGivesItBack() async {
    slow()
    downloads.load(a)
    #expect(await eventually { (downloads.stored[a]?.bytes ?? 0) > 0 })
    #expect(await open(a))
    #expect(await eventually { controller.fetchState == .running })
    #expect(downloads.queue.wishes == [a] && downloads.queue.loading == nil)
    await open(b)
    await open(c)
    #expect(await eventually { downloads.queue.loading == a })
    fast()
    #expect(await eventually { isComplete(a) && downloads.queue.wishes == [] })
  }

  @Test func ofQuickTapsTheLastOpens() async {
    slow()
    downloads.load(a)
    // Tasks of the main actor start in the order they are made; `async let` promises no order.
    let first = Task { await open(a) }
    let second = Task { await open(b) }
    _ = await first.value
    let isOpened = await second.value
    #expect(isOpened && controller.current == b)
    // The first one is free again.
    #expect(await eventually { downloads.queue.loading == a || controller.downloading.contains(a) })
  }

  @Test func pausedBehindThePlayerThenTheNextOne() async {
    slow()
    await open(a)
    await open(b)
    #expect(await eventually { downloads.state(of: a, hasNetwork: true) != .none })
    downloads.setNext(c)
    downloads.pause(a)
    #expect(await eventually { controller.downloading == [b] && line.running(a) == 0 })
    #expect(!line.asked.contains(c))
    fast()
    #expect(await eventually { isComplete(b) && isComplete(c) })
    #expect(!isComplete(a))
  }

  @Test func restsWhileThePlayerWaitsAndForAWhileAfter() async {
    line.bytesPerStep.withLock { $0 = 100 }
    downloads.load(a)
    #expect(await eventually { downloads.queue.loading == a })
    await open(b, play: true)
    engine.become { $0.needFrom = 0 }
    #expect(await eventually { controller.status == .waitingForNetwork && downloads.queue.loading == nil })
    #expect(downloads.state(of: b, hasNetwork: true).isWaiting)
    engine.sound()
    let start = ContinuousClock.now
    #expect(await eventually { downloads.queue.loading == a })
    #expect(ContinuousClock.now - start > .milliseconds(900))
  }
}

extension DownloadsTests {
  /// Two bytes a step are nothing: the open episode never gets complete.
  private func playing(_ id: EpisodeID) async {
    line.bytesPerStep.withLock { $0 = 2 }
    await open(id, play: true)
    engine.sound()
    #expect(await eventually { controller.status == .playing })
  }

  private func stall() async {
    engine.stall(needFrom: 0)
    #expect(await eventually { controller.status == .waitingForNetwork })
  }

  @Test func aStallInTheMiddleLeavesTheLineToTheOpenEpisode() async throws {
    await playing(b)
    downloads.load(a)
    #expect(await eventually { downloads.queue.loading == a })
    await stall()
    #expect(await eventually { downloads.queue.loading == nil })
    engine.sound()
    // Three times the rest after a wait at the opening.
    try await Task.sleep(for: .seconds(3))
    #expect(controller.status == .playing && downloads.queue.loading == nil && downloads.queue.wishes == [a])
    controller.pause()
    #expect(await eventually { downloads.queue.loading == a })
    controller.play()
    engine.sound()
    #expect(await eventually { downloads.queue.loading == nil })
    // Complete: the line is free.
    fast()
    #expect(await eventually { isComplete(a) && controller.fetchState == .complete })
  }

  @Test func anotherEpisodeBeginsWithoutTheOldGrudge() async {
    await playing(b)
    downloads.load(a)
    await stall()
    #expect(await eventually { downloads.queue.loading == nil })
    await playing(c)
    #expect(await eventually { downloads.queue.loading == a })
  }

  @Test func theEpisodeJustLeftMakesRoomWhenTheNewOneWaits() async {
    await playing(b)
    await open(c, play: true)
    #expect(controller.downloading == [b, c])
    await stall()
    #expect(await eventually { controller.downloading == [c] && line.running(b) == 0 })
    #expect(downloads.queue.wishes == [])
  }

  @Test func anOpenEpisodeThatIsRefusedStopsNobody() async {
    line.refused.withLock { $0 = [b] }
    await open(b, play: true)
    engine.become { $0.needFrom = 0 }
    downloads.load(a)
    #expect(await eventually { controller.fetchState == .gone && controller.status == .waitingForNetwork })
    #expect(await eventually { downloads.isGone(b) && downloads.state(of: b, hasNetwork: true) == .none })
    #expect(await eventually { isComplete(a) })
  }

  /// The last word of a fetcher that was stopped arrives when the new one is at work.
  @Test func askedForAgainWhileItStopsTheWishStays() async {
    line.bytesPerStep.withLock { $0 = 2 }
    for _ in 0..<20 {
      downloads.load(a)
      #expect(await eventually { line.running(a) > 0 })
      downloads.pause(a)
      downloads.load(a)
      #expect(await eventually { downloads.queue.loading == a && line.running(a) > 0 })
      try? await Task.sleep(for: .milliseconds(20))
      #expect(downloads.queue.wishes == [a] && downloads.queue.loading == a)
    }
  }

  @Test func theNextEpisodeNamedAgainWhileItStopsIsLoaded() async throws {
    fast()
    await open(b)
    #expect(await eventually { controller.fetchState == .complete })
    line.bytesPerStep.withLock { $0 = 2 }
    for _ in 0..<20 {
      downloads.setNext(a)
      #expect(await eventually { downloads.queue.loading == a && line.running(a) > 0 })
      downloads.setNext(nil)
      downloads.setNext(a)
      try await Task.sleep(for: .milliseconds(20))
      #expect(await eventually { downloads.queue.loading == a && line.running(a) > 0 })
    }
  }
}

extension DownloadsTests {
  /// The player asks a server that refused again and again, and never looks as if it waited for a network meanwhile.
  @Test func aNewAttemptAtAnEpisodeThatIsGoneShowsNothing() async {
    line.refused.withLock { $0 = [b] }
    await open(b, play: true)
    engine.become { $0.needFrom = 0 }
    #expect(await eventually { downloads.isGone(b) })
    line.refused.withLock { $0 = [] }
    line.isSilent.withLock { $0 = true }
    controller.play()
    #expect(await eventually { controller.fetchState == .running && controller.status == .waitingForNetwork })
    try? await Task.sleep(for: .milliseconds(200))
    #expect(downloads.isGone(b) && downloads.state(of: b, hasNetwork: false) == .none)
    // It has come back: bytes prove it.
    line.isSilent.withLock { $0 = false }
    controller.pause()
    #expect(await eventually { !downloads.isGone(b) && downloads.stored[b] != nil })
  }

  @Test func anEpisodeRefusedByHandIsGoneUntilItIsAskedForAgain() async {
    line.refused.withLock { $0 = [a] }
    downloads.load(a)
    #expect(await eventually { downloads.isGone(a) && downloads.queue.loading == nil })
    #expect(downloads.state(of: a, hasNetwork: false) == .none)
    line.refused.withLock { $0 = [] }
    downloads.load(a)
    #expect(!downloads.isGone(a))
    #expect(await eventually { isComplete(a) })
  }
}

extension DownloadState {
  fileprivate var isWaiting: Bool { if case .waiting = self { true } else { false } }
}
