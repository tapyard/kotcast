import AudioCore
import Foundation
import Testing

@testable import Library

struct FeedLoaderTests {
  @Test func outcomesAreToldApart() async {
    let bodies = FakeBodies([
      "https://a/feed": .body(fixture("radio-t.xml"), etag: "v2"),
      "https://b/feed": .notModified,
      "https://c/feed": .body(fixture("radio-t-page.html")),
      "https://d/feed": .error(.offline),
    ])
    let requests = ["a", "b", "c", "d", "e"].map {
      FeedRequest(url: link("https://\($0)/feed"), validator: BodyValidator(etag: "v1"), isArchive: $0 == "e")
    }
    var outcomes: [URL: FeedOutcome] = [:]
    for await result in FeedLoader(bodies: bodies).refresh(requests) { outcomes[result.request.url] = result.outcome }
    guard case .loaded(let loaded) = outcomes[requests[0].url] else {
      Issue.record("\(String(describing: outcomes[requests[0].url]))")
      return
    }
    #expect(loaded.feed.title == "Радио-Т")
    #expect(loaded.validator == BodyValidator(etag: "v2"))
    #expect(outcomes[requests[1].url] == .notModified)
    #expect(outcomes[requests[2].url] == .failed(.notAFeed))
    #expect(outcomes[requests[3].url] == .failed(.load(.offline)))
    #expect(outcomes[requests[4].url] == .failed(.load(.status(404))))
    #expect(bodies.calls.allSatisfy { $0.validator == BodyValidator(etag: "v1") })
    #expect(bodies.calls.filter { $0.kind == .archive }.map(\.url) == [requests[4].url])
    #expect(bodies.calls.filter { $0.kind == .feed }.count == 4)
  }

  @Test func atMostThreeAtATime() async {
    let bodies = FakeBodies(delay: .milliseconds(20)) { _ in .notModified }
    let requests = (0..<10).map { FeedRequest(url: link("https://example.com/\($0)")) }
    var count = 0
    for await _ in FeedLoader(bodies: bodies).refresh(requests) { count += 1 }
    #expect(count == 10)
    #expect(bodies.peak == 3)
  }

  @Test func oneThatHangsDoesNotHoldTheOthersAndEndsWithTheReader() async {
    let bodies = FakeBodies { $0.path() == "/0" ? .hang : .notModified }
    let requests = (0..<8).map { FeedRequest(url: link("https://example.com/\($0)")) }
    let reader = Task {
      var seen = 0
      for await result in FeedLoader(bodies: bodies).refresh(requests) {
        #expect(result.outcome == .notModified)
        seen += 1
        if seen == 7 { break }
      }
      return seen
    }
    #expect(await reader.value == 7)
  }
}
