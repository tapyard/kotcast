#if DEBUG
  import AudioCore
  import Foundation
  import Synchronization

  /// Lets data through at a given speed, shared by all requests. Makes the buffer short, so that an outage is felt.
  struct SpeedLimitedTransport: Transport {
    final class Limit: Sendable {
      private struct State {
        var bytesPerSecond: Double
        /// Bytes that still pass at once.
        var free = 0
        var next = ContinuousClock.now
      }

      private let state: Mutex<State>

      init(bytesPerSecond: Double) {
        state = Mutex(State(bytesPerSecond: bytesPerSecond))
      }

      func set(bytesPerSecond: Double) { state.withLock { $0.bytesPerSecond = bytesPerSecond } }

      func letThrough(_ bytes: Int) { state.withLock { $0.free = bytes } }

      func wait(for count: Int) async throws {
        let until: ContinuousClock.Instant? = state.withLock { state in
          if state.free > 0 {
            state.free -= count
            return nil
          }
          state.next = max(.now, state.next) + .seconds(Double(count) / state.bytesPerSecond)
          return state.next
        }
        if let until { try await ContinuousClock().sleep(until: until) }
      }
    }

    private static let piece = 4096

    let base: any Transport
    let limit: Limit

    func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
      AsyncThrowingStream { continuation in
        let task = Task {
          do {
            for try await event in base.send(request) {
              guard case .data(var data) = event else {
                continuation.yield(event)
                continue
              }
              while !data.isEmpty {
                let next = Data(data.prefix(Self.piece))
                try await limit.wait(for: next.count)
                continuation.yield(.data(next))
                data = data.dropFirst(next.count)
              }
            }
            continuation.finish()
          } catch {
            continuation.finish(throwing: error)
          }
        }
        continuation.onTermination = { _ in task.cancel() }
      }
    }
  }
#endif
