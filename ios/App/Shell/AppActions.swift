import AudioCore
import DesignSystem
import Foundation
import Library
import SwiftUI

/// What the buttons of the screens do, with the toasts and questions that belong to it.
extension AppModel {
  // MARK: - Playing

  /// The play button of a row or a page: pause when this one sounds, else play it and show the player. `place`: from a chapter or the
  /// history. A row with a file of a book means the book: whatever part of it is in the player goes on.
  func play(_ id: EpisodeID, at place: TimeInterval? = nil) {
    if place == nil, isPlaying(id) { return playback.pause() }
    playback.play(place == nil && isCurrent(id) ? playback.item?.id ?? id : id, at: place)
    router.openPlayer()
  }

  /// It sounds, or will as soon as its bytes come. For a file of a book: any part of that book does.
  func isPlaying(_ id: EpisodeID) -> Bool { isCurrent(id) && playback.isPlaying }

  /// It is in the player, or another part of its book.
  func isCurrent(_ id: EpisodeID) -> Bool {
    if isOpen(file: id) { return true }
    guard let book = bookInPlayer else { return false }
    return self.book(of: id) == book
  }

  /// This very file, for the pages of one part of a book.
  func isOpen(file id: EpisodeID) -> Bool { playback.item?.id == id }
  func isPlaying(file id: EpisodeID) -> Bool { isOpen(file: id) && playback.isPlaying }

  /// This very file from its own place, whatever else of its book plays.
  func play(file id: EpisodeID) {
    if isPlaying(file: id) { return playback.pause() }
    playback.play(id)
    router.openPlayer()
  }

  /// For the page of an episode when it is shown: chapters that stand only in its audio, if that is on disk. They come with
  /// `library.episode(id)`.
  func readChapters(of id: EpisodeID) async { await playback.readChapters(of: id) }

  /// «Отметить прослушанным», «Отметить непрослушанным»
  func setFinished(_ id: EpisodeID, _ isFinished: Bool) {
    router.sheet = nil
    let isOpen = playback.item?.id == id
    playback.setFinished(id, isFinished)
    // Of the open one the server hears by what is played.
    if !isOpen { Task { await sync.marked(id, isFinished) } }
  }

  func extendSleepTimer() {
    router.sheet = nil
    playback.extendSleepTimer()
    router.toast = String(localized: "Добавили 15 минут")
  }

  /// `false` when the minutes make no sense; the toast says so.
  @discardableResult func startSleepTimer(_ kind: SleepTimer.Kind) -> Bool {
    guard playback.startSleepTimer(kind) else {
      router.toast = String(localized: "Введите от 1 до 1440 минут")
      return false
    }
    router.sheet = nil
    return true
  }

  // MARK: - Queue

  /// «В очередь», «Убрать из очереди». `isQueued`: as the screen shows it now.
  func toggleQueue(_ id: EpisodeID, isQueued: Bool) {
    router.sheet = nil
    let isBook = book(of: id) != nil
    if isQueued {
      router.toast = String(localized: "Убрали из очереди")
    } else if isCurrent(id) {
      router.toast = isBook ? String(localized: "Эта книга сейчас играет.") : String(localized: "Этот выпуск уже в плеере")
      return
    } else {
      router.toast = isBook ? String(localized: "В очереди") : String(localized: "Выпуск в очереди")
    }
    pick(id, isQueued: isQueued)
  }

  /// It, or the book it is a file of.
  func isQueued(_ id: EpisodeID) -> Bool { queued.contains(id) || book(of: id).map(queuedBooks.contains) ?? false }

  /// The same without a word, for «Добавить в очередь».
  func pick(_ id: EpisodeID, isQueued: Bool) {
    if !isQueued { downloads.allow(id) }
    Task { if isQueued { try? await library.remove(id) } else { try? await library.enqueue(id) } }
  }

  /// To the place in the queue after the move; 0 plays next.
  func moveInQueue(_ id: EpisodeID, to index: Int) {
    Task { try? await library.move(id, to: index) }
  }

  // MARK: - Saved

  /// «Сохранить»: the mark, and the audio is loaded. «Не сохранять» takes away only the mark. `isSaved`: as the screen shows it now. Of a
  /// book all files, whichever is named; they load over Wi-Fi, as after «Загрузить книгу».
  func toggleSaved(_ id: EpisodeID, isSaved: Bool) {
    router.sheet = nil
    Task {
      let book = book(of: id)
      let files = book.flatMap { books[$0]?.files.map(\.id) } ?? [id]
      if !isSaved, !(await mayBeSaved(Set(files))) {
        router.toast = String(localized: "Оставьте 1 ГБ для плеера. Увеличьте лимит кэша.")
        return
      }
      guard (try? await library.setSaved(id, !isSaved)) != nil, !isSaved else { return }
      if let book {
        if let free = await load(book: book) { router.toast = String(localized: "Не хватит места. Доступно \(Format.size(bytes: free)).") }
        return
      }
      router.toast = String(localized: "Выпуск сохранён")
      if downloads.state(of: id, hasNetwork: true) != .complete { downloads.load(id) }
    }
  }

  // MARK: - Downloads

  /// The server has deleted the audio: «Выпуск недоступен».
  func isGone(_ id: EpisodeID) -> Bool { downloads.isGone(id) }

  func downloadState(of id: EpisodeID) -> DownloadState {
    switch downloads.state(of: id, hasNetwork: hasEpisodeNetwork) {
    case .none: .none
    case .complete: .downloaded
    case .partly(let share): .partial(share)
    case .loading(let share): .loading(share)
    case .waiting(let share): network.isHeldForWiFi || hasEpisodeNetwork && !downloads.mayLoadMany && downloads.queue.bulk.contains(id) ? .waitingForWiFi(share) : .waitingForNetwork(share)
    }
  }

  enum DownloadAction {
    /// «Загрузить»
    case load
    /// «Продолжить загрузку»
    case resume
    /// «Приостановить загрузку»
    case pause
    /// «Удалить загрузку»
    case delete
    /// «Сведения о загрузке» of the open episode.
    case details
  }

  func downloadAction(for id: EpisodeID) -> DownloadAction {
    let state = downloads.state(of: id, hasNetwork: true)
    if state == .complete { return .delete }
    if player.current == id { return .details }
    switch state {
    case .loading, .waiting: return .pause
    case .partly: return .resume
    case .none, .complete: return .load
    }
  }

  /// Does what `downloadAction` says; before something is deleted it asks.
  func performDownloadAction(for id: EpisodeID) {
    switch downloadAction(for: id) {
    case .load, .resume: downloads.ask(id)
    case .pause: downloads.pause(id)
    case .details: router.sheet = .loaded(id)
    case .delete: deleteDownload(id)
    }
  }

  func deleteDownload(_ id: EpisodeID) {
    guard downloads.canDelete(id) else {
      router.toast = String(localized: "Этот выпуск сейчас играет")
      return
    }
    let size = Format.size(bytes: downloads.stored[id]?.bytes ?? 0)
    router.confirmation = Confirmation(
      "Удалить аудио?", message: "Освободим \(size). Позиция сохранится.", button: "Удалить"
    ) { [downloads] in downloads.delete(id) }
  }

  /// «Удалить из кэша» in «Загрузка», also of the episode in the player: it closes there.
  func deleteAudio(of id: EpisodeID, bytes: Int64) {
    // A question does not stand over another sheet.
    router.sheet = nil
    router.confirmation = Confirmation(
      "Удалить аудио?", message: "Освободим \(Format.size(bytes: bytes)). Позиция сохранится, сам выпуск больше не загрузится.",
      button: "Удалить"
    ) { [playback] in playback.deleteAudio(of: id) }
  }

  // MARK: - Shows

  /// «Подписаться», or the question before «Отписаться».
  func toggleSubscription(_ show: Show) {
    router.sheet = nil
    guard show.isSubscribed else {
      Task { await subscribe(show.id, title: show.title) }
      return
    }
    router.confirmation = Confirmation(
      "Отписаться?", message: "\(show.title) исчезнет из подписок. Загрузки останутся.", button: "Отписаться"
    ) { [library] in Task { try? await library.unsubscribe(show.id) } }
  }

  func subscribe(_ id: ShowID, title: String) async {
    guard (try? await library.subscribe(id)) != nil else { return }
    router.toast = String(localized: "Вы подписались на \(title)")
  }

  /// Puts a show into the library without following it: an address the listener pasted, or `DirectoryShow.feedURL.absoluteString`.
  /// Throws `LinkError`, whose `errorDescription` is for the screen, or `CancellationError`.
  func add(_ address: String) async throws -> ShowID {
    do {
      return try await feeds.add(address)
    } catch let error where !(error is LinkError || error is CancellationError) {
      throw LinkError.notLoaded
    }
  }

  /// Pull to refresh.
  func refresh() async { _ = await reloadAll() }

  // MARK: - For the components of the design

  /// On disk as a whole.
  var completeDownloads: Set<EpisodeID> { Set(downloads.stored.filter(\.value.isComplete).keys) }

  /// - Parameter isFile: a file of a book stands for itself and not for the book.
  func rowData(_ item: EpisodeItem, isFile: Bool = false) -> EpisodeRowData {
    if let book = item.book { return isFile ? fileData(item, book) : bookData(item, book) }
    let progress: EpisodeRowData.Progress =
      if item.isFinished {
        .finished
      } else if let duration = item.duration, item.listedPosition > 30 {
        .left(max(0, duration - item.listedPosition))
      } else {
        .fresh(item.duration)
      }
    return EpisodeRowData(
      title: item.title, cover: covers.image(item.artworkURL), date: item.publishedAt, progress: progress,
      download: downloadState(of: item.id), isSaved: item.savedAt != nil, hasTranscript: transcription.state(of: item.id) == .complete,
      isQueued: queued.contains(item.id), work: transcription.state(of: item.id).inList)
  }

  private func bookData(_ item: EpisodeItem, _ book: BookRow) -> EpisodeRowData {
    let isBegun = book.position > 30
    let parts = Format.plural(book.count, "часть", "части", "частей", english: "part")
    return EpisodeRowData(
      title: item.showTitle, cover: covers.image(item.artworkURL), date: nil,
      progress: book.isFinished ? .finished : isBegun ? .left(book.left) : .fresh(book.duration),
      download: downloadState(ofBook: item.showID), isSaved: item.savedAt != nil, isQueued: queuedBooks.contains(item.showID),
      work: book.isFinished || book.count == 1 ? nil : isBegun ? book.place : parts)
  }

  private func fileData(_ item: EpisodeItem, _ book: BookRow) -> EpisodeRowData {
    EpisodeRowData(
      title: item.title, cover: covers.image(item.artworkURL), date: nil,
      label: book.count > 1 ? String(localized: "Часть \(book.number)") : nil, progress: .fresh(item.duration), download: downloadState(of: item.id),
      hasTranscript: transcription.state(of: item.id) == .complete)
  }

  /// Reads the position: only for a view of its own.
  func timeline(levels: [Float?] = []) -> TimelineData {
    let duration = playback.duration
    func share(_ time: TimeInterval) -> Double { duration.map { min(max(time / $0, 0), 1) } ?? 0 }
    let listening = playback.listening
    return TimelineData(
      position: playback.position, duration: duration,
      heard: listening.heard.filter { $0.from < $0.to }.map { share($0.from)..<max(share($0.from), share($0.to)) },
      loaded: playback.isOpen ? player.downloaded.map { min($0.lowerBound, 1)..<min($0.upperBound, 1) } : [],
      chapters: playback.chapters.map { share($0.start) }, chapterNames: playback.chapters.map(\.title), flag: flag, levels: levels,
      rate: Double(player.rate))
  }
}
