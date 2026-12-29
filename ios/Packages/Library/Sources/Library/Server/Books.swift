import AudioCore
import Foundation

/// A book of the server that was opened once: for its page.
public struct Book: Identifiable, Equatable, Sendable {
  public struct Part: Identifiable, Equatable, Sendable {
    public var id: EpisodeID
    /// From 1.
    public var number: Int
    public var title: String
    /// From the start of the book.
    public var start: TimeInterval
    public var duration: TimeInterval
    public var bytes: Int64?
    /// Heard to its end here. A place that came from elsewhere says nothing of the parts before it.
    public var isFinished: Bool
  }

  /// The show.
  public var id: ShowID
  public var item: ServerItem
  public var summary: String
  public var year: String?
  public var parts: [Part]
  /// The part where the listener is, or the first.
  public var partID: EpisodeID
  /// From the start of the book.
  public var position: TimeInterval
  public var duration: TimeInterval
  public var isFinished: Bool
  /// Since when all of it is to stay on the phone; `nil`: not saved.
  public var savedAt: Date?
}

/// What a row that stands for a whole book says of it. `EpisodeRow.title` is that of the part, `EpisodeRow.showTitle` that of the book.
public struct BookRow: Equatable, Sendable {
  /// From 1.
  public var number: Int
  public var count: Int
  /// Of the part, from the start of the book.
  public var start: TimeInterval
  public var duration: TimeInterval
  /// From the start of the book, as fresh as the lists.
  public var position: TimeInterval
  public var isFinished: Bool
  public var author = ""

  public var left: TimeInterval { max(0, duration - position) }
}

extension EpisodeRow {
  /// What stands over the title: the podcast, or the book. A book in one file is the title itself, and its author stands there.
  public var overTitle: String {
    guard let book, book.count == 1, !book.author.isEmpty else { return showTitle }
    return book.author
  }
}

/// «Продолжить»: begun here or elsewhere, the last one first.
public struct ServerBegun: Identifiable, Equatable, Sendable {
  public var id: String { item.id + (episode?.id ?? "") }
  public var item: ServerItem
  /// Of a podcast.
  public struct Episode: Equatable, Sendable {
    public var id: String
    public var title: String
  }
  public var episode: Episode?
  /// That episode in the library.
  public var episodeID: EpisodeID? { episode.map { ServerURL.episode($0.id, of: item.id) } }
  public var position: TimeInterval
  public var duration: TimeInterval
  public var updatedAt: Date
}

/// The files of a book that was opened, for what is done with all of them: what is on the phone, whether it is in the player, in the queue.
public struct BookFiles: Equatable, Sendable {
  public struct File: Equatable, Sendable {
    public var id: EpisodeID
    /// As the server says it.
    public var bytes: Int64?

    public init(id: EpisodeID, bytes: Int64?) {
      self.id = id
      self.bytes = bytes
    }
  }

  /// In their order.
  public var files: [File]
  /// Where the listener is.
  public var partID: EpisodeID
  public var isSaved: Bool

  public init(files: [File], partID: EpisodeID, isSaved: Bool = false) {
    self.files = files
    self.partID = partID
    self.isSaved = isSaved
  }
}

/// How much of a book is on the phone. Pure.
public struct BookOnDisk: Equatable, Sendable {
  public private(set) var bytes: Int64 = 0
  /// Of the whole book; `nil`: of some files nobody knows it.
  public private(set) var total: Int64? = 0
  /// Files that are here as a whole.
  public private(set) var complete = 0
  public private(set) var count = 0

  public init(_ files: [BookFiles.File], stored: [EpisodeID: StoredEpisode]) {
    count = files.count
    for file in files {
      let here = stored[file.id]
      bytes += here?.bytes ?? 0
      if here?.isComplete == true { complete += 1 }
      // What is here knows better than the list of the server.
      let whole = here?.isComplete == true ? here?.bytes : here?.total ?? file.bytes
      total = total.flatMap { sum in whole.flatMap { $0 > 0 ? sum + $0 : nil } }
    }
  }

  public var isComplete: Bool { count > 0 && complete == count }

  /// 1 only when all of it is here. Without the size the files are counted.
  public var share: Double {
    guard !isComplete, count > 0 else { return count > 0 ? 1 : 0 }
    let share = total.map { Double(bytes) / Double(max($0, 1)) } ?? Double(complete) / Double(count)
    return min(share, 0.999)
  }
}
