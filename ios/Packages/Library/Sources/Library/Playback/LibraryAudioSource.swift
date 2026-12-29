import AudioCore
import Foundation

/// The address of the audio as the library knows it now: a feed may move it while the episode is open.
public struct LibraryAudioSource: AudioSource {
  public struct Unknown: Error {}

  public let id: EpisodeID
  private let library: Library
  private let refresher: FeedUpdates

  public init(id: EpisodeID, library: Library, refresher: FeedUpdates) {
    self.id = id
    self.library = library
    self.refresher = refresher
  }

  public func url(refresh: Bool) async throws -> URL {
    guard var episode = try await library.currentEpisode(id) else { throw Unknown() }
    if refresh {
      // First the key to the server of the listener. Without one there is no address: the fetcher waits and asks again, and the episode is
      // not taken for one that is gone.
      if episode.audioURL.scheme == ServerURL.scheme { try await refresher.renewKey() }
      // An episode that is gone for good is asked for every 30 s.
      _ = await refresher.refresh(episode.showID, unlessYoungerThan: 10 * 60)
      episode = try await library.currentEpisode(id) ?? episode
    }
    return episode.audioURL
  }
}
