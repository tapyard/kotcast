#if DEBUG
import Foundation
import Synchronization

/// A transport whose network can be taken away, for tests and the lab.
public final class OutageTransport: Transport {
  /// How the network is gone.
  public enum Outage: Equatable, Sendable {
    /// Every request fails at once, as when the phone knows that it has no network.
    case cut
    /// Packets vanish, as in a lift: no byte comes and no error.
    case silent
  }

  private struct Running {
    var mailbox: Mailbox
    var pump: Task<Void, Never>?
    /// It was under way in a silent outage: a connection whose packets were lost for long does not come back.
    var isDead = false
  }

  private struct State {
    var outage: Outage?
    var running: [Int: Running] = [:]
    var made = 0
  }

  private let base: any Transport
  private let state = Mutex(State())

  public init(_ base: any Transport) {
    self.base = base
  }

  /// Not over for the one who asked, dead ones too.
  var runningCount: Int { state.withLock { $0.running.count } }

  /// Going offline cuts running streams with `URLError(.networkConnectionLost)`.
  public func setOffline(_ offline: Bool) { setOutage(offline ? .cut : nil) }

  /// `.cut` ends running streams with `URLError(.networkConnectionLost)`. `.silent` leaves them open without another byte; they stay
  /// so when the network is back, until the consumer gives up.
  public func setOutage(_ outage: Outage?) {
    let (cut, silenced) = state.withLock { state -> ([Mailbox], [Task<Void, Never>]) in
      state.outage = outage
      let running = state.running.values
      switch outage {
      case nil: return ([], [])
      case .cut: return (running.map(\.mailbox), [])
      case .silent:
        for id in state.running.keys { state.running[id]?.isDead = true }
        return ([], running.compactMap(\.pump))
      }
    }
    for pump in silenced { pump.cancel() }
    for mailbox in cut {
      mailbox.finish(throwing: URLError(.networkConnectionLost), discarding: true)
    }
  }

  public func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let mailbox = Mailbox()
    let id = state.withLock { state -> Int? in
      guard state.outage != .cut else { return nil }
      state.made += 1
      state.running[state.made] = Running(mailbox: mailbox, isDead: state.outage == .silent)
      return state.made
    }
    guard let id else {
      mailbox.finish(throwing: URLError(.notConnectedToInternet))
      return mailbox.stream()
    }

    // The base stream is read only when the consumer asks, so its back pressure reaches the network.
    let (demand, demands) = AsyncStream<Void>.makeStream()
    let pump = Task { [base] in
      guard !self.isDead(id) else { return }
      var events = base.send(request).makeAsyncIterator()
      for await _ in demand {
        do {
          let event = try await events.next()
          // The end of a silenced request is only its cancellation.
          guard !self.isDead(id) else { return }
          guard let event else { return mailbox.finish() }
          mailbox.push(event)
        } catch {
          guard !self.isDead(id) else { return }
          return mailbox.finish(throwing: error)
        }
      }
    }
    let isDead = state.withLock { state in
      state.running[id]?.pump = pump
      return state.running[id]?.isDead ?? false
    }
    if isDead { pump.cancel() }
    mailbox.attach(
      Mailbox.Hooks(
        pull: { demands.yield() },
        end: {
          pump.cancel()
          self.state.withLock { $0.running[id] = nil }
        }))
    return mailbox.stream()
  }

  private func isDead(_ id: Int) -> Bool { state.withLock { $0.running[id]?.isDead ?? false } }
}
#endif
