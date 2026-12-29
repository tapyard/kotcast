import Foundation
import Synchronization

extension NetworkPath {
  /// A VPN shows as one more interface beside the real one.
  var isMobileOnly: Bool { interfaces.contains("cellular") && interfaces.isDisjoint(with: ["wifi", "wiredEthernet"]) }
}

/// Keeps the episodes off the mobile network while the listener does not allow it, and off every network in «Офлайн-режим». It is the
/// transport of the fetchers and their view of the network: a `Fetcher` sends whatever the path says, so while it is closed new requests are refused and running ones end, and
/// the path, reported as gone, gives the state "waiting" and the new attempt at once when the gate opens.
final class NetworkGate: Transport, NetworkStatus {
  private struct State {
    var allowsCellular = true
    var isOff = false
    var path: NetworkPath?
    var running: [Int: Mailbox] = [:]
    var made = 0

    /// Open only when the way is known not to be the mobile one alone.
    var isClosed: Bool {
      if isOff { return true }
      guard !allowsCellular else { return false }
      guard let path, path.isSatisfied else { return true }
      return path.isMobileOnly
    }
  }

  private let base: any Transport
  private let state = Mutex(State())
  /// One change at a time, so that paths go out in their order. Taken before `state`.
  private let order = Mutex(())
  private let shown = Broadcast<NetworkPath>()
  /// `true`: only the switch keeps the episodes from loading.
  private let onChange: @Sendable (_ isHeld: Bool, _ path: NetworkPath?) -> Void
  private let listener = Mutex<Task<Void, Never>?>(nil)

  init(
    _ base: any Transport, _ status: any NetworkStatus,
    onChange: @escaping @Sendable (_ isHeld: Bool, _ path: NetworkPath?) -> Void = { _, _ in }
  ) {
    self.base = base
    self.onChange = onChange
    listener.withLock {
      $0 = Task { [weak self] in for await path in status.paths() { self?.update { $0.path = path } } }
    }
  }

  deinit { listener.withLock { $0?.cancel() } }

  func setMobileData(allowed: Bool) { update { $0.allowsCellular = allowed } }

  func setOff(_ isOff: Bool) { update { $0.isOff = isOff } }

  func paths() -> AsyncStream<NetworkPath> { shown.stream() }

  private func update(_ change: (inout State) -> Void) {
    order.withLock { _ in
      let (path, isClosed, isOff, ended) = state.withLock { state in
        change(&state)
        return (state.path, state.isClosed, state.isOff, state.isClosed ? Array(state.running.values) : [])
      }
      for mailbox in ended { mailbox.finish(throwing: URLError(.notConnectedToInternet), discarding: true) }
      // Closed first and then told: whoever hears of the path finds the gate as it says.
      var view = path
      if isClosed {
        view = path ?? NetworkPath(isSatisfied: false)
        view?.isSatisfied = false
      } else if path == nil, shown.value != nil {
        view = NetworkPath(isSatisfied: true)
      }
      if let view, view != shown.value { shown.send(view) }
      onChange(isClosed && !isOff && path?.isSatisfied == true, path)
    }
  }

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let mailbox = Mailbox()
    let id = state.withLock { state -> Int? in
      guard !state.isClosed else { return nil }
      state.made += 1
      state.running[state.made] = mailbox
      return state.made
    }
    guard let id else {
      mailbox.finish(throwing: URLError(.notConnectedToInternet))
      return mailbox.stream()
    }
    // The base stream is read only when the consumer asks, so its back pressure reaches the network.
    let (demand, demands) = AsyncStream<Void>.makeStream()
    let pump = Task { [base] in
      guard !Task.isCancelled else { return }
      var events = base.send(request).makeAsyncIterator()
      for await _ in demand {
        do {
          guard let event = try await events.next() else { return mailbox.finish() }
          mailbox.push(event)
        } catch {
          return mailbox.finish(throwing: error)
        }
      }
    }
    mailbox.attach(
      Mailbox.Hooks(
        pull: { demands.yield() },
        end: {
          pump.cancel()
          self.state.withLock { $0.running[id] = nil }
        }))
    return mailbox.stream()
  }
}
