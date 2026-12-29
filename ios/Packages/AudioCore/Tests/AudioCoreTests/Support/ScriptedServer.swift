import Foundation
import Synchronization

@testable import AudioCore

/// A transport that answers each request with a script, on the clock of the test.
final class ScriptedServer: Transport {
  enum Step: Sendable {
    case wait(Duration)
    case head(ResponseHead)
    case data(Data)
    case fail(any Error)
    /// Without it, or `fail`, the request stays silent at the end of its script.
    case end
  }

  struct Call: Sendable {
    var request: RangeRequest
    var time: Duration
    var isRunning = true
  }

  private struct State {
    var calls: [Call] = []
    var peak = 0
  }

  private let clock: ManualClock
  private let script: @Sendable (RangeRequest, Int) -> [Step]
  private let state = Mutex(State())

  /// `script` gets the number of the request too, from 1.
  init(_ clock: ManualClock, _ script: @escaping @Sendable (RangeRequest, Int) -> [Step]) {
    self.clock = clock
    self.script = script
  }

  var calls: [Call] { state.withLock { $0.calls } }
  var requests: [RangeRequest] { calls.map(\.request) }
  var running: [RangeRequest] { calls.filter(\.isRunning).map(\.request) }
  /// The most requests at a time.
  var peak: Int { state.withLock { $0.peak } }

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let number = state.withLock { state in
      state.calls.append(Call(request: request, time: clock.time))
      state.peak = max(state.peak, state.calls.count(where: \.isRunning))
      return state.calls.count
    }
    let mailbox = Mailbox()
    let work = Task { [self] in
      for step in script(request, number) {
        switch step {
        case .wait(let time): try await clock.sleep(for: time)
        case .head(let head): mailbox.push(.head(head))
        case .data(let data): mailbox.push(.data(data))
        // Over before the consumer can know it, and so before it sends the next one.
        case .fail(let error):
          ended(number)
          mailbox.finish(throwing: error)
        case .end:
          ended(number)
          mailbox.finish()
        }
      }
    }
    mailbox.attach(
      Mailbox.Hooks(end: {
        work.cancel()
        self.ended(number)
      }))
    return mailbox.stream()
  }

  private func ended(_ number: Int) { state.withLock { $0.calls[number - 1].isRunning = false } }

  /// What a server does that has `body`: a 206 for a range, a 200 else or when `If-Range` names another version.
  /// `limit`: silent after so many bytes.
  static func answer(
    _ request: RangeRequest, _ body: Data, etag: String? = "\"v1\"", ranges: Bool = true, limit: Int = .max,
    after wait: Duration = .zero, finalURL: URL? = nil, type: String = "text/xml"
  ) -> [Step] {
    let asked = request.range.map { $0.clamped(to: 0..<Int64(body.count)) }
    let isPart = ranges && asked != nil && (request.ifRange == nil || request.ifRange == etag)
    let range = isPart ? asked! : 0..<Int64(body.count)
    let head = ResponseHead(
      status: isPart ? 206 : 200,
      info: RemoteInfo(total: Int64(body.count), validator: etag, mimeType: type, acceptsRanges: ranges),
      rangeStart: range.lowerBound, finalURL: finalURL ?? request.url, validators: BodyValidator(etag: etag),
      length: Int64(range.count))
    let part = Data(body[Int(range.lowerBound)..<Int(range.upperBound)])
    let steps: [Step] = [.wait(wait), .head(head), .data(Data(part.prefix(limit)))]
    return part.count <= limit ? steps + [.end] : steps
  }

  static func status(_ status: Int, _ request: RangeRequest) -> [Step] {
    let info = RemoteInfo(total: 0, validator: nil, mimeType: nil, acceptsRanges: false)
    return [.head(ResponseHead(status: status, info: info, rangeStart: 0, finalURL: request.url)), .end]
  }
}
