import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Добавить в очередь»: several in a row, a second press takes one away again.
struct PickPage: View {
  private struct Question: Equatable {
    var query: String
    var stored: Set<EpisodeID>
    var current: EpisodeID?
  }

  @Environment(AppModel.self) private var app
  @State private var query = ""
  /// The answer, and what it was asked for.
  @State private var picks: EpisodePicks?
  @State private var answered = ""
  @State private var queued: Set<EpisodeID> = []

  var body: some View {
    let question = Question(
      query: query.trimmingCharacters(in: .whitespacesAndNewlines),
      stored: app.completeDownloads, current: app.playback.item?.id)
    Page(.inline("Добавить в очередь")) {
      Field("Выпуск или подкаст", text: $query, kind: .search)
      if let picks {
        if answered.isEmpty { groups(picks) } else { found(picks.found) }
      }
    }
    .task(id: question) {
      for await new in app.library.picks(matching: question.query, stored: question.stored, except: question.current) {
        (picks, answered) = (new, question.query)
      }
    }
    .task { for await new in app.library.queue() { queued = Set(new.map(\.id)) } }
  }

  @ViewBuilder private func groups(_ picks: EpisodePicks) -> some View {
    if picks.begun.isEmpty, picks.stored.isEmpty, picks.rest.isEmpty {
      EmptyState("Пока нечего добавить", text: "Подпишитесь на подкаст, и его выпуски появятся здесь.") {
        ActionButton("Найти подкаст", icon: .search) { app.router.openSearch(.directories) }
      }
    } else {
      group("Начатые", picks.begun)
      group("Загруженные", picks.stored)
      group("Остальные", picks.rest)
    }
  }

  @ViewBuilder private func group(_ title: LocalizedStringResource, _ items: [EpisodeItem]) -> some View {
    if !items.isEmpty { PageSection(title) { rows(items) } }
  }

  @ViewBuilder private func found(_ items: [EpisodeItem]) -> some View {
    if items.isEmpty {
      EmptyState("Ничего не нашлось", text: "Ищем среди ваших подкастов.") {
        ActionButton("Искать в каталогах", icon: .search) { app.router.openSearch(.directories, words: query) }
      }
    } else {
      rows(items)
    }
  }

  private func rows(_ items: [EpisodeItem]) -> some View {
    EpisodeRows(items) { EpisodeCell($0, .pick, isQueued: queued.contains($0.id)) }
  }
}
