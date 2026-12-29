import Testing

@testable import AudioCore

private let a = EpisodeID(rawValue: "a"), b = EpisodeID(rawValue: "b"), c = EpisodeID(rawValue: "c")
private let d = EpisodeID(rawValue: "d")

private typealias Player = DownloadQueue.Player

/// `a` plays; the parts of it that a test changes are named.
private func playing(
  _ current: EpisodeID = a, complete: Bool = false, behind: Set<EpisodeID> = [], waiting: Bool = false
) -> Player {
  Player(
    current: current, hasAllOfCurrent: complete, downloading: complete ? behind : behind.union([current]),
    isWaitingForNetwork: waiting)
}

private enum Step {
  case ask(EpisodeID), pause(EpisodeID), delete(EpisodeID), removed(EpisodeID)
  case handOver(EpisodeID), player(Player), next(EpisodeID?)
  case fetcher(Fetcher.State, EpisodeID), stopped(EpisodeID)

  func run(_ queue: inout DownloadQueue) -> [DownloadQueue.Command] {
    switch self {
    case .ask(let id): queue.ask(for: id)
    case .pause(let id): queue.pause(id)
    case .delete(let id): queue.delete(id)
    case .removed(let id): queue.removed(id)
    case .handOver(let id): queue.handOver(id)
    case .player(let player): queue.playerIs(player)
    case .next(let id): queue.setNext(id)
    case .fetcher(let state, let id): queue.fetcherIs(state, for: id)
    case .stopped(let id): queue.stopped(id)
    }
  }
}

private struct Story: CustomTestStringConvertible {
  let testDescription: String
  let steps: [(Step, [DownloadQueue.Command])]

  init(_ name: String, _ steps: [(Step, [DownloadQueue.Command])]) {
    testDescription = name
    self.steps = steps
  }
}

private let stories: [Story] = [
  Story("one after another, in the order they were asked for", [
    (.ask(b), [.start(b)]),
    (.ask(c), []),
    (.ask(d), []),
    (.ask(c), []),
    (.fetcher(.running, b), []),
    (.fetcher(.waitingForNetwork, b), []),
    (.fetcher(.complete, b), [.stop(b)]),
    (.stopped(b), [.start(c)]),
    (.fetcher(.complete, c), [.stop(c)]),
    (.stopped(c), [.start(d)]),
    (.fetcher(.complete, d), [.stop(d)]),
    (.stopped(d), []),
  ]),
  Story("a pause gives the turn to the next one, and the paused one goes to the end", [
    (.ask(b), [.start(b)]),
    (.ask(c), []),
    (.pause(b), [.stop(b)]),
    (.ask(b), []),
    (.stopped(b), [.start(c)]),
    (.pause(c), [.stop(c)]),
    (.stopped(c), [.start(b)]),
  ]),
  Story("asked again while it stops: started only when it has stopped", [
    (.ask(b), [.start(b)]),
    (.pause(b), [.stop(b)]),
    (.ask(b), []),
    (.pause(b), []),
    (.ask(b), []),
    (.stopped(b), [.start(b)]),
  ]),
  Story("late news of a fetcher that stops change nothing", [
    (.ask(b), [.start(b)]),
    (.pause(b), [.stop(b)]),
    (.fetcher(.gone, b), []),
    (.fetcher(.idle, b), []),
    (.ask(b), []),
    (.stopped(b), [.start(b)]),
    (.stopped(c), []),
    (.fetcher(.complete, c), []),
  ]),
  Story("the player takes an episode over and gives it back unfinished", [
    (.player(playing(a)), []),
    (.ask(b), [.start(b)]),
    (.ask(c), []),
    (.handOver(b), [.stop(b)]),
    (.stopped(b), [.start(c)]),
    (.player(playing(b, behind: [a])), []),
    (.fetcher(.complete, c), [.stop(c)]),
    (.stopped(c), []),
    (.player(playing(d, behind: [b])), []),
    (.player(playing(a, behind: [d])), [.start(b)]),
  ]),
  Story("given back, it waits for the one at work", [
    (.ask(b), [.start(b)]),
    (.handOver(b), [.stop(b)]),
    (.stopped(b), []),
    (.player(playing(b)), []),
    (.ask(c), [.start(c)]),
    (.player(playing(a)), []),
    (.fetcher(.complete, c), [.stop(c)]),
    (.stopped(c), [.start(b)]),
  ]),
  Story("nobody asked for it: given back, it stays as it is", [
    (.player(playing(a)), []),
    (.player(playing(b, behind: [a])), []),
    (.player(playing(c, behind: [b])), []),
  ]),
  Story("complete while the player had it: the wish is fulfilled", [
    (.ask(b), [.start(b)]),
    (.handOver(b), [.stop(b)]),
    (.stopped(b), []),
    (.player(playing(b)), []),
    (.player(playing(b, complete: true)), []),
    (.player(playing(a)), []),
  ]),
  Story("the episode after the open one: only when that is complete, and ahead of the wishes", [
    (.player(playing(a)), []),
    (.next(b), []),
    (.ask(c), [.start(c)]),
    (.player(playing(a, complete: true)), [.stop(c)]),
    (.stopped(c), [.start(b)]),
    (.fetcher(.complete, b), [.stop(b)]),
    (.stopped(b), [.start(c)]),
  ]),
  Story("another next one", [
    (.player(playing(a, complete: true)), []),
    (.next(b), [.start(b)]),
    (.next(c), [.stop(b)]),
    (.stopped(b), [.start(c)]),
    (.next(nil), [.stop(c)]),
    (.stopped(c), []),
  ]),
  Story("the next one plays", [
    (.player(playing(a, complete: true)), []),
    (.next(b), [.start(b)]),
    (.handOver(b), [.stop(b)]),
    (.next(c), []),
    (.stopped(b), [.start(c)]),
    (.player(playing(b)), [.stop(c)]),
    (.stopped(c), []),
    (.player(playing(b, complete: true)), [.start(c)]),
  ]),
  Story("the next one is not loaded against the listener's word", [
    (.player(playing(a, complete: true)), []),
    (.next(b), [.start(b)]),
    (.pause(b), [.stop(b)]),
    (.stopped(b), []),
    (.next(b), []),
    (.ask(b), [.start(b)]),
    (.delete(b), [.stop(b), .remove(b)]),
    (.stopped(b), []),
    (.removed(b), []),
    // Played once, the word is forgotten.
    (.handOver(b), []),
    (.player(playing(b)), []),
    (.next(b), []),
    (.player(playing(c, complete: true)), [.start(b)]),
  ]),
  Story("rest while the player waits for the network", [
    (.player(playing(a)), []),
    (.ask(b), [.start(b)]),
    (.player(playing(a, waiting: true)), [.stop(b)]),
    (.stopped(b), []),
    (.ask(c), []),
    (.player(playing(a)), [.start(b)]),
  ]),
  Story("what the player loads beside the open one makes room too, and comes back if it was asked for", [
    (.ask(a), [.start(a)]),
    (.handOver(a), [.stop(a)]),
    (.stopped(a), []),
    (.player(playing(a)), []),
    (.player(playing(b, behind: [a, c])), []),
    (.player(playing(b, behind: [a, c], waiting: true)), [.letGo(a), .letGo(c)]),
    (.player(playing(b, waiting: true)), []),
    (.player(playing(b)), [.start(a)]),
  ]),
  Story("a deleted episode is not loaded again", [
    (.ask(b), [.start(b)]),
    (.ask(c), []),
    (.delete(b), [.stop(b), .remove(b)]),
    (.delete(b), []),
    (.stopped(b), [.start(c)]),
    (.removed(b), []),
    (.fetcher(.complete, c), [.stop(c)]),
    (.stopped(c), []),
  ]),
  Story("asked for again right after the deletion: only when the old file is gone", [
    (.ask(b), [.start(b)]),
    (.delete(b), [.stop(b), .remove(b)]),
    (.stopped(b), []),
    (.ask(b), []),
    (.removed(b), [.start(b)]),
  ]),
  Story("the open episode cannot be deleted, nor one that is about to open", [
    (.player(playing(a)), []),
    (.delete(a), []),
    (.handOver(b), []),
    (.delete(b), []),
    (.player(playing(b, behind: [a])), []),
    (.delete(b), []),
    (.delete(a), [.remove(a)]),
  ]),
  Story("what the player loads in the background is paused there", [
    (.player(playing(b, behind: [a])), []),
    (.ask(a), []),
    (.pause(a), [.letGo(a)]),
    (.player(playing(b)), []),
    // The open one loads on.
    (.pause(b), []),
  ]),
  Story("no space: nothing more until something is deleted or the listener asks", [
    (.ask(b), [.start(b)]),
    (.ask(c), []),
    (.fetcher(.noSpace, b), [.stop(b)]),
    (.stopped(b), []),
    (.player(playing(a)), []),
    (.delete(d), [.remove(d)]),
    (.removed(d), [.start(b)]),
    (.fetcher(.noSpace, b), [.stop(b)]),
    (.stopped(b), []),
    (.ask(c), [.start(b)]),
  ]),
  Story("a server that refuses is not asked again by itself", [
    (.player(playing(a, complete: true)), []),
    (.next(b), [.start(b)]),
    (.ask(c), []),
    (.fetcher(.gone, b), [.stop(b)]),
    (.stopped(b), [.start(c)]),
    (.fetcher(.gone, c), [.stop(c)]),
    (.stopped(c), []),
    (.ask(c), [.start(c)]),
  ]),
  Story("a file that vanished is not loaded again", [
    (.ask(b), [.start(b)]),
    (.fetcher(.idle, b), [.stop(b)]),
    (.stopped(b), []),
  ]),
]

@Suite struct DownloadQueueTests {
  @Test(arguments: stories) private func decides(_ story: Story) {
    var queue = DownloadQueue()
    for (index, (step, expected)) in story.steps.enumerated() {
      let commands = step.run(&queue)
      #expect(commands == expected, "step \(index + 1), \(step)")
    }
  }

  @Test func theFileIsFreeWhenItsFetcherHasStoppedAndNothingIsDeleted() {
    var queue = DownloadQueue()
    _ = queue.ask(for: b)
    _ = queue.handOver(b)
    #expect(!queue.isFree(b) && queue.isHandedOver(b))
    _ = queue.stopped(b)
    #expect(queue.isFree(b))
    #expect(queue.wishes == [b])

    // Deleted, and tapped before the file is gone.
    _ = queue.handOver(c)
    #expect(!queue.isHandedOver(b))
    _ = queue.delete(d)
    _ = queue.handOver(d)
    #expect(!queue.isFree(d))
    _ = queue.removed(d)
    #expect(queue.isFree(d))
    _ = queue.playerIs(playing(d))
    #expect(queue.isHandedOver(d) && !queue.isHandedOver(c))
  }

  /// Whatever happens in whatever order.
  @Test(arguments: 0..<200) func neverTwoFetchersOnOneFile(seed: UInt64) {
    var world = World(random: Seeded(state: seed))
    for _ in 0..<300 { world.step() }
    #expect(world.starts > 5)
  }

  @Test func whatIsShown() {
    let some = StoredEpisode(bytes: 40, total: 100, isComplete: false)
    let all = StoredEpisode(bytes: 100, total: 100, isComplete: true)
    var queue = DownloadQueue()
    #expect(queue.state(of: b, stored: nil, hasNetwork: true) == .none)
    #expect(queue.state(of: b, stored: some, hasNetwork: true) == .partly(0.4))
    #expect(queue.state(of: b, stored: all, hasNetwork: true) == .complete)
    _ = queue.ask(for: a)
    _ = queue.ask(for: b)
    #expect(queue.state(of: b, stored: nil, hasNetwork: true) == .loading(0))
    #expect(queue.state(of: b, stored: some, hasNetwork: true) == .loading(0.4))
    #expect(queue.state(of: b, stored: some, hasNetwork: false) == .partly(0.4))
    #expect(queue.state(of: b, stored: nil, hasNetwork: false) == .waiting(0))
    _ = queue.pause(b)
    #expect(queue.state(of: b, stored: some, hasNetwork: true) == .partly(0.4))
    // The player loads one nobody asked for.
    _ = queue.playerIs(playing(b))
    #expect(queue.state(of: b, stored: some, hasNetwork: true) == .loading(0.4))
    _ = queue.playerIs(playing(c))
    _ = queue.fetcherIs(.noSpace, for: a)
    #expect(queue.state(of: a, stored: some, hasNetwork: true) == .partly(0.4))
    #expect(queue.state(of: c, stored: some, hasNetwork: true) == .loading(0.4))
  }
}

private struct Shown: Sendable, CustomTestStringConvertible {
  var testDescription: String
  /// Shares of the file on disk.
  var share: Double?
  var hasNetwork = true
  var isSoundWaiting = false
  var hasGivenUp = false
  var says: DownloadState
}

extension DownloadQueueTests {
  /// Section 9 of the spec, for the open episode.
  @Test(arguments: [
    Shown(testDescription: "loads while it plays", share: 0.4, says: .loading(0.4)),
    Shown(testDescription: "plays from disk without a network", share: 0.4, hasNetwork: false, says: .partly(0.4)),
    Shown(testDescription: "paused without a network, nothing here", hasNetwork: false, says: .waiting(0)),
    Shown(testDescription: "the sound waits", share: 0.4, hasNetwork: false, isSoundWaiting: true, says: .waiting(0.4)),
    Shown(testDescription: "the sound waits, the server is silent", share: 0.4, isSoundWaiting: true, says: .waiting(0.4)),
    Shown(testDescription: "refused or full, sound wanted", share: 0.4, isSoundWaiting: true, hasGivenUp: true, says: .partly(0.4)),
    Shown(testDescription: "refused or full, nothing here", hasNetwork: false, isSoundWaiting: true, hasGivenUp: true, says: .none),
    Shown(testDescription: "complete", share: 1, hasNetwork: false, says: .complete),
  ])
  private func theOpenEpisodeSays(shown: Shown) {
    var queue = DownloadQueue()
    _ = queue.playerIs(playing(a))
    let stored = shown.share.map { StoredEpisode(bytes: Int64($0 * 100), total: 100, isComplete: $0 == 1) }
    #expect(
      queue.state(
        of: a, stored: stored, hasNetwork: shown.hasNetwork, isSoundWaiting: shown.isSoundWaiting, hasGivenUp: shown.hasGivenUp)
        == shown.says)
  }

  @Test func aRefusedDownloadSaysWhatIsHere() {
    var queue = DownloadQueue()
    _ = queue.ask(for: b)
    _ = queue.fetcherIs(.gone, for: b)
    #expect(queue.state(of: b, stored: nil, hasNetwork: false) == .none)
    #expect(queue.state(of: b, stored: StoredEpisode(bytes: 40, total: 100, isComplete: false), hasNetwork: true) == .partly(0.4))
  }
}

/// Does what the queue says, and lets things happen at random.
private struct World {
  var random: Seeded
  var queue = DownloadQueue()
  var player = Player()
  var opening: EpisodeID?
  var working: EpisodeID?
  var isStopping = false
  var removing: Set<EpisodeID> = []
  var starts = 0

  init(random: Seeded) { self.random = random }

  mutating func step() {
    let id = [a, b, c, d].randomElement(using: &random)!
    switch Int.random(in: 0..<11, using: &random) {
    case 0, 1: take(queue.ask(for: id))
    case 2: take(queue.pause(id))
    case 3: take(queue.delete(id))
    case 4: take(queue.setNext(id))
    case 5:
      opening = id == player.current ? nil : id
      take(queue.handOver(id))
    case 6:
      guard let ready = opening, queue.isFree(ready) else { return }
      #expect(working != ready && !removing.contains(ready))
      opening = nil
      player = playing(ready, behind: Set([player.current].compactMap(\.self)), waiting: .random(using: &random))
      take(queue.playerIs(player))
    case 7:
      guard let current = player.current else { return }
      player = playing(current, complete: true)
      take(queue.playerIs(player))
    case 8:
      guard let working, !isStopping else { return }
      take(queue.fetcherIs([.complete, .gone, .noSpace, .running].randomElement(using: &random)!, for: working))
    case 9:
      guard let stopped = working, isStopping else { return }
      (working, isStopping) = (nil, false)
      take(queue.stopped(stopped))
    default:
      guard let gone = removing.min(by: { $0.rawValue < $1.rawValue }) else { return }
      removing.remove(gone)
      take(queue.removed(gone))
    }
  }

  private mutating func take(_ commands: [DownloadQueue.Command]) {
    for command in commands {
      switch command {
      case .start(let id):
        #expect(working == nil && !removing.contains(id))
        #expect(id != opening && id != player.current && !player.downloading.contains(id))
        working = id
        starts += 1
      case .stop(let id):
        #expect(working == id && !isStopping)
        isStopping = true
      case .letGo(let id), .remove(let id):
        #expect(id != player.current)
        if command == .remove(id) { removing.insert(id) }
        if player.downloading.remove(id) != nil { take(queue.playerIs(player)) }
      }
    }
  }
}

private struct Seeded: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return (state ^ state >> 29) &* 0x9E37_79B9_7F4A_7C15
  }
}

/// What loads by itself, and what iOS works on.
@Suite struct AutomaticQueueTests {
  @Test func theListenerGoesFirstAndANetworkMayBeForbidden() {
    var queue = DownloadQueue()
    #expect(queue.loadByItself([a, b]) == [.start(a)])
    #expect(queue.ask(for: c) == [.stop(a)])
    #expect(queue.stopped(a) == [.start(c)])
    #expect(queue.setMayLoadAutomatic(false) == [])
    #expect(queue.fetcherIs(.complete, for: c) == [.stop(c)])
    #expect(queue.stopped(c) == [])
    #expect(queue.setMayLoadAutomatic(true) == [.start(a)])
    #expect(queue.setMayLoadAutomatic(false) == [.stop(a)])
  }

  @Test func whatWasDeletedDoesNotComeBackByItself() {
    var queue = DownloadQueue()
    _ = queue.decline([a])
    #expect(queue.loadByItself([a]) == [])
    #expect(queue.setNext(a) == [])
    #expect(queue.playerIs(playing(b, complete: true)) == [])
    #expect(queue.allow(a) == [.start(a)])
  }

  @Test func nobodyElseWorksOnALentEpisode() {
    var queue = DownloadQueue()
    #expect(queue.lend(a) == true)
    #expect(queue.lend(a) == false)
    #expect(queue.loadByItself([a, b]) == [.start(b)])
    #expect(queue.lend(b) == false)
    #expect(queue.state(of: a, stored: nil, hasNetwork: true) == .loading(0))
    _ = queue.handOver(a)
    #expect(!queue.isFree(a))
    #expect(queue.returned(a, isComplete: false) == [])
    #expect(queue.isFree(a) && queue.isHandedOver(a))
    #expect(queue.playerIs(playing(c)) == [])
    #expect(queue.lend(c) == false)
  }

  @Test func whatComesBackIsLoadedHereUnlessItIsComplete() {
    var queue = DownloadQueue()
    #expect(queue.lend(a) == true)
    #expect(queue.lend(b) == true)
    _ = queue.loadByItself([a, b])
    #expect(queue.returned(a, isComplete: true) == [])
    #expect(queue.returned(b, isComplete: false) == [.start(b)])
  }

  @Test func theSilentOnesWaitForTheOthers() {
    var queue = DownloadQueue()
    #expect(queue.askForMany([a, b]) == [.start(a)])
    #expect(queue.loadByItself([c]) == [])
    #expect(queue.passOver([a, b]) == [.stop(a)])
    #expect(queue.stopped(a) == [.start(c)])
    #expect(queue.fetcherIs(.complete, for: c) == [.stop(c)])
    // Nothing else is left: the one that waited longest, and it stays.
    #expect(queue.stopped(c) == [.start(b)])
    #expect(queue.passOver([a, b]) == [])
    #expect(queue.askForMany([d]) == [])
    #expect(queue.passOver([a, b]) == [.stop(b)])
    #expect(queue.stopped(b) == [.start(d)])
    // It answers again: the usual order counts.
    #expect(queue.isHeard() == [])
    #expect(queue.fetcherIs(.complete, for: d) == [.stop(d)])
    #expect(queue.stopped(d) == [.start(a)])
    #expect(queue.setNext(a) == [] && queue.passOver([a]) == [.stop(a)])
    #expect(queue.stopped(a) == [.start(b)])
  }

  @Test func withoutRoomTheNextInLineComes() {
    var queue = DownloadQueue()
    _ = queue.playerIs(playing(d, complete: true))
    #expect(queue.setNext(a) == [.start(a)])
    _ = queue.ask(for: b)
    #expect(queue.noRoom(for: a) == [.stop(a)])
    #expect(queue.stopped(a) == [.start(b)])
    // Something was deleted: there may be room now.
    _ = queue.delete(c)
    #expect(queue.removed(c) == [.stop(b)])
  }
}

/// «Загрузить выпуски»
@Suite struct ManyAtOnceTests {
  @Test func theyComeAfterTheWishesAndBeforeTheNewOnes() {
    var queue = DownloadQueue()
    _ = queue.setMayLoadBulk(false)
    #expect(queue.askForMany([a, b]) == [])
    #expect(queue.state(of: a, stored: nil, hasNetwork: true) == .waiting(0), "for Wi-Fi")
    #expect(queue.loadByItself([b, c]) == [.start(c)])
    #expect(queue.automatic == [c])
    #expect(queue.setMayLoadBulk(true) == [.stop(c)])
    #expect(queue.stopped(c) == [.start(a)])
    #expect(queue.ask(for: d) == [.stop(a)])
    #expect(queue.stopped(a) == [.start(d)])
    _ = queue.fetcherIs(.complete, for: d)
    #expect(queue.stopped(d) == [.start(a)])
    _ = queue.fetcherIs(.gone, for: a)
    #expect(queue.bulk == [b] && queue.refused == [a])
    #expect(queue.stopped(a) == [.start(b)])
    #expect(queue.forgetMany([b]) == [.stop(b)])
    #expect(queue.stopped(b) == [.start(c)])
  }

  @Test func oneThatIsStoppedOrDeletedIsNotAskedForAgain() {
    var queue = DownloadQueue()
    _ = queue.askForMany([a, b, c])
    _ = queue.pause(b)
    _ = queue.delete(c)
    #expect(queue.bulk == [a])
    // Again, with what is still there.
    _ = queue.askForMany([a, b, c])
    #expect(queue.bulk == [a, b, c])
    _ = queue.ask(for: c)
    #expect(queue.bulk == [a, b] && queue.wishes == [c])
  }
}
