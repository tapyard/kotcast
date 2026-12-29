import AudioCore
import Dispatch
import GRDB

/// Listening states in the library. A tick is one small `UPDATE` and the last segment, and wakes no list.
/// An actor on its own queue, because a full sync may take long.
public actor LibraryListeningStore: ListeningStore {
  /// What this store last gave or got of an episode.
  private struct Seen {
    var finished: Bool
    var segments: [ListeningSegment]
    /// The number of the first of `segments` in the table.
    var base = 0
    var listedAt: ContinuousClock.Instant
  }

  private let pool: DatabasePool
  private let now: @Sendable () -> ContinuousClock.Instant
  private var seen: [EpisodeID: Seen] = [:]
  private let queue = DispatchSerialQueue(label: "kotcast.library-listening", qos: .userInitiated)

  public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  init(pool: DatabasePool, now: @escaping @Sendable () -> ContinuousClock.Instant) {
    self.pool = pool
    self.now = now
  }

  /// `nil` when nothing was saved yet. Throws when that cannot be told.
  public func load(_ id: EpisodeID) throws -> ListeningState? {
    seen[id] = nil
    let state = try pool.read { db -> ListeningState? in
      let sql = "SELECT position, flag, finished, heard, furthest FROM listening WHERE episodeID = ?"
      guard let row = try Row.fetchOne(db, sql: sql, arguments: [id.rawValue]) else { return nil }
      return ListeningState(
        position: row[0], flag: row[1], segments: try Self.segments(db, id), finished: row[2],
        heard: try JSON.value(row[3]), furthest: row[4])
    }
    if let state { seen[id] = Seen(finished: state.finished, segments: state.segments, listedAt: now()) }
    return state
  }

  public func save(_ state: ListeningState, for id: EpisodeID) throws {
    let now = now()
    let heard = try JSON.text(state.heard)
    seen[id] = try pool.write { [old = seen[id]] db in
      var seen = try old ?? Self.firstSight(of: state, id, db, now)
      // Never `finished` or `listedPosition` here: naming them in a statement wakes every list.
      try db.execute(
        sql: "UPDATE listening SET position = ?, heard = ?, furthest = ?, flag = ? WHERE episodeID = ?",
        arguments: [state.position, heard, state.furthest, state.flag, id.rawValue])
      for (index, segment) in state.segments.enumerated()
      where index >= seen.segments.count || seen.segments[index] != segment {
        try db.execute(
          sql: """
            INSERT INTO segment (episodeID, number, startedAt, start, stop) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT DO UPDATE SET startedAt = excluded.startedAt, start = excluded.start, stop = excluded.stop
            """,
          arguments: [id.rawValue, seen.base + index, segment.startedAt.stored, segment.from, segment.to])
      }
      // Only a change made by the player itself. A late save of an episode just left knows nothing of a mark made since.
      let isFinishedChanged = state.finished != seen.finished
      if isFinishedChanged {
        try db.execute(
          sql: "UPDATE listening SET finished = ? WHERE episodeID = ? AND finished <> ?",
          arguments: [state.finished, id.rawValue, state.finished])
      }
      // 0 is the place after the end.
      if isFinishedChanged || state.position == 0 || now - seen.listedAt >= .seconds(60) {
        try db.execute(
          sql: "UPDATE listening SET listedPosition = ? WHERE episodeID = ? AND listedPosition <> ? AND finished = ?",
          arguments: [state.position, id.rawValue, state.position, state.finished])
        seen.listedAt = now
      }
      seen.finished = state.finished
      seen.segments = state.segments
      return seen
    }
  }

  /// A state this store did not give: of an episode never listened to, or of one it could not read.
  private static func firstSight(
    of state: ListeningState, _ id: EpisodeID, _ db: Database, _ now: ContinuousClock.Instant
  ) throws -> Seen {
    let sql = "SELECT finished FROM listening WHERE episodeID = ?"
    guard let finished = try Bool.fetchOne(db, sql: sql, arguments: [id.rawValue]) else {
      try db.execute(
        sql: "INSERT INTO listening (episodeID, position, heard, finished, listedPosition) VALUES (?, ?, '[]', 0, ?)",
        arguments: [id.rawValue, state.position, state.position])
      return Seen(finished: false, segments: [], listedAt: now)
    }
    let stored = try segments(db, id)
    let isContinued = stored.map(\.startedAt) == state.segments.prefix(stored.count).map(\.startedAt)
    // Else the history in the table stays, and this one goes after it.
    return Seen(
      finished: finished && state.finished, segments: isContinued ? stored : [], base: isContinued ? 0 : stored.count,
      listedAt: now)
  }

  private static func segments(_ db: Database, _ id: EpisodeID) throws -> [ListeningSegment] {
    let sql = "SELECT episodeID, startedAt, start, stop FROM segment WHERE episodeID = ? ORDER BY number"
    return try Row.fetchAll(db, sql: sql, arguments: [id.rawValue]).map { ListeningSegment($0) }
  }
}
