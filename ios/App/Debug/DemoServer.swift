#if DEBUG
  import AudioCore
  import Foundation
  import Library
  import Synchronization

  /// The Audiobookshelf of the demo at `books.example.org`: answers as the real one from `server.json`, made by `scripts/demo.sh`. Its sound
  /// and its covers are in the manifest, as those of the feeds.
  final class DemoServer: Sendable {
    static let host = "books.example.org"
    static let address = URL(string: "https://\(host)")!
    private static let token = "demo"
    /// What `ServerAccount` keeps after a login.
    static let key = #"{"access":"demo","margin":0,"device":"00000000-0000-0000-0000-00000000DE40"}"#

    /// What a listener had done here before.
    struct Past: Decodable, Sendable {
      var opened: [String]
      /// So many parts from the first.
      var heard: [String: Int]
      var queue: [String]
      var stored: [String: [[Double]]]
    }

    let past: Past
    private let libraries: Data
    /// By library, and one by one.
    private let lists: [String: Data]
    private let items: [String: Data]
    /// By item and episode.
    private let progress: Mutex<[String: Data]>

    init(_ folder: URL) throws {
      let file = try Data(contentsOf: folder.appending(path: "server.json"))
      past = try JSONDecoder().decode(Past.self, from: file)
      let all = try JSONSerialization.jsonObject(with: file) as? [String: Any] ?? [:]
      let items = all["items"] as? [[String: Any]] ?? []
      func data(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
      libraries = try data(["libraries": all["libraries"] ?? []])
      lists = try Dictionary(grouping: items) { $0["libraryId"] as? String ?? "" }.mapValues { try data(["results": $0]) }
      self.items = try Dictionary(uniqueKeysWithValues: items.map { ($0["id"] as? String ?? "", try data($0)) })
      progress = Mutex(
        try Dictionary(uniqueKeysWithValues: (all["progress"] as? [[String: Any]] ?? []).map { (Self.key(of: $0), try data($0)) }))
    }

    private static func key(of progress: [String: Any]) -> String {
      "\(progress["libraryItemId"] as? String ?? "") \(progress["episodeId"] as? String ?? "")"
    }

    /// `nil`: not one of its calls, look in the manifest.
    func answer(_ request: RangeRequest) -> (status: Int, body: Data)? {
      let names = request.url.path().split(separator: "/").map(String.init)
      let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
      func say(_ value: Any, _ status: Int = 200) -> (Int, Data) { (status, (try? JSONSerialization.data(withJSONObject: value)) ?? Data()) }
      switch names.first {
      case "status": return say(["app": "audiobookshelf", "serverVersion": "2.39.0", "isInit": true])
      case "logout": return say([:])
      case "login":
        // Any will do that is long enough: a UI test types on whatever keyboard there is.
        guard (body["password"] as? String)?.count ?? 0 >= 4 else { return say(["error": "Invalid username or password"], 401) }
        return say(["user": ["username": body["username"] ?? "", "token": Self.token]])
      default: break
      }
      guard request.headers["Authorization"] == "Bearer \(Self.token)" else { return say(["error": "Unauthorized"], 401) }
      let rest = Array(names.dropFirst())
      switch (rest.first, rest.count) {
      case ("libraries", 1): return (200, libraries)
      case ("libraries", 3): return lists[rest[1]].map { (200, $0) } ?? say(["results": []])
      case ("items", 2): return items[rest[1]].map { (200, $0) } ?? say([:], 404)
      case ("me", 1):
        let all = progress.withLock { $0.values.compactMap { try? JSONSerialization.jsonObject(with: $0) } }
        return say(["mediaProgress": all])
      case ("me", _): return say([:])
      case ("session", _): return say(["results": take(body["sessions"] as? [[String: Any]] ?? [])])
      default: return nil
      }
    }

    private func take(_ sessions: [[String: Any]]) -> [[String: Any]] {
      sessions.map { session in
        let (position, duration) = (session["currentTime"] as? Double ?? 0, session["duration"] as? Double ?? 0)
        let new: [String: Any] = [
          "libraryItemId": session["libraryItemId"] ?? "", "episodeId": session["episodeId"] ?? NSNull(), "currentTime": position, "duration": duration,
          "isFinished": duration - position < 10, "lastUpdate": session["updatedAt"] ?? 0,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: new) { progress.withLock { $0[Self.key(of: new)] = data } }
        return ["id": session["id"] ?? "", "success": true]
      }
    }

    /// What the app would have after the first refresh and some days of use.
    func seed(_ library: Library, _ client: any ServerAsking, store: @Sendable (EpisodeID, URL, [[Double]]) async throws -> Void) async throws {
      let libraries = try await client.libraries()
      try await library.take(libraries)
      for one in libraries { try await library.take(try await client.items(of: one), of: one.id) }
      try await library.take(try await client.places())
      for podcast in try await library.unknownBegunPodcasts() { try await library.take(try await client.podcast(podcast)) }
      for id in past.opened {
        let show = try await library.take(try await client.book(id))
        var parts: [EpisodeItem] = []
        for await rows in library.episodes(of: show) {
          parts = rows
          break
        }
        for part in parts.prefix(past.heard[id] ?? 0) { try await library.setFinished(part.id, true) }
        if past.queue.contains(id), let first = parts.first {
          try await library.enqueue(first.id)
          for await rows in library.queue() {
            if let row = rows.first(where: { $0.showID == show }) { try await library.move(row.id, to: 0) }
            break
          }
        }
        for (number, shares) in Dictionary(grouping: past.stored[id] ?? [], by: { Int($0[0]) }) {
          let part = parts[number - 1].id
          // The sound is in the manifest by its real address.
          guard let url = try await library.currentEpisode(part)?.audioURL else { continue }
          try await store(part, Self.address.appending(path: "api/items/\(id)/file/\(url.lastPathComponent)"), shares.map { Array($0.dropFirst()) })
        }
      }
    }
  }
#endif
