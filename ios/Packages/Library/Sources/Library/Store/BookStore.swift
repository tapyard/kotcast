import AudioCore
import Foundation
import GRDB

/// Books and podcasts of the server that were opened: shows and episodes like all others, and what a book is beside that.
extension Library {
  /// Puts a book into the library or brings it up to date, without following it. Its files are the episodes of the show.
  @discardableResult public func take(_ book: ServerBook, at date: Date = .now) async throws -> ShowID {
    var feed = ParsedFeed()
    (feed.title, feed.author, feed.summary, feed.artworkURL) = (book.item.title, book.item.author, book.summary, book.item.artworkURL)
    let (starts, duration) = book.starts
    feed.episodes = zip(book.parts, starts).enumerated().map { index, file in
      let (part, start) = file
      var episode = ParsedEpisode(title: book.name(of: index), audioURL: ServerURL.file(book.item.id, part.file))
      (episode.guid, episode.duration, episode.byteCount, episode.mimeType) = (part.path, part.duration, part.bytes, part.mimeType)
      episode.chapters = book.chapters(from: start, to: start + part.duration)
      return episode
    }
    guard !feed.episodes.isEmpty else { throw ServerError.notFound }
    let language = LanguageGuess.of(feed)
    return try await pool.write { [feed] db in
      let id = try FeedMerge(
        feed: feed, url: book.item.address, isArchive: false, sameShow: [], validator: nil, date: date, spokenLanguage: language
      ).run(db)
      let parts = feed.episodes.map { EpisodeID(hashing: "\(book.item.address.absoluteString)\n\($0.guid ?? "")") }
      let old = try String.fetchOne(db, sql: "SELECT partID FROM book WHERE showID = ?", arguments: [id.rawValue]).map { EpisodeID(rawValue: $0) }
      try db.execute(
        sql: """
          INSERT INTO book (showID, item, partID, count, duration, year, content) VALUES (?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT DO UPDATE SET count = excluded.count, duration = excluded.duration, year = excluded.year, content = excluded.content
          """, arguments: [id.rawValue, book.item.id, parts[0].rawValue, parts.count, duration, book.year, JSON.text(book.item)])
      try db.execute(
        sql: "DELETE FROM bookPart WHERE showID = ? AND episodeID NOT IN (SELECT value FROM json_each(?))",
        arguments: [id.rawValue, JSON.text(parts.map(\.rawValue))])
      for (number, (part, start)) in zip(parts, starts).enumerated() {
        try db.execute(
          sql: """
            INSERT INTO bookPart (episodeID, showID, number, start) VALUES (?, ?, ?, ?)
            ON CONFLICT DO UPDATE SET number = excluded.number, start = excluded.start
            """, arguments: [part.rawValue, id.rawValue, number + 1, start])
      }
      // A file that came later belongs to a saved book too.
      try db.execute(
        sql: """
          INSERT INTO savedEpisode (episodeID, savedAt)
          SELECT p.episodeID, (SELECT MIN(v.savedAt) FROM savedEpisode v JOIN bookPart o ON o.episodeID = v.episodeID WHERE o.showID = p.showID)
          FROM bookPart p WHERE p.showID = ?1 AND EXISTS
            (SELECT 1 FROM savedEpisode v JOIN bookPart o ON o.episodeID = v.episodeID WHERE o.showID = ?1)
          ON CONFLICT DO NOTHING
          """, arguments: [id.rawValue])
      // New here, or its file is gone: where the listener is says the place of the whole book.
      if old == nil || !parts.contains(old!), let place = try ServerPlace.fetch(db, item: book.item.id) { try Self.go(to: place, in: id, db) }
      return id
    }
  }

  /// The same for a podcast. Its episodes have dates and stand on the usual page.
  @discardableResult public func take(_ podcast: ServerPodcast, at date: Date = .now) async throws -> ShowID {
    var feed = ParsedFeed()
    (feed.title, feed.author, feed.summary) = (podcast.item.title, podcast.item.author, podcast.summary)
    feed.artworkURL = podcast.item.artworkURL
    feed.episodes = podcast.episodes.map { new in
      var episode = ParsedEpisode(title: new.title, audioURL: ServerURL.file(podcast.item.id, new.file))
      (episode.guid, episode.publishedAt, episode.duration) = (new.id, new.publishedAt, new.duration)
      (episode.byteCount, episode.mimeType, episode.notes, episode.chapters) = (new.bytes, new.mimeType, new.notes, new.chapters)
      return episode
    }
    let id = try await merge(feed, from: podcast.item.address, at: date)
    try await pool.write { db in
      for place in try ServerPlace.fetchAll(db, "WHERE item = ? AND episode <> ''", [podcast.item.id]) {
        guard let episode = place.episodeID else { continue }
        let isHeard = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM listening WHERE episodeID = ?)", arguments: [episode.rawValue])
        if isHeard != true { try Self.setPlace(place.isFinished ? 0 : place.position, isFinished: place.isFinished, of: episode, db) }
      }
    }
    return id
  }

  // MARK: - Reading

  /// For the page of a book. `nil`: it was never opened.
  public func book(_ id: ShowID) -> AsyncStream<Book?> { stream { try Book.fetch($0, id) } }

  /// Of every book that was opened, by its show.
  public func bookFiles() -> AsyncStream<[ShowID: BookFiles]> {
    stream { db in
      let sql = """
        SELECT p.showID, p.episodeID, e.byteCount, b.partID, v.savedAt IS NOT NULL
        FROM bookPart p JOIN book b ON b.showID = p.showID JOIN episode e ON e.id = p.episodeID
          LEFT JOIN savedEpisode v ON v.episodeID = b.partID
        ORDER BY p.showID, p.number
        """
      var books: [ShowID: BookFiles] = [:]
      for row in try Row.fetchAll(db, sql: sql) {
        let new = BookFiles(files: [], partID: EpisodeID(rawValue: row[3]), isSaved: row[4])
        books[ShowID(rawValue: row[0]), default: new].files.append(BookFiles.File(id: EpisodeID(rawValue: row[1]), bytes: row[2]))
      }
      return books
    }
  }

  /// The files of the books that these are of, themselves included; others as they are.
  public func wholeBooks(of ids: [EpisodeID]) async throws -> [EpisodeID] {
    try await pool.read { db in
      try ids.flatMap { id -> [EpisodeID] in
        let sql = "SELECT episodeID FROM bookPart WHERE showID = (SELECT showID FROM bookPart WHERE episodeID = ?) ORDER BY number"
        let parts = try String.fetchAll(db, sql: sql, arguments: [id.rawValue]).map { EpisodeID(rawValue: $0) }
        return parts.isEmpty ? [id] : parts
      }
    }
  }

  /// Where the listener is in the book of this show, for the main button of its page. A finished one begins anew.
  public func currentPart(of id: ShowID) async throws -> EpisodeID? {
    try await pool.read {
      try String.fetchOne($0, sql: "SELECT partID FROM book WHERE showID = ?", arguments: [id.rawValue]).map { EpisodeID(rawValue: $0) }
    }
  }

  // MARK: - Where the listener is

  /// The file that stands for the book of this one; any other episode for itself.
  static func standIn(_ db: Database, for id: EpisodeID) throws -> EpisodeID {
    let sql = "SELECT b.partID FROM bookPart p JOIN book b ON b.showID = p.showID WHERE p.episodeID = ?"
    return try String.fetchOne(db, sql: sql, arguments: [id.rawValue]).map { EpisodeID(rawValue: $0) } ?? id
  }

  /// It is in the player now: from here on it stands for its book.
  public func opened(_ id: EpisodeID) async throws {
    try await pool.write { db in try Self.standForBook(id, db) }
  }

  private static func standForBook(_ id: EpisodeID, _ db: Database) throws {
    let old = try standIn(db, for: id)
    guard old != id else { return }
    try db.execute(
      sql: "UPDATE book SET partID = ?1 WHERE showID = (SELECT showID FROM bookPart WHERE episodeID = ?1)", arguments: [id.rawValue])
    try db.execute(sql: "UPDATE OR IGNORE queueItem SET episodeID = ? WHERE episodeID = ?", arguments: [id.rawValue, old.rawValue])
  }

  /// A file of a book is over. The book goes on with the next one, also when that does not play now; after the last it is finished and stands
  /// at its beginning.
  public func ended(_ id: EpisodeID, at date: Date = .now) async throws {
    try await pool.write { db in
      let sql = """
        SELECT b.item, b.duration, n.episodeID, n.start, f.episodeID FROM bookPart p JOIN book b ON b.showID = p.showID
          LEFT JOIN bookPart n ON n.showID = p.showID AND n.number = p.number + 1
          JOIN bookPart f ON f.showID = p.showID AND f.number = 1
        WHERE p.episodeID = ?
        """
      guard let row = try Row.fetchOne(db, sql: sql, arguments: [id.rawValue]) else { return }
      let next = (row[2] as String?).map { EpisodeID(rawValue: $0) }
      try ServerPlace(
        item: row[0], position: next == nil ? row[1] : row[3], duration: row[1], isFinished: next == nil, updatedAt: date
      ).save(db)
      let stands = next ?? EpisodeID(rawValue: row[4])
      try Self.setPlace(0, isFinished: false, of: stands, db)
      try Self.standForBook(stands, db)
    }
  }

  /// «Отметить прослушанной», «Отметить непрослушанной» for a whole book that is not open. Either way it begins anew.
  public func setBookFinished(_ id: ShowID, _ isFinished: Bool, at date: Date = .now) async throws {
    try await pool.write { db in
      let sql = "SELECT b.item, b.duration, p.episodeID FROM book b JOIN bookPart p ON p.showID = b.showID AND p.number = 1 WHERE b.showID = ?"
      guard let row = try Row.fetchOne(db, sql: sql, arguments: [id.rawValue]) else { return }
      try ServerPlace(item: row[0], position: isFinished ? row[1] : 0, duration: row[1], isFinished: isFinished, updatedAt: date).save(db)
      let first = EpisodeID(rawValue: row[2])
      try Self.setPlace(0, isFinished: false, of: first, db)
      try Self.standForBook(first, db)
      // Nothing of it is ticked any more.
      guard !isFinished else { return }
      try db.execute(
        sql: "UPDATE listening SET finished = 0 WHERE finished AND episodeID IN (SELECT episodeID FROM bookPart WHERE showID = ?)",
        arguments: [id.rawValue])
    }
  }

  /// The place that is open next time and that the lists show. Not for the open episode: the player would write its own over it.
  static func setPlace(_ position: TimeInterval, isFinished: Bool, of id: EpisodeID, _ db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO listening (episodeID, position, heard, finished, listedPosition) VALUES (?1, ?2, '[]', ?3, ?2)
        ON CONFLICT DO UPDATE SET position = excluded.position, finished = excluded.finished, listedPosition = excluded.listedPosition
        WHERE position <> excluded.position OR finished <> excluded.finished OR listedPosition <> excluded.listedPosition
        """, arguments: [id.rawValue, position, isFinished])
  }

  /// To the file with this place, and there.
  static func go(to place: ServerPlace, in id: ShowID, _ db: Database) throws {
    let position = place.isFinished || place.position >= place.duration - 1 && place.duration > 0 ? 0 : max(0, place.position)
    let sql = "SELECT episodeID, start FROM bookPart WHERE showID = ? AND start <= ? ORDER BY number DESC LIMIT 1"
    guard let row = try Row.fetchOne(db, sql: sql, arguments: [id.rawValue, position + 0.01]) else { return }
    let part = EpisodeID(rawValue: row[0])
    try setPlace(max(0, position - row[1]), isFinished: false, of: part, db)
    try standForBook(part, db)
  }
}

extension ServerBook {
  /// Of each part, from the start of the book, and how long the whole is.
  var starts: (starts: [TimeInterval], whole: TimeInterval) {
    var whole = 0.0
    let starts = parts.map { part in
      defer { whole += max(0, part.duration) }
      return whole
    }
    return (starts, whole)
  }

  /// What the listener reads for a file. Of a book in one piece the name of the book: that of its file says less.
  func name(of index: Int) -> String {
    let title = parts[index].title.trimmingCharacters(in: .whitespacesAndNewlines)
    if parts.count == 1, !item.title.isEmpty { return item.title }
    // «02_03_01»: the name of the file and no title.
    let isNumber = title.allSatisfy { $0.isNumber || $0.isWhitespace || ".-–_".contains($0) }
    return isNumber ? InterfaceLanguage.text("Часть \(index + 1)", "Part \(index + 1)") : title
  }

  /// Those that begin in this stretch, from its start on. One alone divides nothing.
  func chapters(from start: TimeInterval, to end: TimeInterval) -> [Chapter] {
    // The times of files and of chapters come from two sources.
    let inside = chapters.filter { $0.start >= start - 0.5 && $0.start < end - 0.5 }
    guard inside.count >= 2 else { return [] }
    return inside.map { Chapter(start: max(0, $0.start - start), title: $0.title) }
  }
}

extension Book {
  static func fetch(_ db: Database, _ id: ShowID) throws -> Book? {
    let sql = """
      SELECT b.content, b.partID, b.duration, b.year, s.summary, p.start + COALESCE(l.listedPosition, 0), bp.isFinished, v.savedAt
      FROM book b JOIN show s ON s.id = b.showID JOIN bookPart p ON p.episodeID = b.partID LEFT JOIN listening l ON l.episodeID = b.partID
        LEFT JOIN serverPlace bp ON bp.item = b.item AND bp.episode = '' LEFT JOIN savedEpisode v ON v.episodeID = b.partID
      WHERE b.showID = ?
      """
    let parts = try Row.fetchAll(
      db,
      sql: """
        SELECT p.episodeID, p.number, e.title, p.start, COALESCE(e.duration, e.learnedDuration, 0), e.byteCount, \(EpisodeRow.isFinished)
        FROM bookPart p JOIN episode e ON e.id = p.episodeID LEFT JOIN listening l ON l.episodeID = e.id WHERE p.showID = ? ORDER BY p.number
        """, arguments: [id.rawValue])
    guard let row = try Row.fetchOne(db, sql: sql, arguments: [id.rawValue]) else { return nil }
    let isFinished = row[6] as Bool? ?? false
    return Book(
      id: id, item: try JSON.value(row[0]), summary: row[4], year: row[3],
      parts: parts.map {
        Part(id: EpisodeID(rawValue: $0[0]), number: $0[1], title: $0[2], start: $0[3], duration: $0[4], bytes: $0[5], isFinished: $0[6])
      },
      partID: EpisodeID(rawValue: row[1]), position: isFinished ? row[2] : min(row[5], row[2]), duration: row[2], isFinished: isFinished,
      savedAt: Date(stored: row[7]))
  }
}
