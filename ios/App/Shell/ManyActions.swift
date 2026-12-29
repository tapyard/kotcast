import AudioCore
import DesignSystem
import Foundation
import Library

/// «Загрузить выпуски»: many of a podcast at once, also the old ones.
extension AppModel {
  enum Room: Equatable {
    case fits
    /// The phone has only so much for them.
    case phone(Int64)
    /// «Лимит кэша» is less than they need.
    case limit
  }

  /// Of these the player or the queue still has something to load.
  func waiting(of episodes: [EpisodeItem]) -> [EpisodeID] {
    let bulk = Set(downloads.queue.bulk)
    return episodes.map(\.id).filter(bulk.contains)
  }

  /// Whether they have room beside what is there and what was asked for before.
  func room(for many: ManyEpisodes) async -> Room {
    let ids = Set(many.episodes.map(\.id))
    let before = Set(downloads.queue.bulk).subtracting(ids)
    let facts = (try? await library.audioFacts(before)) ?? [:]
    let others = before.reduce(Int64(0)) { $0 + max(0, (facts[$1]?.expectedBytes ?? 0) - (downloads.stored[$1]?.bytes ?? 0)) }
    let free = max(0, StorageKeeper.freeOnPhone() - StorageKeeper.keptFree - others)
    guard many.bytes <= free else { return .phone(free) }
    return await mayBeSaved(ids) ? .fits : .limit
  }

  func loadMany(_ episodes: [EpisodeItem]) async {
    let ids = episodes.map(\.id)
    guard await startMany(ids) else { return }
    let count = Format.plural(ids.count, "выпуск", "выпуска", "выпусков", english: "episode")
    router.toast = downloads.mayLoadMany ? String(localized: "Загружаем \(count)") : String(localized: "Загрузим по Wi-Fi: \(count)")
  }

  /// They load over Wi-Fi, also after another start of the app.
  func startMany(_ ids: [EpisodeID]) async -> Bool {
    guard !ids.isEmpty, (try? await library.markMany(ids)) != nil else { return false }
    downloads.loadMany(ids)
    return true
  }

  func stopMany(_ ids: [EpisodeID]) {
    downloads.stopMany(ids)
    forgetMany(ids)
  }

  func forgetMany(_ ids: [EpisodeID]) {
    let stored = Set(downloads.stored.keys)
    Task { try? await library.forgetMany(ids, stored: stored) }
  }

  /// What was asked for before the app ended. Once, after `start`.
  func resumeMany() async {
    guard !hasResumedMany else { return }
    hasResumedMany = true
    await start()
    // One the listener asked for and did not stop: iOS may have ended the app in the background meanwhile.
    for id in (try? await library.askedIDs()) ?? [] where downloads.stored[id]?.isComplete != true { downloads.load(id) }
    guard let ids = try? await library.manyWanted(), !ids.isEmpty else { return }
    downloads.loadMany(ids)
  }
}
