import DesignSystem
import Library
import SwiftUI

struct NewPage: View {
  @Environment(AppModel.self) private var app
  @State private var items: [EpisodeItem]?
  @State private var hasFailed = false
  /// Pressed just now; the settings follow.
  @State private var choice: Bool?

  private var showsCalendar: Bool { choice ?? app.settings.showsCalendar }

  var body: some View {
    Page(.root("Новое"), refresh: { await refresh() }) {
      if let items {
        if items.isEmpty {
          EmptyState(
            "Что послушаем?", text: "Подпишитесь на первый подкаст. Новые выпуски появятся здесь.", mood: .listening
          ) {
            ActionButton("Найти подкаст", icon: .search, kind: .primary) { app.router.openSearch(.directories) }
            TextButton("Добавить по ссылке") { app.router.sheet = .addByLink }
          }
        } else {
          SegmentedControl(
            [Choice(false, "Список"), Choice(true, "Календарь")],
            selection: Binding(get: { showsCalendar }, set: { show(calendar: $0) })
          )
          .padding(.bottom, 5)
          if hasFailed { FailureState("Не удалось обновить подкасты") { Task { await refresh() } } }
          if showsCalendar { ReleaseCalendar() } else { EpisodeRows(items) { EpisodeCell($0) } }
        }
      } else {
        LoadingState()
      }
    } actions: {
      BarButton(.queue, "Очередь") { app.router.push(.queue) }
      BarButton(.gear, "Настройки") { app.router.push(.settings) }
    }
    .task { for await new in app.library.timeline(limit: 100) { items = new } }
    // Another page may have had more luck since.
    .onChange(of: app.settings.lastRefresh) { hasFailed = false }
  }

  private func show(calendar isOn: Bool) {
    choice = isOn
    app.playback.change { $0.showsCalendar = isOn }
  }

  private func refresh() async {
    hasFailed = false
    hasFailed = await app.reloadAll() == .failed
  }
}

extension AppModel {
  var noNetwork: String { network.isOff ? String(localized: "Включён офлайн-режим") : String(localized: "Нет сети") }

  /// Why a link did not become a podcast.
  func words(for error: any Error) -> String {
    network.isOff && error as? LinkError == .offline ? noNetwork : error.localizedDescription
  }

  /// `failed` only when no feed came at all: one that is gone must not trouble the lists.
  func reloadAll() async -> RefreshResult { said(await feeds.refreshAll()) }

  func reload(_ id: ShowID) async -> RefreshResult { said(await feeds.refresh(id)) }

  private func said(_ result: RefreshResult) -> RefreshResult {
    if result == .offline { router.toast = noNetwork }
    Task { await autos.update() }
    return result
  }
}
