import AudioCore
import DesignSystem
import Foundation
import Library
import SwiftUI

/// Space on the phone and what loads by itself, with the questions that belong to it.
extension AppModel {
  // MARK: - The limit

  func setLimit(_ new: AudioLimit) async {
    guard new != settings.audioLimit else { return }
    let isLess = (new.bytes ?? .max) < settings.audioLimit.bytes ?? .max
    guard isLess else { return apply(new) }
    let plan = await storage.plan(limit: new.bytes)
    guard plan.fits, await savedBytes() <= Self.mostSaved(new) else {
      router.toast = String(localized: "Слишком много сохранённых выпусков. Для плеера нужен 1 ГБ.")
      return
    }
    guard !plan.removed.isEmpty else { return apply(new) }
    router.confirmation = Confirmation(
      "Уменьшить лимит?",
      message: "Освободим \(Format.size(bytes: bytes(of: plan.removed))). Сохранённые и текущий выпуски останутся.",
      button: "Уменьшить до \(Format.size(bytes: new.bytes ?? 0))"
    ) { [weak self] in self?.apply(new) }
  }

  private func apply(_ limit: AudioLimit) {
    playback.change { $0.audioLimit = limit }
    Task {
      await storage.setLimit(limit.bytes)
      await autos.update()
    }
  }

  /// So much of a limit saved episodes may take.
  private static func mostSaved(_ limit: AudioLimit) -> Int64 {
    limit.bytes.map { $0 - StorageKeeper.keptForPlayer } ?? .max
  }

  private func savedBytes(with ids: Set<EpisodeID> = []) async -> Int64 {
    (try? await library.savedBytes(stored: downloads.stored.mapValues { $0.total ?? $0.bytes }, with: ids)) ?? 0
  }

  func mayBeSaved(_ id: EpisodeID) async -> Bool { await mayBeSaved([id]) }

  /// Of «Лимит кэша», for what is to stay.
  func roomInLimit() async -> Int64 { max(0, Self.mostSaved(settings.audioLimit) - (await savedBytes())) }

  func mayBeSaved(_ ids: Set<EpisodeID>) async -> Bool {
    settings.audioLimit == .none ? true : await savedBytes(with: ids) <= Self.mostSaved(settings.audioLimit)
  }

  // MARK: - Deleting

  /// The one in the player, also before it is opened: «Очистить кэш» leaves it.
  func isKept(_ id: EpisodeID) -> Bool { !downloads.canDelete(id) || isOpen(file: id) }

  func bytes(of ids: some Sequence<EpisodeID>) -> Int64 { ids.reduce(0) { $0 + (downloads.stored[$1]?.bytes ?? 0) } }

  /// «Очистить кэш», or «Удалить загрузки» of one podcast. Without a question that names the amount nothing goes.
  func clear(_ ids: Set<EpisodeID>, isAll: Bool) {
    let gone = ids.filter { !isKept($0) }
    let size = Format.size(bytes: bytes(of: gone))
    let message: LocalizedStringResource =
      ids.contains(where: isKept)
      ? "Освободим \(size). Текущий выпуск останется. Подписки, позиции, расшифровки и заметки сохранятся."
      : "Освободим \(size). Подписки, позиции, расшифровки и заметки сохранятся."
    router.confirmation = Confirmation(
      isAll ? "Очистить кэш?" : "Удалить аудио?", message: message, button: "Удалить \(size)"
    ) { [downloads, router] in
      downloads.delete(Array(gone))
      router.toast = String(localized: "Освободили \(size)")
    }
  }

  // MARK: - By themselves

  func setAutoDownload(_ rule: AutoDownload, for id: ShowID) {
    router.sheet = nil
    Task {
      try? await library.setAutoDownload(rule, for: id)
      await autos.update()
    }
  }

  /// The network lets only small pieces of its audio through, and iOS cannot load so in the background.
  func isInPieces(_ id: EpisodeID) async -> Bool {
    guard let host = try? await library.currentEpisode(id)?.audioURL.policyHost else { return false }
    return await policy.mode(for: host) == .smallPieces
  }
}

extension AutoDownload {
  /// In the row of a podcast.
  var name: String {
    switch self {
    case .ifListening: String(localized: "Если слушаю")
    case .always: String(localized: "Всегда")
    case .never: String(localized: "Никогда")
    }
  }

  /// In the choice.
  var title: LocalizedStringResource {
    switch self {
    case .ifListening: "Если слушаю регулярно"
    case .always: "Всегда"
    case .never: "Никогда"
    }
  }

  var explanation: LocalizedStringResource {
    switch self {
    case .ifListening: "Хотя бы два из четырёх последних выпусков прослушаны наполовину."
    case .always: "Загружать каждый новый выпуск."
    case .never: "Загружать только вручную."
    }
  }
}
