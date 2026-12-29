import AudioCore
import Foundation

/// Decides when the sound fades and stops. It has no clock: the owner tells it with `tick` about every 0.25 s what the player does, also
/// in a pause and after a stop, does what the answer says, and asks `episodeEnded` before it goes on to the next episode.
public struct SleepTimer: Equatable, Sendable {
  public enum Kind: Equatable, Sendable { case minutes(Int), endOfChapter, endOfEpisode }

  public enum Playback: Sendable {
    /// `waiting`: sound is wanted, but there is none now.
    case playing, waiting, paused
  }

  /// What the player does now.
  public struct Moment: Equatable, Sendable {
    public var episode: EpisodeID
    /// The place asked for, from a seek on.
    public var position: TimeInterval
    /// As the player says; `nil` until known.
    public var duration: TimeInterval?
    public var rate: Double
    public var playback: Playback
    public var chapters: [Chapter]

    public init(
      episode: EpisodeID, position: TimeInterval, duration: TimeInterval?, rate: Double = 1, playback: Playback = .playing,
      chapters: [Chapter] = []
    ) {
      self.episode = episode
      self.position = position
      self.duration = duration
      self.rate = rate
      self.playback = playback
      self.chapters = chapters
    }
  }

  public enum Action: Equatable, Sendable {
    case none
    /// 0...1, for the engine. It goes back to 1 by the same way: after the stop, `+15` and «Отключить».
    case volume(Double)
    /// Pause. Comes once; the timer is off then.
    case stop
  }

  public static let presets = [15, 30, 45, 60]
  public static let allowedMinutes = 1...1440
  static let fade: TimeInterval = 15
  /// The length of an episode is an estimate, wrong by seconds: it may end that much later than it should.
  static let lateEnd: TimeInterval = 30

  private enum Goal: Equatable {
    case minutes(left: TimeInterval)
    /// `nil`: the last chapter, which ends with the episode.
    case chapter(end: TimeInterval?)
    case episode
  }

  private var goal: Goal?
  private var last: Moment?
  private var volume = 1.0

  /// Where it was last switched on. The owner keeps it in `AppSettings`: by the morning the app is often gone. It stays after the stop
  /// until the listener went back there or starts the timer again.
  public private(set) var bookmark: SleepBookmark?
  /// Seconds of real time until the stop, not of the episode; `nil` when off, and while the length of the episode is unknown.
  public private(set) var remaining: TimeInterval?

  public init(bookmark: SleepBookmark? = nil) {
    self.bookmark = bookmark
  }

  public var isRunning: Bool { goal != nil }
  /// For the button, as `14:59`.
  public var shownSeconds: Int? { remaining.map { Int($0.rounded(.up)) } }
  /// «Звук затихает»
  public var isFading: Bool { remaining.map { $0 < Self.fade } ?? false }

  /// `false`, and nothing changes, when the minutes are not in `allowedMinutes`.
  @discardableResult public mutating func start(_ kind: Kind, at now: Moment) -> Bool {
    switch kind {
    case .minutes(let minutes):
      guard Self.allowedMinutes.contains(minutes) else { return false }
      goal = .minutes(left: Double(minutes) * 60)
    case .endOfChapter: goal = .chapter(end: Self.chapterEnd(now))
    case .endOfEpisode: goal = .episode
    }
    bookmark = SleepBookmark(episode: now.episode, position: now.position)
    last = now
    remaining = secondsLeft(now)
    return true
  }

  /// «+15 минут»: from now on it counts minutes, whatever it was.
  public mutating func extend() {
    guard isRunning else { return }
    let left = max(0, remaining ?? 0) + 15 * 60
    goal = .minutes(left: left)
    remaining = left
  }

  public mutating func turnOff() {
    goal = nil
    remaining = nil
  }

  /// The place to go back to, once.
  public mutating func takeBookmark() -> SleepBookmark? {
    defer { bookmark = nil }
    return bookmark
  }

  /// - Parameter elapsed: real seconds since the tick before, or since `start`, by a clock that runs on while the phone sleeps. They count
  ///   as what the player did at the tick before: the app may have been suspended in a pause.
  public mutating func tick(_ now: Moment, elapsed: TimeInterval) -> Action {
    follow(now, elapsed: elapsed)
    if case .minutes(let left) = goal, let last, last.playback != .paused { goal = .minutes(left: left - max(0, elapsed)) }
    last = now

    let left = secondsLeft(now)
    if let left, left <= (endsWithEpisode ? -Self.lateEnd : 0) {
      turnOff()
      return .stop
    }
    remaining = left.map { max(0, $0) }
    let wanted = remaining.map { min(1, $0 / Self.fade) } ?? 1
    guard wanted != volume else { return .none }
    volume = wanted
    return .volume(wanted)
  }

  /// An episode is over, by itself or marked as heard. `true`: the timer ends with it, and nothing may follow, whatever the end rule
  /// says. A timer in minutes goes on in the next episode; without one it is off, else it would stop the sound of the next morning.
  ///
  /// - Parameter isFollowed: whether the end rule has a next episode.
  public mutating func episodeEnded(isFollowed: Bool) -> Bool {
    switch goal {
    case nil: return false
    case .minutes:
      if !isFollowed { turnOff() }
      return false
    case .chapter, .episode:
      turnOff()
      return true
    }
  }

  /// Then the player says when that is: a stop just before the end would leave the episode unfinished.
  private var endsWithEpisode: Bool { goal == .episode || goal == .chapter(end: nil) }

  /// What a jump and a change of episode do to the goal.
  private mutating func follow(_ now: Moment, elapsed: TimeInterval) {
    guard let last else { return }
    if now.episode != last.episode {
      // Another one opened by hand: what was left becomes minutes. If that is unknown, the end of the new one counts.
      if case .minutes = goal { return }
      if let remaining, remaining <= 0 { return turnOff() }
      if isRunning { goal = remaining.map { .minutes(left: $0) } ?? .episode }
      return
    }
    guard case .chapter(let end) = goal else { return }
    let played = last.playback == .playing ? max(0, elapsed) * now.rate : 0
    if now.position > last.position + played + 1 {
      // A jump over the end, not sound that came to it. Half a second: a seek to a chapter may land just before it.
      if let end, now.position + 0.5 >= end { goal = .chapter(end: Self.chapterEnd(now)) }
    } else if now.position < last.position {
      // To the start of a chapter, as the button does. A few seconds back over a border still mean the chapter that was chosen.
      let isAtStart = now.chapters.contains { (-0.5...played + 0.5).contains(now.position - $0.start) }
      if isAtStart { goal = .chapter(end: Self.chapterEnd(now)) }
    }
  }

  private func secondsLeft(_ now: Moment) -> TimeInterval? {
    let end: TimeInterval?
    switch goal {
    case nil: return nil
    case .minutes(let left): return left
    case .chapter(let place): end = place ?? now.duration
    case .episode: end = now.duration
    }
    return end.map { ($0 - now.position) / max(now.rate, 0.1) }
  }

  private static func chapterEnd(_ now: Moment) -> TimeInterval? {
    now.chapters.map(\.start).filter { $0 > now.position + 0.5 }.min()
  }
}
