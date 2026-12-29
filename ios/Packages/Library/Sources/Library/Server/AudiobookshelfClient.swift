import AudioCore
import Foundation

/// The calls of Audiobookshelf. It knows neither the address nor the key: both are of `ServerAccount`.
struct AudiobookshelfClient: ServerAsking {
  /// The body of a good answer; throws as `ServerAsking` says.
  let send: @Sendable (RangeRequest) async throws -> Data
  let renew: @Sendable () async throws -> Void
  /// Which phone it is, for the statistics of the server. Says nothing of the listener.
  let device: @Sendable () async -> UUID?

  func libraries() async throws -> [ServerLibrary] {
    try await get(ServerAnswer.Libraries.self, "libraries").libraries.all.compactMap { library in
      ServerLibrary.Kind(library.mediaType).map { ServerLibrary(id: library.id, name: library.name.asName, kind: $0) }
    }
  }

  func items(of library: ServerLibrary) async throws -> [ServerItem] {
    let query = [URLQueryItem(name: "limit", value: "0"), URLQueryItem(name: "minified", value: "1")]
    return try await get(ServerAnswer.Items.self, "libraries", library.id, "items", query: query)
      .results.all.filter(\.isAudible).compactMap { $0.item(in: library.id) }
  }

  func book(_ id: String) async throws -> ServerBook {
    guard let book = try await item(id).book else { throw ServerError.notFound }
    return book
  }

  func podcast(_ id: String) async throws -> ServerPodcast {
    guard let podcast = try await item(id).podcast else { throw ServerError.notFound }
    return podcast
  }

  func places() async throws -> [ServerPlace] { try await get(ServerAnswer.Me.self, "me").mediaProgress.all.compactMap(\.place) }

  func send(_ sessions: [ServerSession]) async throws -> Set<UUID> {
    guard !sessions.isEmpty else { return [] }
    let device = SessionsBody.Device(deviceId: await device()?.uuidString.lowercased())
    let body = SessionsBody(sessions: sessions.map(SessionsBody.Session.init), deviceInfo: device)
    let answer = try await decode(ServerAnswer.Sessions.self, send(call("POST", ["session", "local-all"], body: body)))
    return Set(answer.results.all.filter(\.success).compactMap { UUID(uuidString: $0.id) })
  }

  func setFinished(_ isFinished: Bool, item: String, episode: String?, duration: TimeInterval) async throws {
    // Without a length the server would not know it for an item that was never begun.
    let body = FinishedBody(isFinished: isFinished, duration: duration > 0 ? duration : nil)
    _ = try await send(call("PATCH", ["me", "progress", item] + [episode].compactMap(\.self), body: body))
  }

  func renewKey() async throws { try await renew() }

  // MARK: - Requests

  private func item(_ id: String) async throws -> ServerAnswer.Item {
    try await get(ServerAnswer.Item.self, "items", id, query: [URLQueryItem(name: "expanded", value: "1")])
  }

  private func get<Answer: Decodable>(_ type: Answer.Type, _ path: String..., query: [URLQueryItem] = []) async throws -> Answer {
    try await decode(type, send(call("GET", path, query: query, body: nil as Never?)))
  }

  private func decode<Answer: Decodable>(_ type: Answer.Type, _ data: Data) throws -> Answer {
    do { return try JSONDecoder().decode(type, from: data) } catch { throw ServerError.failed }
  }

  private func call(_ method: String, _ path: [String], query: [URLQueryItem] = [], body: (some Encodable)?) throws -> RangeRequest {
    try RangeRequest(json: ServerURL.api(path, query), method: method, body: body)
  }
}

extension RangeRequest {
  init(json url: URL, method: String = "GET", body: (some Encodable)?) throws {
    self.init(url: url, isWholeBody: true)
    self.method = method
    guard let body else { return }
    guard let data = try? JSONEncoder().encode(body) else { throw ServerError.failed }
    self.body = data
    headers["Content-Type"] = "application/json"
  }
}

extension ServerURL {
  /// `audiobookshelf://api/<path>`: `AppNetwork` makes the real address.
  static func api(_ path: [String], _ query: [URLQueryItem] = []) -> URL {
    var parts = URLComponents()
    (parts.scheme, parts.host, parts.path) = (scheme, "api", "/" + path.joined(separator: "/"))
    if !query.isEmpty { parts.queryItems = query }
    return parts.url!
  }
}

private struct FinishedBody: Encodable {
  var isFinished: Bool
  var duration: Double?
}

private struct SessionsBody: Encodable {
  struct Device: Encodable {
    var deviceId: String?
    var clientName = "kotcast"
    var clientVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    var manufacturer = "Apple"
    var model = "iPhone"
  }

  struct Session: Encodable {
    var id: String
    var libraryItemId: String
    var episodeId: String?
    var mediaType: String
    /// From a file on the phone.
    var playMethod = 3
    var mediaPlayer = "kotcast"
    var duration: Double
    var startTime: Double
    var currentTime: Double
    var timeListening: Double
    var startedAt: Int64
    var updatedAt: Int64

    init(_ session: ServerSession) {
      id = session.id.uuidString.lowercased()
      (libraryItemId, episodeId) = (session.item, session.episode)
      mediaType = session.episode == nil ? "book" : "podcast"
      (duration, startTime, currentTime, timeListening) = (session.duration, session.from, session.position, session.listened)
      (startedAt, updatedAt) = (session.startedAt.milliseconds, session.updatedAt.milliseconds)
    }
  }

  var sessions: [Session]
  var deviceInfo: Device
}
