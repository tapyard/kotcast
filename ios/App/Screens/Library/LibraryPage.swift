import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Библиотека»: the queue, what was saved and what was heard last, two of each, and the ways to the whole lists.
struct LibraryPage: View {
  @Environment(AppModel.self) private var app
  @State private var queue: [EpisodeItem]?
  @State private var saved: [EpisodeItem]?
  @State private var recent: [EpisodeItem]?
  // Of the server.
  @State private var libraries: [ServerLibrary]?
  @State private var counts: [String: Int]?
  @State private var begun: [ServerBegun]?

  var body: some View {
    let router = app.router
    let hasServer = app.server.state != .none
    let sync = app.sync
    let refresh: @MainActor @Sendable () async -> Void = { await sync.refresh() }
    Page(.root("Библиотека"), refresh: hasServer ? refresh : nil) {
      // Together, or they would push each other down.
      if let queue, let saved, let recent, let libraries, let counts, let begun {
        Shelf("Очередь", queue, emptyText: "Очередь пуста") {
          router.push(.queue)
        } row: {
          ShelfCell(item: $0)
        } beside: {
          TextButton("Добавить") { router.push(.pick) }
        }
        if hasServer { ServerShelves(libraries: libraries, counts: counts, begun: begun) }
        Shelf("Сохранённые", saved, emptyText: "Нет сохранённых выпусков") {
          router.push(.saved)
        } row: {
          ShelfCell(item: $0)
        }
        Shelf("Недавние", recent, emptyText: "Нет прослушанных выпусков") {
          router.push(.recent)
        } row: {
          ShelfCell(item: $0, isRecent: true)
        }
        ShelfLinks {
          ShelfLink("Заметки", .notes) { router.push(.notes) }
          ShelfLink("Загруженные", .download) { router.push(.downloaded) }
        }
        if !hasServer { ShelfLinks { ShelfLink(.verbatim("Audiobookshelf"), .link) { router.push(.serverLogin) } } }
      }
    } actions: {
      BarButton(.gear, "Настройки") { router.push(.settings) }
    }
    .task { for await new in app.library.queue() { queue = new } }
    .task { for await new in app.library.saved() { saved = new } }
    .task { for await new in app.library.recent(limit: 2) { recent = new } }
    .task { for await new in app.library.serverLibraries() { libraries = new } }
    .task { for await new in app.library.serverCounts() { counts = new } }
    .task { for await new in app.library.serverBegun(limit: 2) { begun = new } }
  }
}

/// An episode on a shelf. A view of its own, so that a download redraws only its row.
struct ShelfCell: View {
  var item: EpisodeItem
  /// With the place where the listener stopped.
  var isRecent = false
  @Environment(AppModel.self) private var app

  var body: some View {
    ShelfRow(app.rowData(item), show: item.book == nil ? item.showTitle : "", place: place, isPlaying: app.isPlaying(item.id)) {
      // «Недавние»: a press goes on from that place. A book opens its page everywhere.
      if place == nil || item.book != nil {
        app.router.push(app.page(of: item))
      } else if app.isPlaying(item.id) {
        app.router.openPlayer()
      } else {
        app.play(item.id)
      }
    } play: {
      app.play(item.id)
    }
    .modifier(HeldEpisode(item: item))
  }

  private var place: ShelfRow.Place? {
    guard isRecent else { return nil }
    if let book = item.book { return book.isFinished || book.position <= 0 ? nil : ShelfRow.Place(position: book.position, duration: book.duration) }
    guard !item.isFinished, item.listedPosition > 0 else { return nil }
    return item.duration.map { ShelfRow.Place(position: item.listedPosition, duration: $0) }
  }
}
