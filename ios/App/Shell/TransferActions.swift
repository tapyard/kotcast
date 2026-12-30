import AudioCore
import DesignSystem
import Foundation
import Library
import UIKit

/// «Импорт и экспорт»: what is going on, for its page.
struct TransferState {
  enum Work: Equatable {
    case exporting
    /// `feeds`: podcasts one by one, from the network.
    case importing(done: Double, feeds: Int?)
  }

  var work: Work?
  /// Podcasts still to be asked for, and how many were.
  var waiting: [OPML.Feed] = []
  var added = 0
  /// Podcasts of the last list that did not load.
  var failed: [OPML.Feed] = []
  /// The last file is in the library: what was in it, for the first launch. `nil` while it is read, and when it could not be.
  var brought: Brought?

  struct Brought: Equatable {
    var shows = 0, history = 0, queue = 0, notes = 0, transcripts = 0
  }
}

enum ExportKind { case all, subscriptions, history, notes, transcripts }

extension AppModel {
  // MARK: - Export

  func export(_ kind: ExportKind) {
    guard transfer.work == nil else { return }
    transfer.work = .exporting
    Task {
      defer { transfer.work = nil }
      do {
        let folder = try Self.exportFolder()
        let day = Date.now.formatted(.iso8601.year().month().day())
        func file(_ name: String) -> URL { folder.appending(path: name) }
        switch kind {
        case .all:
          let file = file("kotcast \(day).kotcast")
          try await library.exportBackup(to: file)
          share([file])
        case .subscriptions:
          let file = file(String(localized: "Подписки \(day)") + ".opml")
          let count = try await library.exportSubscriptions(to: file)
          share(count == 0 ? [] : [file], orSay: "Нет подписок")
        case .history:
          let file = file(String(localized: "История прослушивания \(day)") + ".csv")
          let count = try await library.exportHistory(to: file)
          share(count == 0 ? [] : [file], orSay: "Нет прослушанных выпусков")
        case .notes:
          let file = file(String(localized: "Заметки \(day)") + ".md")
          let count = try await library.exportNotes(to: file)
          share(count == 0 ? [] : [file], orSay: "Нет заметок")
        case .transcripts:
          share(try await library.exportTranscripts(to: folder), orSay: "Нет расшифровок")
        }
      } catch {
        router.toast = String(localized: "Не удалось создать файл")
      }
    }
  }

  /// As a text to read.
  func shareTranscript(of id: EpisodeID) {
    router.sheet = nil
    Task {
      guard let folder = try? Self.exportFolder(), let file = try? await library.exportTranscript(of: id, to: folder) else {
        router.toast = String(localized: "Не удалось создать файл")
        return
      }
      share([file])
    }
  }

  /// Empty: what was made before is not needed any more.
  static func exportFolder() throws -> URL {
    let folder = URL.temporaryDirectory.appending(path: "Export")
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  func share(_ files: [URL], orSay nothing: LocalizedStringResource = "Не удалось создать файл") {
    guard !files.isEmpty else {
      router.toast = String(localized: nothing)
      return
    }
    UIApplication.shared.topController?.present(UIActivityViewController(activityItems: files, applicationActivities: nil), animated: true)
  }

  // MARK: - Import

  /// Chosen on the page, or opened with the app in «Файлы». Asks before anything is added.
  func openFile(_ url: URL) {
    guard transfer.work == nil else { return }
    Task {
      do {
        switch try await TransferFile.read(Self.contents(of: url)) {
        case .subscriptions(let feeds):
          router.confirmation = Confirmation(
            "Добавить подписки?", message: "В файле \(Format.plural(feeds.count, "подкаст", "подкаста", "подкастов", english: "podcast")).", button: "Добавить",
            isDangerous: false
          ) { [weak self] in
            self?.showTransfer()
            self?.add(feeds)
          }
        case .backup(let backup):
          router.confirmation = Confirmation(
            "Импортировать данные?", message: "\(Self.summary(of: backup)). Ваши данные сохранятся.", button: "Импортировать",
            isDangerous: false
          ) { [weak self] in
            self?.showTransfer()
            self?.add(backup)
          }
        }
      } catch {
        router.toast = (error as? TransferError)?.localizedDescription ?? String(localized: "Не удалось открыть файл")
      }
    }
  }

  /// Chosen in the first launch, where a press on «Выбрать файл» is the answer already.
  func bring(_ url: URL) {
    guard transfer.work == nil else { return }
    Task {
      do {
        let file = try await TransferFile.read(Self.contents(of: url))
        showTransfer()
        switch file {
        case .subscriptions(let feeds): add(feeds)
        case .backup(let backup): add(backup)
        }
      } catch {
        router.toast = (error as? TransferError)?.localizedDescription ?? String(localized: "Не удалось открыть файл")
      }
    }
  }

  /// Where it is seen how far it is.
  private func showTransfer() { if let welcome { welcome.go(to: .bringing) } else { router.push(.transfer) } }

  @concurrent private nonisolated static func contents(of url: URL) async throws -> Data {
    let isScoped = url.startAccessingSecurityScopedResource()
    defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
    var data: Result<Data, any Error> = .failure(CocoaError(.fileReadUnknown))
    var problem: NSError?
    // Loads a file that is still in iCloud.
    NSFileCoordinator().coordinate(readingItemAt: url, error: &problem) { url in data = Result { try Data(contentsOf: url) } }
    if let problem { throw problem }
    return try data.get()
  }

  private static func summary(of backup: Backup) -> String {
    let parts = [
      (backup.shows.count { $0.isSubscribed == true }, ["подписка", "подписки", "подписок", "subscription", "subscriptions"]),
      (backup.episodes.count { $0.listening != nil }, ["выпуск в истории", "выпуска в истории", "выпусков в истории", "episode in history", "episodes in history"]),
      (backup.episodes.count { $0.transcript != nil }, ["расшифровка", "расшифровки", "расшифровок", "transcript", "transcripts"]),
      (backup.episodes.count { $0.notes != nil }, ["заметка", "заметки", "заметок", "note", "notes"]),
    ]
    let text = parts.filter { $0.0 > 0 }.map { Format.plural($0.0, $0.1[0], $0.1[1], $0.1[2], english: $0.1[3], $0.1[4]) }.joined(separator: ", ")
    return text.isEmpty ? String(localized: "В файле нет подписок и истории") : String(localized: "В файле: \(text)")
  }

  /// Three at a time; those that are there already count too.
  func add(_ feeds: [OPML.Feed]) {
    guard transfer.work == nil else { return }
    // «Повторить»: those that came before count too.
    let before = feeds == transfer.failed ? transfer.brought?.shows ?? 0 : 0
    transfer = TransferState(work: .importing(done: 0, feeds: feeds.count), waiting: feeds)
    let wasWelcoming = welcome != nil
    Task {
      async let one: Void = addWaiting(of: feeds.count)
      async let two: Void = addWaiting(of: feeds.count)
      async let three: Void = addWaiting(of: feeds.count)
      _ = await (one, two, three)
      // In the order of the file.
      let failed = Set(transfer.failed)
      let added = before + feeds.count - failed.count
      transfer = TransferState(failed: feeds.filter(failed.contains), brought: added > 0 ? TransferState.Brought(shows: added) : nil)
      // The first launch says it on its page.
      if welcome != nil {
      } else if wasWelcoming, !failed.isEmpty {
        sayFailed(transfer.failed)
      } else if failed.count < feeds.count {
        router.toast = String(localized: "Добавили \(Format.plural(feeds.count - failed.count, "подписку", "подписки", "подписок", english: "podcast"))")
      }
      await autos.update()
    }
  }

  /// Podcasts chosen in the first launch did not come: where they can be tried again.
  func sayFailed(_ feeds: [OPML.Feed]) {
    guard !feeds.isEmpty else { return }
    router.showToast(
      String(localized: "Не удалось добавить: \(Format.plural(feeds.count, "подкаст", "подкаста", "подкастов", english: "podcast"))"),
      action: ToastAction("Открыть", icon: .info) { [router] in router.push(.transfer) })
  }

  private func addWaiting(of count: Int) async {
    while !transfer.waiting.isEmpty {
      let feed = transfer.waiting.removeFirst()
      do {
        try await library.subscribe(feeds.add(feed.url))
      } catch {
        transfer.failed.append(feed)
      }
      transfer.added += 1
      transfer.work = .importing(done: Double(transfer.added) / Double(count), feeds: count)
    }
  }

  private func add(_ backup: Backup) {
    guard transfer.work == nil else { return }
    transfer = TransferState(work: .importing(done: 0, feeds: nil))
    Task {
      guard
        let result = try? await library.add(
          backup, playing: player.current,
          progress: { share in Task { @MainActor [weak self] in if self?.transfer.work != nil { self?.transfer.work = .importing(done: share, feeds: nil) } } })
      else {
        // What was read before stays, and another try adds the rest.
        transfer.work = nil
        router.toast = String(localized: "Не удалось импортировать данные")
        return
      }
      transcription.adopt(result.transcripts)
      if result.wasEmpty, let settings = backup.settings { apply(settings) }
      transfer.work = nil
      transfer.brought = TransferState.Brought(
        shows: backup.shows.count { $0.isSubscribed == true }, history: backup.episodes.count { $0.listening != nil }, queue: result.queued,
        notes: backup.episodes.count { $0.notes != nil }, transcripts: backup.episodes.count { $0.transcript != nil })
      let isWhole = !result.isNothing && backup.skipped == 0
      // The first launch says on its page that all went well.
      if welcome == nil || !isWhole {
        router.toast =
          if result.isNothing {
            String(localized: "Всё это уже есть в приложении")
          } else if backup.skipped > 0 {
            String(localized: "Данные импортированы, но часть файла повреждена")
          } else {
            String(localized: "Данные импортированы")
          }
      }
      result.saved.forEach { downloads.load($0) }
      await feeds.refreshAll()
      await autos.update()
    }
  }

  /// On a new phone.
  private func apply(_ settings: Backup.Settings) {
    if let theme = settings.theme.flatMap(Theme.init), Theme.available.contains(theme) { setTheme(theme) }
    if let appearance = settings.appearance.flatMap(Appearance.init) { setAppearance(appearance) }
    if let accent = settings.accent.flatMap(Accent.init) { setAccent(accent) }
    if let isAllowed = settings.usesMobileData { setMobileData(isAllowed) }
    if settings.loadsNew == false { setNewEpisodes(.never) } else if let isAllowed = settings.loadsNewOverMobileData { setNewEpisodes(isAllowed ? .anywhere : .wifi) }
    if let limit = AudioLimit(named: settings.audioLimit) { Task { await setLimit(limit) } }
    playback.change {
      if let isOn = settings.transcribesAll { $0.transcribesAll = isOn }
      if let isOn = settings.transcribesOnCharger { $0.transcribesOnCharger = isOn }
      if let rate = settings.rate, (0.5...3).contains(rate) { $0.rate = rate }
      $0.takeSound(from: settings)
      $0.takeSteps(from: settings)
      if let rule = EndRule(named: settings.endRule) { $0.endRule = rule }
      if let showsCalendar = settings.showsCalendar { $0.showsCalendar = showsCalendar }
      if let country = settings.country, country.count == 2 { $0.country = country }
    }
  }
}
