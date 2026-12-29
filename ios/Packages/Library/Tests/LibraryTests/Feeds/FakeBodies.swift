import AudioCore
import Foundation
import Synchronization

/// Answers from a table, by address. An address that is not there is a 404.
final class FakeBodies: BodyLoading {
  enum Answer: Sendable {
    case body(Data, etag: String? = nil, finalURL: URL? = nil)
    case notModified
    case error(BodyError)
    /// Until the task is cancelled.
    case hang
  }

  struct Call: Equatable {
    var url: URL
    var kind: BodyKind
    var validator: BodyValidator?
  }

  private struct State {
    var calls: [Call] = []
    var running = 0
    var peak = 0
  }

  private let state = Mutex(State())
  private let answer: @Sendable (URL) -> Answer
  private let delay: Duration

  init(delay: Duration = .zero, _ answer: @escaping @Sendable (URL) -> Answer) {
    self.delay = delay
    self.answer = answer
  }

  convenience init(_ table: [String: Answer]) {
    self.init { table[$0.absoluteString] ?? .error(.status(404)) }
  }

  var calls: [Call] { state.withLock { $0.calls } }
  var peak: Int { state.withLock { $0.peak } }

  func load(_ url: URL, as kind: BodyKind, validator: BodyValidator?) async throws -> Body {
    state.withLock {
      $0.calls.append(Call(url: url, kind: kind, validator: validator))
      $0.running += 1
      $0.peak = max($0.peak, $0.running)
    }
    defer { state.withLock { $0.running -= 1 } }
    // Only to let the other requests of a group arrive, for the count of those that run at once.
    if delay > .zero { try await Task.sleep(for: delay) }
    switch answer(url) {
    case .body(let data, let etag, let finalURL):
      return Body(data: data, finalURL: finalURL ?? url, validator: etag.map { BodyValidator(etag: $0) })
    case .notModified:
      return Body(data: Data(), finalURL: url, validator: validator, isNotModified: true)
    case .error(let error):
      throw error
    case .hang:
      try await Task.sleep(for: .seconds(3600))
      throw BodyError.timedOut
    }
  }
}
