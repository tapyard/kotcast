import AudioCore
import Foundation
import Testing

@testable import Library

private func list(_ shows: [(String, String, Int)], genre: Int = 1533) -> Data {
  let results = shows.map {
    "{\"collectionName\":\"\($0.0)\",\"feedUrl\":\"\($0.1)\",\"collectionId\":\($0.2),\"genreIds\":[\"\(genre)\",26]}"
  }
  return Data("{\"results\":[\(results.joined(separator: ","))]}".utf8)
}

private let isApple: @Sendable (URL) -> Bool = { $0.host() == "itunes.apple.com" }

private func all(_ stream: AsyncThrowingStream<DirectoryAnswer, any Error>) async throws -> [DirectoryAnswer] {
  var answers: [DirectoryAnswer] = []
  for try await answer in stream { answers.append(answer) }
  return answers
}

struct DirectoriesTests {
  @Test func appleFirstThenWhatOnlyTheOtherOneHas() async throws {
    let bodies = FakeBodies { url in
      isApple(url)
        ? .body(list([("наука", "https://a.example/f", 1), ("Б", "https://b.example/f", 2)]))
        : .body(
          list([("То же", "http://A.example/f/", 0), ("Тот же номер", "https://x.example", 2), ("Своё", "https://c.example", 3)]))
    }
    let answers = try await all(Directories(bodies: bodies).search("наука", country: "KZ"))
    #expect(answers.last?.shows.map(\.title) == ["наука", "Б", "Своё"])
    #expect(answers.last?.isPartial == false)
    #expect(answers.last?.shows[2].genres == [1533, 26])
    #expect(bodies.calls.filter { isApple($0.url) }.allSatisfy { $0.url.absoluteString.contains("country=kz") })
    // A show has just this name: no other variant is asked for.
    #expect(bodies.calls.count == 2)
  }

  @Test func theSameQuestionIsAnsweredFromMemory() async throws {
    let bodies = FakeBodies { _ in .body(list([("наука", "https://a.example/f", 1)])) }
    let directories = Directories(bodies: bodies)
    _ = try await all(directories.search("наука", country: "RU"))
    let count = bodies.calls.count
    #expect(try await all(directories.search("наука ", country: "RU")).last?.shows.count == 1)
    #expect(bodies.calls.count == count)
  }

  @Test(arguments: [true, false]) func oneDirectoryIsDown(apple: Bool) async throws {
    let bodies = FakeBodies { isApple($0) == apple ? .error(.timedOut) : .body(list([("Наука", "https://a.example/f", 1)])) }
    let last = try await all(Directories(bodies: bodies).search("наука", country: "RU")).last
    #expect(last?.shows.map(\.title) == ["Наука"])
    #expect(last?.isPartial == true)
  }

  @Test func aSlowAppleIsNotWaitedForForLong() async throws {
    let bodies = FakeBodies { isApple($0) ? .hang : .body(list([("Наука", "https://a.example/f", 1)])) }
    for try await answer in Directories(bodies: bodies, patience: .milliseconds(50)).search("наука", country: "RU") {
      #expect(answer == DirectoryAnswer(shows: answer.shows, isPartial: false))
      #expect(answer.shows.count == 1)
      return
    }
    Issue.record("no answer")
  }

  @Test(arguments: [(BodyError.offline, DirectoryError.offline), (.timedOut, .failed)])
  func bothAreDown(error: BodyError, expected: DirectoryError) async {
    let directories = Directories(bodies: FakeBodies { _ in .error(error) })
    await #expect(throws: expected) { try await all(directories.search("наука", country: "RU")) }
  }

  @Test func thePopularOnesInTheirOrder() async throws {
    let bodies = FakeBodies { url in
      if url.path().contains("toppodcasts") {
        #expect(url.absoluteString == "https://itunes.apple.com/kz/rss/toppodcasts/limit=200/genre=1533/json")
        let entries = [7, 8, 9].map { "{\"id\":{\"attributes\":{\"im:id\":\"\($0)\"}}}" }.joined(separator: ",")
        return .body(Data("{\"feed\":{\"entry\":[\(entries)]}}".utf8))
      }
      // The other order, and one without a feed.
      return .body(list([("Девять", "https://9.example", 9), ("Семь", "https://7.example", 7)]))
    }
    let directories = Directories(bodies: bodies)
    #expect(try await directories.popular(country: "KZ", genre: 1533).map(\.title) == ["Семь", "Девять"])
    _ = try await directories.popular(country: "KZ", genre: 1533)
    #expect(bodies.calls.count == 2)
  }

  @Test func aCountryWithoutPopularShowsOrWithOne() async throws {
    let none = FakeBodies { _ in .body(Data(#"{"feed":{"title":{}}}"#.utf8)) }
    #expect(try await Directories(bodies: none).popular(country: "RU", genre: nil).isEmpty)
    let one = FakeBodies { url in
      .body(
        url.path().contains("toppodcasts")
          ? Data(#"{"feed":{"entry":{"id":{"attributes":{"im:id":"7"}}}}}"#.utf8) : list([("Семь", "https://7.example", 7)]))
    }
    #expect(try await Directories(bodies: one).popular(country: "RU", genre: nil).count == 1)
  }

  @Test func countries() {
    #expect(DirectoryCountry.all.count == 175)
    #expect(DirectoryCountry.matching("америка").map(\.id) == ["US"])
    #expect(DirectoryCountry.matching("Казах").map(\.name) == ["Казахстан"])
    #expect(DirectoryCountry.standard("DE") == "DE")
    #expect(DirectoryCountry.standard("AQ") == "RU")
    #expect(Genre.names(of: [1533, 26, 1543]) == ["Наука"])
  }

  /// `KOTCAST_LIVE=1`
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KOTCAST_LIVE"] == "1"))
  func theLiveDirectories() async throws {
    let directories = Directories(bodies: LiveBodies())
    for query in ["история", "наука", "radio-t"] {
      let answers = try await all(directories.search(query, country: "RU"))
      print("LIVE \(query): \(answers.map(\.shows.count)), \(answers.last!.shows.prefix(3).map(\.title))")
      #expect(answers.last?.isPartial == false)
    }
    for genre in [nil, 1533] {
      let shows = try await directories.popular(country: "RU", genre: genre)
      print("LIVE popular \(genre ?? 0): \(shows.count), \(shows.prefix(3).map(\.title))")
      #expect(shows.count > 100)
    }
  }
}
