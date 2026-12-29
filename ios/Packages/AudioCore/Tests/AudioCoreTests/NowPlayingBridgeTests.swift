import Testing

@testable import AudioCore

private func info(_ elapsed: Double, rate: Double = 1, defaultRate: Double = 1, duration: Double? = 600) -> NowPlayingTimes {
  NowPlayingTimes(duration: duration, elapsed: elapsed, rate: rate, defaultRate: defaultRate)
}

/// The system moves the elapsed time on by itself, so it is told again only when that would be wrong.
struct NowPlayingClockTests {
  @Test func theFirstIsAlwaysTold() {
    var clock = NowPlayingClock()
    let due = clock.isDue(info(0), at: 0)
    #expect(due)
  }

  @Test func playingOnIsNotToldAgain() {
    var clock = NowPlayingClock()
    _ = clock.isDue(info(10), at: 0)
    for tick in 1...40 {
      let due = clock.isDue(info(10 + 0.25 * Double(tick)), at: 0.25 * Double(tick))
      #expect(!due)
    }
  }

  @Test func playingOnAtTripleSpeedIsNotToldAgain() {
    var clock = NowPlayingClock()
    _ = clock.isDue(info(10, rate: 3, defaultRate: 3), at: 0)
    let due = clock.isDue(info(16.5, rate: 3, defaultRate: 3), at: 2.0)
    #expect(!due)
  }

  @Test(arguments: [25.0, -5.0])
  func aJumpIsTold(by jump: Double) {
    var clock = NowPlayingClock()
    _ = clock.isDue(info(10), at: 0)
    let due = clock.isDue(info(11 + jump), at: 1)
    #expect(due)
  }

  @Test func aStallIsToldAsRateZeroAndThenNotRepeated() {
    var clock = NowPlayingClock()
    _ = clock.isDue(info(10), at: 0)
    let stalled = clock.isDue(info(11, rate: 0), at: 1)
    #expect(stalled)
    let later = clock.isDue(info(11, rate: 0), at: 300)
    #expect(!later)
  }

  @Test func changesOfRateAndDurationAreTold() {
    var clock = NowPlayingClock()
    _ = clock.isDue(info(10), at: 0)
    let faster = clock.isDue(info(10, rate: 1.5, defaultRate: 1.5), at: 0)
    #expect(faster)
    let longer = clock.isDue(info(10, rate: 1.5, defaultRate: 1.5, duration: 601), at: 0)
    #expect(longer)
    // The chosen speed while paused.
    _ = clock.isDue(info(10, rate: 0, defaultRate: 1.5), at: 1)
    let chosen = clock.isDue(info(10, rate: 0, defaultRate: 2), at: 1)
    #expect(chosen)
  }

  /// The clock keeps what was told, not what was last asked about: a slow drift adds up.
  @Test func aSlowDriftIsToldInTheEnd() {
    var clock = NowPlayingClock()
    _ = clock.isDue(info(10), at: 0)
    // The position stands still while the system is told that it runs.
    let early = clock.isDue(info(10), at: 0.5)
    #expect(!early)
    let late = clock.isDue(info(10), at: 1.5)
    #expect(late)
  }
}

@Test(arguments: [
  ("Радио-Т", "О циклах и заводах", "Радио-Т · О циклах и заводах"), ("Радио-Т", nil, "Радио-Т"), ("Радио-Т", "", "Радио-Т"),
])
func theChapterStandsBesideTheShow(show: String, chapter: String?, line: String) {
  #expect(nowPlayingLine(show: show, chapter: chapter) == line)
}
