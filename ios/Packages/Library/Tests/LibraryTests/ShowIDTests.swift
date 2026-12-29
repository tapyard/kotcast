import Foundation
import Testing

@testable import Library

@Test func showIDIsStable() {
  let id = ShowID(feedURL: URL(string: "https://example.com/feed")!)
  #expect(id == ShowID(feedURL: URL(string: "https://example.com/feed")!))
  #expect(id != ShowID(feedURL: URL(string: "https://example.com/other")!))
}
