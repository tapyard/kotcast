import AudioCore
import Foundation
import GRDB

/// Where the listener looks for an episode.
public enum EpisodePlace: Equatable, Sendable {
  /// The shows the listener follows.
  case followed
  case show(ShowID)
  /// The queue, the saved, the recent and `stored`, the episodes that are complete on disk; in this order.
  case library(stored: Set<EpisodeID>)
}

extension Library {
  /// «Недавние»: heard for 5 s at least, the latest first. As fresh as the lists.
  public func recent(limit: Int = 200) -> AsyncStream<[EpisodeRow]> {
    quietStream(also: Self.listed) {
      try EpisodeRow.fetch($0, "JOIN (\(Self.heard)) h ON h.episodeID = e.id ORDER BY h.at DESC LIMIT ?", [limit])
    }
  }

  /// These episodes, the newest first: those that are on disk.
  public func episodes(among ids: Set<EpisodeID>) -> AsyncStream<[EpisodeRow]> {
    stream {
      try EpisodeRow.fetch(
        $0, "WHERE \(EpisodeRow.standsForAll) AND \(EpisodeRow.isAmong(":ids")) ORDER BY \(EpisodeRow.newestFirst)",
        ["ids": JSON.text(ids.map(\.rawValue).sorted())])
    }
  }

  /// What the shows the listener follows have brought out, for the calendar; the newest first.
  public func releases(in time: DateInterval) -> AsyncStream<[EpisodeRow]> {
    stream {
      try EpisodeRow.fetch(
        $0, "WHERE s.isSubscribed AND e.publishedAt >= ? AND e.publishedAt < ? ORDER BY \(EpisodeRow.newestFirst)",
        [time.start.stored, time.end.stored])
    }
  }

  /// Episodes by their title or that of their show, written as people do: without the dash, in the other alphabet, on the other
  /// keyboard. Without words: all there are. The newest first, those of `.library` in its order.
  public func find(_ query: String, in place: EpisodePlace, limit: Int = 100) -> AsyncStream<[EpisodeRow]> {
    let words = Self.words(of: query)
    let isSearch = query.contains { !$0.isWhitespace }
    var arguments: StatementArguments = ["limit": limit]
    if isSearch { arguments += ["words": words] }
    let isFound = isSearch ? "(isFound(e.title, :words) OR isFound(s.title, :words))" : "1"
    switch place {
    case .followed:
      return stream { [arguments] in
        try EpisodeRow.fetch($0, "WHERE s.isSubscribed AND \(isFound) ORDER BY \(EpisodeRow.newestFirst) LIMIT :limit", arguments)
      }
    case .show(let id):
      arguments += ["show": id.rawValue]
      let isTitled = isSearch ? "isFound(e.title, :words)" : "1"
      return stream { [arguments] in
        try EpisodeRow.fetch(
          $0, "WHERE e.showID = :show AND \(isTitled) ORDER BY \(EpisodeRow.newestFirst) LIMIT :limit", arguments)
      }
    case .library(let stored):
      arguments += ["stored": (try? JSON.text(stored.map(\.rawValue).sorted())) ?? "[]"]
      return quietStream(also: Self.listed + ["SELECT episodeID, place FROM queueItem"]) { [arguments] in
        try EpisodeRow.fetch(
          $0,
          """
          LEFT JOIN queueItem q ON q.episodeID = e.id LEFT JOIN (\(Self.heard)) h ON h.episodeID = e.id
          WHERE (q.place IS NOT NULL OR v.savedAt IS NOT NULL OR h.at IS NOT NULL OR \(EpisodeRow.isAmong(":stored")))
            AND \(EpisodeRow.standsForAll) AND \(isFound)
          ORDER BY q.place IS NULL, q.place, v.savedAt IS NULL, v.savedAt DESC, h.at IS NULL, h.at DESC, \(EpisodeRow.newestFirst)
          LIMIT :limit
          """, arguments)
      }
    }
  }

  /// The shows the listener follows, by title: those that are called so.
  public func shows(matching query: String) -> AsyncStream<[Show]> {
    let words = Self.words(of: query)
    return stream { db in
      try Row.fetchAll(db, sql: "SELECT * FROM show WHERE isSubscribed AND isFound(title, ?) ORDER BY title", arguments: [words])
        .compactMap(Show.init)
    }
  }

  /// For `isFound`.
  static func words(of query: String) -> String {
    Set(SearchVariants.of(query).map(bare)).filter { !$0.isEmpty }.sorted().joined(separator: "\n")
  }

  /// When an episode was last heard, or any file of a book. The table changes at every tick, so it never wakes a list.
  private static let heard = """
    SELECT COALESCE(hb.partID, g.episodeID) AS episodeID, MAX(g.startedAt) AS at
    FROM segment g LEFT JOIN bookPart hp ON hp.episodeID = g.episodeID LEFT JOIN book hb ON hb.showID = hp.showID
    WHERE g.stop - g.start >= 5 GROUP BY 1
    """

  /// What the rows of a list show, besides the place.
  private static let listed = [
    "SELECT title, publishedAt, byteCount, artworkURL FROM episode", "SELECT id, title, artworkURL FROM show",
    "SELECT episodeID, savedAt FROM savedEpisode", "SELECT showID, partID FROM book",
  ]
}
