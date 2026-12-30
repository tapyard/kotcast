import AudioCore
import Foundation
import GRDB

/// Shows, episodes, listening, the queue and the settings, in one database. Make one of it.
///
/// Reads are streams: the current value first, then every other one, off the main thread; a slow reader gets only the newest.
/// They never fail and never end by themselves.
public final class Library: Sendable {
  /// For the player. It is the only one that may write listening ticks.
  public let listening: LibraryListeningStore
  let pool: DatabasePool
  private let log = Log("library")

  /// Throws when the database cannot be opened. The directory is made if needed.
  public convenience init(directory: URL) throws {
    try self.init(directory: directory, onStatement: nil)
  }

  /// `onStatement` hears of every statement of every connection.
  init(
    directory: URL, onStatement: (@Sendable (String) -> Void)?,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
  ) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var configuration = Configuration()
    configuration.prepareDatabase { db in
      db.add(function: Self.isFound)
      if let onStatement {
        db.trace { if case .statement(let statement) = $0 { onStatement(statement.sql) } }
      }
    }
    pool = try DatabasePool(path: directory.appending(path: "library.sqlite").path, configuration: configuration)
    // GRDB lowers it to NORMAL for a pool, which may lose the last seconds in a crash of the phone. `fullfsync`: on Apple's
    // systems a plain sync only reaches the cache of the drive.
    try pool.writeWithoutTransaction { try $0.execute(sql: "PRAGMA synchronous = FULL; PRAGMA fullfsync = ON") }
    try Schema.migrator.migrate(pool)
    // The app may have been killed while playing, up to a minute after the last time.
    try pool.write { try $0.execute(sql: "UPDATE listening SET listedPosition = position WHERE listedPosition <> position") }
    listening = LibraryListeningStore(pool: pool, now: now)
  }

  // MARK: - Shows

  public func subscribe(_ id: ShowID) async throws { try await setSubscribed(true, id) }

  /// The show, its episodes and their history stay.
  public func unsubscribe(_ id: ShowID) async throws { try await setSubscribed(false, id) }

  private func setSubscribed(_ isSubscribed: Bool, _ id: ShowID) async throws {
    try await execute("UPDATE show SET isSubscribed = ? WHERE id = ?", [isSubscribed, id.rawValue])
  }

  /// `nil`: the common rule.
  public func setEndRule(_ rule: EndRule?, for id: ShowID) async throws {
    try await execute("UPDATE show SET endRule = ? WHERE id = ?", [rule?.rawValue, id.rawValue])
  }

  /// Its own speed and pitch; `nil`: the common ones again.
  public func setSpeed(_ speed: ShowSpeed?, for id: ShowID) async throws {
    try await execute("UPDATE show SET rate = ?, pitch = ? WHERE id = ?", [speed?.rate, speed?.pitch, id.rawValue])
  }

  /// «Больше не спрашивать», or «Снова спрашивать».
  public func setDeclinesSpeed(_ declines: Bool, for id: ShowID) async throws {
    try await execute("UPDATE show SET declinesSpeed = ? WHERE id = ?", [declines, id.rawValue])
  }

  // MARK: - Episodes

  /// Learned while playing. It wins over what the feed says, from now on.
  public func setDuration(_ duration: TimeInterval, for id: EpisodeID) async throws {
    guard duration.isFinite, duration > 0 else { return }
    try await execute(
      "UPDATE episode SET learnedDuration = ? WHERE id = ? AND learnedDuration IS NOT ?",
      [duration, id.rawValue, duration])
  }

  /// In place of the chapters of the feed; empty: those of the feed again.
  public func setChapters(_ chapters: [Chapter], for id: EpisodeID) async throws {
    let chapters = chapters.filter(\.start.isFinite)
    let text = chapters.isEmpty ? nil : try JSON.text(chapters)
    try await execute("UPDATE episode SET ownChapters = ? WHERE id = ?", [text, id.rawValue])
  }

  /// For an episode that is not open in the player; for the open one ask the controller. Either way it begins anew the next time.
  public func setFinished(_ id: EpisodeID, _ finished: Bool) async throws {
    try await execute(
      """
      INSERT INTO listening (episodeID, position, heard, finished, listedPosition) VALUES (?, 0, '[]', ?, 0)
      ON CONFLICT DO UPDATE SET finished = excluded.finished, position = 0, furthest = NULL, flag = NULL, listedPosition = 0
      WHERE finished OR excluded.finished
      """, [id.rawValue, finished])
  }

  /// Lists show the saved place from now on. Call it on a pause, when another episode is opened and in the background: while
  /// playing, lists follow only once a minute.
  public func updateListedPosition(of id: EpisodeID) async throws {
    try await execute(
      "UPDATE listening SET listedPosition = position WHERE episodeID = ? AND listedPosition <> position", [id.rawValue])
  }

  // MARK: - Queue

  /// At the end. An episode that is in the queue already stays where it is. A book is in it once: as the file where the listener is.
  public func enqueue(_ id: EpisodeID) async throws {
    try await pool.write { db in
      let id = try Self.standIn(db, for: id)
      try db.execute(
        sql: """
          INSERT INTO queueItem (episodeID, place) VALUES (?, (SELECT COALESCE(MAX(place), -1) + 1 FROM queueItem))
          ON CONFLICT DO NOTHING
          """, arguments: [id.rawValue])
    }
  }

  /// From the queue; for any file of a book the book.
  public func remove(_ id: EpisodeID) async throws {
    try await pool.write { db in
      try db.execute(sql: "DELETE FROM queueItem WHERE episodeID = ?", arguments: [Self.standIn(db, for: id).rawValue])
    }
  }

  /// To `index` in the queue as it is after the move. Does nothing when the episode is not in the queue.
  public func move(_ id: EpisodeID, to index: Int) async throws {
    try await pool.write { db in
      var ids = try String.fetchAll(db, sql: "SELECT episodeID FROM queueItem ORDER BY place")
      guard let old = ids.firstIndex(of: id.rawValue) else { return }
      ids.insert(ids.remove(at: old), at: min(max(0, index), ids.count))
      for (place, id) in ids.enumerated() {
        try db.execute(sql: "UPDATE queueItem SET place = ? WHERE episodeID = ?", arguments: [place, id])
      }
    }
  }

  // MARK: - Settings

  /// At once, for the first frame of the app.
  /// No podcast was ever added or looked at: the app is new here.
  public func isNew() throws -> Bool {
    try pool.read { try Bool.fetchOne($0, sql: "SELECT NOT EXISTS (SELECT 1 FROM show)") ?? true }
  }

  public func currentSettings() throws -> AppSettings { try pool.read(AppSettings.read) }

  public func updateSettings(_ change: @escaping @Sendable (inout AppSettings) -> Void) async throws {
    try await pool.write { db in
      let old = try AppSettings.read(db)
      var new = old
      change(&new)
      try new.write(db, over: old)
    }
  }

  // MARK: - Helpers

  private func execute(_ sql: String, _ arguments: StatementArguments) async throws {
    try await pool.write { try $0.execute(sql: sql, arguments: arguments) }
  }

  /// `read` must run the same statements every time.
  func stream<Value: Equatable & Sendable>(
    _ read: @escaping @Sendable (Database) throws -> Value
  ) -> AsyncStream<Value> {
    stream(ValueObservation.trackingConstantRegion(read).removeDuplicates())
  }

  func stream<Reducer: ValueReducer>(_ observation: ValueObservation<Reducer>) -> AsyncStream<Reducer.Value>
  where Reducer.Value: Sendable {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let task = Task.detached { [pool, log] in
        while !Task.isCancelled {
          do {
            for try await value in observation.values(in: pool, bufferingPolicy: .bufferingNewest(1)) {
              continuation.yield(value)
            }
          } catch {
            log.error("cannot read the library: \(String(describing: error), privacy: .public)")
          }
          // A list must not stay dead until the next start.
          try? await Task.sleep(for: .seconds(1))
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// SQLite ignores letter case only in Latin.
  static func fold(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
  }

  /// Only letters and digits: «Радио-Т», «радио т» and «радиот» are one name.
  static func bare(_ text: String) -> String { fold(text).filter { $0.isLetter || $0.isNumber } }

  /// `isFound(name, words)`: the name has one of the bare words, which stand in lines.
  private static let isFound = DatabaseFunction("isFound", argumentCount: 2, pure: true) { values in
    guard let name = String.fromDatabaseValue(values[0]).map(bare), let words = String.fromDatabaseValue(values[1]) else {
      return false
    }
    return words.split(separator: "\n").contains { name.contains($0) }
  }
}
