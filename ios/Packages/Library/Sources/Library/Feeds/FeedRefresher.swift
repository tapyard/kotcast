import AudioCore
import Foundation

/// What came of loading a feed into the library, for a screen.
public enum RefreshResult: Equatable, Sendable { case updated, unchanged, offline, failed }

public struct ShowRefresh: Equatable, Sendable {
  public var show: ShowID
  public var result: RefreshResult
}

/// Loads feeds into the library: the one place that does.
public struct FeedRefresher: Sendable {
  private let library: Library
  private let loader: FeedLoader
  private let resolver: LinkResolver
  /// The one of the listener; `nil`: none is entered.
  private let server: @Sendable () async -> (any ServerAsking)?

  private static let week: TimeInterval = 7 * 24 * 3600
  private static let halfHour: TimeInterval = 30 * 60
  /// For `merge`: in each group the main feed first.
  private static let sameShow = KnownFeeds.groups.map { $0.feeds + [$0.archive].compactMap { $0 } }

  public init(library: Library, bodies: any BodyLoading, server: @escaping @Sendable () async -> (any ServerAsking)? = { nil }) {
    self.library = library
    self.server = server
    loader = FeedLoader(bodies: bodies)
    resolver = LinkResolver(bodies: bodies)
  }

  /// Puts the show behind an address into the library, without following it: a feed, an Apple Podcasts link, a page.
  /// Throws `LinkError`, `CancellationError` or a database error. Call `refreshArchive` afterwards: it is not waited
  /// for here.
  ///
  /// A show that is known by the address is given back without loading it, but for two cases: its main feed has been
  /// silent for a week (the address is then loaded and may take its place), or it is not followed and was loaded more
  /// than half an hour ago (it is refreshed, as `refreshAll` leaves it out). A load that fails then is no error.
  public func add(_ text: String) async throws -> ShowID {
    guard let url = try? LinkResolver.address(text), let known = try await library.showID(at: url),
      let show = await current(known)
    else { return try await load(text) }
    // The same paid feed with another secret: the old one has been taken back.
    if url.isPersonalFeed, url != show.feedURL { return try await load(text) }
    if show.isSilent(at: .now) {
      do { return try await load(text) } catch is LinkError { return known }
    }
    if !show.isSubscribed, show.refreshedAt.map({ Date.now.timeIntervalSince($0) > Self.halfHour }) ?? true {
      _ = try await refresh(known)
    }
    return known
  }

  private func load(_ text: String) async throws -> ShowID {
    let found = try await resolver.resolve(text)
    let isArchive = KnownFeeds.group(of: found.url)?.archive.map { FeedAddress.key($0) } == FeedAddress.key(found.url)
    let id = try await library.merge(
      found.feed, from: found.url, isArchive: isArchive, sameShow: Self.sameShow, validator: found.validator)
    // Asked by its archive, a show still wants its current episodes and its own name.
    if isArchive { _ = try await refresh(id) }
    return id
  }

  /// The current feed of one show. Throws only `CancellationError`.
  public func refresh(_ id: ShowID) async throws -> RefreshResult {
    guard let show = await current(id) else { return .failed }
    if let item = ServerURL.item(of: show.firstFeedURL) { return try await refresh(item.id, item.kind) }
    var result = try await load(show.feedURL, validator: show.validator, into: id)
    // A new address the feed has named may be wrong or gone: the old one is still asked.
    if result == .failed, show.feedURL != show.firstFeedURL {
      result = try await load(show.firstFeedURL, validator: nil, into: id)
    }
    return result
  }

  private func refresh(_ item: String, _ kind: ServerLibrary.Kind) async throws -> RefreshResult {
    guard let server = await server() else { return .failed }
    do {
      switch kind {
      case .books: try await library.take(try await server.book(item))
      case .podcasts: try await library.take(try await server.podcast(item))
      }
      return .updated
    } catch let error as ServerError {
      return error == .offline ? .offline : .failed
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return .failed
    }
  }

  /// The key was refused while a file was read.
  func renewKey() async throws { try await server()?.renewKey() }

  /// Every followed show, three at a time. Archives are not part of it.
  public func refreshAll() -> AsyncStream<ShowRefresh> {
    let library = library
    return AsyncStream { continuation in
      let task = Task {
        let shows = await library.shows().first { _ in true } ?? []
        for await refresh in atMostThree(
          shows.map(\.id),
          { id in (try? await refresh(id)).map { ShowRefresh(show: id, result: $0) } })
        {
          continuation.yield(refresh)
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// The feed of old episodes, when the show has one that was never loaded or not for a week; else `nil`. It is large:
  /// call it after `add` and seldom, never along with a refresh. Throws only `CancellationError`.
  public func refreshArchive(_ id: ShowID, now: Date = .now) async throws -> RefreshResult? {
    guard let show = await current(id),
      let archive = show.archiveURL ?? KnownFeeds.group(of: show.firstFeedURL)?.archive
        ?? KnownFeeds.group(of: show.feedURL)?.archive,
      show.archiveLoadedAt.map({ now.timeIntervalSince($0) >= Self.week }) ?? true
    else { return nil }
    return try await load(archive, validator: nil, into: id, isArchive: true, at: now)
  }

  private func current(_ id: ShowID) async -> Show? {
    await library.show(id).first { _ in true } ?? nil
  }

  private func load(
    _ url: URL, validator: BodyValidator?, into id: ShowID, isArchive: Bool = false, at date: Date = .now
  ) async throws -> RefreshResult {
    let outcome = try await loader.load(FeedRequest(url: url, validator: validator, isArchive: isArchive))
    do {
      switch outcome {
      case .loaded(let loaded):
        try await library.merge(
          loaded.feed, from: url, isArchive: isArchive, sameShow: Self.sameShow, validator: loaded.validator, at: date)
        return .updated
      case .notModified:
        try await library.markRefreshed(id, isArchive: isArchive, at: date)
        return .unchanged
      case .failed(let error):
        return error == .load(.offline) ? .offline : .failed
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return .failed
    }
  }
}
