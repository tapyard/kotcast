import AudioCore
import Foundation
import Testing

@testable import Library

/// A listener with a player of 600 s, with chapters at 0, 100, 200 and 500 s; a tick is 0.25 s.
private struct Night {
  enum Step: Sendable {
    /// Real seconds.
    case play(Double), wait(Double), pause(Double)
    case seek(Double), rate(Double), start(SleepTimer.Kind), extend, off
    /// The app is suspended; the next tick comes that much later.
    case suspended(Double)
    /// The player reports the end; the next episode follows if the timer lets it.
    case end
    /// The same, but the end rule has nothing to follow.
    case endOfAll
    /// By hand.
    case open(String)
  }

  static let first = EpisodeID(rawValue: "a")
  var timer = SleepTimer()
  var now = SleepTimer.Moment(
    episode: first, position: 0, duration: 600, chapters: [0, 100, 200, 500].map { Chapter(start: $0, title: "") })
  var time = 0.0
  var overdue = 0.0
  var volume = 1.0
  var stops: [Double] = []
  /// Of the ticks before the first stop.
  var volumes: [Double] = []

  mutating func run(_ steps: [Step]) {
    for step in steps {
      switch step {
      case .play(let seconds): pass(seconds, .playing)
      case .wait(let seconds): pass(seconds, .waiting)
      case .pause(let seconds): pass(seconds, .paused)
      case .seek(let place): now.position = place
      case .rate(let rate): now.rate = rate
      case .start(let kind): timer.start(kind, at: now)
      case .extend: timer.extend()
      case .off: timer.turnOff()
      case .end:
        now.position = now.duration ?? now.position
        if timer.episodeEnded(isFollowed: true) { stops.append(time) } else { open("next") }
      case .endOfAll:
        now.position = now.duration ?? now.position
        if timer.episodeEnded(isFollowed: false) { stops.append(time) }
      case .suspended(let seconds):
        time += seconds
        overdue += seconds
      case .open(let name): open(name)
      }
    }
  }

  private mutating func open(_ name: String) {
    now = .init(episode: EpisodeID(rawValue: name), position: 0, duration: 600, rate: now.rate)
  }

  private mutating func pass(_ seconds: Double, _ playback: SleepTimer.Playback) {
    for _ in 0..<Int(seconds * 4) {
      time += 0.25
      // After a stop the player is paused, as the owner is told to do.
      now.playback = stops.isEmpty ? playback : .paused
      if now.playback == .playing { now.position += 0.25 * now.rate }
      defer { overdue = 0 }
      switch timer.tick(now, elapsed: 0.25 + overdue) {
      case .none: break
      case .volume(let value):
        volume = value
        if stops.isEmpty { volumes.append(value) }
      case .stop: stops.append(time)
      }
    }
  }
}

struct SleepTimerTests {
  struct Case: Sendable, CustomTestStringConvertible {
    var testDescription: String
    fileprivate var steps: [Night.Step]
    /// Real seconds since the beginning at which the sound stopped.
    var stops: [Double]

    fileprivate init(_ name: String, _ steps: [Night.Step], stops: [Double]) {
      testDescription = name
      self.steps = steps
      self.stops = stops
    }
  }

  static let cases: [Case] = [
    Case("minutes: stops once", [.start(.minutes(1)), .play(200)], stops: [60]),
    Case("minutes: run in a stall and stop in it", [.start(.minutes(1)), .play(30), .wait(100), .play(50)], stops: [60]),
    Case("minutes: stand still in a pause", [.start(.minutes(1)), .play(30), .pause(500), .play(100)], stops: [560]),
    Case("minutes: suspended in a pause", [.start(.minutes(1)), .play(30), .pause(5), .suspended(3600), .play(100)], stops: [3665]),
    Case("minutes: nothing follows, the morning is not cut", [.start(.minutes(1)), .play(30), .endOfAll, .pause(5), .play(200)], stops: []),
    Case("minutes: go on across an episode change", [.start(.minutes(1)), .play(30), .end, .play(100)], stops: [60]),
    Case("minutes: go on when another one is opened", [.start(.minutes(1)), .play(30), .open("b"), .play(100)], stops: [60]),
    Case("minutes: an episode ends during the fade", [.start(.minutes(1)), .play(55), .end, .play(100)], stops: [60]),
    Case("minutes: a seek changes nothing", [.start(.minutes(1)), .play(30), .seek(599), .play(100)], stops: [60]),
    Case("minutes: real time at speed 2", [.rate(2), .start(.minutes(1)), .play(100)], stops: [60]),

    Case("episode: ends with it", [.start(.endOfEpisode), .play(600), .end, .play(100)], stops: [600]),
    Case("episode: ends before the estimate", [.start(.endOfEpisode), .play(590), .end, .play(100)], stops: [590]),
    Case("episode: ends after the estimate", [.start(.endOfEpisode), .play(620), .end, .play(100)], stops: [620]),
    Case("episode: an end that never comes", [.start(.endOfEpisode), .play(800)], stops: [630]),
    Case("episode: a seek near the end", [.start(.endOfEpisode), .play(10), .seek(599), .play(1), .end, .play(100)], stops: [11]),
    Case("episode: a stall moves the stop", [.start(.endOfEpisode), .wait(700), .play(600), .end], stops: [1300]),
    Case("episode: another one opened counts what was left", [.seek(500), .start(.endOfEpisode), .play(40), .open("b"), .play(100)], stops: [100]),
    Case("episode: another one opened after the estimated end", [.start(.endOfEpisode), .play(610), .open("b"), .play(100)], stops: []),
    Case("episode: nothing follows", [.start(.endOfEpisode), .play(600), .endOfAll, .play(100)], stops: [600]),
    Case("episode: marked as heard", [.start(.endOfEpisode), .play(10), .end, .play(100)], stops: [10]),

    Case("chapter: stops at its end", [.start(.endOfChapter), .play(300)], stops: [100]),
    Case("chapter: speed 2", [.rate(2), .start(.endOfChapter), .play(300)], stops: [50]),
    Case("chapter: speed changed on the way", [.start(.endOfChapter), .play(50), .rate(2), .play(300)], stops: [75]),
    Case("chapter: stall and pause move the stop", [.start(.endOfChapter), .play(50), .wait(30), .pause(20), .play(300)], stops: [150]),
    Case("chapter: button «next» counts the new one", [.start(.endOfChapter), .play(10), .seek(100), .play(300)], stops: [110]),
    Case("chapter: «next» lands a little early", [.start(.endOfChapter), .play(10), .seek(99.7), .play(300)], stops: [110.5]),
    Case("chapter: a jump over two", [.start(.endOfChapter), .play(10), .seek(250), .play(300)], stops: [260]),
    Case("chapter: +30 over the end counts the new one", [.start(.endOfChapter), .play(90), .seek(120), .play(300)], stops: [170]),
    Case("chapter: button «previous» counts the new one", [.seek(210), .start(.endOfChapter), .play(10), .seek(100), .play(300)], stops: [110]),
    Case("chapter: 15 s back over the border", [.seek(205), .start(.endOfChapter), .seek(190), .play(400)], stops: [310]),
    Case("chapter: a seek near its end", [.start(.endOfChapter), .play(10), .seek(98), .play(300)], stops: [12]),
    Case("chapter: a jump in a pause", [.start(.endOfChapter), .pause(5), .seek(200), .pause(5), .play(400)], stops: [310]),
    Case("chapter: suspended in a pause, then «next»", [.start(.endOfChapter), .play(10), .pause(5), .suspended(3600), .seek(100), .play(300)], stops: [3715]),
    Case("chapter: suspended in a pause, then a little back", [.seek(205), .start(.endOfChapter), .pause(5), .suspended(3600), .seek(190), .play(400)], stops: [3915]),
    Case("chapter: the last one ends with the episode", [.seek(550), .start(.endOfChapter), .play(50), .end, .play(100)], stops: [50]),
    Case("chapter: back from the last one", [.seek(550), .start(.endOfChapter), .play(10), .seek(200), .play(400)], stops: [310]),

    Case("+15 in the fade", [.start(.minutes(1)), .play(50), .extend, .play(1000)], stops: [960]),
    Case("+15 turns a chapter into minutes", [.start(.endOfChapter), .play(40), .extend, .seek(0), .play(590), .end, .play(500)], stops: [1000]),
    Case("+15 turns the episode into minutes", [.seek(500), .start(.endOfEpisode), .play(100), .extend, .end, .play(1000)], stops: [1000]),
    Case("+15 when off", [.extend, .play(1000)], stops: []),
    Case("off", [.start(.minutes(1)), .play(50), .off, .play(100), .end, .play(100)], stops: []),
    Case("off: the end of an episode stops nothing", [.start(.endOfEpisode), .off, .play(10), .end, .play(100)], stops: []),
    Case("started again", [.start(.minutes(1)), .play(50), .start(.minutes(2)), .play(200)], stops: [170]),
  ]

  /// Review Focus 5.
  @Test(arguments: cases) func stops(_ test: Case) {
    var night = Night()
    night.run(test.steps)
    #expect(night.stops == test.stops)
    night.run([.pause(1)])
    #expect(night.volume == 1, "loud again for the next play")
    #expect(!night.timer.isRunning || test.stops.isEmpty)
  }

  @Test func fadesOverTheLastFifteenSeconds() {
    var night = Night()
    night.run([.start(.minutes(1)), .play(45)])
    #expect(night.volumes.isEmpty)
    #expect(!night.timer.isFading)
    night.run([.play(7.5)])
    #expect(night.timer.isFading)
    #expect(night.volume == 0.5)
    night.run([.play(7.25)])
    #expect(night.volumes == night.volumes.sorted(by: >))
    #expect(night.volumes.count == 59)
    #expect(night.volume < 0.02)
  }

  @Test func fadeRunsInRealTimeAtSpeedTwo() {
    var night = Night()
    night.run([.rate(2), .start(.endOfEpisode), .play(285)])
    #expect(night.volume == 1)
    night.run([.play(7.5)])
    #expect(night.volume == 0.5)
  }

  @Test func pauseKeepsTheFadeAndExtendingEndsIt() {
    var night = Night()
    // The first tick of a pause still counts: up to it there was sound.
    night.run([.start(.minutes(1)), .play(52.25), .pause(0.25)])
    #expect(night.volume == 0.5)
    night.run([.pause(100)])
    #expect(night.volume == 0.5)
    night.timer.extend()
    night.run([.play(0.25)])
    #expect(night.volume == 1)
  }

  @Test func buttonShowsWhatIsLeft() {
    var night = Night()
    #expect(night.timer.shownSeconds == nil)
    night.run([.start(.minutes(15))])
    #expect(night.timer.shownSeconds == 900)
    night.run([.play(0.25)])
    #expect(night.timer.shownSeconds == 900)
    night.run([.play(1)])
    #expect(night.timer.shownSeconds == 899)
    night.run([.rate(2), .start(.endOfChapter)])
    #expect(night.timer.shownSeconds == 50)
    night.run([.extend])
    #expect(night.timer.shownSeconds == 950)
    night.run([.off])
    #expect(night.timer.shownSeconds == nil)
  }

  @Test func unknownLengthShowsNothingAndStillStops() {
    var night = Night()
    night.now.duration = nil
    night.run([.start(.endOfEpisode), .play(100)])
    #expect(night.timer.isRunning)
    #expect(night.timer.remaining == nil)
    night.run([.end])
    #expect(night.stops == [100])
  }

  @Test(arguments: [0, -5, 1441]) func refusesOtherMinutes(_ minutes: Int) {
    var timer = SleepTimer()
    let now = SleepTimer.Moment(episode: Night.first, position: 5, duration: 600)
    let isAccepted = timer.start(.minutes(minutes), at: now)
    #expect(!isAccepted)
    #expect(timer == SleepTimer())
    timer.start(.minutes(1440), at: now)
    #expect(timer.shownSeconds == 86_400)
  }

  @Test func bookmarkIsWhereTheTimerWasSwitchedOn() {
    var night = Night()
    night.run([.play(20), .start(.minutes(1)), .play(30), .extend, .end, .play(1000)])
    #expect(!night.stops.isEmpty)
    let saved = night.timer.bookmark
    #expect(saved == SleepBookmark(episode: Night.first, position: 20))
    var morning = SleepTimer(bookmark: saved)
    let first = morning.takeBookmark()
    #expect(first == saved)
    #expect(morning.bookmark == nil)
  }
}
