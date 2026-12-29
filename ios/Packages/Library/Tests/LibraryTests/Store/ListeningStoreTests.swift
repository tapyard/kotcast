import AudioCore
import Foundation
import GRDB
import Testing

@testable import Library

@Suite struct ListeningStoreTests {
  let test: TestLibrary
  var library: Library { test.library }
  var store: LibraryListeningStore { test.library.listening }
  let id = episodeID(1)

  init() throws { test = try TestLibrary() }

  private func start(duration: TimeInterval? = 3600) async throws -> ShowID {
    var first = item(1)
    first.duration = duration
    let show = try await library.merge(feed([first]), from: mainURL)
    try await library.subscribe(show)
    return show
  }

  private func row() async -> EpisodeRow? { await library.row(id).current }

  @Test func aStateComesBackWhole() async throws {
    #expect(try await store.load(id) == nil)
    var state = ListeningState(
      position: 1998.123456789, flag: 2700.1,
      segments: [
        ListeningSegment(startedAt: Date(timeIntervalSinceReferenceDate: 812_345_678.123456), from: 0, to: 1085.3),
        ListeningSegment(startedAt: Date(timeIntervalSinceReferenceDate: 812_400_000.7), from: 1085.3, to: 2700.1),
      ],
      finished: true, heard: [HeardRange(from: 0, to: 0.1 + 0.2), HeardRange(from: 5, to: 2700.1)], furthest: 2700.1)
    try await store.save(state, for: id)
    #expect(try await store.load(id) == state)
    state.flag = nil
    state.segments[1].to = 2800
    state.segments.append(ListeningSegment(startedAt: Date(timeIntervalSinceReferenceDate: 812_500_000), from: 1, to: 2))
    try await store.save(state, for: id)
    #expect(try await Library(directory: test.directory).listening.load(id) == state)
  }

  @Test func aStateThatCannotBeReadThrows() async throws {
    try await store.save(ListeningState(position: 10, heard: [HeardRange(from: 0, to: 10)]), for: id)
    try await library.pool.write { try $0.execute(sql: "UPDATE listening SET heard = 'x'") }
    await #expect(throws: (any Error).self) { try await store.load(id) }
    try await library.pool.write { try $0.execute(sql: "DROP TABLE segment; DROP TABLE listening") }
    await #expect(throws: (any Error).self) { try await store.load(id) }
  }

  /// After a load that failed the controller begins with nothing.
  @Test func aHistoryThatWasNotReadIsNotLost() async throws {
    let old = ListeningSegment(startedAt: Date(timeIntervalSinceReferenceDate: 1), from: 0, to: 60)
    let new = ListeningSegment(startedAt: Date(timeIntervalSinceReferenceDate: 9999), from: 0, to: 6)
    try await store.save(ListeningState(position: 60, segments: [old]), for: id)
    try await library.pool.write { try $0.execute(sql: "UPDATE listening SET heard = 'x'") }
    _ = try? await store.load(id)
    try await store.save(ListeningState(position: 6, segments: [new]), for: id)
    try await store.save(ListeningState(position: 7, segments: [new]), for: id)
    #expect(try await store.load(id)?.segments == [old, new])
  }

  @Test func theTimelineIsNotReadDuring100Saves() async throws {
    let show = try await start()
    var timeline = library.timeline(limit: 10).makeAsyncIterator()
    var history = library.history(ofShow: show).makeAsyncIterator()
    _ = await timeline.next()
    _ = await history.next()
    var tracker = ListeningTracker(ListeningState(position: 1))
    // An observation that has just begun may read twice: count only after it has told of a change.
    try await store.save(tracker.state, for: id)
    #expect(await timeline.next()?.first?.listedPosition == 1)
    test.statements.clear()
    for tick in 1...100 {
      tracker.played(to: 1 + Double(tick) / 2, at: Date(timeIntervalSinceReferenceDate: Double(tick) / 2))
      try await store.save(tracker.state, for: id)
      test.clock.advance(by: .seconds(0.5))
    }
    #expect(test.statements.containing("UPDATE listening").count == 100)
    #expect(test.statements.containing("INTO segment").count == 100)
    // The one read is that of this change: it would come after any that a save had caused.
    try await library.updateListedPosition(of: id)
    #expect(await timeline.next()?.first?.listedPosition == 51)
    #expect(await history.next()?.first?.heardSeconds == 50)
    #expect(test.statements.containing("WHERE s.isSubscribed").count == 1)
  }

  @Test func listsFollowOnceAMinute() async throws {
    _ = try await start()
    try await store.save(ListeningState(position: 100), for: id)
    test.clock.advance(by: .seconds(59))
    try await store.save(ListeningState(position: 159), for: id)
    #expect(await row()?.listedPosition == 100)
    test.clock.advance(by: .seconds(1))
    try await store.save(ListeningState(position: 160), for: id)
    #expect(await row()?.listedPosition == 160)
  }

  @Test func aRestartShowsTheTruePlace() async throws {
    _ = try await start()
    try await store.save(ListeningState(position: 10), for: id)
    try await store.save(ListeningState(position: 3000), for: id)
    #expect(await row()?.listedPosition == 10)
    #expect(try await Library(directory: test.directory).row(id).current?.listedPosition == 3000)
  }

  @Test func aLateSaveDoesNotTakeBackTheMark() async throws {
    _ = try await start()
    try await store.save(ListeningState(position: 100), for: id)
    try await library.setFinished(id, true)
    #expect(await row()?.isFinished == true)
    test.clock.advance(by: .seconds(100))
    try await store.save(ListeningState(position: 101), for: id)
    #expect(await row()?.isFinished == true)
    #expect(try await store.load(id)?.finished == true)
  }

  @Test func theFirstSaveDoesNotTakeBackTheMark() async throws {
    _ = try await start()
    #expect(try await store.load(id) == nil)
    try await library.setFinished(id, true)
    try await store.save(ListeningState(position: 2), for: id)
    #expect(try await store.load(id)?.finished == true)
  }

  @Test func aLateSaveDoesNotBringBackAMarkThatWasTaken() async throws {
    _ = try await start()
    try await store.save(ListeningState(finished: true), for: id)
    try await library.setFinished(id, false)
    try await store.save(ListeningState(position: 1, finished: true), for: id)
    #expect(try await store.load(id)?.finished == false)
  }

  @Test func thePlayerItselfChangesTheMark() async throws {
    _ = try await start()
    try await store.save(ListeningState(position: 100), for: id)
    try await store.save(ListeningState(position: 0, finished: true), for: id)
    #expect(await row()?.isFinished == true)
    #expect(await row()?.listedPosition == 0)
    #expect(try await store.load(id)?.finished == true)
    try await store.save(ListeningState(position: 0, finished: false), for: id)
    #expect(await row()?.isFinished == false)
  }

  @Test(arguments: [(30.0, 3600.0, true), (31, 3600, false), (3569, 3600, false), (3590, 3600, true), (500, nil, false)])
  func aFinishedEpisodeHeardAgainShowsWhatIsLeft(place: Double, duration: Double?, isFinished: Bool) async throws {
    _ = try await start(duration: duration)
    try await store.save(ListeningState(position: 0, finished: true), for: id)
    try await store.save(ListeningState(position: place, finished: true), for: id)
    try await library.updateListedPosition(of: id)
    #expect(await row()?.isFinished == isFinished)
    #expect(await library.picks(stored: []).current.begun.isEmpty == isFinished)
  }

  @Test func anUnreadableStateDoesNotHideTheHistoryOfTheShow() async throws {
    let show = try await library.merge(feed([item(1), item(2)]), from: mainURL)
    for number in 1...2 {
      let segment = ListeningSegment(startedAt: Date(timeIntervalSinceReferenceDate: Double(number)), from: 0, to: 60)
      try await store.save(
        ListeningState(position: 60, segments: [segment], heard: [HeardRange(from: 0, to: 60)]), for: episodeID(number))
    }
    try await library.pool.write {
      try $0.execute(sql: "UPDATE listening SET heard = 'x' WHERE episodeID = ?", arguments: [episodeID(1).rawValue])
    }
    let history = await library.history(ofShow: show).current
    #expect(history.map(\.id) == [episodeID(2), episodeID(1)])
    #expect(history.map(\.heardSeconds) == [60, 0])
    #expect(history.map(\.segments.count) == [1, 1])
  }

  @Test func theHistoryCountsDifferentPlaces() async throws {
    let show = try await start()
    #expect(await library.history(of: id).current == ListeningHistory(id: id))
    #expect(await library.history(ofShow: show).current.isEmpty)
    let segments = [(1.0, 0.0, 900.0), (2, 0, 900), (3, 2000, 2004), (4, 2700, 3600)].map {
      ListeningSegment(startedAt: Date(timeIntervalSinceReferenceDate: $0), from: $1, to: $2)
    }
    try await store.save(
      ListeningState(position: 3600, segments: segments, heard: [HeardRange(from: 0, to: 900), HeardRange(from: 2700, to: 3600)]),
      for: id)
    let history = ListeningHistory(
      id: id, segments: [segments[3], segments[1], segments[0]], heardSeconds: 1800, heardFraction: 0.5)
    #expect(await library.history(of: id).current == history)
    #expect(await library.history(ofShow: show).current == [history])
  }
}
