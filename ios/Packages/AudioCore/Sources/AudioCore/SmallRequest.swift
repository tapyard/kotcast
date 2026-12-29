import Foundation

/// What a server said to one small request, whatever the status.
public struct SmallAnswer: Sendable {
  public var status: Int
  public var data: Data
  /// Where the redirects ended.
  public var finalURL: URL
}

/// One request with its whole answer in memory, tried once: for calls that are no files. Unlike `BodyLoader` it has no ways around a
/// silenced host: such calls know no ranges.
struct SmallRequest: Sendable {
  static let sizeLimit: Int64 = 50 << 20

  let transport: any Transport
  let clock: any Clock<Duration>

  /// Throws only `BodyError` and `CancellationError`.
  func send(_ request: RangeRequest, within limit: Duration) async throws -> SmallAnswer {
    do {
      return try await withThrowingTaskGroup(of: SmallAnswer.self) { group in
        defer { group.cancelAll() }
        group.addTask { try await read(request) }
        group.addTask {
          try await clock.sleep(for: limit)
          throw BodyError.timedOut
        }
        return try await group.next()!
      }
    } catch let error as BodyError {
      throw error
    } catch {
      try Task.checkCancellation()
      switch (error as? URLError)?.code {
      case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: throw BodyError.offline
      case .timedOut: throw BodyError.timedOut
      default: throw BodyError.failed
      }
    }
  }

  private func read(_ request: RangeRequest) async throws -> SmallAnswer {
    var answer: SmallAnswer?
    for try await event in transport.send(request) {
      switch event {
      case .head(let head):
        guard head.length ?? 0 <= Self.sizeLimit else { throw BodyError.tooLarge }
        answer = SmallAnswer(status: head.status, data: Data(), finalURL: head.finalURL)
      case .data(let data):
        answer?.data.append(data)
        guard answer?.data.count ?? 0 <= Self.sizeLimit else { throw BodyError.tooLarge }
      }
    }
    // A cancelled request ends as if it were over.
    try Task.checkCancellation()
    guard let answer else { throw BodyError.failed }
    return answer
  }
}
