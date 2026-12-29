import AudioCore
import DesignSystem
import Library
import SwiftUI

/// What «Библиотека» shows of the server: its libraries and what was begun.
struct ServerShelves: View {
  var libraries: [ServerLibrary]
  var counts: [String: Int]
  var begun: [ServerBegun]
  @Environment(AppModel.self) private var app

  var body: some View {
    let router = app.router
    VStack(alignment: .leading, spacing: 0) {
      ShelfCard(.verbatim(ServerAccount.title)) {
        if libraries.isEmpty {
          NoLibraries()
        } else {
          // Without a network the whole app says so, and a login is asked for beside the title.
          if app.server.state == .ready, let error = app.sync.error, error != .offline { ServerNotice().padding(.top, -12).padding(.bottom, 10) }
          Card {
            LibraryRows(libraries: Array(libraries.prefix(2)), counts: counts)
            if libraries.count > 2 { Row("Все библиотеки", icon: .archive) { router.push(.serverLibraries) } }
          }
        }
      } beside: {
        if app.server.state == .needsLogin {
          TextButton("Войти", isSmall: true) { router.push(.serverLogin) }
        } else {
          TextButton("Сервер", isSmall: true) { router.push(.server) }
        }
      }
      if !begun.isEmpty {
        Shelf("Продолжить", begun, emptyText: .verbatim("")) {
          router.push(.serverBegun)
        } row: {
          BegunCell(begun: $0)
        }
      }
    }
  }
}

private struct LibraryRows: View {
  var libraries: [ServerLibrary]
  var counts: [String: Int]
  @Environment(AppModel.self) private var app

  var body: some View {
    ForEach(libraries) { library in
      Row(.verbatim(library.name), icon: library.kind == .books ? .shelf : .podcasts, value: counts[library.id].map(String.init)) {
        app.router.push(.serverLibrary(library))
      }
    }
  }
}

/// Before the first answer, or when there is nothing for this listener.
private struct NoLibraries: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let sync = app.sync
    if sync.isRefreshing {
      LoadingState(height: 104)
    } else if let error = sync.error, error != .needsLogin {
      FailureState(app.words(for: error, else: "Не удалось обновить библиотеку")) { Task { await sync.refresh() } }
    } else {
      Note("Нет доступных библиотек").padding(.vertical, 10)
    }
  }
}

/// Above rows that stay: why they may be old.
struct ServerNotice: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    if app.server.state == .needsLogin {
      Notice("Сеанс завершён. Войдите снова.", button: "Войти") { app.router.push(.serverLogin) }
    } else if let error = app.sync.error {
      Notice(app.words(for: error, else: "Не удалось обновить библиотеку"), button: "Повторить") { Task { await app.sync.refresh() } }
    }
  }
}

/// «Все библиотеки»
struct ServerLibrariesPage: View {
  @Environment(AppModel.self) private var app
  @State private var libraries: [ServerLibrary]?
  @State private var counts: [String: Int] = [:]

  var body: some View {
    Page(.large("Все библиотеки"), spacing: 20, refresh: { [sync = app.sync] in await sync.refresh() }) {
      if let libraries {
        ServerNotice()
        PageSection {
          if libraries.isEmpty { NoLibraries() } else { Card { LibraryRows(libraries: libraries, counts: counts) } }
        }
      }
    }
    .task { for await new in app.library.serverLibraries() { libraries = new } }
    .task { for await new in app.library.serverCounts() { counts = new } }
  }
}

/// «Продолжить»: all of it.
struct ServerBegunPage: View {
  @Environment(AppModel.self) private var app
  @State private var begun: [ServerBegun]?

  var body: some View {
    Page(.large("Продолжить"), refresh: { [sync = app.sync] in await sync.refresh() }) {
      if let begun { ShelfRows(begun) { BegunCell(begun: $0) } } else { LoadingState() }
    }
    .task { for await new in app.library.serverBegun() { begun = new } }
  }
}

/// A book or an episode of a podcast, with the place in the whole of it. A press on the row opens its page.
private struct BegunCell: View {
  var begun: ServerBegun
  @Environment(AppModel.self) private var app

  var body: some View {
    let (item, episode) = (begun.item, begun.episodeID)
    let data = EpisodeRowData(
      title: begun.episode?.title ?? item.title, cover: app.covers.image(item.artworkURL), date: nil,
      progress: .left(max(0, begun.duration - begun.position)),
      download: episode.map(app.downloadState) ?? app.downloadState(ofBook: item.showID))
    ShelfRow(
      data, show: episode == nil ? "" : item.title, place: ShelfRow.Place(position: begun.position, duration: begun.duration),
      isPlaying: episode.map { app.isPlaying($0) } ?? app.isPlaying(book: item.showID)
    ) {
      app.router.push(episode.map { .episode($0) } ?? .serverItem(item))
    } play: {
      if let episode { app.play(episode) } else { app.withBook(item) { app.play($0) } }
    }
    .modifier(HeldBook(item: episode == nil ? item : nil, place: nil))
  }
}

/// The menu of a book of the server, also of one that was never opened.
struct HeldBook: ViewModifier {
  /// `nil`: no book, and no menu.
  var item: ServerItem?
  var place: ServerPlace?
  @Environment(AppModel.self) private var app

  func body(content: Content) -> some View {
    if let item { content.heldMenu(BookMenu(item, place: place, in: app)) } else { content }
  }
}
