import Foundation
import Testing

@testable import DesignSystem

struct TimelineTests {
  /// A resting finger zooms in: an eighth of the episode over the width, between one and ten minutes, and the place under it stays.
  @Test func theZoomKeepsThePlaceUnderTheFinger() {
    #expect(TimelineGeometry.zoomSpan(4 * 3600) == 600)
    #expect(TimelineGeometry.zoomSpan(25 * 60) == 187.5)
    #expect(TimelineGeometry.zoomSpan(5 * 60) == 60)
    #expect(TimelineGeometry.zoomSpan(40) == 40)
    let start = TimelineGeometry.zoomStart(at: 3000, x: 100, width: 400, span: 600)
    #expect(start == 2850)
    #expect(TimelineGeometry.time(atX: 100, start: start, span: 600, width: 400, duration: 14400) == 3000)
    #expect(TimelineGeometry.time(atX: 400, start: start, span: 600, width: 400, duration: 14400) == 3450)
    // Not before the start, nor in the last second.
    #expect(TimelineGeometry.time(atX: 0, start: -50, span: 600, width: 400, duration: 14400) == 0)
    #expect(TimelineGeometry.time(atX: 400, start: 14000, span: 600, width: 400, duration: 14400) == 14399)
  }

  /// While the track zooms in, one point stays: the same place on the whole episode and on the zoomed track.
  @Test func theZoomStretchesAboutAPlaceThatStays() {
    for (start, span, duration) in [(2850.0, 600.0, 14400.0), (-50, 600, 14400), (0, 60, 300), (240, 60, 300)] {
      let anchor = TimelineGeometry.zoomAnchor(start: start, span: span, duration: duration)
      #expect(abs((anchor * duration - start) / span - anchor) < 1e-9)
    }
  }

  @Test func theZoomedFingerSticksToTheStartOfAChapter() {
    let starts: [TimeInterval] = [0, 1200, 2500]
    #expect(TimelineGeometry.stuck(1210, to: starts, within: 15) == 1200)
    #expect(TimelineGeometry.stuck(1190, to: starts, within: 15) == 1200)
    #expect(TimelineGeometry.stuck(1230, to: starts, within: 15) == 1230)
    #expect(TimelineGeometry.stuck(1230, to: [], within: 15) == 1230)
  }

  @Test func theZoomedTrackShowsItsPartOfTheRanges() {
    // 1000 s; the zoom shows 400...600.
    let zoomed = TimelineGeometry.zoomed([0..<0.45, 0.5..<0.55, 0.9..<1], duration: 1000, start: 400, span: 200)
    #expect(zoomed.count == 2)
    #expect(abs(zoomed[0].upperBound - 0.25) < 1e-9 && zoomed[0].lowerBound == 0)
    #expect(abs(zoomed[1].lowerBound - 0.5) < 1e-9 && abs(zoomed[1].upperBound - 0.75) < 1e-9)
    #expect(TimelineGeometry.tickStep(600) == 60)
    #expect(TimelineGeometry.tickStep(60) == 5)
    #expect(TimelineGeometry.tickStep(187.5) == 15)
  }

  @Test func barsTakeTheColorOfTheirMiddle() {
    // Four bars with middles at 0.125, 0.375, 0.625, 0.875; an island in the last one.
    let tones = TimelineGeometry.tones(count: 4, heard: [0..<0.2], loaded: [0..<0.5, 0.8..<0.9])
    #expect(tones == [.heard, .loaded, .missing, .loaded])
  }

  @Test func theColorsStayWhileThePositionIsInsideOneBar() {
    let a = TimelineGeometry.tones(count: 86, heard: [0..<0.2000], loaded: [0..<1])
    let b = TimelineGeometry.tones(count: 86, heard: [0..<0.2001], loaded: [0..<1])
    #expect(a == b)
  }

  @Test func heightsAreFlatWithoutSound() {
    let tones: [TimelineGeometry.Tone] = [.heard, .loaded, .missing, .loaded]
    #expect(TimelineGeometry.heights(levels: [1, 0, 1, nil], tones: tones, tallest: 60) == [60, 6, 5, 5])
    #expect(TimelineGeometry.heights(levels: [], tones: tones, tallest: 60) == [5, 5, 5, 5])
  }

  @Test func anotherNumberOfLevelsIsSpreadOverTheBars() {
    let tones = [TimelineGeometry.Tone](repeating: .loaded, count: 4)
    #expect(TimelineGeometry.heights(levels: [0, 1], tones: tones, tallest: 60) == [6, 6, 60, 60])
    #expect(TimelineGeometry.heights(levels: [2, -1, 0, 0], tones: tones, tallest: 60) == [60, 6, 6, 6])
  }

  @Test(arguments: [(-20, 0), (0, 0), (150, 1800), (300, 3599), (400, 3599)] as [(CGFloat, Double)])
  func dragToPlace(x: CGFloat, time: Double) {
    let share = TimelineGeometry.share(at: x, width: 300)
    #expect(TimelineGeometry.time(at: share, in: 3600) == time)
  }

  @Test(arguments: [(0.05, nil), (0.1, 0), (0.4995, 1), (0.6, 1), (1, 2)] as [(Double, Int?)])
  func chapterUnderTheFinger(share: Double, chapter: Int?) {
    #expect(TimelineGeometry.chapter(at: share, starts: [0.1, 0.5, 0.9]) == chapter)
    #expect(TimelineGeometry.chapter(at: share, starts: []) == nil)
  }

  @Test(arguments: [(0, 0), (150, 50), (290, 100), (300, 100)] as [(CGFloat, CGFloat)])
  func theBubbleStaysInsideTheTrack(x: CGFloat, left: CGFloat) {
    #expect(TimelineGeometry.bubbleX(at: x, bubble: 200, width: 300) == left)
    #expect(TimelineGeometry.bubbleX(at: x, bubble: 320, width: 300) == 0)
  }

  @Test func oddLengthsDoNotBreakTheTrack() {
    #expect(TimelineData(position: 5, duration: .nan).duration == nil)
    #expect(TimelineData(position: 5, duration: 0).duration == nil)
    #expect(TimelineGeometry.share(of: 5, in: nil) == 0)
    #expect(TimelineGeometry.share(of: 50, in: 10) == 1)
    #expect(TimelineGeometry.share(at: 10, width: 0) == 0)
    #expect(TimelineGeometry.time(at: 1, in: 0.5) == 0)
  }

  @Test(arguments: [(0, 2), (0.5, 150), (1, 298)] as [(Double, CGFloat)])
  func flagStaysInside(share: Double, x: CGFloat) {
    #expect(TimelineGeometry.flagX(share, width: 300) == x)
  }

  @Test func heightsAreAddedAsOneValue() {
    var sum = Heights.zero + Heights([1, 2]) - Heights([1])
    sum.scale(by: 2)
    #expect(sum == Heights([0, 4]))
  }

  @Test(arguments: [(0.5, 0), (1, 5), (3, 25), (9, 25), (0, 0)] as [(Double, Int)])
  func wheelStops(rate: Double, index: Int) {
    #expect(SpeedWheel.index(of: rate) == index)
    #expect(SpeedWheel.rates.count == 26)
    #expect(SpeedWheel.rates[5] == 1)
  }
}

/// The first scene of `PlayerShow`: the sound never comes to where nothing is on the phone.
@Test func theShowWithoutANetworkNeverRunsDry() {
  var last = OfflineMoment(at: 0)
  for step in 0...Int(OfflineMoment.length * 10) {
    let now = OfflineMoment(at: Double(step) / 10)
    #expect(now.share < now.loaded - 0.05)
    #expect(now.loaded >= last.loaded)
    if now.network == .gone, last.network == .gone { #expect(now.loaded == last.loaded) }
    last = now
  }
  #expect(last.download == .downloaded)
}

/// The finger of the last scene comes to rest on the beginning of a chapter, on the track of a short episode and of a long one.
@Test(arguments: [1500.0, 2520, 12_000]) func theFingerOfTheShowFindsAChapter(duration: Double) {
  let chapter = duration * 0.6
  let episode = PlayerShow.Episode(
    title: "", show: "", cover: nil, duration: duration, chapters: [ChapterItem(start: 0, title: "a"), ChapterItem(start: chapter, title: "b")])
  let (rough, end) = episode.drag
  let span = TimelineGeometry.zoomSpan(duration)
  let start = TimelineGeometry.zoomStart(at: rough * duration, x: rough * 300, width: 300, span: span)
  let found = TimelineGeometry.time(atX: end * 300, start: start, span: span, width: 300, duration: duration)
  #expect(abs(found - chapter) < 0.01)
  #expect((0.1...0.95).contains(end))
}
