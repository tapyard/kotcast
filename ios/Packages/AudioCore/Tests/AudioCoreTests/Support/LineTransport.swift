import Foundation
import Synchronization

@testable import AudioCore

/// A healthy server at the end of a line with a latency and a speed, on the clock of the test. The file is all zeros.
final class LineTransport: Transport {
  private struct State {
    var bytesPerSecond: Double
    var sent: [Duration] = []
  }

  private let total: Int64
  private let latency: Duration
  private let clock: ManualClock
  /// Body bytes that a connection brings before it falls silent for good.
  private let silentAfter: Int?
  private let state: Mutex<State>

  /// `latency`: from the request to its head, so with the setup of the connection.
  init(total: Int64, latency: Duration, bytesPerSecond: Double, clock: ManualClock, silentAfter: Int? = nil) {
    self.silentAfter = silentAfter
    self.total = total
    self.latency = latency
    self.clock = clock
    state = Mutex(State(bytesPerSecond: bytesPerSecond))
  }

  func setSpeed(_ bytesPerSecond: Double) { state.withLock { $0.bytesPerSecond = bytesPerSecond } }
  /// When each request was sent.
  var sent: [Duration] { state.withLock { $0.sent } }

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    state.withLock { $0.sent.append(clock.time) }
    let mailbox = Mailbox()
    let range = (request.range ?? 0..<total).clamped(to: 0..<total)
    let work = Task { [self] in
      try await clock.sleep(for: latency)
      let info = RemoteInfo(total: total, validator: "1", mimeType: "audio/mpeg", acceptsRanges: true)
      mailbox.push(.head(ResponseHead(status: 206, info: info, rangeStart: range.lowerBound, finalURL: request.url)))
      var left = Int(range.count)
      let end = silentAfter.map { max(0, left - $0) } ?? 0
      while left > end {
        let speed = state.withLock { $0.bytesPerSecond }
        let part = min(left - end, max(1, Int(speed / 10)))
        try await clock.sleep(for: .seconds(Double(part) / speed))
        mailbox.push(.data(Data(count: part)))
        left -= part
      }
      if left == 0 { mailbox.finish() }
    }
    mailbox.attach(Mailbox.Hooks(end: { work.cancel() }))
    return mailbox.stream()
  }
}
