import Foundation

/// One stretch of listening, for the history: `to` is its furthest place.
public struct ListeningSegment: Equatable, Sendable, Codable {
  public var startedAt: Date
  public var from: TimeInterval
  public var to: TimeInterval

  public init(startedAt: Date, from: TimeInterval, to: TimeInterval) {
    self.startedAt = startedAt
    self.from = from
    self.to = to
  }
}

/// A part of the episode that has really sounded.
public struct HeardRange: Equatable, Sendable, Codable {
  public var from: TimeInterval
  public var to: TimeInterval

  public init(from: TimeInterval, to: TimeInterval) {
    self.from = from
    self.to = to
  }
}

public struct ListeningState: Equatable, Sendable, Codable {
  public var position: TimeInterval
  /// `furthest`, once it is shown to the listener.
  public var flag: TimeInterval?
  public var segments: [ListeningSegment]
  /// Playback reached the end at least once, or the listener said so. Only the listener takes it back, not listening again.
  public var finished: Bool
  /// Sorted and merged.
  public var heard: [HeardRange]
  /// The furthest place listened to and left behind, kept even while the flag is hidden.
  public var furthest: TimeInterval?

  public init(
    position: TimeInterval = 0, flag: TimeInterval? = nil, segments: [ListeningSegment] = [],
    finished: Bool = false, heard: [HeardRange] = [], furthest: TimeInterval? = nil
  ) {
    self.position = position
    self.flag = flag
    self.segments = segments
    self.finished = finished
    self.heard = heard
    self.furthest = furthest
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    position = try values.decodeIfPresent(TimeInterval.self, forKey: .position) ?? 0
    flag = try values.decodeIfPresent(TimeInterval.self, forKey: .flag)
    segments = try values.decodeIfPresent([ListeningSegment].self, forKey: .segments) ?? []
    finished = try values.decodeIfPresent(Bool.self, forKey: .finished) ?? false
    heard = try values.decodeIfPresent([HeardRange].self, forKey: .heard) ?? []
    // Without it a flag from an older version would never be cleared.
    furthest = try values.decodeIfPresent(TimeInterval.self, forKey: .furthest) ?? flag
  }
}

public enum FlagRule: Sendable { case overAMinute, always }

public protocol ListeningStore: Sendable {
  func load(_ id: EpisodeID) async throws -> ListeningState?
  func save(_ state: ListeningState, for id: EpisodeID) async throws
}

public struct ListeningTracker: Sendable {
  public private(set) var state: ListeningState
  /// Where and when sound was last heard by this tracker.
  private var lastHeard: (place: TimeInterval, at: Date)?

  public init(_ state: ListeningState) {
    self.state = state
  }

  /// The current time of a playing episode, up to 4 times a second.
  public mutating func played(to time: TimeInterval, at: Date) {
    guard time.isFinite else { return }
    let from = state.position
    state.position = time
    // At speed 3 and 4 calls a second a step is 0.75 s; 5 s forgives late calls. A longer leap or a step
    // back without `jumped` is a glitch: follow the player, but nothing was heard on the way.
    guard time > from, time - from <= 5 else { return }
    hear(from, time)
    extendSegment(from, time, at: at)
    clearFlagIfReached()
  }

  /// The player went on by itself without a sound: nothing was heard on the way.
  mutating func crept(to time: TimeInterval) {
    if time.isFinite { state.position = time }
  }

  public mutating func jumped(to time: TimeInterval, showFlag: FlagRule = .overAMinute, at: Date) {
    // Infinity or NaN would make every later save fail.
    guard time.isFinite else { return }
    let time = max(0, time)
    let left = state.position
    state.position = time
    if time < left {
      // The flag marks how far the listener has heard, so a place only skipped to gives way to the last
      // one heard before it. A tap in the transcript (`.always`) marks the previous place whatever it is.
      let place = showFlag == .always ? left : state.heard.last(where: { $0.from < left }).map { min($0.to, left) }
      if let place { state.furthest = max(state.furthest ?? place, place) }
    }
    clearFlagIfReached()
    if let furthest = state.furthest, state.flag != nil || showFlag == .always || furthest - time > 60 {
      state.flag = furthest
    }
  }

  public mutating func reachedEnd(at: Date) {
    state.finished = true
    state.flag = nil
    state.furthest = nil
  }

  /// The listener marks it as not listened to. What was heard stays.
  public mutating func takeBackEnd() { state.finished = false }

  /// The share of different places heard, 0...1.
  public func heardFraction(duration: TimeInterval) -> Double {
    guard duration > 0 else { return 0 }
    let heard = state.heard.reduce(0) { $0 + max(0, min($1.to, duration) - max($1.from, 0)) }
    return min(1, heard / duration)
  }

  private mutating func hear(_ from: TimeInterval, _ to: TimeInterval) {
    // Ranges up to 0.5 s apart are one: rounding, not audio that was skipped.
    let first = state.heard.firstIndex { $0.to >= from - 0.5 } ?? state.heard.count
    var merged = HeardRange(from: from, to: to)
    var end = first
    while end < state.heard.count, state.heard[end].from <= to + 0.5 {
      merged.from = min(merged.from, state.heard[end].from)
      merged.to = max(merged.to, state.heard[end].to)
      end += 1
    }
    state.heard.replaceSubrange(first..<end, with: [merged])
  }

  private mutating func extendSegment(_ from: TimeInterval, _ to: TimeInterval, at: Date) {
    if let lastHeard, at.timeIntervalSince(lastHeard.at) <= 600, abs(from - lastHeard.place) <= 60,
      let last = state.segments.indices.last
    {
      state.segments[last].from = min(state.segments[last].from, from)
      state.segments[last].to = max(state.segments[last].to, to)
    } else {
      state.segments.append(ListeningSegment(startedAt: at, from: from, to: to))
    }
    lastHeard = (to, at)
  }

  private mutating func clearFlagIfReached() {
    guard let furthest = state.furthest, state.position >= furthest - 0.5 else { return }
    state.flag = nil
    state.furthest = nil
  }
}
