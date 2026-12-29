import AudioCore
import Foundation

public struct Show: Identifiable, Equatable, Sendable {
  public var id: ShowID
  /// The address the show was first found by. Never changes: the ids of its episodes are made from it.
  public var firstFeedURL: URL
  /// Where it is loaded from now.
  public var feedURL: URL
  /// A second feed with the old episodes.
  public var archiveURL: URL?
  public var title: String
  public var author: String
  public var summary: String
  public var artworkURL: URL?
  public var siteURL: URL?
  public var isSubscribed: Bool
  /// `nil`: the common rule.
  public var endRule: EndRule?
  /// «Автозагрузка»
  public var autoDownload = AutoDownload.ifListening
  /// Its own speed and pitch; `nil`: the common ones.
  public var speed: ShowSpeed?
  /// «Больше не спрашивать»: its own speed is not offered.
  public var declinesSpeed = false
  public var refreshedAt: Date?
  public var archiveLoadedAt: Date?
  public var validator: BodyValidator?

  public init(feedURL: URL, title: String) {
    id = ShowID(feedURL: feedURL)
    firstFeedURL = feedURL
    self.feedURL = feedURL
    self.title = title
    author = ""
    summary = ""
    isSubscribed = false
  }
}

/// Which new episodes load by themselves.
public enum AutoDownload: Int, Codable, CaseIterable, Sendable { case ifListening, always, never }

/// What happens when an episode is over.
public enum EndRule: Int, Codable, CaseIterable, Sendable { case stop, queue, nextInShow, newest }
