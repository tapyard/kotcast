import DesignSystem
import Library
import SwiftUI

struct PodcastsPage: View {
  @Environment(AppModel.self) private var app
  @State private var shows: [Show]?
  @State private var latest: [ShowID: EpisodeItem] = [:]
  @State private var hasFailed = false

  var body: some View {
    Page(.root("Подкасты"), refresh: { await refresh() }) {
      if let shows {
        if shows.isEmpty {
          EmptyState("Пока нет подписок", text: "Здесь будут ваши подкасты.") {
            ActionButton("Найти подкаст", icon: .search, kind: .primary) { app.router.openSearch(.directories) }
          }
        } else if hasFailed {
          FailureState("Не удалось обновить подкасты") { Task { await refresh() } }
        }
        Rows {
          ForEach(shows) { show in
            FollowedShowCell(show: show, latest: latest[show.id])
          }
          Row("Добавить по ссылке", icon: .plus) { app.router.sheet = .addByLink }
        }
      } else {
        LoadingState()
      }
    } actions: {
      BarButton(.plus, "Добавить по ссылке") { app.router.sheet = .addByLink }
      BarButton(.gear, "Настройки") { app.router.push(.settings) }
    }
    .task {
      // Together at first, or the rows would grow under the eye.
      for await new in app.library.latestEpisodes() {
        latest = new
        break
      }
      for await new in app.library.shows() { shows = new }
    }
    .task { for await new in app.library.latestEpisodes() { latest = new } }
    // Another page may have had more luck since.
    .onChange(of: app.settings.lastRefresh) { hasFailed = false }
  }

  private func refresh() async {
    hasFailed = false
    hasFailed = await app.reloadAll() == .failed
  }
}
