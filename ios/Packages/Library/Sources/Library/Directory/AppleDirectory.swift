import AudioCore
import Foundation

/// The directory of Apple Podcasts. Apple allows about twenty requests a minute, so a search should wait for the
/// typing to stop.
public struct AppleDirectory: Sendable {
  private let bodies: any BodyLoading
  private let memory = DirectoryMemory()

  public init(bodies: any BodyLoading) {
    self.bodies = bodies
  }

  /// The query as typed; its other variants only when its answer has not brought what was asked for. One of those that fails
  /// spoils nothing.
  public func search(_ query: String, country: String = "RU") async throws -> [DirectoryShow] {
    let variants = SearchVariants.of(query)
    guard let typed = variants.first else { return [] }
    var answers = [try await result(typed, country)]
    if !isEnough(answers[0], for: typed), await memory.recentCount + variants.count - 1 <= 18 {
      answers += try await withThrowingTaskGroup(of: (Int, Result<[DirectoryShow], DirectoryError>).self) { group in
        for (index, variant) in variants.enumerated().dropFirst() {
          group.addTask { (index, try await result(variant, country)) }
        }
        var answers: [Int: Result<[DirectoryShow], DirectoryError>] = [:]
        for try await (index, answer) in group { answers[index] = answer }
        return variants.indices.dropFirst().map { answers[$0]! }
      }
    }
    if !answers.contains(where: { (try? $0.get()) != nil }) {
      throw answers.allSatisfy { $0 == .failure(.offline) } ? DirectoryError.offline : .failed
    }
    return merged(answers.map { (try? $0.get()) ?? [] }, variants: variants)
  }

  /// The most popular shows of a country, all or of one genre. The list of Apple has no feeds, so they are asked for at once.
  public func popular(country: String, genre: Int?) async throws -> [DirectoryShow] {
    let part = genre.map { "/genre=\($0)" } ?? ""
    let url = URL(string: "https://itunes.apple.com/\(country.lowercased())/rss/toppodcasts/limit=200\(part)/json")!
    if let known = await memory.answer(for: url) { return known }
    let chart: Chart = try await bodies.json(at: url, memory)
    let ids = chart.ids
    guard !ids.isEmpty else { return [] }
    let found = try await ask("lookup", [("id", ids.map(String.init).joined(separator: ",")), ("entity", "podcast")], country)
    let shows = Dictionary(found.compactMap { show in show.appleID.map { ($0, show) } }, uniquingKeysWith: { first, _ in first })
    let popular = ids.compactMap { shows[$0] }
    await memory.keep(popular, for: url)
    return popular
  }

  /// The feed behind an Apple Podcasts link; `nil` when the directory has none for this number.
  public func lookup(id: Int, country: String = "ru") async throws -> DirectoryShow? {
    try await ask("lookup", [("id", String(id)), ("entity", "podcast")], country).first
  }

  private func result(_ variant: String, _ country: String) async throws -> Result<[DirectoryShow], DirectoryError> {
    do {
      return .success(try await ask("search", [("term", variant), ("limit", "50")], country))
    } catch let error as DirectoryError {
      return .failure(error)
    }
  }

  /// A show has just this name, or five have these words in theirs. Apple that is silent or refuses is not asked more.
  private func isEnough(_ answer: Result<[DirectoryShow], DirectoryError>, for typed: String) -> Bool {
    guard case .success(let shows) = answer else { return true }
    let words = SearchVariants.withoutPunctuation(typed)
    let titles = shows.map { SearchVariants.withoutPunctuation($0.title.lowercased()) }
    return titles.contains(words) || titles.count { " \($0) ".contains(" \(words) ") } >= 5
  }

  /// In the order of the best variant that found a show. A show named as asked, which the query as typed did not
  /// find, goes first.
  private func merged(_ answers: [[DirectoryShow]], variants: [String]) -> [DirectoryShow] {
    let names = Set(variants.map(SearchVariants.withoutPunctuation))
    let typed = Set((answers.first ?? []).map { FeedAddress.key($0.feedURL) })
    var best: [String: (show: DirectoryShow, place: (Int, Int, Int))] = [:]
    for (variant, shows) in answers.enumerated() {
      for (rank, show) in shows.enumerated() {
        let key = FeedAddress.key(show.feedURL)
        let isNamed = names.contains(SearchVariants.withoutPunctuation(show.title.lowercased()))
        let place = (isNamed && !typed.contains(key) ? 0 : 1, variant, rank)
        if best[key].map({ place < $0.place }) ?? true { best[key] = (show, place) }
      }
    }
    return KnownFeeds.withoutArchives(best.values.sorted { $0.place < $1.place }.map(\.show))
  }

  private func ask(_ method: String, _ parameters: [(String, String)], _ country: String) async throws -> [DirectoryShow] {
    let query = (parameters + [("media", "podcast"), ("country", country.lowercased())])
      .map { "\($0)=\($1.inQuery)" }.joined(separator: "&")
    return try await bodies.shows(at: URL(string: "https://itunes.apple.com/\(method)?\(query)")!, memory)
  }

  /// The feed of the most popular shows, turned into JSON by Apple: one entry is not in a list.
  private struct Chart: Decodable {
    var feed: Feed
    var ids: [Int] { (feed.entry?.all ?? []).compactMap { Int($0.id.attributes.number) } }

    struct Feed: Decodable { var entry: Entries? }
    struct Entries: Decodable {
      var all: [Entry]
      init(from decoder: any Decoder) throws {
        all = try (try? [Entry](from: decoder)) ?? [Entry(from: decoder)]
      }
    }
    struct Entry: Decodable { var id: ID }
    struct ID: Decodable { var attributes: Attributes }
    struct Attributes: Decodable {
      var number: String
      enum CodingKeys: String, CodingKey { case number = "im:id" }
    }
  }
}
