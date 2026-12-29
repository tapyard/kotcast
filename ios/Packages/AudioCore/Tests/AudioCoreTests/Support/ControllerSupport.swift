import Foundation
import Synchronization

@testable import AudioCore

/// Keeps every save; can be slow, full or damaged.
actor MemoryStore: ListeningStore {
  struct Damaged: Error {}
  private(set) var saves: [(id: EpisodeID, state: ListeningState)] = []
  private var states: [EpisodeID: ListeningState] = [:]
  private var isDamaged = false
  private var isFull = false
  private var isHeld = false
  private(set) var saving = 0
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func set(_ state: ListeningState, _ id: EpisodeID) { states[id] = state }
  func damage() { isDamaged = true }
  func fill(_ full: Bool) { isFull = full }
  /// Everything waits until `release`.
  func hold() { isHeld = true }
  func releaseOne() { if !waiting.isEmpty { waiting.removeFirst().resume() } }
  func release() {
    isHeld = false
    for continuation in waiting { continuation.resume() }
    waiting = []
  }

  func load(_ id: EpisodeID) async throws -> ListeningState? {
    if isHeld { await withCheckedContinuation { waiting.append($0) } }
    if isDamaged { throw Damaged() }
    return states[id]
  }

  func save(_ state: ListeningState, for id: EpisodeID) async throws {
    saving += 1
    if isHeld { await withCheckedContinuation { waiting.append($0) } }
    saving -= 1
    if isFull { throw EpisodeFileError.noSpace }
    states[id] = state
    saves.append((id, state))
  }

  func positions(_ id: EpisodeID) -> [TimeInterval] { saves.filter { $0.id == id }.map(\.state.position) }
}

/// The clock of the controller alone: it tells when the next tick is due, and so when the last one is done. The suites with a
/// real player keep the main thread busy, and `ManualClock` does not wait for that.
final class TickClock: Clock {
  let base: ManualClock
  private let state = Mutex<(sleeps: Int, deadline: ManualClock.Instant?)>((0, nil))
  init(_ base: ManualClock) { self.base = base }

  var now: ManualClock.Instant { base.now }
  var minimumResolution: Duration { .zero }
  func sleep(until deadline: ManualClock.Instant, tolerance: Duration?) async throws {
    state.withLock { $0 = ($0.sleeps + 1, deadline) }
    try await base.sleep(until: deadline, tolerance: tolerance)
  }

  func advance(by duration: Duration) async {
    let end = base.time + duration
    while case (let sleeps, let deadline?) = state.withLock({ $0 }), deadline.offset <= end {
      await base.advance(by: max(.zero, deadline.offset - base.time))
      while state.withLock({ $0.sleeps }) == sleeps { try? await Task.sleep(for: .milliseconds(1)) }
    }
    await base.advance(by: end - base.time)
  }
}

/// `eventually` for a condition that has to wait itself.
@MainActor func eventually(within seconds: Double = 10, _ condition: () async -> Bool) async -> Bool {
  let end = ContinuousClock.now + .seconds(seconds)
  while ContinuousClock.now < end {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return await condition()
}
