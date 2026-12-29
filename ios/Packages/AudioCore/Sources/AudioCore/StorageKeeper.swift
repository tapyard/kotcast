import Foundation
import Synchronization

/// Keeps all audio within the limit of the listener: asked before an episode is loaded and again when its real length is known, it
/// deletes what may go **before** the new bytes are written. A loading episode counts with its whole length, whoever loads it.
///
/// The open episode is never refused and never deleted: at most `keptForPlayer` less than the limit can be saved, so there is room.
@MainActor public final class StorageKeeper {
  /// So much of the limit is not for saved episodes.
  public static let keptForPlayer: Int64 = 1_000_000_000
  /// What loads by itself or with many others leaves so much free on the phone.
  public static let keptFree: Int64 = 1_000_000_000

  /// What happens right now, from `Downloads`.
  struct Now {
    var open: Set<EpisodeID> = []
    var loading: Set<EpisodeID> = []
    var next: EpisodeID?
  }

  /// `nil`: «Без лимита».
  public private(set) var limit: Int64?
  var now: @MainActor () -> Now = { Now() }
  /// Returns when the audio is gone.
  var remove: @MainActor ([EpisodeID]) async -> Void = { _ in }

  private let files: EpisodeFiles
  private let facts: @Sendable (Set<EpisodeID>) async -> [EpisodeID: AudioFacts]
  private let freeSpace: @Sendable () -> Int64
  /// The lengths the servers named.
  private var totals: [EpisodeID: Int64] = [:]
  /// One question at a time: two at once would count on the same room.
  private var last: Task<Void, Never>?
  private let log = Log("storage")

  public convenience init(
    files: EpisodeFiles, limit: Int64?, facts: @escaping @Sendable (Set<EpisodeID>) async -> [EpisodeID: AudioFacts]
  ) {
    self.init(files: files, limit: limit, facts: facts, freeSpace: Self.freeOnPhone)
  }

  init(
    files: EpisodeFiles, limit: Int64?, facts: @escaping @Sendable (Set<EpisodeID>) async -> [EpisodeID: AudioFacts],
    freeSpace: @escaping @Sendable () -> Int64
  ) {
    self.files = files
    self.limit = limit
    self.facts = facts
    self.freeSpace = freeSpace
  }

  public nonisolated static func freeOnPhone() -> Int64 {
    let values = try? URL(filePath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityKey])
    return values?.volumeAvailableCapacity.map(Int64.init) ?? .max
  }

  /// `false`: there is no room, and nothing was deleted for it. `total`: `nil` until the server has named it.
  func makeRoom(for id: EpisodeID, total: Int64?, isAutomatic: Bool = false, leavesFree: Bool = false) async -> Bool {
    await inTurn { [self] in
      let now = now()
      let isOpen = now.open.contains(id)
      let stored = await files.stored()
      let facts = await facts(Set(stored.keys).union(now.loading).union([id]))
      // Kept also when it is refused: the next question about it may come without a length.
      if let total { totals[id] = total }
      let mine = max(totals[id] ?? stored[id]?.total ?? facts[id]?.expectedBytes ?? 0, stored[id]?.bytes ?? 0)
      if isAutomatic || leavesFree, freeSpace() - (mine - (stored[id]?.bytes ?? 0)) < Self.keptFree { return false }
      let plan = StoragePlanner.plan(
        items(stored, facts, now.loading, except: id), limit: limit, room: mine, next: now.next,
        // Only the open episode may end the load of another one, and only what is wanted may delete the one that plays next.
        spared: now.open.union(isOpen ? [] : now.loading).union(isAutomatic ? [now.next].compactMap(\.self) : []))
      guard plan.fits || isOpen else {
        log.info("no room for \(mine) bytes")
        return false
      }
      if !plan.removed.isEmpty {
        log.info("\(plan.removed.count) episodes make room for \(mine) bytes")
        await remove(plan.removed)
      }
      return true
    }
  }

  /// iOS says how long a transfer from before the start of the app is.
  func learn(_ total: Int64, of id: EpisodeID) { totals[id] = total }

  /// What another limit would delete.
  public func plan(limit: Int64?) async -> StoragePlanner.Plan {
    let now = now()
    let stored = await files.stored()
    let facts = await facts(Set(stored.keys).union(now.loading))
    return StoragePlanner.plan(items(stored, facts, now.loading), limit: limit, next: now.next, spared: now.open)
  }

  /// Returns when everything is within it, but for the open episode and the saved ones.
  public func setLimit(_ new: Int64?) async {
    limit = new
    await inTurn { [self] in
      let removed = await plan(limit: limit).removed
      if !removed.isEmpty { await remove(removed) }
    }
  }

  private func items(
    _ stored: [EpisodeID: StoredEpisode], _ facts: [EpisodeID: AudioFacts], _ loading: Set<EpisodeID>, except id: EpisodeID? = nil
  ) -> [StoragePlanner.Item] {
    loading.union(stored.keys).subtracting([id].compactMap(\.self)).map { id in
      let there = stored[id]?.bytes ?? 0
      let whole = loading.contains(id) ? totals[id] ?? stored[id]?.total ?? facts[id]?.expectedBytes ?? 0 : 0
      return StoragePlanner.Item(id: id, bytes: max(there, whole), facts: facts[id] ?? AudioFacts())
    }
  }

  private func inTurn<Value: Sendable>(_ work: @escaping @MainActor () async -> Value) async -> Value {
    let before = last
    let task = Task {
      await before?.value
      return await work()
    }
    last = Task { _ = await task.value }
    return await task.value
  }
}

/// The transport of the fetcher of one episode. The first answer that names the length of the file waits until there is room for it; if
/// there is none, the request ends with `EpisodeFileError.noSpace`.
public struct RoomTransport: Transport {
  private let base: any Transport
  private let id: EpisodeID
  private let keeper: StorageKeeper
  private let granted = Granted()

  private final class Granted: Sendable {
    let total = Mutex<Int64?>(nil)
  }

  public init(_ base: any Transport, id: EpisodeID, keeper: StorageKeeper) {
    self.base = base
    self.id = id
    self.keeper = keeper
  }

  public func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    // Nothing is read ahead, so the back pressure of the consumer reaches the network.
    let events = Events(base.send(request))
    return AsyncThrowingStream { [id, keeper, granted] in
      let event = try await events.next()
      if case .head(let head) = event, head.status == 200 || head.status == 206, head.info.total > 0,
        granted.total.withLock({ $0 }) != head.info.total
      {
        guard await keeper.makeRoom(for: id, total: head.info.total) else { throw EpisodeFileError.noSpace }
        granted.total.withLock { $0 = head.info.total }
      }
      return event
    }
  }

  /// Goes away with the stream, and with it the request.
  private final class Events: Sendable {
    private let stream: AsyncThrowingStream<TransportEvent, any Error>
    init(_ stream: AsyncThrowingStream<TransportEvent, any Error>) { self.stream = stream }
    func next() async throws -> TransportEvent? {
      var iterator = stream.makeAsyncIterator()
      return try await iterator.next()
    }
  }
}
