import AudioCore
import Foundation

/// Where the center gets the audio of an episode from. Replaceable in tests.
@MainActor public protocol EpisodeSupply: AnyObject {
  /// The whole audio on disk; `nil` while something is missing.
  func audio(of id: EpisodeID) async -> (url: URL, mimeType: String?)?
  /// Asks for all of it.
  func load(_ id: EpisodeID)
  /// Not wanted any more.
  func stop(_ id: EpisodeID)
  func state(of id: EpisodeID) -> EpisodeSupplyState
}

public enum EpisodeSupplyState: Equatable, Sendable {
  /// A share, 0...1.
  case loading(Double)
  case waitingForNetwork
  case noSpace
  case gone
  /// Nobody loads it: the listener stopped the download.
  case stopped
}

@MainActor public final class DownloadedEpisodes: EpisodeSupply {
  private let files: EpisodeFiles
  private let downloads: Downloads
  private let hasNetwork: () -> Bool

  public init(files: EpisodeFiles, downloads: Downloads, hasNetwork: @escaping () -> Bool) {
    self.files = files
    self.downloads = downloads
    self.hasNetwork = hasNetwork
  }

  public func audio(of id: EpisodeID) async -> (url: URL, mimeType: String?)? { await files.completeAudio(id) }

  public func load(_ id: EpisodeID) { downloads.load(id) }
  public func stop(_ id: EpisodeID) { downloads.pause(id) }

  public func state(of id: EpisodeID) -> EpisodeSupplyState {
    if downloads.isGone(id) { return .gone }
    if downloads.queue.isFull { return .noSpace }
    return switch downloads.state(of: id, hasNetwork: hasNetwork()) {
    case .complete: .loading(1)
    case .loading(let share): .loading(share)
    case .waiting: .waitingForNetwork
    // Without a network it says the same as after a press.
    case .none, .partly: hasNetwork() ? .stopped : .waitingForNetwork
    }
  }
}
