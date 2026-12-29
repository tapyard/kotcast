import AudioCore
import Foundation
import Observation

/// Brings what the server has into the library, and tells it what was listened to here. The later place wins; what plays is never moved.
///
/// The server hears of the listening as from an app that was offline: in sessions, which wait in the library until it has taken them.
@MainActor @Observable public final class ServerSync {
  /// The place in the library, so that an app that is ended loses no more.
  static let savedEvery: TimeInterval = 15
  static let sentEvery: TimeInterval = 60
  /// While it plays, as the lists do with every episode.
  static let listedEvery: TimeInterval = 60
  /// After a longer rest it is another session.
  static let longestRest: TimeInterval = 10 * 60
  private static let listsStaleAfter: TimeInterval = 15 * 60
  private static let placesStaleAfter: TimeInterval = 30

  public private(set) var isRefreshing = false
  /// Of the last refresh; `nil`: it went well.
  public private(set) var error: ServerError?

  @ObservationIgnored private let library: Library
  @ObservationIgnored private let playback: PlaybackCoordinator
  /// `nil`: no server is entered.
  @ObservationIgnored private let server: @MainActor () -> (any ServerAsking)?
  @ObservationIgnored private let now: @MainActor () -> Date
  @ObservationIgnored private let log = Log("server")

  @ObservationIgnored private var refreshing: (lists: Bool, task: Task<Void, Never>)?
  @ObservationIgnored private var sending: Task<Void, Never>?
  @ObservationIgnored private var listsAt = Date.distantPast
  @ObservationIgnored private var placesAt = Date.distantPast

  /// What plays now, if it is of a server.
  private struct Playing {
    var id: EpisodeID
    var part: ServerPart
    /// In the file, at the last look, and how long that is.
    var place: TimeInterval
    var length: TimeInterval?
    var lookedAt: Date
  }
  @ObservationIgnored private var playing: Playing?
  @ObservationIgnored private var session: ServerSession?
  @ObservationIgnored private var savedAt = Date.distantPast
  @ObservationIgnored private var sentAt = Date.distantPast
  @ObservationIgnored private var listedAt = Date.distantPast
  @ObservationIgnored private var ticks: Task<Void, Never>?
  @ObservationIgnored private var changes: Task<Void, Never>?

  public init(
    library: Library, playback: PlaybackCoordinator, server: @escaping @MainActor () -> (any ServerAsking)?,
    now: @escaping @MainActor () -> Date = { .now }
  ) {
    self.library = library
    self.playback = playback
    self.server = server
    self.now = now
    watch()
  }

  // MARK: - From the server

  /// Libraries, their lists and the places. Joins the refresh that is under way.
  public func refresh() async { await refresh(lists: true) }

  /// When the app comes to the front: where the listener is, and now and then the lists.
  public func refreshIfStale() async {
    guard server() != nil else { return }
    if now().timeIntervalSince(listsAt) > Self.listsStaleAfter {
      await refresh(lists: true)
    } else if now().timeIntervalSince(placesAt) > Self.placesStaleAfter {
      await refresh(lists: false)
    }
  }

  private func refresh(lists: Bool) async {
    if let refreshing {
      await refreshing.task.value
      if refreshing.lists || !lists { return }
      if self.refreshing != nil { return await refresh(lists: true) }
    }
    guard let server = server() else { return }
    isRefreshing = true
    let task = Task {
      do {
        if lists { try await readLists(server) }
        try await readPlaces(server)
        error = nil
      } catch {
        self.error = error as? ServerError ?? .failed
        log.info("not refreshed: \(String(describing: self.error), privacy: .public)")
      }
      isRefreshing = false
      refreshing = nil
    }
    refreshing = (lists, task)
    await task.value
  }

  private func readLists(_ server: any ServerAsking) async throws {
    let libraries = try await server.libraries()
    try await library.take(libraries)
    for one in libraries { try await library.take(try await server.items(of: one), of: one.id) }
    listsAt = now()
  }

  private func readPlaces(_ server: any ServerAsking) async throws {
    // First what is newer here: then the server says what is newest of all.
    await send()
    let places = try await server.places()
    let moved = try await library.take(places, playing: playback.isPlaying ? playback.item?.id : nil)
    placesAt = now()
    if !moved.isEmpty { log.info("\(moved.count) places are newer on the server") }
    await follow(moved)
    for item in try await library.unknownBegunPodcasts().prefix(5) { try await library.take(try await server.podcast(item)) }
  }

  /// The player shows a book or an episode that went on elsewhere.
  private func follow(_ moved: [EpisodeID: TimeInterval]) async {
    guard let shown = playback.item?.id, let own = try? await library.serverPart(shown) else { return }
    for (id, place) in moved {
      guard let part = try? await library.serverPart(id), part.item == own.item, part.episode == own.episode else { continue }
      playback.standAt(id, place)
    }
  }

  /// The show of a book or a podcast, loaded anew if the server answers. Throws only when it was never opened before.
  public func open(_ item: ServerItem) async throws -> ShowID {
    do {
      guard let server = server() else { throw ServerError.needsLogin }
      switch item.kind {
      case .books: return try await library.take(try await server.book(item.id))
      case .podcasts: return try await library.take(try await server.podcast(item.id))
      }
    } catch {
      if try await library.showID(at: item.address) != nil { return item.showID }
      throw error
    }
  }

  // MARK: - To the server

  /// The whole book, by hand. One that is open in the player is marked there, part by part.
  public func setBookFinished(_ id: ShowID, _ isFinished: Bool) async {
    guard (try? await library.setBookFinished(id, isFinished, at: now())) != nil, let first = try? await library.currentPart(of: id),
      let part = try? await library.serverPart(first)
    else { return }
    await tell(part, position: isFinished ? part.duration : 0)
  }

  /// An episode that was marked by hand while it was not open.
  public func marked(_ id: EpisodeID, _ isFinished: Bool) async {
    guard let part = try? await library.serverPart(id), part.episode != nil else { return }
    await tell(part, position: isFinished ? part.duration : 0)
  }

  private func tell(_ part: ServerPart, position: TimeInterval) async {
    let at = now()
    let session = ServerSession(
      item: part.item, episode: part.episode, startedAt: at, updatedAt: at, from: position, position: position, listened: 0, duration: part.duration)
    try? await library.note(session, isKept: server() != nil)
    await send()
  }

  /// Returns when what is known here is saved and the server had its chance to take it. For the moment the app leaves the screen.
  public func leave() async {
    await look(isLast: true)
    await send()
  }

  /// Sends what waits. One at a time; a failure waits for the next occasion.
  func send() async {
    if let sending { return await sending.value }
    guard let server = server() else { return }
    let task = Task {
      do {
        while true {
          let sessions = try await library.unsentSessions()
          guard !sessions.isEmpty else { break }
          let taken = try await server.send(sessions)
          let old = now().addingTimeInterval(-30 * 24 * 3600)
          // Of something the server does not have any more: not forever.
          let done = sessions.filter { taken.contains($0.id) || $0.updatedAt < old }
          try await library.markSent(done)
          if done.count < sessions.count || sessions.count < 50 { break }
        }
        sentAt = now()
      } catch { log.info("sessions wait: \(String(describing: error), privacy: .public)") }
      sending = nil
    }
    sending = task
    await task.value
  }

  // MARK: - What plays

  private func watch() {
    withObservationTracking {
      _ = (playback.isPlaying, playback.item?.id)
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.changed()
        self?.watch()
      }
    }
  }

  private func changed() {
    let before = changes
    changes = Task {
      await before?.value
      let id = playback.isPlaying ? playback.item?.id : nil
      guard playing?.id != id else { return }
      if playing != nil {
        await look(isLast: true)
        playing = nil
        ticks?.cancel()
        Task { await send() }
      }
      guard let id, let part = try? await library.serverPart(id) else { return }
      let at = now()
      playing = Playing(id: id, part: part, place: playback.position, length: playback.duration, lookedAt: at)
      listedAt = .distantPast
      let place = part.start + playback.position
      if session?.item != part.item || session?.episode != part.episode || at.timeIntervalSince(session?.updatedAt ?? .distantPast) > Self.longestRest {
        session = ServerSession(
          item: part.item, episode: part.episode, startedAt: at, updatedAt: at, from: place, position: place, listened: 0, duration: part.duration)
      }
      ticks = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(5))
          guard !Task.isCancelled else { return }
          await self?.look(isLast: false)
        }
      }
    }
  }

  /// `isLast`: it does not go on, or nobody knows whether it will.
  private func look(isLast: Bool) async {
    guard var mine = playing, var session else { return }
    let at = now()
    let isOpen = playback.item?.id == mine.id
    var place = isOpen ? playback.position : mine.place
    // It was over before anybody looked again: after the end the player stands at 0, or has gone on to another one.
    if isLast, let length = mine.length, mine.place > length - 12, !isOpen || !playback.isPlaying && place < 1 { place = length }
    let passed = at.timeIntervalSince(mine.lookedAt)
    if place != mine.place { session.listened += min(max(0, passed), 30) }
    if isOpen { mine.length = playback.duration ?? mine.length }
    (mine.place, mine.lookedAt) = (place, at)
    playing = mine
    (session.position, session.updatedAt) = (min(mine.part.start + place, max(session.duration, mine.part.start)), at)
    self.session = session
    guard session.listened > 0, isLast || at.timeIntervalSince(savedAt) >= Self.savedEvery else { return }
    savedAt = at
    let isListed = isLast || at.timeIntervalSince(listedAt) >= Self.listedEvery
    if isListed { listedAt = at }
    do { try await library.note(session, isKept: server() != nil, isListed: isListed) } catch { log.error("place not kept: \(String(describing: error), privacy: .public)") }
    if !isLast, at.timeIntervalSince(sentAt) >= Self.sentEvery { Task { await send() } }
  }
}
