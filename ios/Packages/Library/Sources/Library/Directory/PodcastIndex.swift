import AudioCore
import Foundation

/// The open directory. Without a key it can only search, and it knows no countries.
struct PodcastIndex: Sendable {
  private let bodies: any BodyLoading
  private let memory = DirectoryMemory()

  init(bodies: any BodyLoading) { self.bodies = bodies }

  /// The words as typed and, when those find nothing, the other ways to write them.
  func search(_ query: String) async throws -> [DirectoryShow] {
    for variant in SearchVariants.of(query).prefix(3) {
      let url = URL(string: "https://api.podcastindex.org/search?term=\(variant.inQuery)")!
      let shows = try await bodies.shows(at: url, memory)
      if !shows.isEmpty { return shows }
    }
    return []
  }
}
