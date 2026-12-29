import Foundation

/// How fast an episode loads, from what is on disk now and then. Over the last seconds, so that the number stands still enough to be read
/// and follows the line all the same.
public struct LoadSpeed: Equatable, Sendable {
  static let window: Duration = .seconds(8)
  /// Before that a single piece would decide.
  static let shortest: Duration = .seconds(2)

  private var samples: [(at: Duration, bytes: Int64)] = []

  public init() {}

  public static func == (one: Self, other: Self) -> Bool { one.samples.elementsEqual(other.samples) { $0 == $1 } }

  /// - Parameter time: since any fixed moment.
  public mutating func add(_ bytes: Int64, at time: Duration) {
    // Deleted, or another file.
    if let last = samples.last, bytes < last.bytes { samples = [] }
    samples.append((time, bytes))
    while samples.count > 2, samples[1].at <= time - Self.window { samples.removeFirst() }
  }

  /// `nil`: not known yet, or nothing comes.
  public var bytesPerSecond: Double? {
    guard let first = samples.first, let last = samples.last, last.at - first.at >= Self.shortest, last.bytes > first.bytes else { return nil }
    return Double(last.bytes - first.bytes) / ((last.at - first.at) / .seconds(1))
  }

  /// Seconds until `missing` bytes are here.
  public func timeLeft(for missing: Int64) -> TimeInterval? { bytesPerSecond.map { Double(max(missing, 0)) / $0 } }
}
