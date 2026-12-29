import AudioCore
import Foundation

/// Loads new episodes by themselves and takes finished ones away. Asked at the start of the app, after every refresh and when a rule
/// changes; it has no clock of its own.
@MainActor public final class AutoDownloads {
  private let library: Library
  private let files: EpisodeFiles
  private let downloads: Downloads
  /// «Автозагрузка» in the settings. Finished episodes go all the same.
  public var isOn = true
  private var running: Task<Void, Never>?
  private var isAskedAgain = false
  /// Notes in the order they were made.
  private var notes: Task<Void, Never>?
  private let log = Log("auto")

  public init(library: Library, files: EpisodeFiles, downloads: Downloads) {
    self.library = library
    self.files = files
    self.downloads = downloads
    downloads.onWanted = { [unowned self] id in note { try await library.markWanted(id) } }
    downloads.onCleared = { [unowned self] ids, byHand in note { try await library.markCleared(ids, byHand: byHand) } }
    downloads.onAsked = { [unowned self] id in note { try await library.markAsked(id) } }
  }

  private func note(_ write: @escaping @Sendable () async throws -> Void) {
    let before = notes
    notes = Task {
      await before?.value
      try? await write()
    }
  }

  /// Returns when what is wanted is known and given to `Downloads`.
  public func update() async {
    if let running {
      isAskedAgain = true
      return await running.value
    }
    let task = Task {
      repeat {
        isAskedAgain = false
        await look()
      } while isAskedAgain
      running = nil
    }
    running = task
    await task.value
  }

  private func look() async {
    await notes?.value
    do {
      let stored = await files.stored()
      // The one in the player stays, also before it is opened.
      let old = try await library.finishedLongAgo(among: Set(stored.keys)).filter { $0 != downloads.shown }
      if !old.isEmpty {
        log.info("\(old.count) finished episodes go")
        downloads.delete(old, byHand: false)
        await notes?.value
      }
      let complete = Set(stored.filter(\.value.isComplete).keys).subtracting(old)
      let followed = try await library.followedForAutoDownload(complete: complete)
      // Begun before the app ended: they go on, though the picker might not choose them again.
      let partial = Set(stored.filter { !$0.value.isComplete }.keys).subtracting(old)
      let started = isOn ? try await library.startedByItself(among: partial) : []
      let picked = isOn ? started + AutoDownloadPicker.pick(followed).filter { !started.contains($0) } : []
      let new = picked.filter { !downloads.queue.wishes.contains($0) }
      try await library.markAutomatic(new)
      if !new.isEmpty { log.info("\(new.count) new episodes to load") }
      downloads.loadByItself(new)
      downloads.lookAhead(followed.compactMap(\.episodes.first?.id))
    } catch { log.error("cannot look for new episodes: \(String(describing: error), privacy: .public)") }
  }
}
