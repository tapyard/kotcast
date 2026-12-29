import Foundation

/// A part of an episode. It lasts until the next one.
public struct Chapter: Codable, Equatable, Sendable {
  public var start: TimeInterval
  public var title: String

  public init(start: TimeInterval, title: String) {
    self.start = start
    self.title = title
  }
}
