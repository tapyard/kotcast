import AudioCore
import Foundation
import GRDB

/// What was last seen on the server, and the places that go both ways.
extension Library {
  // MARK: - Lists

  public func serverLibraries() -> AsyncStream<[ServerLibrary]> {
    stream { db in
      try Row.fetchAll(db, sql: "SELECT id, name, kind FROM serverLibrary ORDER BY place").compactMap { row in
        ServerLibrary.Kind(rawValue: row[2]).map { ServerLibrary(id: row[0], name: row[1], kind: $0) }
      }
    }
  }

  /// By title. Thousands of them: read it once for a page and search in what came.
  public func serverItems(of library: String) -> AsyncStream<[ServerItem]> {
    stream { db in
      try String.fetchAll(db, sql: "SELECT content FROM serverItem WHERE libraryID = ?", arguments: [library])
        .compactMap { try? JSON.value($0) as ServerItem }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
  }

  /// How many books or podcasts each library has.
  public func serverCounts() -> AsyncStream<[String: Int]> {
    stream { db in
      let rows = try Row.fetchAll(db, sql: "SELECT libraryID, COUNT(*) FROM serverItem GROUP BY libraryID")
      return Dictionary(uniqueKeysWithValues: rows.map { ($0[0] as String, $0[1] as Int) })
    }
  }

  /// Of whole books and by item, for the marks in a list.
  public func bookPlaces() -> AsyncStream<[String: ServerPlace]> {
    stream { db in
      let places = try ServerPlace.fetchAll(db, "WHERE episode = ''", [])
      return Dictionary(places.map { ($0.item, $0) }) { first, _ in first }
    }
  }

  /// «Продолжить»
  public func serverBegun(limit: Int = 50) -> AsyncStream<[ServerBegun]> {
    stream { db in
      let sql = """
        SELECT i.content, l.position, l.duration, l.updatedAt, l.episode, e.title
        FROM serverPlace l JOIN serverItem i ON i.id = l.item
          LEFT JOIN episode e ON l.episode <> '' AND e.guid = l.episode AND e.showID = (SELECT id FROM show WHERE firstFeedURL = ? || l.item)
        WHERE NOT l.isFinished AND NOT l.isHidden AND l.position > 0 AND (l.episode = '' OR e.id IS NOT NULL)
        ORDER BY l.updatedAt DESC LIMIT ?
        """
      return try Row.fetchAll(db, sql: sql, arguments: ["\(ServerURL.scheme)://podcast/", limit]).compactMap { row in
        guard let item: ServerItem = try? JSON.value(row[0]) else { return nil }
        let episode = (row[4] as String).isEmpty ? nil : ServerBegun.Episode(id: row[4], title: row[5] ?? "")
        return ServerBegun(
          item: item, episode: episode, position: row[1], duration: row[2], updatedAt: Date(stored: row[3]) ?? .distantPast)
      }
    }
  }

  /// In place of those that were there; so are their items, once they are read.
  public func take(_ libraries: [ServerLibrary]) async throws {
    try await pool.write { db in
      let old = try Row.fetchAll(db, sql: "SELECT id, name, kind FROM serverLibrary ORDER BY place").map { "\($0[0] as String)\($0[1] as String)\($0[2] as String)" }
      guard old != libraries.map({ $0.id + $0.name + $0.kind.rawValue }) else { return }
      try db.execute(sql: "DELETE FROM serverLibrary")
      for (place, library) in libraries.enumerated() {
        try db.execute(
          sql: "INSERT INTO serverLibrary (id, place, name, kind) VALUES (?, ?, ?, ?)",
          arguments: [library.id, place, library.name, library.kind.rawValue])
      }
      try db.execute(
        sql: "DELETE FROM serverItem WHERE libraryID NOT IN (SELECT value FROM json_each(?))", arguments: [JSON.text(libraries.map(\.id))])
    }
  }

  public func take(_ items: [ServerItem], of library: String) async throws {
    let new = try Dictionary(items.map { ($0.id, try JSON.sortedText($0)) }) { first, _ in first }
    try await pool.write { db in
      var old: [String: String] = [:]
      for row in try Row.fetchAll(db, sql: "SELECT id, content FROM serverItem WHERE libraryID = ?", arguments: [library]) { old[row[0]] = row[1] }
      guard old != new else { return }
      for id in old.keys where new[id] == nil { try db.execute(sql: "DELETE FROM serverItem WHERE id = ?", arguments: [id]) }
      for (id, content) in new where old[id] != content {
        try db.execute(
          sql: """
            INSERT INTO serverItem (id, libraryID, content) VALUES (?, ?, ?)
            ON CONFLICT DO UPDATE SET libraryID = excluded.libraryID, content = excluded.content
            """, arguments: [id, library, content])
      }
    }
  }

  /// The listener has logged out: the lists go. What was opened, heard and loaded stays.
  public func forgetServer() async throws {
    try await pool.write { try $0.execute(sql: "DELETE FROM serverLibrary; DELETE FROM serverItem; DELETE FROM serverSession") }
  }

  // MARK: - Places

  /// What the server says of an episode: of which item, and where a file of a book begins. `nil`: not of a server.
  public func serverPart(_ id: EpisodeID) async throws -> ServerPart? {
    try await pool.read { db in
      let sql = """
        SELECT s.firstFeedURL, e.guid, p.start, b.duration, COALESCE(e.learnedDuration, e.duration, 0)
        FROM episode e JOIN show s ON s.id = e.showID LEFT JOIN bookPart p ON p.episodeID = e.id LEFT JOIN book b ON b.showID = p.showID
        WHERE e.id = ?
        """
      guard let row = try Row.fetchOne(db, sql: sql, arguments: [id.rawValue]), let url = URL(stored: row[0]),
        let item = ServerURL.item(of: url)
      else { return nil }
      if item.kind == .podcasts { return ServerPart(item: item.id, episode: row[1], start: 0, duration: row[4]) }
      guard let start = row[2] as Double?, let duration = row[3] as Double? else { return nil }
      return ServerPart(item: item.id, episode: nil, start: start, duration: duration)
    }
  }

  /// Of these those whose audio lies where that of `id` does.
  public func onSameServer(as id: EpisodeID, among ids: [EpisodeID]) async throws -> Set<EpisodeID> {
    try await pool.read { db in
      func host(_ url: String?) -> String? { URL(stored: url)?.policyHost }
      guard let own = host(try String.fetchOne(db, sql: "SELECT audioURL FROM episode WHERE id = ?", arguments: [id.rawValue])) else { return [] }
      let rows = try Row.fetchAll(
        db, sql: "SELECT id, audioURL FROM episode WHERE id IN (SELECT value FROM json_each(?))", arguments: [JSON.text(ids.map(\.rawValue))])
      return Set(rows.filter { host($0[1]) == own }.map { EpisodeID(rawValue: $0[0]) })
    }
  }

  /// The listener is there now. `isKept`: the server is to hear of it. `isListed`: the lists are to show it now.
  public func note(_ session: ServerSession, isKept: Bool, isListed: Bool = true) async throws {
    try await pool.write { db in
      try ServerPlace(
        item: session.item, episode: session.episode, position: session.position, duration: session.duration,
        isFinished: session.duration > 0 && session.position >= session.duration - 1, updatedAt: session.updatedAt
      ).save(db, wakesLists: isListed)
      guard isKept else { return }
      try db.execute(
        sql: """
          INSERT INTO serverSession (id, updatedAt, content) VALUES (?, ?, ?)
          ON CONFLICT DO UPDATE SET updatedAt = excluded.updatedAt, content = excluded.content
          """, arguments: [session.id.uuidString, session.updatedAt.stored, JSON.text(session)])
    }
  }

  /// What the server does not know yet, the oldest first.
  public func unsentSessions(limit: Int = 50) async throws -> [ServerSession] {
    try await pool.read {
      try String.fetchAll($0, sql: "SELECT content FROM serverSession ORDER BY updatedAt LIMIT ?", arguments: [limit])
        .compactMap { try? JSON.value($0) as ServerSession }
    }
  }

  /// The server has them. One that has grown since stays.
  public func markSent(_ sessions: [ServerSession]) async throws {
    guard !sessions.isEmpty else { return }
    try await pool.write { db in
      for session in sessions {
        try db.execute(
          sql: "DELETE FROM serverSession WHERE id = ? AND updatedAt <= ?", arguments: [session.id.uuidString, session.updatedAt.stored])
      }
    }
  }

  /// What the server says, where that is later than what is known here. Returns where the listener is now in what was opened before: for an
  /// episode that is open and does not play. `playing` is left as it is, with all of its book.
  @discardableResult public func take(_ places: [ServerPlace], playing: EpisodeID? = nil) async throws -> [EpisodeID: TimeInterval] {
    let own = try await playing.asyncFlatMap { try await serverPart($0) }
    return try await pool.write { db in
      var moved: [EpisodeID: TimeInterval] = [:]
      for place in places where place.item != own?.item || place.episode != own?.episode {
        let old = try ServerPlace.fetch(db, item: place.item, episode: place.episode)
        // To the millisecond, as the server keeps it. Of what it got from here it may say that it is finished: ten seconds before the end.
        let isLater = old.map { place.updatedAt.timeIntervalSince($0.updatedAt) } ?? .infinity
        if isLater < -0.002 || isLater < 0.002 && old?.isFinished == place.isFinished { continue }
        try place.save(db)
        // Seen before with the same place: only its time was written anew.
        if let old, (old.position, old.isFinished) == (place.position, place.isFinished) { continue }
        if let episode = place.episodeID {
          guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM episode WHERE id = ?)", arguments: [episode.rawValue]) == true else {
            continue
          }
          let position = place.isFinished ? 0 : place.position
          try Self.setPlace(position, isFinished: place.isFinished, of: episode, db)
          moved[episode] = position
        } else if let id = try String.fetchOne(db, sql: "SELECT showID FROM book WHERE item = ?", arguments: [place.item]) {
          try Self.go(to: place, in: ShowID(rawValue: id), db)
          let sql = "SELECT b.partID, l.position FROM book b JOIN listening l ON l.episodeID = b.partID WHERE b.showID = ?"
          if let row = try Row.fetchOne(db, sql: sql, arguments: [id]) { moved[EpisodeID(rawValue: row[0])] = row[1] }
        }
      }
      return moved
    }
  }

  /// Podcasts that were begun elsewhere and never opened here: «Продолжить» wants the names of their episodes.
  public func unknownBegunPodcasts() async throws -> [String] {
    try await pool.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT DISTINCT l.item FROM serverPlace l JOIN serverItem i ON i.id = l.item
          WHERE l.episode <> '' AND NOT l.isFinished AND NOT l.isHidden AND l.position > 0 AND NOT EXISTS
            (SELECT 1 FROM episode e JOIN show s ON s.id = e.showID WHERE e.guid = l.episode AND s.firstFeedURL = ? || l.item)
          """, arguments: ["\(ServerURL.scheme)://podcast/"])
    }
  }
}

/// Where an episode stands on the server.
public struct ServerPart: Equatable, Sendable {
  public var item: String
  public var episode: String?
  /// Of a file, from the start of the book.
  public var start: TimeInterval
  /// Of the whole.
  public var duration: TimeInterval
}

extension ServerPlace {
  /// Of a podcast.
  var episodeID: EpisodeID? {
    episode.map { ServerURL.episode($0, of: item) }
  }

  static func fetch(_ db: Database, item: String, episode: String? = nil) throws -> ServerPlace? {
    try fetchAll(db, "WHERE item = ? AND episode = ?", [item, episode ?? ""]).first
  }

  static func fetchAll(_ db: Database, _ rest: String, _ arguments: StatementArguments) throws -> [ServerPlace] {
    let sql = "SELECT item, episode, position, duration, isFinished, isHidden, updatedAt FROM serverPlace \(rest)"
    return try Row.fetchAll(db, sql: sql, arguments: arguments).map { row in
      ServerPlace(
        item: row[0], episode: (row[1] as String).isEmpty ? nil : row[1], position: row[2], duration: row[3], isFinished: row[4],
        isHidden: row[5], updatedAt: Date(stored: row[6]) ?? .distantPast)
    }
  }

  func save(_ db: Database, wakesLists: Bool = true) throws {
    try db.execute(
      sql: """
        INSERT INTO serverPlace (item, episode, position, duration, isFinished, isHidden, updatedAt) VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT DO UPDATE SET position = excluded.position, duration = excluded.duration, isFinished = excluded.isFinished,
          isHidden = excluded.isHidden, updatedAt = excluded.updatedAt
        """, arguments: [item, episode ?? "", position, duration, isFinished, isHidden, updatedAt.stored])
    // SQLite says nothing of what changes in a table without rowids.
    if wakesLists { try db.notifyChanges(in: Table("serverPlace")) }
  }
}

extension Optional {
  fileprivate func asyncFlatMap<Value>(_ make: (Wrapped) async throws -> Value?) async rethrows -> Value? {
    guard let self else { return nil }
    return try await make(self)
  }
}

extension JSON {
  /// The same text for the same value.
  static func sortedText(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return String(decoding: try encoder.encode(value), as: UTF8.self)
  }
}
