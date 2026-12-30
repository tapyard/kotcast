import DesignSystem
import Library
import SwiftUI
import UniformTypeIdentifiers

/// «Импорт и экспорт»
struct TransferPage: View {
  @Environment(AppModel.self) private var app
  @State private var isChoosing = false
  /// Among the subscriptions there are feeds with a secret of the listener.
  @State private var hasPersonal = false

  var body: some View {
    let transfer = app.transfer
    Page(.large("Импорт и экспорт"), isGrouped: true) {
      if let work = transfer.work { WorkStatus(work: work).padding(.top, 12) }
      if transfer.work == nil, !transfer.failed.isEmpty {
        PageSection("Не удалось добавить") {
          Card {
            ForEach(transfer.failed, id: \.self) { feed in
              Row(.verbatim(feed.title), subtitle: .verbatim(feed.url), accessory: .none) { app.add(transfer.failed) }.lineLimit(2)
            }
          }
        } trailing: {
          TextButton("Повторить", isSmall: true) { app.add(transfer.failed) }
        }
      }
      PageSection("Экспорт", footer: hasPersonal
        ? "Аудио и настройки прокси не экспортируются. В файлы попадут ваши личные ссылки на платные подкасты: не передавайте их другим."
        : "Аудио и настройки прокси не экспортируются.") {
        Card {
          Row("Все данные", subtitle: "Подписки, история, очередь, заметки и расшифровки", value: "kotcast") { app.export(.all) }
          Row(LocalizedStringResource("Подписки.OPML", defaultValue: "Подписки"), value: "OPML") { app.export(.subscriptions) }
          Row("История прослушивания", value: "CSV") { app.export(.history) }
          Row("Заметки", value: "Markdown") { app.export(.notes) }
          Row("Расшифровки", value: "WebVTT") { app.export(.transcripts) }
        }
        .disabled(transfer.work != nil)
      }
      PageSection("Импорт", footer: "Подойдут файлы kotcast, OPML из другого приложения и CSV с историей.") {
        Card { Row("Выбрать файл", icon: .plus) { isChoosing = true } }.disabled(transfer.work != nil)
      }
    }
    .task { for await shows in app.library.shows() { hasPersonal = shows.contains { $0.feedURL.isPersonalFeed } } }
    // Lists of subscriptions come under many names, and what is inside is looked at anyway.
    .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.data]) { if case .success(let url) = $0 { app.openFile(url) } }
  }
}

/// «Добавляем подкасты · 3 из 23», also in the first launch.
struct WorkStatus: View {
  var work: TransferState.Work

  var body: some View {
    switch work {
    case .exporting: TranscriptStatus(String(localized: "Создаём файл"), share: nil)
    case .importing(let done, let feeds?):
      TranscriptStatus(String(localized: "Добавляем подкасты · \(Int((done * Double(feeds)).rounded())) из \(feeds)"), share: done)
    case .importing(let done, nil): TranscriptStatus(String(localized: "Импортируем данные · \(Format.percent(done))"), share: done)
    }
  }
}
