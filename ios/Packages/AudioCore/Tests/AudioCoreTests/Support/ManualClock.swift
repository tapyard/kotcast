import Foundation
import Synchronization
@testable import AudioCore

/// A clock that moves only when a test says so.
///
/// `advance` stops at every deadline on the way and lets the woken code finish before it goes on, so repeated sleeps happen
/// at their exact times. `jump` moves the clock in one step, as for an app that slept.
final class ManualClock: Clock, Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (a: Instant, b: Instant) -> Bool { a.offset < b.offset }
  }

  private struct Sleeper {
    var deadline: Instant
    var continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var now = Instant(offset: .zero)
    var sleepers: [Int: Sleeper] = [:]
    var cancelled: Set<Int> = []
    var made = 0
    /// Grows with every use of the clock.
    var uses = 0
    var fetchers: [@Sendable () async -> Void] = []
  }

  private let state = Mutex(State())

  var now: Instant {
    state.withLock {
      $0.uses += 1
      return $0.now
    }
  }
  var minimumResolution: Duration { .zero }
  /// Time since the clock was made.
  var time: Duration { state.withLock { $0.now.offset } }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let id = state.withLock {
      $0.made += 1
      $0.uses += 1
      return $0.made
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let result = state.withLock { state -> Result<Void, any Error>? in
          if state.cancelled.remove(id) != nil { return .failure(CancellationError()) }
          if deadline <= state.now { return .success(()) }
          state.sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
          return nil
        }
        if let result { continuation.resume(with: result) }
      }
    } onCancel: {
      let sleeper = state.withLock { state in
        state.uses += 1
        let sleeper = state.sleepers.removeValue(forKey: id)
        if sleeper == nil { state.cancelled.insert(id) }
        return sleeper
      }
      sleeper?.continuation.resume(throwing: CancellationError())
    }
  }

  func advance(by duration: Duration) async {
    await settle()
    let end = Instant(offset: time + duration)
    while let deadline = state.withLock({ $0.sleepers.values.map(\.deadline).min() }), deadline <= end {
      move(to: deadline)
      await settle()
    }
    move(to: end)
    await settle()
  }

  func jump(by duration: Duration) async {
    await settle()
    move(to: Instant(offset: time + duration))
    await settle()
  }

  private func move(to instant: Instant) {
    let due = state.withLock { state in
      state.now = max(state.now, instant)
      let due = state.sleepers.filter { $0.value.deadline <= state.now }
      for id in due.keys { state.sleepers[id] = nil }
      return due.values.sorted { $0.deadline < $1.deadline }
    }
    for sleeper in due { sleeper.continuation.resume() }
  }

  /// `settle` waits for it as well: a write to a slow disk takes long and does not look at the clock.
  func watch(_ fetcher: Fetcher) -> Fetcher {
    state.withLock { $0.fetchers.append { [weak fetcher] in _ = await fetcher?.policyHost } }
    return fetcher
  }

  /// Returns once nobody has used the clock for a few turns. The turns run at a low priority, behind whatever work is
  /// ready, also in the queue of each fetcher, and the caller waits on a continuation because awaiting the task would raise its
  /// priority.
  func settle() async {
    await withCheckedContinuation { continuation in
      Task.detached(priority: .utility) {
        var quiet = 0
        var last = -1
        while quiet < 5 {
          try? await Task.sleep(for: .milliseconds(1), tolerance: .zero)
          for turn in self.state.withLock({ $0.fetchers }) { await turn() }
          let uses = self.state.withLock { $0.uses }
          quiet = uses == last ? quiet + 1 : 0
          last = uses
        }
        continuation.resume()
      }
    }
  }
}
