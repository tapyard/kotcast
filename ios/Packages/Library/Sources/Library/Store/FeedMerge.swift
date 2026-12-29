import AudioCore
import Foundation
import GRDB

extension Library {
  /// Puts what a feed said into the database, all of it or nothing. The same show by another address is recognised.
  ///
  /// - `url`: the address that was asked for.
  /// - `isArchive`: a second feed with old episodes: it only adds episodes. So does any address that is not `Show.feedURL` or
  ///   `Show.firstFeedURL`, as long as those answer: after a week of silence another address takes the place of `Show.feedURL`.
  /// - `sameShow`: groups of addresses known to be of one show, in each the main feed first.
  /// - `validator`: of this body.
  ///
  /// When the feed names a new address, `Show.feedURL` is that one afterwards. If it cannot be loaded, load `firstFeedURL`.
  @discardableResult
  public func merge(
    _ feed: ParsedFeed, from url: URL, isArchive: Bool = false, sameShow: [[URL]] = [], validator: BodyValidator? = nil,
    at date: Date = .now
  ) async throws -> ShowID {
    let language = isArchive ? nil : LanguageGuess.of(feed)
    return try await pool.write { db in
      let merge = FeedMerge(
        feed: feed, url: url, isArchive: isArchive, sameShow: sameShow, validator: validator, date: date, spokenLanguage: language)
      return try merge.run(db)
    }
  }

  /// The server said that nothing has changed.
  public func markRefreshed(_ id: ShowID, isArchive: Bool = false, at date: Date = .now) async throws {
    let column = isArchive ? "archiveLoadedAt" : "refreshedAt"
    try await pool.write {
      try $0.execute(sql: "UPDATE show SET \(column) = ? WHERE id = ?", arguments: [date.stored, id.rawValue])
    }
  }
}

extension Show {
  /// Its main feed has not answered for a week: another address may take its place.
  func isSilent(at date: Date) -> Bool {
    refreshedAt.map { date.timeIntervalSince($0) > 7 * 24 * 3600 } ?? true
  }
}

/// Addresses that differ only by `http` or `https`, the letter case of the host or a last `/` are one, and so are those of one paid
/// feed with another secret.
enum FeedAddress {
  static func key(_ url: URL, withQuery: Bool = true) -> String {
    let url = url.withoutSecret ?? url
    guard let parts = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true), let host = parts.percentEncodedHost
    else { return url.absoluteString }
    var key = "//" + host.lowercased()
    if let port = parts.port, port != 80, port != 443 { key += ":\(port)" }
    key += parts.percentEncodedPath
    if key.hasSuffix("/") { key.removeLast() }
    if withQuery, let query = parts.percentEncodedQuery, !query.isEmpty { key += "?" + query }
    return key
  }

  static func show(_ db: Database, at key: String) throws -> ShowID? {
    try String.fetchOne(db, sql: "SELECT showID FROM feedAddress WHERE key = ?", arguments: [key]).map(ShowID.init)
  }
}

struct FeedMerge {
  let feed: ParsedFeed
  let url: URL
  let isArchive: Bool
  let sameShow: [[URL]]
  let validator: BodyValidator?
  let date: Date
  let spokenLanguage: String?

  private struct Item {
    let guid: String
    let episode: ParsedEpisode

    var published: Double? { episode.publishedAt.map(\.stored).flatMap { $0.isFinite ? $0 : nil } }
  }

  /// Of items with the same guid the first wins.
  private var items: [Item] {
    var guids = Set<String>()
    return feed.episodes.compactMap { episode in
      let guid = episode.guid?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let item = Item(guid: guid.isEmpty ? episode.audioURL.withoutQuery : guid, episode: episode)
      return guids.insert(item.guid).inserted ? item : nil
    }
  }

  func run(_ db: Database) throws -> ShowID {
    let items = items
    let group = sameShow.first { $0.contains { FeedAddress.key($0) == FeedAddress.key(url) } } ?? []
    let show = try knownShow(db, group, items) ?? insertShow(db, group)
    let isMain =
      !isArchive
      && (show.isSilent(at: date) || [show.feedURL, show.firstFeedURL].contains { FeedAddress.key($0) == FeedAddress.key(url) })

    for key in keys + group.map({ FeedAddress.key($0) }) {
      // An address of another show stays with that show.
      try db.execute(
        sql: "INSERT INTO feedAddress (key, showID) VALUES (?, ?) ON CONFLICT DO NOTHING", arguments: [key, show.id.rawValue])
    }
    if isMain { try updateShow(db, show) }
    if let language = feed.language {
      try db.execute(
        sql: """
          INSERT INTO showSpeech (showID, feedLanguage) VALUES (?, ?) ON CONFLICT DO UPDATE SET feedLanguage = excluded.feedLanguage
          WHERE feedLanguage IS NULL OR (? AND feedLanguage <> excluded.feedLanguage)
          """, arguments: [show.id.rawValue, language, isMain])
    }
    if let spokenLanguage, isMain {
      try db.execute(
        sql: """
          INSERT INTO showSpeech (showID, detectedLanguage) VALUES (?, ?) ON CONFLICT DO UPDATE SET detectedLanguage = excluded.detectedLanguage
          WHERE detectedLanguage IS NOT excluded.detectedLanguage
          """, arguments: [show.id.rawValue, spokenLanguage])
    }
    if isArchive {
      try db.execute(
        sql: "UPDATE show SET archiveURL = ?, archiveLoadedAt = ? WHERE id = ?",
        arguments: [url.absoluteString, date.stored, show.id.rawValue])
    }
    try write(items, db, show, isMain: isMain)
    return show.id
  }

  // MARK: - Show

  /// What this feed calls itself.
  private var keys: [String] {
    var keys = [FeedAddress.key(url)]
    // It may name the address of the open feed, and would then get only its episodes from the next time on.
    if url.isPersonalFeed { return keys }
    keys += [feed.selfURL, feed.newFeedURL].compactMap { $0 }.filter(\.isWeb).map { FeedAddress.key($0) }
    if let guid = feed.podcastGUID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !guid.isEmpty {
      keys.append("guid:" + guid)
    }
    return keys
  }

  private func knownShow(_ db: Database, _ group: [URL], _ items: [Item]) throws -> Show? {
    for key in [FeedAddress.key(url)] + group.map({ FeedAddress.key($0) }) + keys {
      if let id = try FeedAddress.show(db, at: key) { return try Show.fetch(db, id) }
    }
    if url.withoutSecret != nil {
      // Added by a version that kept the secret in the key.
      let shows = try Row.fetchAll(db, sql: "SELECT * FROM show").compactMap(Show.init)
      if let show = shows.first(where: { FeedAddress.key($0.feedURL) == FeedAddress.key(url) }) { return show }
    }
    let show = try showWithSameEpisodes(db, items).flatMap { try Show.fetch(db, $0) }
    return show?.feedURL.isPersonalFeed == url.isPersonalFeed ? show : nil
  }

  /// With at least 3 of these episodes, or all when either has fewer: the same guid and the same audio. The feed of a network
  /// carries some episodes of each of its shows, so they must also be half of both in the time that both cover.
  private func showWithSameEpisodes(_ db: Database, _ items: [Item]) throws -> ShowID? {
    let audio = Dictionary(uniqueKeysWithValues: items.map { ($0.guid, FeedAddress.key($0.episode.audioURL, withQuery: false)) })
    let rows = try Row.fetchAll(
      db, sql: "SELECT showID, guid, audioURL FROM episode WHERE guid IN (SELECT value FROM json_each(?))",
      arguments: [JSON.text(items.map(\.guid))])
    var matches: [String: Int] = [:]
    for row in rows {
      guard let url = URL(stored: row[2]), audio[row[1]] == FeedAddress.key(url, withQuery: false) else { continue }
      matches[row[0], default: 0] += 1
    }
    let dates = items.map(\.published)
    for (id, count) in matches.sorted(by: { ($1.value, $0.key) < ($0.value, $1.key) }) {
      let known = try Double?.fetchAll(db, sql: "SELECT publishedAt FROM episode WHERE showID = ?", arguments: [id])
      if count >= min(3, dates.count, known.count),
        2 * count >= max(Self.count(dates, within: known), Self.count(known, within: dates))
      {
        return ShowID(rawValue: id)
      }
    }
    return nil
  }

  /// How many lie between the first and the last of `others`. Those without a date count.
  private static func count(_ dates: [Double?], within others: [Double?]) -> Int {
    let dated = others.compactMap { $0 }
    guard let first = dated.min(), let last = dated.max() else { return dates.count }
    return dates.count { $0.map { (first...last).contains($0) } ?? true }
  }

  private func insertShow(_ db: Database, _ group: [URL]) throws -> Show {
    // Found by its archive first, a show still belongs to its main feed.
    let first = isArchive ? group.first ?? url : url
    let title = feed.title.isEmpty ? first.host() ?? first.absoluteString : feed.title
    var show = Show(feedURL: first, title: title)
    show.author = feed.author
    show.summary = feed.summary
    try db.execute(
      sql: """
        INSERT INTO show (id, firstFeedURL, feedURL, title, author, summary, artworkURL, siteURL)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """,
      arguments: [
        show.id.rawValue, first.absoluteString, first.absoluteString, title, feed.author, feed.summary,
        feed.artworkURL?.absoluteString, feed.siteURL?.absoluteString,
      ])
    return show
  }

  private func updateShow(_ db: Database, _ show: Show) throws {
    // The listener of a paid feed may have got a new secret.
    var address = FeedAddress.key(show.feedURL) == FeedAddress.key(url) && !url.isPersonalFeed ? show.feedURL : url
    if let new = feed.newFeedURL, new.isWeb, try FeedAddress.show(db, at: FeedAddress.key(new)) == show.id { address = new }
    // It recognises the body of one address only.
    let validator = FeedAddress.key(address) == FeedAddress.key(url) ? validator : nil
    try db.execute(
      sql: "UPDATE show SET feedURL = ?, refreshedAt = ?, etag = ?, lastModified = ? WHERE id = ?",
      arguments: [address.absoluteString, date.stored, validator?.etag, validator?.lastModified, show.id.rawValue])
    // Apart, because lists read these: they are left alone when nothing has changed.
    let artwork = (feed.artworkURL ?? show.artworkURL)?.absoluteString
    let site = (feed.siteURL ?? show.siteURL)?.absoluteString
    let title = feed.title.isEmpty ? show.title : feed.title
    let author = feed.author.isEmpty ? show.author : feed.author
    let summary = feed.summary.isEmpty ? show.summary : feed.summary
    let values: StatementArguments = [title, author, summary, artwork, site]
    try db.execute(
      sql: """
        UPDATE show SET (title, author, summary, artworkURL, siteURL) = (?, ?, ?, ?, ?) WHERE id = ?
        AND (title IS NOT ? OR author IS NOT ? OR summary IS NOT ? OR artworkURL IS NOT ? OR siteURL IS NOT ?)
        """, arguments: values + [show.id.rawValue] + values)
  }

  // MARK: - Episodes

  /// A row that says the same already is not touched, so no list wakes up.
  private static let updateFromMain: String = {
    let columns = [
      ("title", "excluded.title"), ("audioURL", "excluded.audioURL"),
      ("byteCount", "CASE audioURL WHEN excluded.audioURL THEN COALESCE(excluded.byteCount, byteCount) ELSE excluded.byteCount END"),
      ("mimeType", "excluded.mimeType"), ("publishedAt", "COALESCE(excluded.publishedAt, publishedAt)"),
      ("feedOrder", "excluded.feedOrder"), ("duration", "COALESCE(excluded.duration, duration)"),
      ("artworkURL", "excluded.artworkURL"), ("isGone", "0"), ("chaptersURL", "excluded.chaptersURL"),
      ("chapters", "excluded.chapters"), ("notes", "excluded.notes"),
    ]
    return "SET " + columns.map { "\($0) = \($1)" }.joined(separator: ", ")
      + " WHERE " + columns.map { "\($0) IS NOT \($1)" }.joined(separator: " OR ")
  }()

  private static let updateFromOther = "SET isGone = 0, isInOtherFeed = 1 WHERE isGone OR NOT isInOtherFeed"

  private func write(_ items: [Item], _ db: Database, _ show: Show, isMain: Bool) throws {
    // Those without a date that another feed adds come after the ones that are there.
    let firstOrder =
      isMain
      ? 0
      : try Int.fetchOne(
        db, sql: "SELECT COALESCE(MAX(feedOrder), -1) + 1 FROM episode WHERE showID = ?", arguments: [show.id.rawValue]) ?? 0
    let statement = try db.makeStatement(
      sql: """
        INSERT INTO episode (id, showID, guid, title, audioURL, byteCount, mimeType, publishedAt, feedOrder, duration, artworkURL,
          isInOtherFeed, chaptersURL, chapters, notes)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT DO UPDATE \(isMain ? Self.updateFromMain : Self.updateFromOther)
        """)
    var ids: [EpisodeID] = []
    for (index, item) in items.enumerated() {
      let new = item.episode
      let id = Episode(
        showID: show.id, firstFeedURL: show.firstFeedURL, guid: item.guid, title: new.title, audioURL: new.audioURL
      ).id
      ids.append(id)
      let published = item.published
      try statement.execute(arguments: [
        id.rawValue, show.id.rawValue, item.guid, new.title, new.audioURL.absoluteString,
        new.byteCount.flatMap { $0 > 0 ? $0 : nil }, new.mimeType, published, published == nil ? firstOrder + index : nil,
        new.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }, new.artworkURL?.absoluteString, !isMain,
        new.chaptersURL?.absoluteString, JSON.text(new.chapters.filter(\.start.isFinite)), new.notes,
      ])
    }
    // An empty feed is a mistake of the server, not a show without episodes.
    guard isMain, !ids.isEmpty else { return }
    try db.execute(
      sql: """
        UPDATE episode SET isGone = 1
        WHERE showID = ? AND NOT isGone AND NOT isInOtherFeed AND id NOT IN (SELECT value FROM json_each(?))
        """, arguments: [show.id.rawValue, JSON.text(ids.map(\.rawValue))])
  }
}

extension URL {
  var isWeb: Bool { ["http", "https"].contains(scheme?.lowercased()) }
  /// Of a show or an episode in a file that the app has written: also one of the server.
  var isKept: Bool { isWeb || scheme == ServerURL.scheme }

  fileprivate var withoutQuery: String {
    String(absoluteString.prefix { $0 != "?" && $0 != "#" })
  }
}
