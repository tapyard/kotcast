import AudioCore
import DesignSystem
import Foundation
import Library

/// A book of the server: many files for the player and the downloads, one thing for the listener.
extension AppModel {
  // MARK: - Which one

  func isBook(_ id: ShowID) -> Bool { books[id] != nil }

  /// Of any of its files.
  func book(of id: EpisodeID) -> ShowID? { bookOfFile[id] }

  /// The book in the player, whichever part of it that is.
  var bookInPlayer: ShowID? { playback.item.flatMap { $0.row.book == nil ? nil : $0.row.showID } }

  func isPlaying(book id: ShowID) -> Bool { bookInPlayer == id && playback.isPlaying }

  /// The page of a podcast, or that of a book.
  func page(of show: ShowID) -> Route { isBook(show) ? .book(show) : .show(show) }

  /// What a press on a row opens: a row with a file of a book stands for the book.
  func page(of item: EpisodeItem) -> Route { item.book == nil ? .episode(item.id) : .book(item.showID) }

  /// At once, for what was opened just now.
  func readBooks() async {
    for await new in library.bookFiles() { return take(new) }
  }

  // MARK: - Playing

  /// From where the listener is; a book that sounds is paused.
  func play(book id: ShowID) {
    guard let part = bookInPlayer == id ? playback.item?.id : books[id]?.partID else { return }
    play(part)
  }

  /// A press on a part in a list: the one where the listener is goes on, every other begins.
  func play(part id: EpisodeID, of book: ShowID) {
    let isPlace = bookInPlayer == book ? playback.item?.id == id : books[book]?.partID == id
    playback.play(id, at: isPlace ? nil : 0)
    router.openPlayer()
  }

  /// The arrows of the player. A book that is paused stays so.
  func stepPart(by offset: Int) {
    guard let row = playback.item?.row, let place = row.book?.number, let files = books[row.showID]?.files,
      files.indices.contains(place - 1 + offset)
    else { return }
    let id = files[place - 1 + offset].id
    if playback.isPlaying || !playback.standAt(id, 0) { playback.play(id, at: 0) }
  }

  /// From a list of the server, where a book may never have been opened. `act` gets the part where the listener is.
  func withBook(_ item: ServerItem, _ act: @escaping @MainActor (EpisodeID) -> Void) {
    Task {
      do {
        if books[item.showID] == nil {
          _ = try await sync.open(item)
          await readBooks()
        }
        if let part = books[item.showID]?.partID { act(part) }
      } catch { router.toast = String(localized: words(for: error, else: "Не удалось загрузить книгу")) }
    }
  }

  func setFinished(book id: ShowID, _ isFinished: Bool) {
    router.sheet = nil
    Task { await sync.setBookFinished(id, isFinished) }
  }

  // MARK: - On the phone

  func disk(of book: ShowID) -> BookOnDisk { BookOnDisk(books[book]?.files ?? [], stored: downloads.stored) }

  /// Its files that are to be loaded: by «Загрузить книгу», or one by itself.
  func waiting(of book: ShowID) -> [EpisodeID] {
    let asked = Set(downloads.queue.bulk).union(downloads.queue.wishes)
    guard !asked.isEmpty else { return [] }
    return (books[book]?.files ?? []).map(\.id).filter(asked.contains)
  }

  /// Of the whole book. What the player loads for itself is no load of the book.
  func downloadState(ofBook id: ShowID) -> DownloadState {
    let disk = disk(of: id)
    if disk.isComplete { return .downloaded }
    let waiting = waiting(of: id)
    guard let first = waiting.first else { return disk.bytes > 0 ? .partial(disk.share) : .none }
    if !network.isOnline { return .waitingForNetwork(disk.share) }
    let isMany = downloads.queue.bulk.contains(first)
    if network.isHeldForWiFi || isMany && !downloads.mayLoadMany { return .waitingForWiFi(disk.share) }
    return .loading(disk.share)
  }

  /// All of its files, from the part where the listener is on. Returns what is free when that is not enough.
  func load(book id: ShowID) async -> Int64? {
    guard let place = books[id]?.partID else { return nil }
    var rows: [EpisodeItem] = []
    for await all in library.episodes(of: id) {
      rows = all
      break
    }
    if let index = rows.firstIndex(where: { $0.id == place }) { rows = Array(rows[index...] + rows[..<index]) }
    let many = ManyEpisodes(
      rows, part: .all, withFinished: true, asked: Set(waiting(of: id)), stored: downloads.stored.mapValues { ($0.bytes, $0.isComplete) })
    switch await room(for: many) {
    case .phone(let free): return free
    case .limit: return await roomInLimit()
    case .fits:
      pausedBooks.remove(id)
      _ = await startMany(many.episodes.map(\.id))
      return nil
    }
  }

  func pauseLoad(ofBook id: ShowID) {
    pausedBooks.insert(id)
    let ids = waiting(of: id)
    ids.filter(downloads.queue.wishes.contains).forEach(downloads.pause)
    stopMany(ids)
  }

  func deleteDownload(ofBook id: ShowID) {
    router.sheet = nil
    guard bookInPlayer != id else {
      router.toast = String(localized: "Эта книга сейчас играет.")
      return
    }
    let size = Format.size(bytes: disk(of: id).bytes)
    router.confirmation = Confirmation(
      "Удалить загруженную книгу?", message: "Освободим \(size). Позиция сохранится.", button: "Удалить"
    ) { [weak self] in
      guard let self else { return }
      stopMany(waiting(of: id))
      pausedBooks.remove(id)
      downloads.delete((books[id]?.files ?? []).map(\.id).filter { self.downloads.stored[$0] != nil })
    }
  }

  // MARK: - The server

  /// What the listener can do something about goes before what did not work.
  func words(for error: any Error, else other: LocalizedStringResource) -> LocalizedStringResource {
    switch error as? ServerError {
    case .offline: network.isOff ? "Офлайн-режим" : "Нет сети"
    case .needsLogin: "Сеанс завершён. Войдите снова."
    default: other
    }
  }

  func connect(_ draft: ServerDraft) async throws {
    try await server.connect(
      address: draft.address.trimmingCharacters(in: .whitespacesAndNewlines), user: draft.user.trimmingCharacters(in: .whitespacesAndNewlines),
      password: draft.password)
    Task { await sync.refresh() }
  }

  func askToLeaveServer() {
    router.confirmation = Confirmation(
      "Выйти из Audiobookshelf?", message: "Место, где вы остановились, больше не будет синхронизироваться.", button: "Выйти"
    ) { [weak self] in
      guard let self else { return }
      router.popAll()
      Task {
        await self.server.disconnect()
        try? await self.library.forgetServer()
      }
    }
  }

  func order(of library: String) -> ServerOrder { settings.serverOrders[library] ?? .added }

  func setOrder(_ order: ServerOrder, of library: String) { playback.change { $0.serverOrders[library] = order } }
}

extension ServerAccount {
  /// «Audiobookshelf», which the largest text may break only here.
  static let title = "Audiobook\u{AD}shelf"

  /// `nil`: nobody can be asked.
  var asked: (any ServerAsking)? { state == .ready ? client : nil }
}

extension ServerOrder {
  var title: LocalizedStringResource {
    switch self {
    case .added: "Недавно добавленные"
    case .title: "По названию"
    case .author: "По автору"
    }
  }
}

extension BookRow {
  /// «Часть 4 из 34»; `nil` for a book in one piece.
  var place: String? { count > 1 ? String(localized: "Часть \(number) из \(count)") : nil }
}
