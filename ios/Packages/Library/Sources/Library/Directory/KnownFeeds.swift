import Foundation

/// Feeds the app knows to be one show. The copy of `contracts/archives.json` the app has at run time; a test keeps the
/// two alike.
public enum KnownFeeds {
  public struct Group: Codable, Equatable, Sendable {
    /// Addresses of the current episodes.
    public var feeds: [URL]
    /// The feed with the old ones.
    public var archive: URL?
  }

  public static let groups = [
    Group(
      feeds: [URL(string: "https://radio-t.com/podcast.rss")!, URL(string: "https://feeds.feedburner.com/Radio-t")!],
      archive: URL(string: "https://radio-t.com/podcast-archives.rss")!)
  ]

  public static func group(of url: URL) -> Group? {
    let key = FeedAddress.key(url)
    return groups.first { group in
      (group.feeds + [group.archive].compactMap { $0 }).contains { FeedAddress.key($0) == key }
    }
  }
}
