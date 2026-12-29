import AudioCore
import Foundation
import GRDB

/// What the library knows of the audio on the phone: why it is there, and when it goes.
extension Library {
  /// A finished episode stays so long.
  static let keptFinished: TimeInterval = 24 * 3600

  // MARK: - Notes

  /// It loads by itself.
  public func markAutomatic(_ ids: [EpisodeID], at date: Date = .now) async throws {
    try await note(
      ids, "INSERT INTO download (episodeID, isAutomatic, addedAt) VALUES (?, 1, ?) ON CONFLICT DO NOTHING", date)
  }

  /// The listener asked for it or plays it.
  public func markWanted(_ id: EpisodeID, at date: Date = .now) async throws {
    try await note(
      [id],
      """
      INSERT INTO download (episodeID, isAutomatic, addedAt) VALUES (?, 0, ?)
      ON CONFLICT DO UPDATE SET isAutomatic = 0, isCleared = 0, finishedAt = NULL,
        addedAt = CASE WHEN isCleared THEN excluded.addedAt ELSE addedAt END
      """, date)
  }

  /// «Загрузить», «Продолжить загрузку»: `askedIDs` names it at every start of the app until its load is stopped or its audio is gone.
  public func markAsked(_ id: EpisodeID, at date: Date = .now) async throws {
    try await note(
      [id],
      """
      INSERT INTO download (episodeID, isAutomatic, addedAt, isAsked) VALUES (?, 0, ?, 1)
      ON CONFLICT DO UPDATE SET isAutomatic = 0, isCleared = 0, finishedAt = NULL, isAsked = 1,
        addedAt = CASE WHEN isCleared THEN excluded.addedAt ELSE addedAt END
      """, date)
  }

  /// There was no room for it: it is not asked for again by itself.
  public func forgetAsked(_ id: EpisodeID) async throws {
    try await pool.write { try $0.execute(sql: "UPDATE download SET isAsked = 0 WHERE episodeID = ?", arguments: [id.rawValue]) }
  }

  /// Asked for by the listener and not stopped since, also those that are here by now; not the finished ones.
  public func askedIDs() async throws -> [EpisodeID] {
    try await pool.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT d.episodeID FROM download d JOIN episode e ON e.id = d.episodeID LEFT JOIN listening l ON l.episodeID = e.id
          WHERE d.isAsked AND d.isCleared = 0 AND NOT e.isGone AND NOT \(EpisodeRow.isFinished)
          ORDER BY d.addedAt, d.episodeID
          """
      ).map { EpisodeID(rawValue: $0) }
    }
  }

  /// Its audio is gone, or its load was stopped by hand: it does not come back as a new one.
  public func markCleared(_ ids: [EpisodeID], byHand: Bool, at date: Date = .now) async throws {
    try await note(
      ids,
      """
      INSERT INTO download (episodeID, isAutomatic, addedAt, isCleared) VALUES (?, 0, ?, \(byHand ? 1 : 2))
      ON CONFLICT DO UPDATE SET isCleared = CASE isCleared WHEN 1 THEN 1 ELSE excluded.isCleared END, finishedAt = NULL, kept = 0,
        place = NULL, isAsked = 0
      """, date)
  }

  private func note(_ ids: [EpisodeID], _ sql: String, _ date: Date) async throws {
    guard !ids.isEmpty else { return }
    try await pool.write { db in
      for id in ids { try db.execute(sql: sql, arguments: [id.rawValue, date.stored]) }
    }
  }

  /// By hand.
  public func clearedIDs() async throws -> Set<EpisodeID> {
    try await pool.read { db in
      Set(try String.fetchAll(db, sql: "SELECT episodeID FROM download WHERE isCleared = 1").map { EpisodeID(rawValue: $0) })
    }
  }

  // MARK: - What may go

  public func audioFacts(_ ids: Set<EpisodeID>) async throws -> [EpisodeID: AudioFacts] {
    try await pool.read { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT i.value, e.byteCount, COALESCE(d.isAutomatic, 0), d.addedAt, v.savedAt IS NOT NULL,
            (SELECT MAX(g.startedAt) FROM segment g WHERE g.episodeID = i.value),
            COALESCE(\(EpisodeRow.isFinished), 0), COALESCE(d.kept, 0)
          FROM json_each(?) i LEFT JOIN episode e ON e.id = i.value LEFT JOIN download d ON d.episodeID = i.value
            LEFT JOIN savedEpisode v ON v.episodeID = i.value LEFT JOIN listening l ON l.episodeID = i.value
          """, arguments: [try JSON.text(ids.map(\.rawValue))])
      var facts: [EpisodeID: AudioFacts] = [:]
      for row in rows {
        let played = Date(stored: row[5])
        facts[EpisodeID(rawValue: row[0])] = AudioFacts(
          isFinished: row[6], isSaved: row[4], isKept: row[7] == 2 || row[7] == 1 && row[6] == false, isAutomatic: row[2] && played == nil,
          lastUsed: played ?? Date(stored: row[3]) ?? .distantPast, expectedBytes: row[1])
      }
      return facts
    }
  }

  /// Of the episodes on disk those that have been finished for a day; saved ones never. One that is seen as finished for the first time
  /// begins its day now.
  public func finishedLongAgo(among stored: Set<EpisodeID>, now: Date = .now) async throws -> [EpisodeID] {
    let ids = try JSON.text(stored.map(\.rawValue))
    return try await pool.write { db in
      let finished = """
        SELECT e.id FROM episode e JOIN listening l ON l.episodeID = e.id
        WHERE e.id IN (SELECT value FROM json_each(:ids)) AND \(EpisodeRow.isFinished)
        """
      try db.execute(
        sql: """
          INSERT INTO download (episodeID, isAutomatic, addedAt, finishedAt) SELECT id, 0, :now, :now FROM (\(finished)) WHERE true
          ON CONFLICT DO UPDATE SET finishedAt = COALESCE(finishedAt, excluded.finishedAt)
          """, arguments: ["ids": ids, "now": now.stored])
      // Played again meanwhile, or the mark was taken back.
      try db.execute(
        sql: "UPDATE download SET finishedAt = NULL WHERE finishedAt IS NOT NULL AND episodeID NOT IN (\(finished))",
        arguments: ["ids": ids])
      return try String.fetchAll(
        db,
        sql: """
          SELECT episodeID FROM download
          WHERE finishedAt <= ? AND kept <> 2 AND episodeID NOT IN (SELECT episodeID FROM savedEpisode)
          """, arguments: [now.stored - Self.keptFinished]
      ).map { EpisodeID(rawValue: $0) }
    }
  }

  /// The whole length of all episodes that must stay, on disk or not, as far as the feeds say it: the saved ones and those of `loadMany`.
  public func savedBytes(stored: [EpisodeID: Int64], with new: Set<EpisodeID> = []) async throws -> Int64 {
    let ids = try await currentSavedIDs().union(keptIDs(stored: Set(stored.keys))).union(new)
    let facts = try await audioFacts(ids)
    return ids.reduce(0) { $0 + max(stored[$1] ?? 0, facts[$1]?.expectedBytes ?? 0) }
  }

  // MARK: - Many at once

  /// Those a feed still has, the newest first.
  public func loadable(of id: ShowID) -> AsyncStream<[EpisodeRow]> {
    stream { try EpisodeRow.fetch($0, "WHERE e.showID = ? AND NOT e.isGone ORDER BY \(EpisodeRow.newestFirst)", [id.rawValue]) }
  }

  /// «Загрузить выпуски»: they load in this order, also after another start of the app, and stay until they are heard.
  public func markMany(_ ids: [EpisodeID], at date: Date = .now) async throws {
    try await pool.write { db in
      let last = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(place), 0) FROM download") ?? 0
      let statement = try db.makeStatement(
        sql: """
          INSERT INTO download (episodeID, isAutomatic, addedAt, kept, place)
          SELECT e.id, 0, :now, CASE WHEN \(EpisodeRow.isFinished) THEN 2 ELSE 1 END, :place
          FROM episode e LEFT JOIN listening l ON l.episodeID = e.id WHERE e.id = :id
          ON CONFLICT DO UPDATE SET isAutomatic = 0, isCleared = 0, finishedAt = NULL, addedAt = excluded.addedAt, kept = excluded.kept,
            place = excluded.place
          """)
      for (index, id) in ids.enumerated() { try statement.execute(arguments: ["now": date.stored, "place": last + index + 1, "id": id.rawValue]) }
    }
  }

  /// The load was stopped. What is here stays.
  public func forgetMany(_ ids: [EpisodeID], stored: Set<EpisodeID>) async throws {
    try await pool.write { db in
      for id in ids {
        try db.execute(
          sql: "UPDATE download SET place = NULL, kept = CASE WHEN ? THEN kept ELSE 0 END WHERE episodeID = ?",
          arguments: [stored.contains(id), id.rawValue])
      }
    }
  }

  /// In their order; also those that are here by now.
  public func manyWanted() async throws -> [EpisodeID] {
    try await pool.read {
      try String.fetchAll($0, sql: "SELECT episodeID FROM download WHERE place IS NOT NULL ORDER BY place").map { EpisodeID(rawValue: $0) }
    }
  }

  private func keptIDs(stored: Set<EpisodeID>) async throws -> Set<EpisodeID> {
    try await pool.read { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT d.episodeID, d.place IS NOT NULL FROM download d JOIN episode e ON e.id = d.episodeID
            LEFT JOIN listening l ON l.episodeID = e.id
          WHERE d.kept = 2 OR (d.kept = 1 AND NOT \(EpisodeRow.isFinished))
          """)
      return Set(rows.map { (EpisodeID(rawValue: $0[0]), $0[1] as Bool) }.filter { $0.1 || stored.contains($0.0) }.map(\.0))
    }
  }

  // MARK: - By themselves

  public func setAutoDownload(_ rule: AutoDownload, for id: ShowID) async throws {
    try await pool.write {
      try $0.execute(sql: "UPDATE show SET autoDownload = ? WHERE id = ?", arguments: [rule.rawValue, id.rawValue])
    }
  }

  /// Of `partial`, those that began to load by themselves and may go on: of a followed show that has not been set to «Никогда», neither
  /// played nor stopped since, the newest first. The picker may not choose them any more, and nobody stopped them.
  public func startedByItself(among partial: Set<EpisodeID>) async throws -> [EpisodeID] {
    guard !partial.isEmpty else { return [] }
    let ids = try JSON.text(partial.map(\.rawValue))
    return try await pool.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT e.id FROM download d JOIN episode e ON e.id = d.episodeID JOIN show s ON s.id = e.showID
            LEFT JOIN listening l ON l.episodeID = e.id
          WHERE d.episodeID IN (SELECT value FROM json_each(?)) AND d.isAutomatic AND d.isCleared = 0 AND NOT e.isGone AND s.isSubscribed
            AND COALESCE(s.autoDownload, \(AutoDownload.ifListening.rawValue)) <> \(AutoDownload.never.rawValue) AND NOT \(EpisodeRow.isFinished)
          ORDER BY \(EpisodeRow.newestFirst)
          """, arguments: [ids]
      ).map { EpisodeID(rawValue: $0) }
    }
  }

  /// Every followed show with its latest episodes, for `AutoDownloadPicker`. `complete`: the episodes that are whole on disk.
  public func followedForAutoDownload(complete: Set<EpisodeID>) async throws -> [AutoDownloadPicker.Followed] {
    try await pool.read { db in
      let shows = try Row.fetchAll(db, sql: "SELECT id, autoDownload FROM show WHERE isSubscribed ORDER BY id")
      let ids = try JSON.text(complete.map(\.rawValue))
      return try shows.map { show in
        let waiting = try String.fetchAll(
          db,
          sql: """
            SELECT e.id FROM episode e LEFT JOIN listening l ON l.episodeID = e.id
            WHERE e.showID = ? AND e.id IN (SELECT value FROM json_each(?)) AND NOT \(EpisodeRow.isFinished)
            """, arguments: [show[0] as String, ids])
        let episodes = try Row.fetchAll(
          db,
          sql: """
            SELECT e.id, e.publishedAt, \(EpisodeRow.isFinished), l.heard, COALESCE(e.learnedDuration, e.duration),
              COALESCE(d.isCleared, 0), e.isGone
            FROM episode e LEFT JOIN listening l ON l.episodeID = e.id LEFT JOIN download d ON d.episodeID = e.id
            WHERE e.showID = ? ORDER BY \(EpisodeRow.newestFirst) LIMIT 12
            """, arguments: [show[0] as String])
        return AutoDownloadPicker.Followed(
          rule: (show[1] as Int?).flatMap(AutoDownload.init) ?? .ifListening,
          episodes: episodes.map { row in
            let heard: [HeardRange] = (row[3] as String?).flatMap { try? JSON.value($0) } ?? []
            let duration: TimeInterval? = row[4]
            return AutoDownloadPicker.Candidate(
              id: EpisodeID(rawValue: row[0]), publishedAt: Date(stored: row[1]), isFinished: row[2],
              heard: duration.map { ListeningTracker(ListeningState(heard: heard)).heardFraction(duration: $0) } ?? 0,
              isCleared: row[5], isGone: row[6])
          }, waiting: Set(waiting.map { EpisodeID(rawValue: $0) }))
      }
    }
  }
}
