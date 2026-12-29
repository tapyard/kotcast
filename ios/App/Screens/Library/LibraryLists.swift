import AudioCore
import DesignSystem
import Library
import SwiftUI

struct SavedPage: View {
  @Environment(AppModel.self) private var app
  @State private var items: [EpisodeItem]?

  var body: some View {
    Page(.large("Сохранённые")) {
      if let items {
        if items.isEmpty {
          EmptyState("Нет сохранённых выпусков", text: "Нажмите «Сохранить» на странице выпуска. Он загрузится и останется на iPhone.")
        }
        EpisodeRows(items) { EpisodeCell($0) }
      } else {
        LoadingState()
      }
    }
    .task { for await new in app.library.saved() { items = new } }
  }
}

struct RecentPage: View {
  @Environment(AppModel.self) private var app
  @State private var items: [EpisodeItem]?

  var body: some View {
    Page(.large("Недавние")) {
      if let items {
        if items.isEmpty { EmptyState("Нет прослушанных выпусков", text: "Здесь появится то, что вы слушали.") }
        ShelfRows(items) { ShelfCell(item: $0, isRecent: true) }
      } else {
        LoadingState()
      }
    }
    .task { for await new in app.library.recent() { items = new } }
  }
}

/// What is on the phone as a whole.
struct DownloadedPage: View {
  @Environment(AppModel.self) private var app
  @State private var items: [EpisodeItem]?

  var body: some View {
    Page(.large("Загруженные")) {
      if let items {
        if items.isEmpty { EmptyState("Нет загруженных выпусков", text: "Загруженные выпуски можно слушать без сети.") }
        EpisodeRows(items) { EpisodeCell($0) }
      } else {
        LoadingState()
      }
    }
    .task(id: app.completeDownloads) {
      for await new in app.library.episodes(among: app.completeDownloads) { items = new }
    }
  }
}
