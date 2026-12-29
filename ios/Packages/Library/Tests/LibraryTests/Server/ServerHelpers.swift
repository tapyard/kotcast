import AudioCore
import Foundation
import Synchronization

@testable import Library

/// Files of 100 s with a chapter each, unless told otherwise.
func serverBook(_ id: String = "b1", _ title: String = "Книга", parts: Int = 4, length: TimeInterval = 100, chapters: [Chapter] = []) -> ServerBook {
  var item = ServerItem(id: id, libraryID: "l1", kind: .books, title: title)
  (item.author, item.count, item.duration, item.hasCover) = ("Автор", parts, Double(parts) * length, true)
  return ServerBook(
    item: item, summary: "Описание",
    parts: (1...parts).map {
      ServerBook.Part(path: "\($0).mp3", file: "\(1000 + $0)", title: "Глава \($0)", duration: length, bytes: 1_000_000, mimeType: "audio/mpeg")
    }, chapters: chapters)
}

func partID(_ number: Int, of book: String = "b1") -> EpisodeID { EpisodeID(hashing: "audiobookshelf://book/\(book)\n\(number).mp3") }

func serverPodcast(_ id: String = "p1", episodes: Int = 3) -> ServerPodcast {
  var item = ServerItem(id: id, libraryID: "l2", kind: .podcasts, title: "Подкаст с сервера")
  item.count = episodes
  return ServerPodcast(
    item: item,
    episodes: (1...episodes).map {
      var episode = ServerPodcast.Episode(id: "e\($0)", file: "\(2000 + $0)", title: "Выпуск \($0)")
      (episode.publishedAt, episode.duration) = (Date(timeIntervalSinceReferenceDate: Double($0) * 86400), 600)
      return episode
    })
}

func serverEpisodeID(_ number: Int, of podcast: String = "p1") -> EpisodeID { EpisodeID(hashing: "audiobookshelf://podcast/\(podcast)\ne\(number)") }

/// A server in the memory. It takes the place of a session only if that is newer, and calls what is nearly over finished, as the real one does.
final class FakeServer: ServerAsking {
  private struct State {
    var books: [String: ServerBook] = [:]
    var podcasts: [String: ServerPodcast] = [:]
    var places: [String: ServerPlace] = [:]
    var sessions: [UUID: ServerSession] = [:]
    var error: ServerError?
    var renewed = 0
  }
  private let state: Mutex<State>

  init(books: [ServerBook] = [serverBook()], podcasts: [ServerPodcast] = [serverPodcast()]) {
    var state = State()
    for book in books { state.books[book.item.id] = book }
    for podcast in podcasts { state.podcasts[podcast.item.id] = podcast }
    self.state = Mutex(state)
  }

  var error: ServerError? {
    get { state.withLock { $0.error } }
    set { state.withLock { $0.error = newValue } }
  }
  var sessions: [ServerSession] { state.withLock { $0.sessions.values.sorted { $0.startedAt < $1.startedAt } } }
  var renewed: Int { state.withLock { $0.renewed } }
  func place(_ item: String, _ episode: String? = nil) -> ServerPlace? { state.withLock { $0.places[item + (episode ?? "")] } }
  func put(_ place: ServerPlace) { state.withLock { $0.places[place.item + (place.episode ?? "")] = place } }
  func put(_ book: ServerBook) { state.withLock { $0.books[book.item.id] = book } }

  private func ask<Value: Sendable>(_ read: (inout State) throws -> Value) throws -> Value {
    try state.withLock { state throws(any Error) in
      if let error = state.error { throw error }
      return try read(&state)
    }
  }

  func libraries() async throws -> [ServerLibrary] {
    try ask { _ in [ServerLibrary(id: "l1", name: "Книги", kind: .books), ServerLibrary(id: "l2", name: "Подкасты", kind: .podcasts)] }
  }
  func items(of library: ServerLibrary) async throws -> [ServerItem] {
    try ask { library.kind == .books ? $0.books.values.map(\.item) : $0.podcasts.values.map(\.item) }
  }
  func book(_ id: String) async throws -> ServerBook {
    try ask {
      guard let book = $0.books[id] else { throw ServerError.notFound }
      return book
    }
  }
  func podcast(_ id: String) async throws -> ServerPodcast {
    try ask {
      guard let podcast = $0.podcasts[id] else { throw ServerError.notFound }
      return podcast
    }
  }
  func places() async throws -> [ServerPlace] { try ask { Array($0.places.values) } }
  func send(_ sessions: [ServerSession]) async throws -> Set<UUID> {
    try ask { state in
      for session in sessions {
        state.sessions[session.id] = session
        let key = session.item + (session.episode ?? "")
        if let old = state.places[key], old.updatedAt > session.updatedAt { continue }
        state.places[key] = ServerPlace(
          item: session.item, episode: session.episode, position: session.position, duration: session.duration,
          isFinished: session.duration - session.position < 10, updatedAt: session.updatedAt)
      }
      return Set(sessions.map(\.id))
    }
  }
  func setFinished(_ isFinished: Bool, item: String, episode: String?, duration: TimeInterval) async throws {}
  func renewKey() async throws { try ask { $0.renewed += 1 } }
}
