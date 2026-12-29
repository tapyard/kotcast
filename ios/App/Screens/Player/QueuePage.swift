import DesignSystem
import Library
import SwiftUI

struct QueuePage: View {
  @Environment(AppModel.self) private var app
  @State private var queue: [EpisodeItem]?

  var body: some View {
    let (playback, router) = (app.playback, app.router)
    let rule = app.settings.endRule
    Page(.large("Очередь")) {
      PageSection(
        "Когда выпуск закончится",
        footer: rule == .queue
          ? "Если очередь пуста, продолжим непрослушанным выпуском этого подкаста."
          : "Это общее правило для всех подкастов."
      ) {
        Card { Row(rule.title) { router.sheet = .endRule(.everywhere) } }
      }
      if let item = playback.item {
        PageSection("Сейчас") { EpisodeCell(item.row, .next) }
      }
      PageSection("Дальше") {
        if let queue { upcoming(queue) }
      } trailing: {
        TextButton("Добавить", icon: .plus) { router.push(.pick) }
      }
      if playback.item != nil {
        Row("Только на этот раз", subtitle: playback.endRule.title, icon: .queue) { router.sheet = .endRule(.once) }
      }
    }
    .task { for await new in app.library.queue() { queue = new } }
  }

  @ViewBuilder private func upcoming(_ items: [EpisodeItem]) -> some View {
    if !items.isEmpty {
      ReorderableRows(items, move: move) { EpisodeCell($0, .queue) }
    } else if let next = app.playback.next {
      Note("Очередь пуста. По правилу дальше заиграет:")
      EpisodeCell(next, .next)
    } else {
      EmptyState("Очередь пуста", text: "Выберите, что послушать дальше.") {
        ActionButton("Добавить выпуски", icon: .plus, kind: .primary) { app.router.push(.pick) }
      }
    }
  }

  private func move(from: Int, to: Int) {
    guard var items = queue, items.indices.contains(from), items.indices.contains(to) else { return }
    let item = items.remove(at: from)
    items.insert(item, at: to)
    // At once: until the library answers the row would jump back.
    queue = items
    app.moveInQueue(item.id, to: to)
  }
}
