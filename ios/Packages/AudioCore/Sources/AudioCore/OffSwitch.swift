import Foundation
import Synchronization

/// «Офлайн-режим»: the lowest place every request and every path of the app goes through. Switched off it refuses new requests and
/// reports no network; on, it hands both on as they are, so that nothing stands in the way of the sound. What runs already is ended by
/// those above: the episodes by `NetworkGate`, the rest by `RunningLoads`.
final class OffSwitch: Transport, NetworkStatus {
  private struct State {
    var isOff = false
    var path: NetworkPath?
  }

  private let base: any Transport
  private let state = Mutex(State())
  /// One change at a time, so that paths go out in their order. Taken before `state`.
  private let order = Mutex(())
  private let shown = Broadcast<NetworkPath>()
  private let listener = Mutex<Task<Void, Never>?>(nil)

  init(_ base: any Transport, _ status: any NetworkStatus) {
    self.base = base
    listener.withLock {
      $0 = Task { [weak self] in for await path in status.paths() { self?.update { $0.path = path } } }
    }
  }

  deinit { listener.withLock { $0?.cancel() } }

  var isOff: Bool { state.withLock { $0.isOff } }
  func set(_ isOff: Bool) { update { $0.isOff = isOff } }
  func paths() -> AsyncStream<NetworkPath> { shown.stream() }

  private func update(_ change: (inout State) -> Void) {
    order.withLock { _ in
      let now = state.withLock { state in
        change(&state)
        return state
      }
      var path = now.path
      if now.isOff {
        path = path ?? NetworkPath(isSatisfied: false)
        path?.isSatisfied = false
      } else if path == nil, shown.value != nil {
        path = NetworkPath(isSatisfied: true)
      }
      if let path, path != shown.value { shown.send(path) }
    }
  }

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    guard isOff else { return base.send(request) }
    return AsyncThrowingStream { throw URLError(.notConnectedToInternet) }
  }
}

/// Loads that end at once when the network is switched off.
final class RunningLoads: Sendable {
  private let isOff: @Sendable () -> Bool
  private let running = Mutex<[UUID: @Sendable () -> Void]>([:])

  init(isOff: @escaping @Sendable () -> Bool) { self.isOff = isOff }

  func endAll() { running.withLock { Array($0.values) }.forEach { $0() } }

  func run<Value: Sendable>(_ load: @escaping @Sendable () async throws -> Value) async throws -> Value {
    let id = UUID()
    let task = Task { try await load() }
    running.withLock { $0[id] = { task.cancel() } }
    defer { running.withLock { $0[id] = nil } }
    // Switched off between the caller's look and now.
    if isOff() { task.cancel() }
    do {
      return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    } catch is CancellationError where !Task.isCancelled {
      throw BodyError.offline
    }
  }
}

struct SwitchedBodies: BodyLoading {
  let base: any BodyLoading
  let running: RunningLoads

  func load(_ url: URL, as kind: BodyKind, validator: BodyValidator?) async throws -> Body {
    try await running.run { try await base.load(url, as: kind, validator: validator) }
  }
}
