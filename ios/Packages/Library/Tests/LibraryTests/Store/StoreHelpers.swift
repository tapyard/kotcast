import AudioCore
import Foundation
import Synchronization

@testable import Library

func url(_ string: String) -> URL { URL(string: string)! }

let mainURL = url("https://example.com/feed")

/// A library in a folder of its own, removed with it.
final class TestLibrary: Sendable {
  let directory = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID().uuidString)/Kotcast")
  let library: Library
  let statements: Statements
  let clock = ManualClock()

  init() throws {
    let statements = Statements()
    self.statements = statements
    library = try Library(
      directory: directory, onStatement: { statements.add($0) }, now: { [clock] in clock.now })
  }

  deinit { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
}

final class Statements: Sendable {
  private let all = Mutex<[String]>([])
  func add(_ sql: String) { all.withLock { $0.append(sql) } }
  func clear() { all.withLock { $0 = [] } }
  func containing(_ text: String) -> [String] { all.withLock { $0.filter { $0.contains(text) } } }
}

final class ManualClock: Sendable {
  private let instant = Mutex(ContinuousClock.now)
  var now: ContinuousClock.Instant { instant.withLock { $0 } }
  func advance(by duration: Duration) { instant.withLock { $0 += duration } }
}

extension AsyncStream where Element: Sendable {
  /// The value there is now.
  var current: Element {
    get async { await first { _ in true }! }
  }
}

func item(_ number: Int, audio: String? = nil, day: Int? = nil) -> ParsedEpisode {
  var episode = ParsedEpisode(title: "Выпуск \(number)", audioURL: url(audio ?? "https://cdn.example.com/\(number).mp3"))
  episode.guid = "guid-\(number)"
  episode.publishedAt = Date(timeIntervalSinceReferenceDate: Double(day ?? number) * 86400)
  return episode
}

func feed(_ episodes: [ParsedEpisode]) -> ParsedFeed { feed("Подкаст", episodes) }

func feed(_ title: String, _ episodes: [ParsedEpisode]) -> ParsedFeed {
  var feed = ParsedFeed()
  feed.title = title
  feed.episodes = episodes
  return feed
}

func episodeID(_ number: Int, _ first: URL = mainURL) -> EpisodeID {
  EpisodeID(hashing: "\(first.absoluteString)\nguid-\(number)")
}
