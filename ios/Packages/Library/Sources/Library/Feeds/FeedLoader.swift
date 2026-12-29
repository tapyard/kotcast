import AudioCore
import Foundation

public struct FeedRequest: Equatable, Sendable {
  public var url: URL
  /// Of the last feed that was read from `url`.
  public var validator: BodyValidator?
  /// A feed of old episodes: larger, with more time to arrive.
  public var isArchive: Bool

  public init(url: URL, validator: BodyValidator? = nil, isArchive: Bool = false) {
    self.url = url
    self.validator = validator
    self.isArchive = isArchive
  }
}

public struct LoadedFeed: Equatable, Sendable {
  public var feed: ParsedFeed
  /// To be kept with the show once the feed is in the library.
  public var validator: BodyValidator?
  /// Where it came from after redirects. Not the address of the show.
  public var finalURL: URL
}

public enum FeedOutcome: Equatable, Sendable {
  case loaded(LoadedFeed)
  case notModified
  case failed(FeedError)
}

public struct FeedRefresh: Equatable, Sendable {
  public var request: FeedRequest
  public var outcome: FeedOutcome
}

/// Loads and reads feeds. It knows no database.
public struct FeedLoader: Sendable {
  private let bodies: any BodyLoading

  public init(bodies: any BodyLoading) {
    self.bodies = bodies
  }

  /// Throws only `CancellationError`.
  public func load(_ request: FeedRequest) async throws -> FeedOutcome {
    do {
      let body = try await bodies.load(
        request.url, as: request.isArchive ? .archive : .feed, validator: request.validator)
      if body.isNotModified { return .notModified }
      let feed = try FeedParser.parse(body.data, from: body.finalURL)
      return .loaded(LoadedFeed(feed: feed, validator: body.validator, finalURL: body.finalURL))
    } catch let error as BodyError {
      return .failed(.load(error))
    } catch let error as FeedError {
      return .failed(error)
    }
  }

  /// At most three at a time; each result as soon as it is there.
  public func refresh(_ requests: [FeedRequest]) -> AsyncStream<FeedRefresh> {
    atMostThree(requests) { request in
      guard let outcome = try? await load(request) else { return nil }
      return FeedRefresh(request: request, outcome: outcome)
    }
  }
}

/// The work of many items, three at a time, each result as soon as it is there. It ends with its reader.
func atMostThree<Item: Sendable, Output: Sendable>(
  _ items: [Item], _ work: @escaping @Sendable (Item) async -> Output?
) -> AsyncStream<Output> {
  AsyncStream { continuation in
    let task = Task {
      await withTaskGroup(of: Output?.self) { group in
        var rest = items.makeIterator()
        func addNext() {
          guard !Task.isCancelled, let item = rest.next() else { return }
          group.addTask { await work(item) }
        }
        for _ in 0..<3 { addNext() }
        for await result in group {
          if let result { continuation.yield(result) }
          addNext()
        }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
  }
}
