import AudioCore
import Foundation

/// Made from the feed address a show was first found by, and kept when the show moves.
public struct ShowID: Hashable, Sendable, Codable, RawRepresentable {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(feedURL: URL) {
    rawValue = EpisodeID(hashing: feedURL.absoluteString).rawValue
  }
}
