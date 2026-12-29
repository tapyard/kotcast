import AudioCore
import Foundation
import GRDB

/// What can be put into the queue. Finished episodes are not here.
public struct EpisodePicks: Equatable, Sendable {
  /// «Начатые»
  public var begun: [EpisodeRow] = []
  /// «Загруженные»
  public var stored: [EpisodeRow] = []
  /// «Остальные», the newest 20.
  public var rest: [EpisodeRow] = []
  /// The answer to a search, up to 40; the groups are empty then.
  public var found: [EpisodeRow] = []

  public init() {}
}

/// «История прослушивания» of one episode.
public struct ListeningHistory: Identifiable, Equatable, Sendable {
  public var id: EpisodeID
  /// The latest first, without those under 5 s.
  public var segments: [ListeningSegment]
  /// Of different places: what was heard twice counts once.
  public var heardSeconds: TimeInterval
  /// 0...1; `nil` while the duration is unknown.
  public var heardFraction: Double?

  public init(id: EpisodeID, segments: [ListeningSegment] = [], heardSeconds: TimeInterval = 0, heardFraction: Double? = nil) {
    self.id = id
    self.segments = segments
    self.heardSeconds = heardSeconds
    self.heardFraction = heardFraction
  }
}

public struct PlayerItem: Identifiable, Equatable, Sendable {
  public var id: EpisodeID { episode.id }
  public var episode: Episode
  /// Also the title and the cover of the show, and the place while the episode is not open.
  public var row: EpisodeRow
  /// `nil`: the common rule.
  public var showRule: EndRule?
  /// `nil`: the common speed and pitch.
  public var showSpeed: ShowSpeed?
  /// «Больше не спрашивать», for the speed of the show.
  public var declinesSpeed = false
}

public struct FollowUps: Equatable, Sendable {
  public var queue: [EpisodeRow] = []
  /// Not finished. An episode may be there twice.
  public var sameShow: [EpisodeRow] = []
  /// Not finished, of the shows the listener follows.
  public var subscribed: [EpisodeRow] = []
  /// The one that is over is a file of a book.
  public var isBook = false
  /// The next file of the book, heard or not.
  public var nextPart: EpisodeRow?
}

extension Library {
  /// «Новое»: the newest episodes of the shows the listener follows.
  public func timeline(limit: Int) -> AsyncStream<[EpisodeRow]> {
    stream { try EpisodeRow.fetch($0, "WHERE s.isSubscribed ORDER BY \(EpisodeRow.newestFirst) LIMIT ?", [limit]) }
  }

  /// The shows the listener follows, by title.
  public func shows() -> AsyncStream<[Show]> {
    stream { db in
      try Row.fetchAll(db, sql: "SELECT * FROM show WHERE isSubscribed").compactMap(Show.init)
        .sorted { ($0.title.localizedStandardCompare($1.title), $0.id.rawValue) < ($1.title, $1.id.rawValue) }
    }
  }

  /// The latest episode of each show the listener follows.
  public func latestEpisodes() -> AsyncStream<[ShowID: EpisodeRow]> {
    stream { db in
      let rows = try EpisodeRow.fetch(
        db,
        """
        WHERE s.isSubscribed AND e.id =
          (SELECT e.id FROM episode e WHERE e.showID = s.id AND NOT e.isGone ORDER BY \(EpisodeRow.newestFirst) LIMIT 1)
        """, [])
      return Dictionary(rows.map { ($0.showID, $0) }) { first, _ in first }
    }
  }

  /// Also one that is not followed. `nil`: not known.
  public func show(_ id: ShowID) -> AsyncStream<Show?> {
    stream { try Show.fetch($0, id) }
  }

  /// The newest first; those without a date come last, in the order of the feed.
  public func episodes(of id: ShowID) -> AsyncStream<[EpisodeRow]> {
    stream { try EpisodeRow.fetch($0, "WHERE e.showID = ? ORDER BY \(EpisodeRow.newestFirst)", [id.rawValue]) }
  }

  public func episode(_ id: EpisodeID) -> AsyncStream<Episode?> {
    stream { try Episode.fetch($0, id) }
  }

  /// The same episode as lists see it, with its place.
  public func row(_ id: EpisodeID) -> AsyncStream<EpisodeRow?> {
    stream { try EpisodeRow.fetch($0, "WHERE e.id = ?", [id.rawValue]).first }
  }

  public func queue() -> AsyncStream<[EpisodeRow]> {
    stream { try EpisodeRow.fetch($0, "JOIN queueItem q ON q.episodeID = e.id ORDER BY q.place", []) }
  }

  /// `stored`: the episodes that are complete on disk. `current`, the one in the player, is left out.
  public func picks(
    matching query: String = "", stored: Set<EpisodeID>, except current: EpisodeID? = nil
  ) -> AsyncStream<EpisodePicks> {
    // As it is typed by people: without the dash, in the other alphabet, on the other keyboard.
    let isSearch = query.contains { !$0.isWhitespace }
    let words = Self.words(of: query)
    return stream { db in
      let ids = try JSON.text(stored.map(\.rawValue))
      let isStored = EpisodeRow.isAmong(":stored")
      let isBegun = "CASE WHEN b.showID IS NULL THEN COALESCE(l.listedPosition, 0) ELSE COALESCE(bp.position, 0) END > 30"
      func fetch(_ condition: String, limit: Int = -1) throws -> [EpisodeRow] {
        var arguments: StatementArguments = ["stored": ids, "current": current?.rawValue, "limit": limit]
        if isSearch { arguments += ["words": words] }
        return try EpisodeRow.fetch(
          db,
          """
          WHERE (s.isSubscribed OR \(isStored) OR (b.showID IS NOT NULL AND \(isBegun))) AND \(EpisodeRow.standsForAll)
            AND NOT CASE WHEN b.showID IS NULL THEN \(EpisodeRow.isFinished) ELSE COALESCE(bp.isFinished, 0) END
            AND e.id IS NOT :current AND \(condition)
          ORDER BY \(EpisodeRow.newestFirst) LIMIT :limit
          """, arguments)
      }
      var picks = EpisodePicks()
      if !isSearch {
        picks.begun = try fetch(isBegun)
        picks.stored = try fetch("NOT \(isBegun) AND \(isStored)")
        picks.rest = try fetch("NOT \(isBegun) AND NOT \(isStored)", limit: 20)
      } else {
        picks.found = try fetch("(isFound(e.title, :words) OR isFound(s.title, :words))", limit: 40)
      }
      return picks
    }
  }

  /// As fresh as the lists: for the open episode the controller knows more. An episode never listened to has an empty one.
  public func history(of id: EpisodeID) -> AsyncStream<ListeningHistory> {
    quietStream { try ListeningHistory.fetch($0, "l.episodeID = ?", id.rawValue).first ?? ListeningHistory(id: id) }
  }

  /// Of every episode of the show that was listened to, the latest first.
  public func history(ofShow id: ShowID) -> AsyncStream<[ListeningHistory]> {
    quietStream { try ListeningHistory.fetch($0, "e.showID = ?", id.rawValue) }
  }

  /// Everything the player shows of an episode. Its place is that of the lists.
  public func playerItem(_ id: EpisodeID) -> AsyncStream<PlayerItem?> {
    stream { db in
      let episode = try Episode.fetch(db, id)
      let row = try EpisodeRow.fetch(db, "WHERE e.id = ?", [id.rawValue]).first
      let sql = "SELECT s.endRule, s.rate, s.pitch, s.declinesSpeed FROM episode e JOIN show s ON s.id = e.showID WHERE e.id = ?"
      let show = try Row.fetchOne(db, sql: sql, arguments: [id.rawValue])
      guard let episode, let row else { return nil }
      return PlayerItem(
        episode: episode, row: row, showRule: (show?["endRule"] as Int?).flatMap(EndRule.init),
        showSpeed: (show?["rate"] as Double?).map { ShowSpeed(rate: $0, pitch: show?["pitch"] ?? 0) },
        declinesSpeed: show?["declinesSpeed"] ?? false)
    }
  }

  /// «Скорость подкастов»: shows with a speed of their own, or that the listener does not want to be asked about, by title.
  public func speedShows() -> AsyncStream<[SpeedShow]> {
    stream { db in
      try Row.fetchAll(db, sql: "SELECT * FROM show WHERE rate IS NOT NULL OR declinesSpeed").compactMap(Show.init)
        .map { SpeedShow(id: $0.id, title: $0.title, artworkURL: $0.artworkURL, speed: $0.speed) }
        .sorted { ($0.title.localizedStandardCompare($1.title), $0.id.rawValue) < ($1.title, $1.id.rawValue) }
    }
  }

  /// What `NextEpisodePicker` needs to know after `current`. `among`: only these episodes, those on disk; `nil`: any.
  public func followUps(of current: EpisodeID?, among stored: Set<EpisodeID>? = nil) -> AsyncStream<FollowUps> {
    stream { db in
      let ids = try stored.map { try JSON.text($0.map(\.rawValue)) }
      func fetch(_ condition: String, _ order: String) throws -> [EpisodeRow] {
        try EpisodeRow.fetch(
          db,
          """
          WHERE NOT \(EpisodeRow.isFinished) AND e.id IS NOT :current AND \(condition)
            AND (:ids IS NULL OR e.id IN (SELECT value FROM json_each(:ids)))
          ORDER BY \(order) LIMIT :limit
          """, ["current": current?.rawValue, "ids": ids, "limit": ids == nil ? 1 : -1])
      }
      let isSameShow = "e.showID = (SELECT showID FROM episode WHERE id = :current)"
      let isLater = "e.publishedAt > (SELECT publishedAt FROM episode WHERE id = :current)"
      let queue = try EpisodeRow.fetch(db, "JOIN queueItem q ON q.episodeID = e.id ORDER BY q.place", [])
      let part = try EpisodeRow.fetch(
        db, "WHERE (p.showID, p.number) = (SELECT showID, number + 1 FROM bookPart WHERE episodeID = ?)", [current?.rawValue]
      ).first
      let isBook = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM bookPart WHERE episodeID = ?)", arguments: [current?.rawValue])
      var rows = FollowUps(queue: queue, subscribed: try fetch("s.isSubscribed", EpisodeRow.newestFirst))
      // The same statements every time: what is read here is also what wakes it.
      let sameShow = try fetch("\(isSameShow) AND \(isLater)", "e.publishedAt") + fetch(isSameShow, EpisodeRow.newestFirst)
      (rows.isBook, rows.nextPart) = (isBook ?? false, part)
      // What stands before the end of a book is not to be played after it.
      rows.sameShow = rows.isBook ? [] : sameShow
      return rows
    }
  }

  public func settings() -> AsyncStream<AppSettings> { stream(AppSettings.read) }

  // MARK: - Once

  public func currentEpisode(_ id: EpisodeID) async throws -> Episode? {
    try await pool.read { try Episode.fetch($0, id) }
  }

  /// The show that is known by this address, now or from before.
  public func showID(at url: URL) async throws -> ShowID? {
    try await pool.read { try FeedAddress.show($0, at: FeedAddress.key(url)) }
  }

  /// Wakes up when the lists do, not at every tick of the player.
  func quietStream<Value: Equatable & Sendable>(
    also statements: [String] = [], _ read: @escaping @Sendable (Database) throws -> Value
  ) -> AsyncStream<Value> {
    let own = [
      "SELECT episodeID, listedPosition, finished FROM listening", "SELECT id, showID, duration, learnedDuration FROM episode",
    ]
    let regions: [any DatabaseRegionConvertible] = (own + statements).map { SQLRequest<Row>(sql: $0) }
    return stream(ValueObservation.tracking(regions: regions, fetch: read).removeDuplicates())
  }
}

private func < (_ left: (ComparisonResult, String), _ right: (String, String)) -> Bool {
  left.0 == .orderedSame ? left.1 < right.1 : left.0 == .orderedAscending
}

extension EpisodeRow {
  private static let duration = "COALESCE(e.learnedDuration, e.duration)"

  static let newestFirst = "e.publishedAt DESC, e.isGone, e.feedOrder, e.rowid"

  /// A finished episode begins at 0 again, so a place after the first 30 s is one of a new listening; the last 30 s are the end.
  static let isFinished = """
    (COALESCE(l.finished, 0)
      AND NOT (l.listedPosition > 30 AND l.listedPosition < COALESCE(\(duration) - 30, 9e999)))
    """

  /// A book is one row in the lists: the file where the listener is.
  static let standsForAll = "(b.showID IS NULL OR e.id = b.partID)"

  /// `ids`: a parameter with a list in JSON. For a book one of its files is enough.
  static func isAmong(_ ids: String) -> String {
    """
    CASE WHEN b.showID IS NULL THEN e.id IN (SELECT value FROM json_each(\(ids)))
      ELSE EXISTS (SELECT 1 FROM bookPart x WHERE x.showID = b.showID AND x.episodeID IN (SELECT value FROM json_each(\(ids)))) END
    """
  }

  /// `e` episode, `s` show, `l` listening, `v` saved; for a file of a book also `p` that file, `b` the book and `bp` its place.
  static func fetch(_ db: Database, _ rest: String, _ arguments: StatementArguments) throws -> [EpisodeRow] {
    let sql = """
      SELECT e.id, e.showID, e.title, s.title, e.publishedAt, \(duration), e.byteCount, COALESCE(e.artworkURL, s.artworkURL),
        COALESCE(l.listedPosition, 0), \(isFinished), v.savedAt, p.number, b.count, p.start, b.duration, bp.isFinished,
        s.author
      FROM episode e JOIN show s ON s.id = e.showID LEFT JOIN listening l ON l.episodeID = e.id
        LEFT JOIN savedEpisode v ON v.episodeID = e.id LEFT JOIN bookPart p ON p.episodeID = e.id LEFT JOIN book b ON b.showID = p.showID
        LEFT JOIN serverPlace bp ON bp.item = b.item AND bp.episode = ''
      \(rest)
      """
    let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
    return try Array(rows.map(EpisodeRow.init))
  }

  private init(_ row: Row) {
    self.init(
      id: EpisodeID(rawValue: row[0]), showID: ShowID(rawValue: row[1]), title: row[2], showTitle: row[3])
    publishedAt = Date(stored: row[4])
    duration = row[5]
    byteCount = row[6]
    artworkURL = URL(stored: row[7])
    listedPosition = row[8]
    isFinished = row[9]
    savedAt = Date(stored: row[10])
    if let number = row[11] as Int?, let count = row[12] as Int?, let start = row[13] as Double?, let duration = row[14] as Double? {
      let isFinished = row[15] as Bool? ?? false
      book = BookRow(
        number: number, count: count, start: start, duration: duration,
        position: isFinished ? duration : min(start + listedPosition, duration), isFinished: isFinished,
        author: row[16])
    }
  }
}

extension Episode {
  static func fetch(_ db: Database, _ id: EpisodeID) throws -> Episode? {
    let sql = "SELECT e.*, s.firstFeedURL FROM episode e JOIN show s ON s.id = e.showID WHERE e.id = ?"
    guard let row = try Row.fetchOne(db, sql: sql, arguments: [id.rawValue]),
      let firstFeedURL = URL(stored: row["firstFeedURL"]), let audioURL = URL(stored: row["audioURL"])
    else { return nil }
    var episode = Episode(
      showID: ShowID(rawValue: row["showID"]), firstFeedURL: firstFeedURL, guid: row["guid"], title: row["title"],
      audioURL: audioURL)
    episode.id = id
    episode.byteCount = row["byteCount"]
    episode.mimeType = row["mimeType"]
    episode.publishedAt = Date(stored: row["publishedAt"])
    episode.duration = row["learnedDuration"] ?? row["duration"]
    episode.artworkURL = URL(stored: row["artworkURL"])
    episode.notes = row["notes"]
    episode.chapters = try JSON.value(row["ownChapters"] ?? row["chapters"])
    episode.chaptersURL = URL(stored: row["chaptersURL"])
    episode.isGone = row["isGone"]
    return episode
  }
}

extension Show {
  static func fetch(_ db: Database, _ id: ShowID) throws -> Show? {
    try Row.fetchOne(db, sql: "SELECT * FROM show WHERE id = ?", arguments: [id.rawValue]).flatMap(Show.init)
  }

  init?(_ row: Row) {
    guard let firstFeedURL = URL(stored: row["firstFeedURL"]), let feedURL = URL(stored: row["feedURL"]) else {
      return nil
    }
    self.init(feedURL: firstFeedURL, title: row["title"])
    id = ShowID(rawValue: row["id"])
    self.feedURL = feedURL
    archiveURL = URL(stored: row["archiveURL"])
    author = row["author"]
    summary = row["summary"]
    artworkURL = URL(stored: row["artworkURL"])
    siteURL = URL(stored: row["siteURL"])
    isSubscribed = row["isSubscribed"]
    endRule = (row["endRule"] as Int?).flatMap(EndRule.init)
    autoDownload = (row["autoDownload"] as Int?).flatMap(AutoDownload.init) ?? .ifListening
    speed = (row["rate"] as Double?).map { ShowSpeed(rate: $0, pitch: row["pitch"] ?? 0) }
    declinesSpeed = row["declinesSpeed"]
    refreshedAt = Date(stored: row["refreshedAt"])
    archiveLoadedAt = Date(stored: row["archiveLoadedAt"])
    let validator = BodyValidator(etag: row["etag"], lastModified: row["lastModified"])
    if validator != BodyValidator() { self.validator = validator }
  }
}

extension ListeningHistory {
  static func fetch(_ db: Database, _ condition: String, _ id: String) throws -> [ListeningHistory] {
    let segments = try Row.fetchAll(
      db,
      sql: """
        SELECT g.episodeID, g.startedAt, g.start, g.stop
        FROM segment g JOIN listening l ON l.episodeID = g.episodeID LEFT JOIN episode e ON e.id = g.episodeID
        WHERE \(condition) AND g.stop - g.start >= 5 ORDER BY g.number DESC
        """, arguments: [id])
    let byEpisode = Dictionary(grouping: segments) { $0[0] as String }
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT l.episodeID, l.heard, COALESCE(e.learnedDuration, e.duration)
        FROM listening l LEFT JOIN episode e ON e.id = l.episodeID WHERE \(condition)
        """, arguments: [id])
    return rows.compactMap { row in
      let id: String = row[0]
      // One that cannot be read must not take away the history of the whole show.
      let heard: [HeardRange] = (try? JSON.value(row[1])) ?? []
      let segments = (byEpisode[id] ?? []).map { ListeningSegment($0) }
      guard !heard.isEmpty || !segments.isEmpty else { return nil }
      let duration: TimeInterval? = row[2]
      return ListeningHistory(
        id: EpisodeID(rawValue: id),
        segments: segments,
        heardSeconds: heard.reduce(0) { $0 + $1.to - $1.from },
        heardFraction: duration.map { ListeningTracker(ListeningState(heard: heard)).heardFraction(duration: $0) })
    }
    .sorted { ($0.segments.first?.startedAt ?? .distantPast) > ($1.segments.first?.startedAt ?? .distantPast) }
  }
}

extension ListeningSegment {
  /// Of `episodeID, startedAt, start, stop`.
  init(_ row: Row) {
    self.init(startedAt: Date(timeIntervalSinceReferenceDate: row[1]), from: row[2], to: row[3])
  }
}
