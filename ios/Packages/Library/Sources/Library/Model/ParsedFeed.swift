import Foundation

/// What a feed said, before it meets the database. Items that cannot be played are not here.
public struct ParsedFeed: Equatable, Sendable {
  public var title = ""
  public var author = ""
  /// Plain text.
  public var summary = ""
  public var artworkURL: URL?
  public var siteURL: URL?
  /// `atom:link rel=self`
  public var selfURL: URL?
  /// `itunes:new-feed-url`
  public var newFeedURL: URL?
  /// `podcast:guid`
  public var podcastGUID: String?
  /// `<language>`, as it is written there: «ru-RU».
  public var language: String?
  public var episodes: [ParsedEpisode] = []

  public init() {}
}

public struct ParsedEpisode: Equatable, Sendable {
  public var guid: String?
  public var title: String
  public var audioURL: URL
  public var byteCount: Int64?
  public var mimeType: String?
  public var publishedAt: Date?
  public var duration: TimeInterval?
  public var artworkURL: URL?
  /// HTML, as in the feed.
  public var notes = ""
  /// `psc:chapters`
  public var chapters: [Chapter] = []
  /// `podcast:chapters`
  public var chaptersURL: URL?

  public init(title: String, audioURL: URL) {
    self.title = title
    self.audioURL = audioURL
  }
}
