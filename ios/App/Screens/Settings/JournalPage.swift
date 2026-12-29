import DesignSystem
import SwiftUI

/// «Журнал»: for the one who looks for a fault.
struct JournalPage: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let journal = JournalKeeper.shared
    Page(.large("Журнал"), isGrouped: true) {
      PageSection(footer: "Включите, повторите действие, при котором возникла ошибка, и отправьте файл разработчику.") {
        Card { SwitchRow("Записывать журнал", isOn: Binding(get: { journal.isOn }, set: { journal.set($0) })) }
      }
      if journal.isOn || journal.size > 0 {
        PageSection(
          footer: "В журнале есть адреса серверов, модель iPhone и работа приложения: загрузка, воспроизведение, расшифровка. Паролей, личных ссылок и текста выпусков в нём нет."
        ) {
          Card {
            Row("Экспортировать журнал", icon: .archive, value: Format.smallSize(bytes: journal.size), accessory: .none, action: export)
            Row("Удалить журнал", icon: .trash, accessory: .none) { journal.clear() }
          }
        }
      }
    }
    .task {
      while !Task.isCancelled {
        journal.measure()
        try? await Task.sleep(for: .seconds(2))
      }
    }
  }

  private func export() {
    let file = (try? AppModel.exportFolder()).flatMap { try? JournalKeeper.shared.makeFile(in: $0) }
    app.share([file].compactMap(\.self))
  }
}
