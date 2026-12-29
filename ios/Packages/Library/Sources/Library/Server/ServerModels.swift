import AudioCore
import Foundation

/// A library on the server of the listener.
public struct ServerLibrary: Identifiable, Codable, Hashable, Sendable {
  public enum Kind: String, Codable, Sendable { case books, podcasts }

  public var id: String
  public var name: String
  public var kind: Kind

  public init(id: String, name: String, kind: Kind) {
    self.id = id
    self.name = name
    self.kind = kind
  }
}

/// A book or a podcast as the lists of the server show it.
public struct ServerItem: Identifiable, Codable, Hashable, Sendable {
  public var id: String
  public var libraryID: String
  public var kind: ServerLibrary.Kind
  public var title: String
  public var author: String
  public var narrator: String?
  /// With its number: «Миры #3».
  public var series: String?
  public var addedAt: Date?
  public var updatedAt: Date?
  /// Of a book.
  public var duration: TimeInterval?
  /// The files of a book, the episodes of a podcast.
  public var count: Int
  public var bytes: Int64?
  public var hasCover: Bool

  public init(id: String, libraryID: String, kind: ServerLibrary.Kind, title: String) {
    self.id = id
    self.libraryID = libraryID
    self.kind = kind
    self.title = title
    author = ""
    count = 0
    hasCover = false
  }

  /// The show it is in the library once it was opened.
  public var address: URL { ServerURL.show(kind, id) }
  public var showID: ShowID { ShowID(feedURL: address) }
  public var artworkURL: URL? { hasCover ? ServerURL.cover(id, at: updatedAt) : nil }
}

/// Addresses that stay the same when that of the server changes; `AppNetwork` makes the real ones.
public enum ServerURL {
  public static let scheme = "audiobookshelf"

  static func show(_ kind: ServerLibrary.Kind, _ item: String) -> URL { make(kind == .books ? "book" : "podcast", [item]) }
  static func file(_ item: String, _ file: String) -> URL { make("file", [item, file]) }
  /// Known by its show and what the server calls it, as any episode.
  static func episode(_ episode: String, of podcast: String) -> EpisodeID {
    EpisodeID(hashing: "\(show(.podcasts, podcast).absoluteString)\n\(episode)")
  }
  static func cover(_ item: String, at time: Date?) -> URL {
    make("cover", [item], query: time.map { "at=\(Int($0.timeIntervalSince1970))" })
  }

  /// `nil`: not of a server.
  public static func item(of url: URL) -> (kind: ServerLibrary.Kind, id: String)? {
    guard url.scheme == scheme, let id = url.pathComponents.dropFirst().first else { return nil }
    switch url.host() {
    case "book": return (.books, id)
    case "podcast": return (.podcasts, id)
    default: return nil
    }
  }

  private static func make(_ host: String, _ path: [String], query: String? = nil) -> URL {
    var parts = URLComponents()
    (parts.scheme, parts.host, parts.path, parts.query) = (scheme, host, "/" + path.joined(separator: "/"), query)
    return parts.url!
  }
}

/// A book with its files, as the server has it.
public struct ServerBook: Equatable, Sendable {
  public struct Part: Equatable, Sendable {
    /// Of the file in the folder of the book: what the part is known by.
    public var path: String
    /// `ino`
    public var file: String
    public var title: String
    public var duration: TimeInterval
    public var bytes: Int64?
    public var mimeType: String?

    public init(path: String, file: String, title: String, duration: TimeInterval, bytes: Int64? = nil, mimeType: String? = nil) {
      self.path = path
      self.file = file
      self.title = title
      self.duration = duration
      self.bytes = bytes
      self.mimeType = mimeType
    }
  }

  public var item: ServerItem
  public var summary: String
  public var year: String?
  /// In their order.
  public var parts: [Part]
  /// Of the whole book, from its start.
  public var chapters: [Chapter]

  public init(item: ServerItem, summary: String = "", year: String? = nil, parts: [Part], chapters: [Chapter] = []) {
    self.item = item
    self.summary = summary
    self.year = year
    self.parts = parts
    self.chapters = chapters
  }
}

public struct ServerPodcast: Equatable, Sendable {
  public struct Episode: Equatable, Sendable {
    public var id: String
    /// `ino`
    public var file: String
    public var title: String
    public var publishedAt: Date?
    public var duration: TimeInterval?
    public var bytes: Int64?
    public var mimeType: String?
    /// HTML
    public var notes: String
    public var chapters: [Chapter]

    public init(id: String, file: String, title: String) {
      self.id = id
      self.file = file
      self.title = title
      notes = ""
      chapters = []
    }
  }

  public var item: ServerItem
  public var summary: String
  public var episodes: [Episode]

  public init(item: ServerItem, summary: String = "", episodes: [Episode]) {
    self.item = item
    self.summary = summary
    self.episodes = episodes
  }
}

/// How far the listener is in a book or an episode, as the server knows it.
public struct ServerPlace: Equatable, Sendable {
  public var item: String
  /// Of a podcast.
  public var episode: String?
  /// From the start of the whole book.
  public var position: TimeInterval
  public var duration: TimeInterval
  public var isFinished: Bool
  /// Taken out of «Продолжить» on the server.
  public var isHidden: Bool
  public var updatedAt: Date

  public init(
    item: String, episode: String? = nil, position: TimeInterval, duration: TimeInterval, isFinished: Bool = false, isHidden: Bool = false,
    updatedAt: Date
  ) {
    self.item = item
    self.episode = episode
    self.position = position
    self.duration = duration
    self.isFinished = isFinished
    self.isHidden = isHidden
    self.updatedAt = updatedAt
  }
}

/// One stretch of listening, as the server counts it. It grows while the same thing plays.
public struct ServerSession: Identifiable, Codable, Equatable, Sendable {
  public var id: UUID
  public var item: String
  public var episode: String?
  public var startedAt: Date
  public var updatedAt: Date
  /// Both from the start of the whole book.
  public var from: TimeInterval
  public var position: TimeInterval
  /// Seconds of the clock on the wall that were listened to.
  public var listened: TimeInterval
  public var duration: TimeInterval

  public init(
    id: UUID = UUID(), item: String, episode: String? = nil, startedAt: Date, updatedAt: Date, from: TimeInterval, position: TimeInterval,
    listened: TimeInterval, duration: TimeInterval
  ) {
    self.id = id
    self.item = item
    self.episode = episode
    self.startedAt = startedAt
    self.updatedAt = updatedAt
    self.from = from
    self.position = position
    self.listened = listened
    self.duration = duration
  }
}

public enum ServerError: Error, Equatable, Sendable {
  case offline
  /// Not an address, or nothing answers there.
  case notReached
  /// Something answers, but it is no Audiobookshelf.
  case notAServer
  /// Name or password.
  case wrongLogin
  /// The key is no longer taken: the listener has to log in again.
  case needsLogin
  /// Gone, or not for this listener.
  case notFound
  case failed
}

/// What the rest of the library asks of the server. Throws only `ServerError` and `CancellationError`.
public protocol ServerAsking: Sendable {
  func libraries() async throws -> [ServerLibrary]
  /// All of them.
  func items(of library: ServerLibrary) async throws -> [ServerItem]
  func book(_ id: String) async throws -> ServerBook
  func podcast(_ id: String) async throws -> ServerPodcast
  /// Of the listener, all of them.
  func places() async throws -> [ServerPlace]
  /// Those that the server has taken, also when it knew a later place.
  func send(_ sessions: [ServerSession]) async throws -> Set<UUID>
  func setFinished(_ isFinished: Bool, item: String, episode: String?, duration: TimeInterval) async throws
  /// The key was refused, or is about to run out.
  func renewKey() async throws
}

/// Which server the listener has entered. In the settings of the library; the key is in the Keychain.
public struct ServerSettings: Codable, Equatable, Sendable {
  public var address: URL
  public var userName: String
  /// The key is no longer taken.
  public var needsLogin = false

  public init(address: URL, userName: String) {
    self.address = address
    self.userName = userName
  }
}
