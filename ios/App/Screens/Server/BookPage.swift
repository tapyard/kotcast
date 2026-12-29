import AudioCore
import DesignSystem
import Library
import SwiftUI

/// A book of the server with its parts.
struct BookPage: View {
  var id: ShowID
  /// As the list of the server has it: the page has its header before the rest is read.
  var item: ServerItem?
  @Environment(AppModel.self) private var app
  @State private var book: Book?
  @State private var about = AttributedString()
  @State private var error: ServerError?
  @State private var attempt = 0
  /// The one that came to its end: the page is not asked for again each time the listener comes back to it.
  @State private var done: Int?

  var body: some View {
    let shown = book?.item ?? item
    Page(.none, spacing: 20, refresh: { await load() }) {
      if let shown {
        // One piece, as on the page of an episode.
        VStack(alignment: .leading, spacing: 0) {
          if book == nil, error == .notFound {
            EmptyState("Книга недоступна", text: .verbatim(shown.title))
          } else {
            BookHeader(title: shown.title, author: shown.author, facts: facts(shown), cover: app.covers.image(shown.artworkURL))
            if let book {
              BookPlace(book: book)
              MainAction {
                PlayBook(book: book)
              } beside: {
                QueueBook(id: id, partID: book.partID)
              }
              PageSection { BookDownload(id: id) }
              if !about.characters.isEmpty { PageSection("Описание") { BookAbout(text: about) } }
              if book.parts.count > 1 { BookParts(book: book) } else { BookChapters(id: book.partID) }
            } else if let error {
              FailureState(app.words(for: error, else: "Не удалось загрузить книгу")) { attempt += 1 }
            } else {
              LoadingState()
            }
          }
        }
      } else {
        LoadingState()
      }
    } actions: {
      if book != nil { BarButton(.more, "Действия") { app.router.sheet = .bookActions(id) } }
    }
    .task {
      for await new in app.library.book(id) {
        if let new, new.summary != book?.summary { about = await Self.read(new.summary) }
        book = new
      }
    }
    .task(id: attempt) { if done != attempt { await load() } }
  }

  /// What was read before is there at once; what the server has now follows.
  private func load() async {
    error = nil
    var item = item
    if item == nil {
      for await there in app.library.book(id) {
        item = there?.item
        break
      }
    }
    guard let item else { return }
    var failure: ServerError?
    do { _ = try await app.sync.open(item) } catch { failure = error as? ServerError ?? .failed }
    guard !Task.isCancelled else { return }
    (error, done) = (failure, attempt)
  }

  private func facts(_ item: ServerItem) -> [String] {
    let duration = book.map(\.duration) ?? item.duration
    return [
      item.narrator.flatMap { $0.isEmpty ? nil : String(localized: "Читает \($0)") } ?? "", item.series.flatMap { $0 == book?.year ? nil : $0 } ?? "",
      [book?.year, duration.flatMap { $0 > 0 ? Format.duration($0) : nil }].compactMap(\.self).joined(separator: "\u{A0}· "),
    ]
  }

  @concurrent private nonisolated static func read(_ summary: String) async -> AttributedString { NotesText.attributed(summary) }
}

/// Where the listener is. A view of its own: it reads the position of the player.
private struct BookPlace: View {
  var book: Book
  @Environment(AppModel.self) private var app

  var body: some View {
    let open = app.bookInPlayer == book.id ? app.playback.item?.row.book : nil
    let position = open.map { min($0.start + app.playback.position, book.duration) } ?? book.position
    let number = open?.number ?? book.parts.first { $0.id == book.partID }?.number ?? 1
    let count = book.parts.count
    if book.isFinished, open == nil {
      BookProgress(String(localized: "прослушано"))
    } else if position > 0 {
      BookProgress(
        count > 1 ? String(localized: "Часть \(number) из \(count)") : Format.left(book.duration - position),
        left: count > 1 ? Format.left(book.duration - position) : nil, share: position / max(book.duration, 1))
    } else if count > 1 {
      BookProgress(Format.plural(count, "часть", "части", "частей", english: "part"))
    } else {
      Color.clear.frame(height: 6)
    }
  }
}

private struct PlayBook: View {
  var book: Book
  @Environment(AppModel.self) private var app

  var body: some View {
    let isPlaying = app.isPlaying(book: book.id)
    let isBegun = !book.isFinished && book.position > 0 || app.bookInPlayer == book.id
    ActionButton(
      isPlaying ? "Пауза" : isBegun ? "Продолжить" : "Слушать", icon: isPlaying ? .pause : .play, kind: .primary, isWide: true
    ) { app.play(book: book.id) }
  }
}

private struct QueueBook: View {
  var id: ShowID
  var partID: EpisodeID
  @Environment(AppModel.self) private var app

  var body: some View {
    let isQueued = app.queuedBooks.contains(id)
    if app.bookInPlayer == id {
      ActionButton("Очередь", icon: .queue, kind: .soft, isWide: true) { app.router.push(.queue) }
    } else {
      ActionButton(isQueued ? "В очереди" : "В очередь", icon: isQueued ? .check : .queue, kind: .soft, isWide: true) {
        app.toggleQueue(partID, isQueued: isQueued)
      }
      .accessibilityHint(isQueued ? Text("Убрать из очереди") : Text(verbatim: ""))
    }
  }
}

/// All files of the book on the phone. A view of its own: a download changes it every second.
private struct BookDownload: View {
  var id: ShowID
  @Environment(AppModel.self) private var app
  /// What there is, when it was not enough.
  @State private var free: Int64?

  var body: some View {
    let disk = app.disk(of: id)
    let state = app.downloadState(ofBook: id)
    let size = disk.total.map { Format.size(bytes: $0) }
    VStack(alignment: .leading, spacing: 0) {
      if disk.total == nil, disk.complete > 0, !disk.isComplete {
        Note("Загружено \(disk.complete) из \(disk.count)")
      } else {
        DownloadStatus(state, size: disk.bytes > 0 ? Format.size(bytes: disk.bytes) : nil)
      }
      Rows {
        if disk.isComplete {
          if app.bookInPlayer == id {
            Note("Эта книга сейчас играет.").padding(.vertical, 8)
          } else {
            Row("Удалить загрузку", icon: .trash, value: Format.size(bytes: disk.bytes), accessory: .none) { app.deleteDownload(ofBook: id) }
          }
        } else if !app.waiting(of: id).isEmpty {
          Row("Приостановить загрузку", icon: .pause, value: size, accessory: .none) { app.pauseLoad(ofBook: id) }
        } else {
          Row(app.pausedBooks.contains(id) ? "Продолжить загрузку" : "Загрузить книгу", icon: .download, value: size, accessory: .none) {
            Task { free = await app.load(book: id) }
          }
        }
        if free != nil { Row("Хранилище", icon: .disk) { app.router.push(.storage) } }
      }
      if let free { InlineError("Не хватит места. Доступно \(Format.size(bytes: free)).") }
    }
    .onChange(of: app.settings.audioLimit) { free = nil }
  }
}

/// Of a long text only the beginning, or the parts would lie a screen lower.
private struct BookAbout: View {
  var text: AttributedString
  @State private var isExpanded = false

  var body: some View {
    let isLong = text.characters.count > 160 || text.characters.count { $0.isNewline } > 2
    VStack(alignment: .leading, spacing: 0) {
      Prose(text).lineLimit(isLong && !isExpanded ? 3 : nil)
      if isLong, !isExpanded { TextButton("Ещё", isSmall: true) { isExpanded = true } }
    }
  }
}

private struct BookParts: View {
  var book: Book
  @Environment(AppModel.self) private var app
  @Environment(\.showOnPage) private var showOnPage

  var body: some View {
    let place = app.place(in: book)
    let number = book.parts.first { $0.id == place }?.number ?? 1
    PageSection("Части") {
      PartRows(book: book)
    } trailing: {
      if number > 1 { TextButton("К части \(number)", isSmall: true) { showOnPage(AnyHashable(place), .center) } }
    }
  }
}

/// The parts of a book, up to some hundreds; a press plays. For its page and the sheet of the player.
struct PartRows: View {
  var book: Book
  @Environment(AppModel.self) private var app

  var body: some View {
    let (place, isPlaying) = (app.place(in: book), app.isPlaying(book: book.id))
    let isBegun = book.position > 0 && !book.isFinished || app.bookInPlayer == book.id
    EpisodeRows(book.parts, hasFullLines: true) { part in
      let isPlace = part.id == place && isBegun
      PartRow(
        part.number, of: book.parts.count, title: part.title, duration: part.duration,
        mark: isPlace ? (isPlaying ? .sounding : .place) : part.isFinished || book.isFinished ? .heard : .none
      ) { app.play(part: part.id, of: book.id) }
    }
  }
}

extension AppModel {
  /// The part where the listener is; that in the player is known first.
  fileprivate func place(in book: Book) -> EpisodeID { bookInPlayer == book.id ? playback.item?.id ?? book.partID : book.partID }
}

/// A book in one piece may have chapters inside.
private struct BookChapters: View {
  var id: EpisodeID
  @Environment(AppModel.self) private var app
  @State private var chapters: [Chapter] = []

  var body: some View {
    let chapters = app.isOpen(file: id) ? app.playback.chapters : chapters
    VStack(alignment: .leading, spacing: 0) {
      if !chapters.isEmpty { PageSection("Главы") { ChapterRows(id: id, chapters: chapters) } }
    }
    .task { for await new in app.library.episode(id) { self.chapters = new.map(ChapterResolver.resolve) ?? [] } }
  }
}

/// «…» on the page of a book.
struct BookActionsSheet: View {
  var id: ShowID
  @Environment(AppModel.self) private var app
  @State private var book: Book?

  var body: some View {
    let (isQueued, isCurrent) = (app.queuedBooks.contains(id), app.bookInPlayer == id)
    Sheet(.verbatim(book?.item.title ?? "")) {
      Rows {
        if isCurrent {
          Row("Очередь", icon: .queue) { app.router.push(.queue) }
        } else if let book {
          Row(isQueued ? "Убрать из очереди" : "В очередь", icon: .queue, accessory: .none) { app.toggleQueue(book.partID, isQueued: isQueued) }
        }
        if let book {
          let isSaved = book.savedAt != nil
          Row(isSaved ? "Не сохранять" : "Сохранить", icon: isSaved ? .marked : .bookmark, accessory: .none, isOn: isSaved) {
            app.toggleSaved(book.partID, isSaved: isSaved)
          }
          // The player would write its own place over it.
          if !isCurrent {
            Row(book.isFinished ? "Отметить непрослушанной" : "Отметить прослушанной", icon: .check, accessory: .none) {
              app.setFinished(book: id, !book.isFinished)
            }
          }
        }
        let bytes = app.disk(of: id).bytes
        if bytes > 0, !isCurrent {
          Row("Удалить загрузку", icon: .trash, value: Format.size(bytes: bytes), accessory: .none) { app.deleteDownload(ofBook: id) }
        }
      }
      if isCurrent { Note("Эта книга сейчас играет.").padding(.top, 8) }
    }
    .task { for await new in app.library.book(id) { book = new } }
  }
}
