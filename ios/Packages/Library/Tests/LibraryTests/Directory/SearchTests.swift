import AudioCore
import Foundation
import Testing

@testable import Library

private func answer(_ shows: [(String, String)]) -> Data {
  let results = shows.map { "{\"collectionName\":\"\($0.0)\",\"feedUrl\":\"\($0.1)\"}" }
  return Data("{\"resultCount\":\(results.count),\"results\":[\(results.joined(separator: ","))]}".utf8)
}

private func term(of url: URL) -> String {
  URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "term" }!.value!
}

struct SearchTests {
  @Test func variantsOfTheTableOfTheSpec() throws {
    let cases = try contract("search.json", as: [SearchCase].self)
    #expect(cases.count == 6)
    for entry in cases {
      #expect(SearchVariants.of(entry.query) == entry.variants, "\(entry.query)")
    }
  }

  @Test func theWrongLayoutIsUndone() {
    #expect(SearchVariants.of("hflbj-n").contains("радио-т"))
    #expect(SearchVariants.of("яфмекфсфые").contains("zavtracast"))
    #expect(SearchVariants.of("  Радио   Т ") == ["радио т", "radio t"])
    #expect(SearchVariants.of("  ") == [])
    #expect(SearchVariants.of("!!!") == ["!!!"])
  }

  @Test func theAskedShowComesFirstAndOnceFromAllVariants() async throws {
    let bodies = FakeBodies { url in
      switch term(of: url) {
      case "radio-t": .body(answer([("Radio T-Rock", "https://rock.example/feed")]))
      case "radio t":
        .body(
          answer([
            ("Radio T-Rock", "https://rock.example/feed/"), ("Радио-Т Архивы", "https://radio-t.com/podcast-archives.rss"),
            ("Радио-Т", "https://feeds.feedburner.com/Radio-t"),
          ]))
      case "радио т": .body(answer([("Радио-Т", "http://feeds.feedburner.com/Radio-t")]))
      default: .error(.timedOut)
      }
    }
    let shows = try await AppleDirectory(bodies: bodies).search("radio-t")
    #expect(shows.map(\.title) == ["Радио-Т", "Radio T-Rock"])
    #expect(bodies.calls.allSatisfy { $0.kind == .search && $0.url.absoluteString.contains("country=ru") })
    #expect(bodies.calls.allSatisfy { $0.url.absoluteString.contains("media=podcast") })
    #expect(Set(bodies.calls.map { term(of: $0.url) }) == Set(SearchVariants.of("radio-t")))
  }

  @Test func theOrderOfTheBestVariantAndNoNamesakeAboveWhatWasAsked() async throws {
    let bodies = FakeBodies { url in
      switch term(of: url) {
      case "lex fridman":
        .body(
          answer([("Lex Fridman Podcast", "https://a.example"), ("Other", "https://b.example"),
            ("Lex Fridman", "https://c.example")]))
      default: .body(answer([("Junk", "https://d.example"), ("Other", "https://b.example")]))
      }
    }
    let shows = try await AppleDirectory(bodies: bodies).search("lex fridman")
    #expect(shows.map(\.title) == ["Lex Fridman Podcast", "Other", "Lex Fridman"])
  }

  @Test func aRealAnswerOfTheDirectory() async throws {
    let bodies = FakeBodies { _ in .body(fixture("apple-search.json")) }
    let shows = try await AppleDirectory(bodies: bodies).search("радио т")
    #expect(shows.map(\.title) == ["Радио-Т", "Radio T-Rock: Voces del Entretenimiento"])
    #expect(shows[0].feedURL == link("https://feeds.feedburner.com/Radio-t"))
    #expect(shows[0].artworkURL?.lastPathComponent == "600x600bb.jpg")
    #expect(shows[0].author == "Ведущие")
  }

  @Test func aPlusAndAnAmpersandStayInTheQuery() async throws {
    let bodies = FakeBodies { _ in .body(answer([])) }
    _ = try await AppleDirectory(bodies: bodies).search("c++ & co")
    let first = bodies.calls.map(\.url.absoluteString).filter { $0.contains("term=c%2B%2B%20%26%20co&") }
    #expect(first.count == 1)
  }

  @Test(arguments: [
    ([BodyError.offline, .offline], DirectoryError.offline), ([.timedOut, .offline], .failed),
    ([.status(503), .status(503)], .failed),
  ])
  func whenAllFail(errors: [BodyError], expected: DirectoryError) async {
    // "радио т" has two variants.
    let bodies = FakeBodies { .error(term(of: $0) == "радио т" ? errors[0] : errors[1]) }
    await #expect(throws: expected) { try await AppleDirectory(bodies: bodies).search("радио т") }
  }

  @Test func anAnswerThatIsNotOneIsAFailure() async {
    let bodies = FakeBodies { _ in .body(Data("<html>".utf8)) }
    await #expect(throws: DirectoryError.failed) { try await AppleDirectory(bodies: bodies).search("x") }
  }

  @Test func resultsWithoutAFeedOrOfAnotherShapeAreLeftOut() async throws {
    let json = """
      {"results":[{"collectionName":"a"},{"collectionName":1},{"collectionName":"b","feedUrl":"file:///x"},
      {"collectionName":"c","feedUrl":"https://c.example/f","artworkUrl100":"https://c.example/100.jpg"}]}
      """
    let bodies = FakeBodies { _ in .body(Data(json.utf8)) }
    let shows = try await AppleDirectory(bodies: bodies).search("c")
    #expect(shows.map(\.title) == ["c"])
    #expect(shows[0].artworkURL == link("https://c.example/100.jpg"))
  }

  @Test func theAppHasTheArchivesOfTheContract() throws {
    #expect(try contract("archives.json", as: [KnownFeeds.Group].self) == KnownFeeds.groups)
    let archive = link("https://radio-t.com/podcast-archives.rss")
    #expect(KnownFeeds.group(of: link("http://Feeds.Feedburner.com/Radio-t/"))?.archive == archive)
    #expect(KnownFeeds.group(of: link("https://example.com/feed")) == nil)
  }

  /// The live directory, on demand: `KOTCAST_LIVE=1`. It goes over `URLSession` of this Mac, not the app's transport.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["KOTCAST_LIVE"] == "1"))
  func theTableAgainstTheLiveDirectory() async throws {
    let directory = AppleDirectory(bodies: LiveBodies())
    for entry in try contract("search.json", as: [SearchCase].self) {
      let shows = try await directory.search(entry.query)
      let place = shows.firstIndex { $0.title.contains(entry.expect) }
      print("LIVE \(entry.query): place \(place.map { String($0 + 1) } ?? "none") of \(shows.count), \(shows.prefix(3).map(\.title))")
      #expect(place != nil && place! < 3, "\(entry.query)")
    }
  }
}

struct LiveBodies: BodyLoading {
  func load(_ url: URL, as kind: BodyKind, validator: BodyValidator?) async throws -> Body {
    let (data, response) = try await URLSession.shared.data(from: url)
    let status = (response as! HTTPURLResponse).statusCode
    guard status == 200 else { throw BodyError.status(status) }
    return Body(data: data, finalURL: url)
  }
}
