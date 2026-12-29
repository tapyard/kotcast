import AudioCore
import Foundation

public struct Episode: Identifiable, Equatable, Sendable {
  public var id: EpisodeID
  public var showID: ShowID
  public var guid: String
  public var title: String
  public var audioURL: URL
  public var byteCount: Int64?
  public var mimeType: String?
  public var publishedAt: Date?
  /// From the feed, or learned while playing.
  public var duration: TimeInterval?
  public var artworkURL: URL?
  /// HTML, as in the feed.
  public var notes: String
  public var chapters: [Chapter]
  public var chaptersURL: URL?
  /// The feed does not name it any more; it stays for its history.
  public var isGone: Bool

  public init(showID: ShowID, firstFeedURL: URL, guid: String, title: String, audioURL: URL) {
    id = EpisodeID(hashing: "\(firstFeedURL.absoluteString)\n\(guid)")
    self.showID = showID
    self.guid = guid
    self.title = title
    self.audioURL = audioURL
    notes = ""
    chapters = []
    isGone = false
  }
}

/// What a list needs of an episode.
public struct EpisodeRow: Identifiable, Equatable, Sendable {
  public var id: EpisodeID
  public var showID: ShowID
  public var title: String
  public var showTitle: String
  public var publishedAt: Date?
  public var duration: TimeInterval?
  public var byteCount: Int64?
  /// Of the episode, or else of the show.
  public var artworkURL: URL?
  /// The place for lists: brought up to date about once a minute while playing, and on every pause.
  public var listedPosition: TimeInterval
  public var isFinished: Bool
  /// «Сохранить»: since when; `nil`: not saved.
  public var savedAt: Date?
  /// Of a file of a book: the row stands for the whole book in the queue, «Недавние», «Сохранённые» and «Загруженные».
  public var book: BookRow?

  public init(id: EpisodeID, showID: ShowID, title: String, showTitle: String) {
    self.id = id
    self.showID = showID
    self.title = title
    self.showTitle = showTitle
    listedPosition = 0
    isFinished = false
  }
}
