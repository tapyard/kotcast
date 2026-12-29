import AudioCore
import Foundation
import Observation

/// When feeds are loaded: one refresh of all at a time, one load of a show at a time, archives after everything else.
@MainActor @Observable public final class FeedUpdates {
  private static let staleAfter: TimeInterval = 30 * 60

  /// All shows are being refreshed.
  public private(set) var isRefreshing = false

  @ObservationIgnored private let library: Library
  @ObservationIgnored private let refresher: FeedRefresher
  @ObservationIgnored private var all: Task<RefreshResult, Never>?
  @ObservationIgnored private var last: [ShowID: (result: RefreshResult, at: Date)] = [:]
  @ObservationIgnored private var shows: [ShowID: Task<RefreshResult, Never>] = [:]
  /// The last one runs until its archive is there.
  @ObservationIgnored private var archives: Task<Void, Never>?

  public init(library: Library, refresher: FeedRefresher) {
    self.library = library
    self.refresher = refresher
  }

  /// Joins the refresh that is under way. It goes on when the caller is cancelled: a screen was left, but the feeds are still wanted.
  @discardableResult public func refreshAll() async -> RefreshResult {
    if let all { return await all.value }
    isRefreshing = true
    let task = Task { [library, refresher] in
      var results: [RefreshResult] = []
      var reached: [ShowID] = []
      for await refresh in refresher.refreshAll() {
        results.append(refresh.result)
        last[refresh.show] = (refresh.result, .now)
        if refresh.result != .offline { reached.append(refresh.show) }
      }
      // One that failed after `add`, and the renewal of each once a week.
      reached.forEach(loadArchive)
      if results.contains(where: { $0 == .updated || $0 == .unchanged }) {
        let now = Date.now
        try? await library.updateSettings { $0.lastRefresh = now }
      }
      isRefreshing = false
      all = nil
      return [.updated, .unchanged, .failed].first(where: results.contains) ?? (results.isEmpty ? .unchanged : .offline)
    }
    all = task
    return await task.value
  }

  /// For the moment the app comes to the front, or iOS lets it look for new episodes. `true`: the feeds were asked.
  @discardableResult public func refreshIfStale(now: Date = .now) async -> Bool {
    guard let settings = try? library.currentSettings(),
      settings.lastRefresh.map({ abs(now.timeIntervalSince($0)) > Self.staleAfter }) ?? true
    else { return false }
    await refreshAll()
    return true
  }

  /// Joins the load of the same show, and like `refreshAll` goes on without its caller: the fetcher waits 15 s for an address, a feed
  /// may take longer and is there at the next try.
  ///
  /// `unlessYoungerThan`: the last result will do if it is no older, in seconds; one without a network never does.
  @discardableResult public func refresh(_ id: ShowID, unlessYoungerThan age: TimeInterval = 0) async -> RefreshResult {
    if let last = last[id], last.result != .offline, abs(last.at.timeIntervalSinceNow) < age { return last.result }
    if let running = shows[id] { return await running.value }
    let task = Task { [refresher] in
      let result = (try? await refresher.refresh(id)) ?? .failed
      shows[id] = nil
      last[id] = (result, .now)
      return result
    }
    shows[id] = task
    return await task.value
  }

  /// Before the address of a file on the server is asked again.
  func renewKey() async throws { try await refresher.renewKey() }

  /// As `FeedRefresher.add`. The old episodes follow later by themselves.
  public func add(_ address: String) async throws -> ShowID {
    let id = try await refresher.add(address)
    loadArchive(id)
    return id
  }

  /// If there is one that was never loaded, or not for a week.
  private func loadArchive(_ id: ShowID) {
    let before = archives
    archives = Task { [refresher] in
      await before?.value
      _ = try? await refresher.refreshArchive(id)
    }
  }
}
