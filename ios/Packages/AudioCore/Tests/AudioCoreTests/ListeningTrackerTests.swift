import Foundation
import Testing
import AudioCore

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// A tracker with its own wall clock: plays in 0.25 s ticks at the given speed.
private struct Listener {
  var tracker: ListeningTracker
  var now = start

  init(at position: TimeInterval = 0) {
    tracker = ListeningTracker(ListeningState(position: position))
  }

  /// Has heard everything from the start to `place`, and stands at `position`.
  init(heardTo place: TimeInterval, at position: TimeInterval? = nil) {
    tracker = ListeningTracker(
      ListeningState(position: position ?? place, heard: [HeardRange(from: 0, to: place)]))
  }

  var state: ListeningState { tracker.state }

  mutating func play(to end: TimeInterval, speed: Double = 1) {
    while tracker.state.position < end {
      now += 0.25
      tracker.played(to: min(end, tracker.state.position + 0.25 * speed), at: now)
    }
  }

  mutating func jump(to time: TimeInterval, showFlag: FlagRule = .overAMinute) {
    tracker.jumped(to: time, showFlag: showFlag, at: now)
  }

  mutating func wait(_ seconds: TimeInterval) { now += seconds }

  var spans: [[TimeInterval]] { state.segments.map { [$0.from, $0.to] } }
  var heard: [[TimeInterval]] { state.heard.map { [$0.from, $0.to] } }
}

@Suite struct ListeningTrackerTests {
  @Test func playingIsRecorded() {
    var listener = Listener(at: 100)
    listener.play(to: 130, speed: 3)
    #expect(listener.state.position == 130)
    #expect(listener.heard == [[100, 130]])
    #expect(listener.spans == [[100, 130]])
    #expect(listener.state.segments.first?.startedAt == start + 0.25)
  }

  /// Ticks may come late, but over 5 s at once is not something that was heard between two of them.
  @Test func anUnannouncedLeapOrStepBackIsNotHeard() {
    var listener = Listener(at: 100)
    listener.tracker.played(to: 105, at: start)
    #expect(listener.heard == [[100, 105]])
    listener.tracker.played(to: 110.1, at: start + 1)
    #expect(listener.state.position == 110.1)
    listener.tracker.played(to: 50, at: start + 2)
    #expect(listener.state.position == 50)
    #expect(listener.heard == [[100, 105]])
    #expect(listener.spans == [[100, 105]])
    listener.tracker.played(to: 51, at: start + 3)
    #expect(listener.heard == [[50, 51], [100, 105]])
  }

  @Test func aTimeThatIsNotANumberIsIgnored() {
    var listener = Listener(at: 100)
    listener.tracker.played(to: .nan, at: start)
    #expect(listener.state.position == 100)
  }

  @Test func aJumpToNowhereIsIgnoredAndOneBeforeTheStartGoesToIt() throws {
    var listener = Listener(heardTo: 1998)
    listener.jump(to: 700)
    let before = listener.state
    listener.jump(to: .nan)
    listener.jump(to: .infinity)
    #expect(listener.state == before)
    listener.jump(to: -10)
    #expect(listener.state.position == 0)
    #expect(listener.state.flag == 1998)
    _ = try JSONEncoder().encode(listener.state)
  }

  @Test func aJumpMovesThePositionAtOnceAndSkippedAudioIsNotHeard() {
    var listener = Listener()
    listener.play(to: 10)
    listener.jump(to: 40)
    #expect(listener.state.position == 40)
    listener.play(to: 50)
    #expect(listener.heard == [[0, 10], [40, 50]])
    // A jump of a minute or less stays in the segment.
    #expect(listener.spans == [[0, 50]])
  }

  @Test func aSegmentStartsBeforeItsFirstPlaceAfterAShortStepBack() {
    var listener = Listener(at: 100)
    listener.play(to: 110)
    listener.jump(to: 80)
    listener.play(to: 90)
    #expect(listener.spans == [[80, 110]])
  }

  @Test(arguments: [200.0, 2000.0])
  func aJumpOfOverAMinuteStartsASegment(target: TimeInterval) {
    var listener = Listener(at: 1000)
    listener.play(to: 1010)
    listener.jump(to: target)
    listener.play(to: target + 10)
    #expect(listener.spans == [[1000, 1010], [target, target + 10]])
  }

  @Test func aBreakOfOverTenMinutesStartsASegment() {
    var listener = Listener()
    listener.play(to: 10)
    listener.wait(599)
    listener.play(to: 20)
    #expect(listener.spans == [[0, 20]])
    listener.wait(601)
    // Calls that do not move, as during a stall, do not hide the break.
    listener.tracker.played(to: 20, at: listener.now)
    listener.play(to: 30)
    #expect(listener.spans == [[0, 20], [20, 30]])
  }

  @Test func jumpsWithoutPlayingLeaveNoSegments() {
    var listener = Listener(at: 100)
    listener.jump(to: 1000)
    listener.jump(to: 2000)
    listener.jump(to: 10)
    #expect(listener.state.segments == [])
    listener.play(to: 12)
    listener.jump(to: 500)
    listener.jump(to: 12)
    listener.play(to: 14)
    #expect(listener.spans == [[10, 14]])
  }

  @Test func fiveShortJumpsBackAddUpToAFlag() {
    var listener = Listener(heardTo: 1998)
    for step in 1...4 {
      listener.jump(to: 1998 - 15 * Double(step))
      #expect(listener.state.flag == nil)
    }
    #expect(listener.state.furthest == 1998)
    listener.jump(to: 1923)
    #expect(listener.state.flag == 1998)
    listener.play(to: 1997)
    #expect(listener.state.flag == 1998)
    listener.play(to: 1998)
    #expect(listener.state.flag == nil)
    #expect(listener.state.furthest == nil)
  }

  @Test func theFurthestPlaceSurvivesAnotherTracker() throws {
    var listener = Listener(heardTo: 1998)
    for step in 1...4 { listener.jump(to: 1998 - 15 * Double(step)) }
    let data = try JSONEncoder().encode(listener.state)
    var tracker = ListeningTracker(try JSONDecoder().decode(ListeningState.self, from: data))
    tracker.jumped(to: 1923, at: start)
    #expect(tracker.state.flag == 1998)
  }

  @Test func theFlagStaysAtTheFurthestPlace() {
    var listener = Listener(heardTo: 1998)
    listener.jump(to: 700)
    listener.play(to: 710)
    listener.jump(to: 400)
    #expect(listener.state.flag == 1998)
    listener.jump(to: 1997)
    #expect(listener.state.flag == 1998)
  }

  @Test func aFurtherPlaceReplacesTheFlag() {
    var listener = Listener(heardTo: 1000)
    listener.jump(to: 500)
    listener.jump(to: 3000)
    #expect(listener.state.flag == nil)
    listener.play(to: 3010)
    listener.jump(to: 700)
    #expect(listener.state.flag == 3010)
  }

  @Test func aPlaceOnlySkippedToGetsNoFlag() {
    var listener = Listener(heardTo: 1998)
    listener.jump(to: 3000)
    listener.jump(to: 1990)
    #expect(listener.state.flag == nil)
    #expect(listener.state.furthest == 1998)
    listener.jump(to: 1900)
    #expect(listener.state.flag == 1998)
  }

  @Test func whatWasHeardAfterASkipIsRemembered() {
    var listener = Listener(heardTo: 1998)
    listener.jump(to: 3000)
    listener.play(to: 3010)
    listener.jump(to: 1990)
    #expect(listener.state.flag == 3010)
  }

  @Test func fromInsideHeardAudioThePlaceItselfIsRemembered() {
    var listener = Listener(heardTo: 1998, at: 1000)
    listener.jump(to: 500)
    #expect(listener.state.flag == 1000)
  }

  @Test func withNothingHeardBeforeThereIsNoFlag() {
    var listener = Listener(at: 3000)
    listener.jump(to: 100)
    #expect(listener.state.flag == nil)
    #expect(listener.state.furthest == nil)
  }

  @Test func aTapInTheTranscriptMarksEvenAPlaceNotHeard() {
    var listener = Listener(heardTo: 1998)
    listener.jump(to: 3000)
    listener.jump(to: 1990, showFlag: .always)
    #expect(listener.state.flag == 3000)
  }

  @Test(arguments: [1998.0, 2500.0])
  func aJumpToTheFlagOrPastItClearsIt(target: TimeInterval) {
    var listener = Listener(heardTo: 1998)
    listener.jump(to: 700)
    listener.jump(to: target)
    #expect(listener.state.flag == nil)
    #expect(listener.state.furthest == nil)
  }

  @Test func aTapInTheTranscriptShowsTheFlagAtOnce() {
    var listener = Listener(at: 100)
    listener.jump(to: 90, showFlag: .always)
    #expect(listener.state.flag == 100)
    listener.jump(to: 95)
    #expect(listener.state.flag == 100)
    listener.play(to: 100)
    #expect(listener.state.flag == nil)
  }

  @Test func aGlitchDoesNotClearTheFlag() {
    var listener = Listener(heardTo: 1998)
    listener.jump(to: 700)
    listener.tracker.played(to: 2500, at: start)
    #expect(listener.state.flag == 1998)
  }

  @Test func finishedStaysWhenListeningAgain() {
    var listener = Listener(at: 3500)
    listener.jump(to: 3000, showFlag: .always)
    listener.tracker.reachedEnd(at: listener.now)
    #expect(listener.state.finished)
    #expect(listener.state.flag == nil)
    #expect(listener.state.furthest == nil)
    listener.jump(to: 0)
    listener.play(to: 10)
    #expect(listener.state.finished)
  }

  @Test func skippingToTheLastMinuteIsNotListening() {
    var listener = Listener()
    listener.play(to: 30)
    listener.jump(to: 3540)
    listener.play(to: 3600)
    #expect(listener.tracker.heardFraction(duration: 3600) == 0.025)
    #expect(listener.tracker.heardFraction(duration: 0) == 0)
    // The estimate of the duration may be a little short.
    #expect(listener.tracker.heardFraction(duration: 3570) == 60.0 / 3570)
  }

  @Test func audioHeardTwiceCountsOnce() {
    var listener = Listener()
    listener.play(to: 100)
    listener.jump(to: 200)
    listener.play(to: 300)
    listener.jump(to: 50)
    listener.play(to: 250)
    #expect(listener.heard == [[0, 300]])
    #expect(listener.tracker.heardFraction(duration: 600) == 0.5)
  }

  @Test func rangesHalfASecondApartMerge() {
    var listener = Listener()
    listener.play(to: 10)
    listener.jump(to: 10.5)
    listener.play(to: 20)
    listener.jump(to: 20.75)
    listener.play(to: 30)
    #expect(listener.heard == [[0, 20], [20.75, 30]])
  }

  @Test func fiveHoursStaySmall() {
    var listener = Listener()
    // A rebuild every ten minutes, resuming a little before or after the place.
    for part in 1...30 {
      listener.play(to: Double(part) * 600, speed: 1.7)
      listener.jump(to: Double(part) * 600 + (part.isMultiple(of: 2) ? 0.4 : -0.4))
    }
    #expect(listener.state.heard.count == 1)
    #expect(listener.state.segments.count == 1)
    #expect(listener.tracker.heardFraction(duration: 18_000) == 1)
  }

  @Test func decodesWhatAnOlderVersionWrote() throws {
    func decode(_ json: String) throws -> ListeningState {
      try JSONDecoder().decode(ListeningState.self, from: Data(json.utf8))
    }
    #expect(try decode("{}") == ListeningState())
    let old = try decode(#"{"position":400,"flag":1998,"segments":[{"startedAt":0,"from":1,"to":2}],"finished":true}"#)
    #expect(old == ListeningState(
      position: 400, flag: 1998,
      segments: [ListeningSegment(startedAt: Date(timeIntervalSinceReferenceDate: 0), from: 1, to: 2)],
      finished: true, furthest: 1998))
    var tracker = ListeningTracker(old)
    tracker.jumped(to: 1998, at: start)
    #expect(tracker.state.flag == nil)
  }
}
