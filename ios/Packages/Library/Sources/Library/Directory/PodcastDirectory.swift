import AudioCore
import Foundation

/// A podcast as a directory lists it.
public struct DirectoryShow: Hashable, Sendable {
  public var title: String
  public var author: String
  public var feedURL: URL
  /// 600 px.
  public var artworkURL: URL?
  /// Its number in Apple Podcasts.
  public var appleID: Int?
  /// `Genre.id`, also of parts of a genre.
  public var genres: [Int]

  public init(
    title: String, author: String, feedURL: URL, artworkURL: URL? = nil, appleID: Int? = nil, genres: [Int] = []
  ) {
    self.title = title
    self.author = author
    self.feedURL = feedURL
    self.artworkURL = artworkURL
    self.appleID = appleID
    self.genres = genres
  }
}

/// What both directories found so far.
public struct DirectoryAnswer: Equatable, Sendable {
  public var shows: [DirectoryShow] = []
  /// One directory has not answered: «Один из каталогов недоступен».
  public var isPartial = false

  public init(shows: [DirectoryShow] = [], isPartial: Bool = false) {
    self.shows = shows
    self.isPartial = isPartial
  }
}

public enum DirectoryError: Error, Equatable, Sendable { case offline, failed }

/// Fails only with `DirectoryError` and `CancellationError`.
public protocol PodcastDirectory: Sendable {
  /// The answer grows: the first directory that answers does not wait long for the other.
  func search(_ query: String, country: String) -> AsyncThrowingStream<DirectoryAnswer, any Error>
  /// The most popular shows of a country, at most 200; `genre`: `Genre.id`.
  func popular(country: String, genre: Int?) async throws -> [DirectoryShow]
}

/// Apple Podcasts and Podcast Index as one. Answers are kept for an hour.
public final class Directories: PodcastDirectory {
  private let apple: AppleDirectory
  private let index: PodcastIndex
  /// How long what Podcast Index found waits for the answer of Apple, which stands above it.
  private let patience: Duration

  public init(bodies: any BodyLoading) {
    (apple, index, patience) = (AppleDirectory(bodies: bodies), PodcastIndex(bodies: bodies), .seconds(3))
  }

  init(bodies: any BodyLoading, patience: Duration) {
    (apple, index, self.patience) = (AppleDirectory(bodies: bodies), PodcastIndex(bodies: bodies), patience)
  }

  public func popular(country: String, genre: Int?) async throws -> [DirectoryShow] {
    try await apple.popular(country: country, genre: genre)
  }

  private enum Event: Sendable {
    case apple(Result<[DirectoryShow], any Error>)
    case index(Result<[DirectoryShow], any Error>)
    case patienceIsOver
  }

  public func search(_ query: String, country: String) -> AsyncThrowingStream<DirectoryAnswer, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        await withTaskGroup(of: Event.self) { group in
          group.addTask { [apple] in .apple(await Self.result { try await apple.search(query, country: country) }) }
          group.addTask { [index] in .index(await Self.result { try await index.search(query) }) }
          group.addTask { [patience] in
            try? await Task.sleep(for: patience)
            return .patienceIsOver
          }
          var (fromApple, fromIndex): (Result<[DirectoryShow], any Error>?, Result<[DirectoryShow], any Error>?)
          var isPatient = true
          for await event in group {
            switch event {
            case .apple(let result): fromApple = result
            case .index(let result): fromIndex = result
            case .patienceIsOver: isPatient = false
            }
            if Task.isCancelled { break }
            let found = [fromApple, fromIndex].map { (try? $0?.get()) ?? [] }
            let failures = [fromApple, fromIndex].compactMap { $0.flatMap(Self.error) }
            let isComplete = fromApple != nil && fromIndex != nil
            if failures.count == 2 {
              let isOffline = failures.allSatisfy { $0 as? DirectoryError == .offline }
              continuation.finish(throwing: isOffline ? DirectoryError.offline : .failed)
            } else if isComplete || !found[0].isEmpty || !isPatient && !found[1].isEmpty {
              continuation.yield(DirectoryAnswer(shows: Self.merged(found[0], found[1]), isPartial: !failures.isEmpty))
            }
            if isComplete { break }
          }
          group.cancelAll()
        }
        continuation.finish(throwing: Task.isCancelled ? CancellationError() : nil)
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private static func result(_ work: () async throws -> [DirectoryShow]) async -> Result<[DirectoryShow], any Error> {
    do { return .success(try await work()) } catch { return .failure(error) }
  }

  private static func error(_ result: Result<[DirectoryShow], any Error>) -> (any Error)? {
    if case .failure(let error) = result { error } else { nil }
  }

  /// Those of Apple in their order, then what only the other one has. The same show: the same address or number.
  static func merged(_ first: [DirectoryShow], _ second: [DirectoryShow]) -> [DirectoryShow] {
    var addresses: Set<String> = []
    var numbers: Set<Int> = []
    var shows: [DirectoryShow] = []
    for show in first + second {
      let key = FeedAddress.key(show.feedURL)
      let isKnown = addresses.contains(key) || show.appleID.map(numbers.contains) == true
      addresses.insert(key)
      if let id = show.appleID { numbers.insert(id) }
      if !isKnown { shows.append(show) }
    }
    return KnownFeeds.withoutArchives(shows)
  }
}

extension KnownFeeds {
  /// The archive of a show that is in the list is not a second show.
  static func withoutArchives(_ shows: [DirectoryShow]) -> [DirectoryShow] {
    let keys = Set(shows.map { FeedAddress.key($0.feedURL) })
    let hidden = Set(
      groups.compactMap { group in
        group.feeds.contains { keys.contains(FeedAddress.key($0)) } ? group.archive.map { FeedAddress.key($0) } : nil
      })
    return shows.filter { !hidden.contains(FeedAddress.key($0.feedURL)) }
  }
}

/// A list of shows as Apple writes it; Podcast Index answers in the same form.
struct DirectoryList: Decodable {
  private var results: [Lenient]
  var shows: [DirectoryShow] { results.compactMap(\.value?.show) }

  /// A result of an unexpected shape is left out, the others stay.
  private struct Lenient: Decodable {
    var value: Entry?

    init(from decoder: any Decoder) throws {
      value = try? Entry(from: decoder)
    }
  }

  /// Apple writes the numbers of genres as text, Podcast Index as numbers.
  private struct Number: Decodable {
    var value: Int?

    init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()
      value = (try? container.decode(Int.self)) ?? (try? container.decode(String.self)).flatMap(Int.init)
    }
  }

  private struct Entry: Decodable {
    var collectionName: String
    var collectionId: Number?
    var artistName: String?
    var feedUrl: String?
    var artworkUrl600: String?
    var artworkUrl100: String?
    var genreIds: [Number]?

    var show: DirectoryShow? {
      guard let feedUrl, let feed = URL(string: feedUrl), feed.scheme == "http" || feed.scheme == "https",
        feed.host() != nil
      else { return nil }
      return DirectoryShow(
        title: collectionName, author: artistName ?? "", feedURL: feed,
        artworkURL: (artworkUrl600 ?? artworkUrl100).flatMap { URL(string: $0) },
        appleID: collectionId?.value.flatMap { $0 > 0 ? $0 : nil }, genres: (genreIds ?? []).compactMap(\.value))
    }
  }
}

/// Answers of a directory by their address, for an hour.
actor DirectoryMemory {
  private var answers: [URL: (shows: [DirectoryShow], at: ContinuousClock.Instant)] = [:]
  private var asked: [ContinuousClock.Instant] = []

  func answer(for url: URL) -> [DirectoryShow]? {
    guard let answer = answers[url], answer.at.duration(to: .now) < .seconds(3600) else { return nil }
    return answer.shows
  }

  func keep(_ shows: [DirectoryShow], for url: URL) {
    if answers.count >= 100, let oldest = answers.min(by: { $0.value.at < $1.value.at }) { answers[oldest.key] = nil }
    answers[url] = (shows, .now)
  }

  func isAsked() { asked.append(.now) }

  /// Requests in the last minute.
  var recentCount: Int {
    asked.removeAll { $0.duration(to: .now) > .seconds(60) }
    return asked.count
  }
}

extension BodyLoading {
  /// One list of a directory, from the memory if it is there.
  func shows(at url: URL, _ memory: DirectoryMemory) async throws -> [DirectoryShow] {
    if let known = await memory.answer(for: url) { return known }
    let list: DirectoryList = try await json(at: url, memory)
    await memory.keep(list.shows, for: url)
    return list.shows
  }

  func json<Value: Decodable>(at url: URL, _ memory: DirectoryMemory) async throws -> Value {
    await memory.isAsked()
    do {
      return try JSONDecoder().decode(Value.self, from: try await load(url, as: .search).data)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw error as? BodyError == .offline ? DirectoryError.offline : .failed
    }
  }
}

extension String {
  /// As the value of a query.
  var inQuery: String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
  }
}
