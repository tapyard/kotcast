import AudioCore
import DesignSystem
import Library
import SwiftUI

/// What can be done with an episode in a list without opening it.
struct EpisodeMenu: View, Equatable {
  private struct Facts: Equatable {
    enum Text { case none, onTheWay, complete }

    var id: EpisodeID
    var showID: ShowID
    var isPlaying, isCurrent, isQueued, isSaved, isFinished: Bool
    /// `nil`: nothing can be done.
    var download: AppModel.DownloadAction?
    var text: Text
    var namesShow: Bool
    /// One file of a book: the book is saved as a whole, on its own page.
    var isPart: Bool
  }

  private let facts: Facts
  private let app: AppModel

  /// Reads here all that may change, so that it is the row that observes it and not the open menu.
  /// - Parameter namesShow: `false` on the page of its podcast.
  init(_ item: EpisodeItem, namesShow: Bool, in app: AppModel) {
    let id = item.id
    let download = app.downloadAction(for: id)
    let isThere = download != .details && (download != .delete || app.downloads.canDelete(id))
    let text: Facts.Text =
      switch app.transcription.state(of: id) {
      case .none: .none
      case .complete: .complete
      default: .onTheWay
      }
    facts = Facts(
      id: id, showID: item.showID, isPlaying: app.isPlaying(file: id), isCurrent: app.isCurrent(id), isQueued: app.isQueued(id),
      isSaved: item.savedAt != nil, isFinished: item.isFinished, download: isThere ? download : nil, text: text, namesShow: namesShow,
      isPart: item.book != nil)
    self.app = app
  }

  nonisolated static func == (one: Self, other: Self) -> Bool { one.facts == other.facts }

  var body: some View {
    let (id, isPlaying, isQueued) = (facts.id, facts.isPlaying, facts.isQueued)
    Section {
      // The player stays small: the list is not left.
      MenuButton(isPlaying ? "Пауза" : "Слушать", isPlaying ? .pause : .play) {
        if isPlaying { app.playback.pause() } else { app.playback.play(id) }
      }
      if !facts.isCurrent {
        MenuButton("Воспроизвести следующим", .nextChapter) { app.playNext(id, isQueued: isQueued) }
        MenuButton(isQueued ? "Убрать из очереди" : "В очередь", .queue) { app.toggleQueue(id, isQueued: isQueued) }
      }
    }
    Section {
      switch facts.download {
      case .load: MenuButton("Загрузить", .download) { app.performDownloadAction(for: id) }
      case .resume: MenuButton("Продолжить загрузку", .download) { app.performDownloadAction(for: id) }
      case .pause: MenuButton("Приостановить загрузку", .pause) { app.performDownloadAction(for: id) }
      case .delete: MenuButton("Удалить загрузку", .trash, isDangerous: true) { app.performDownloadAction(for: id) }
      case .details, nil: EmptyView()
      }
      if !facts.isPart {
        MenuButton(facts.isSaved ? "Не сохранять" : "Сохранить", facts.isSaved ? .marked : .bookmark) {
          app.toggleSaved(id, isSaved: facts.isSaved)
        }
      }
      MenuButton(facts.isFinished ? "Отметить непрослушанным" : "Отметить прослушанным", .check) { app.setFinished(id, !facts.isFinished) }
    }
    Section {
      switch facts.text {
      case .none: MenuButton("Расшифровать", .transcript) { app.transcribe(id) }
      case .complete:
        MenuButton("Читать расшифровку", .transcript) { app.router.push(.transcript(id, at: nil)) }
        MenuButton("Поделиться расшифровкой", .link) { app.shareTranscript(of: id) }
      case .onTheWay: MenuButton("Ход расшифровки", .transcript) { app.router.push(.transcribing) }
      }
      if facts.namesShow {
        MenuButton(facts.isPart ? "Подробнее о книге" : "Перейти к подкасту", facts.isPart ? .shelf : .podcasts) {
          app.router.push(app.page(of: facts.showID))
        }
      }
    }
  }
}

/// The same for a book: all of it, whichever file stands for it.
struct BookMenu: View, Equatable {
  private struct Facts: Equatable {
    var id: ShowID
    var isPlaying, isCurrent, isQueued, isSaved, isFinished: Bool
  }

  private let facts: Facts
  /// It may never have been opened.
  private let act: (@escaping @MainActor (EpisodeID) -> Void) -> Void
  private let app: AppModel

  init(_ item: EpisodeItem, in app: AppModel) {
    self.init(item.showID, isFinished: item.book?.isFinished == true, in: app) { $0(item.id) }
  }

  init(_ item: ServerItem, place: ServerPlace?, in app: AppModel) {
    self.init(item.showID, isFinished: place?.isFinished == true, in: app) { app.withBook(item, $0) }
  }

  private init(_ id: ShowID, isFinished: Bool, in app: AppModel, act: @escaping (@escaping @MainActor (EpisodeID) -> Void) -> Void) {
    facts = Facts(
      id: id, isPlaying: app.isPlaying(book: id), isCurrent: app.bookInPlayer == id, isQueued: app.queuedBooks.contains(id),
      isSaved: app.books[id]?.isSaved == true, isFinished: isFinished)
    self.app = app
    self.act = act
  }

  nonisolated static func == (one: Self, other: Self) -> Bool { one.facts == other.facts }

  var body: some View {
    let isQueued = facts.isQueued
    Section {
      MenuButton(facts.isPlaying ? "Пауза" : "Слушать", facts.isPlaying ? .pause : .play) {
        if facts.isPlaying { app.playback.pause() } else { act { app.playback.play($0) } }
      }
      if !facts.isCurrent {
        MenuButton("Воспроизвести следующим", .nextChapter) { act { app.playNext($0, isQueued: isQueued) } }
        MenuButton(isQueued ? "Убрать из очереди" : "В очередь", .queue) { act { app.toggleQueue($0, isQueued: isQueued) } }
      }
    }
    Section {
      MenuButton(facts.isSaved ? "Не сохранять" : "Сохранить", facts.isSaved ? .marked : .bookmark) {
        act { app.toggleSaved($0, isSaved: facts.isSaved) }
      }
      if !facts.isCurrent {
        MenuButton(facts.isFinished ? "Отметить непрослушанной" : "Отметить прослушанной", .check) {
          act { _ in app.setFinished(book: facts.id, !facts.isFinished) }
        }
      }
    }
  }
}

/// The same for a podcast of the library.
struct ShowMenu: View, Equatable {
  var show: Show
  var app: AppModel

  /// The rest of a show changes with each visit to its feed.
  nonisolated static func == (one: Self, other: Self) -> Bool {
    let (one, other) = (one.show, other.show)
    return one.id == other.id && one.isSubscribed == other.isSubscribed && one.autoDownload == other.autoDownload && one.feedURL == other.feedURL
  }

  var body: some View {
    let (id, router) = (show.id, app.router)
    if show.isSubscribed {
      Section {
        SubMenu("Автозагрузка", .download) {
          ForEach(AutoDownload.allCases, id: \.self) { rule in
            MenuButton(rule.title, show.autoDownload == rule ? .check : nil) { app.setAutoDownload(rule, for: id) }
          }
        }
        MenuButton("Когда выпуск закончился", .queue) { router.sheet = .endRule(.show(id)) }
        MenuButton("Язык подкаста", .globe) { router.sheet = .speechLanguage(id, then: nil) }
      }
    }
    Section {
      MenuButton("Загрузить выпуски", .archive) { router.push(.many(id)) }
      MenuButton("Обновить", .restore) { Task { _ = await app.reload(id) } }
      if !show.feedURL.isPersonalFeed { MenuButton("Скопировать ссылку", .link) { app.copyLink(show.feedURL) } }
    }
    MenuButton(show.isSubscribed ? "Отписаться" : "Подписаться", show.isSubscribed ? .close : .plus, isDangerous: show.isSubscribed) {
      app.toggleSubscription(show)
    }
  }
}

/// And for one that was found.
struct FoundMenu: View, Equatable {
  var show: DirectoryShow
  /// It is in the library already.
  var own: Show?
  var app: AppModel

  nonisolated static func == (one: Self, other: Self) -> Bool {
    one.show.feedURL == other.show.feedURL
      && one.own.map { ShowMenu(show: $0, app: one.app) } == other.own.map { ShowMenu(show: $0, app: other.app) }
  }

  var body: some View {
    if let own {
      ShowMenu(show: own, app: app)
    } else {
      MenuButton("Подписаться", .plus) { app.follow(show) }
      MenuButton("Скопировать ссылку", .link) { app.copyLink(show.feedURL) }
    }
  }
}

extension AppModel {
  /// «Воспроизвести следующим»: to the head of the queue.
  func playNext(_ id: EpisodeID, isQueued: Bool) {
    if !isQueued { downloads.allow(id) }
    Task {
      if !isQueued { guard (try? await library.enqueue(id)) != nil else { return } }
      // Of a book the file where the listener is stands in the queue.
      let row = book(of: id).flatMap { books[$0]?.partID } ?? id
      guard (try? await library.move(row, to: 0)) != nil else { return }
      router.toast = book(of: id) == nil ? String(localized: "Выпуск заиграет следующим") : String(localized: "В очереди")
    }
  }

  func copyLink(_ url: URL) {
    UIPasteboard.general.string = url.absoluteString
    router.toast = String(localized: "Ссылка скопирована")
  }

  /// Loads the show into the library first, which may take a while.
  func follow(_ show: DirectoryShow) {
    router.toast = String(localized: "Добавляем подкаст…")
    Task {
      do { await subscribe(try await add(show.feedURL.absoluteString), title: show.title) } catch {
        router.toast = String(localized: "Не удалось загрузить подкаст")
      }
    }
  }
}
