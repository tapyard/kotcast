import Foundation

/// What the timeline shows. Shares are parts of the whole length, 0...1.
public struct TimelineData: Equatable, Sendable {
  public var position: TimeInterval
  /// `nil` until it is known: only the time that has passed is shown then, and nothing can be dragged.
  public var duration: TimeInterval?
  public var heard: [Range<Double>]
  public var loaded: [Range<Double>]
  /// Starts of the chapters, in shares. The one at zero is not drawn.
  public var chapters: [Double]
  /// Of the same chapters: seen over the finger while it drags.
  public var chapterNames: [String]
  /// Where the listener was before going back.
  public var flag: TimeInterval?
  /// Loudness 0...1 of `Timeline.barCount` bars, `nil` where the sound is not on the phone. Only «Стекло» draws it.
  public var levels: [Float?]
  /// Of the player: at another speed than 1× the real time left stands below the time of the episode.
  public var rate: Double

  public init(
    position: TimeInterval, duration: TimeInterval?, heard: [Range<Double>] = [], loaded: [Range<Double>] = [],
    chapters: [Double] = [], chapterNames: [String] = [], flag: TimeInterval? = nil, levels: [Float?] = [], rate: Double = 1
  ) {
    self.rate = rate.isFinite && rate > 0 ? rate : 1
    self.position = position
    self.duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    self.heard = heard
    self.loaded = loaded
    self.chapters = chapters
    self.chapterNames = chapterNames
    self.flag = flag
    self.levels = levels
  }
}

enum TimelineGeometry {
  enum Tone: Equatable { case heard, loaded, missing }

  /// The color of every bar, by what is at its middle.
  static func tones(count: Int, heard: [Range<Double>], loaded: [Range<Double>]) -> [Tone] {
    (0..<count).map { index in
      let middle = (Double(index) + 0.5) / Double(count)
      if heard.contains(where: { $0.contains(middle) }) { return .heard }
      return loaded.contains { $0.contains(middle) } ? .loaded : .missing
    }
  }

  /// Heights in points: flat where nothing is on the phone or nothing is measured yet.
  static func heights(levels: [Float?], tones: [Tone], tallest: CGFloat) -> [Double] {
    tones.indices.map { index in
      guard tones[index] != .missing, !levels.isEmpty, let level = levels[index * levels.count / tones.count] else {
        return 5
      }
      return 6 + Double(min(max(level, 0), 1)) * Double(tallest - 6)
    }
  }

  static func share(of time: TimeInterval, in duration: TimeInterval?) -> Double {
    guard let duration, duration > 0, time.isFinite else { return 0 }
    return min(max(time / duration, 0), 1)
  }

  static func share(at x: CGFloat, width: CGFloat) -> Double {
    width > 0 ? Double(min(max(x / width, 0), 1)) : 0
  }

  /// The chapter this place belongs to; `nil` before the first one.
  static func chapter(at share: Double, starts: [Double]) -> Int? {
    // A little early counts: the finger stands on the dot.
    starts.lastIndex { $0 <= share + 0.001 }
  }

  /// Where something of this width stands so that its middle is over the finger, but inside the track.
  static func bubbleX(at x: CGFloat, bubble: CGFloat, width: CGFloat) -> CGFloat {
    min(max(x - bubble / 2, 0), max(width - bubble, 0))
  }

  /// The last second is left out: a drag to the end must not finish the episode.
  static func time(at share: Double, in duration: TimeInterval) -> TimeInterval {
    min(share * duration, max(duration - 1, 0))
  }

  // MARK: - A finger that rests: the track zooms in

  /// The time the whole width shows once a resting finger has zoomed in: an eighth of the episode, between one and ten minutes.
  static func zoomSpan(_ duration: TimeInterval) -> TimeInterval { min(duration, max(60, min(duration / 8, 600))) }

  /// Where the zoomed track begins, so that the place under the finger stays under it.
  static func zoomStart(at time: TimeInterval, x: CGFloat, width: CGFloat, span: TimeInterval) -> TimeInterval {
    width > 0 ? time - Double(x / width) * span : time
  }

  /// The share of the width that stays in place as the whole episode stretches into the zoomed track: the same place on both.
  static func zoomAnchor(start: TimeInterval, span: TimeInterval, duration: TimeInterval) -> Double {
    duration > span ? start / (duration - span) : 0.5
  }

  /// Under the finger, on the zoomed track; inside the episode, the last second left out.
  static func time(atX x: CGFloat, start: TimeInterval, span: TimeInterval, width: CGFloat, duration: TimeInterval) -> TimeInterval {
    let time = start + (width > 0 ? Double(x / width) : 0) * span
    return min(max(time, 0), max(duration - 1, 0))
  }

  /// The start of a chapter within `reach` takes the place: on the zoomed track the finger sticks to it.
  static func stuck(_ time: TimeInterval, to starts: [TimeInterval], within reach: TimeInterval) -> TimeInterval {
    guard let nearest = starts.min(by: { abs($0 - time) < abs($1 - time) }), abs(nearest - time) <= reach else { return time }
    return nearest
  }

  /// Seconds between two ticks of the zoomed track: some ten of them over the whole width.
  static func tickStep(_ span: TimeInterval) -> TimeInterval {
    [5, 10, 15, 30, 60, 120].first { span / $0 <= 14 } ?? 300
  }

  /// Ranges of the whole episode, as shares of the zoomed track.
  static func zoomed(_ spans: [Range<Double>], duration: TimeInterval, start: TimeInterval, span: TimeInterval) -> [Range<Double>] {
    guard span > 0 else { return [] }
    return spans.compactMap { range in
      let low = (range.lowerBound * duration - start) / span
      let high = (range.upperBound * duration - start) / span
      let (from, to) = (max(low, 0), min(high, 1))
      return from < to ? from..<to : nil
    }
  }

  /// The pole of the flag stays inside the track.
  static func flagX(_ share: Double, width: CGFloat) -> CGFloat {
    min(max(CGFloat(share) * width, 2), max(width - 2, 2))
  }
}
