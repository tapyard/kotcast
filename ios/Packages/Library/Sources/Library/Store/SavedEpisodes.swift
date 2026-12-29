import AudioCore
import Foundation
import GRDB

/// «Сохранить»: one mark of an episode. Whoever sets it also starts the download, and a marked episode is never deleted by itself.
/// Deleting its audio leaves the mark; only the listener takes it away.
extension Library {
  /// An episode that is saved already keeps its date. Of a book all files are saved, whichever is named.
  public func setSaved(_ id: EpisodeID, _ isSaved: Bool, at date: Date = .now) async throws {
    // Itself, or the files of its book.
    let all = """
      SELECT id FROM episode WHERE id = ?1
      UNION SELECT episodeID FROM bookPart WHERE showID = (SELECT showID FROM bookPart WHERE episodeID = ?1)
      """
    try await pool.write { db in
      if isSaved {
        try db.execute(
          sql: "INSERT INTO savedEpisode (episodeID, savedAt) SELECT id, ?2 FROM (\(all)) WHERE 1 ON CONFLICT DO NOTHING",
          arguments: [id.rawValue, date.stored])
      } else {
        try db.execute(sql: "DELETE FROM savedEpisode WHERE episodeID IN (\(all))", arguments: [id.rawValue])
      }
    }
  }

  /// «Сохранённые»: the one saved last comes first.
  public func saved() -> AsyncStream<[EpisodeRow]> {
    stream { try EpisodeRow.fetch($0, "WHERE v.savedAt IS NOT NULL AND \(EpisodeRow.standsForAll) ORDER BY v.savedAt DESC, e.rowid", []) }
  }

  /// Which episodes must stay on the phone.
  public func savedIDs() -> AsyncStream<Set<EpisodeID>> { stream(Self.readSaved) }

  /// The same, once: before something is deleted.
  public func currentSavedIDs() async throws -> Set<EpisodeID> { try await pool.read(Self.readSaved) }

  @Sendable private static func readSaved(_ db: Database) throws -> Set<EpisodeID> {
    try Set(String.fetchAll(db, sql: "SELECT episodeID FROM savedEpisode").map { EpisodeID(rawValue: $0) })
  }
}
