import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Хранилище»: what the audio takes, the limit, and what can go.
struct StoragePage: View {
  @Environment(AppModel.self) private var app
  @State private var rows: [EpisodeItem] = []

  var body: some View {
    let stored = Set(app.downloads.stored.keys)
    let used = app.bytes(of: stored)
    let limit = app.settings.audioLimit
    let share = limit.bytes.map { Double(used) / Double($0) }
    let clearable = app.bytes(of: stored.filter { !app.isKept($0) })
    Page(.large("Хранилище"), isGrouped: true) {
      UsageBlock(
        Format.size(bytes: used), of: limit.bytes.map { "из \(Format.size(bytes: $0))" } ?? "аудио", share: share
      )
      .padding(.top, 23)
      if let share, share > 0.94 {
        Note("Кэш почти заполнен.").padding(.top, 11)
      }
      PageSection("Лимит кэша", footer: "Учитываются все загруженные выпуски.") {
        LimitSlider()
        Card {
          Row("Свой размер", value: limit.isOwn ? limit.size : nil, isOn: limit.isOwn) { app.router.sheet = .audioLimit }
        }
        .padding(.top, 10)
      }
      if clearable > 0 {
        ActionButton("Очистить кэш · \(Format.size(bytes: clearable))", icon: .trash, kind: .danger, isWide: true) {
          app.clear(stored, isAll: true)
        }
        .padding(.top, 20)
      }
      HowItWorks()
      PageSection("По подкастам") {
        if stored.isEmpty {
          Note("Загруженных выпусков нет.")
        } else {
          Card { ForEach(shows) { StoredShow(id: $0.id, bytes: $0.bytes) } }
        }
      }
      BesidesAudio()
    }
    .task(id: stored) { for await new in app.library.episodes(among: stored) { rows = new } }
  }

  private struct Amount: Identifiable {
    var id: ShowID
    var bytes: Int64
  }

  /// The largest first.
  private var shows: [Amount] {
    // Of a book one row stands for all of its files.
    Dictionary(grouping: rows, by: \.showID).map { Amount(id: $0, bytes: app.bytes(of: app.books[$0]?.files.map(\.id) ?? $1.map(\.id))) }
      .filter { $0.bytes > 0 }.sorted { ($0.bytes, $0.id.rawValue) > ($1.bytes, $1.id.rawValue) }
  }
}

extension AudioLimit {
  /// `20 ГБ`
  fileprivate var size: String { Format.size(bytes: bytes ?? 0) }
  fileprivate static let choices = presets + [.none]
  fileprivate var isOwn: Bool { !Self.choices.contains(self) }

  /// Among `choices`: 7 GB stands between 5 and 10, and the more it is above 15, the nearer to «Без лимита».
  fileprivate var place: Double {
    guard case .gigabytes(let count) = self else { return Double(Self.choices.count - 1) }
    return count <= 15 ? Double(count - 5) / 5 : 3 - 15 / Double(count)
  }
}

private struct LimitSlider: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let limit = app.settings.audioLimit
    StepSlider(
      "Лимит кэша", steps: AudioLimit.presets.map { .verbatim($0.size) } + ["Без лимита"], place: limit.place,
      own: limit.isOwn ? limit.size : nil
    ) { step in Task { await app.setLimit(AudioLimit.choices[step]) } }
  }
}

/// «Свой размер»
struct AudioLimitSheet: View {
  @Environment(AppModel.self) private var app
  @State private var text = ""
  @State private var isWrong = false

  var body: some View {
    Sheet("Сколько места для аудио?") {
      Field("Гигабайты", text: $text, kind: .number, submit: save)
      if isWrong { InlineError("Введите от 1 до 2000 ГБ") }
      Note("Загружено \(Format.size(bytes: app.bytes(of: app.downloads.stored.keys))), свободно на iPhone \(Format.size(bytes: StorageKeeper.freeOnPhone())).")
        .padding(.top, 8)
      ActionButton("Сохранить", kind: .primary, isWide: true, action: save).padding(.top, 14)
    }
    .onAppear { if case .gigabytes(let count) = app.settings.audioLimit { text = String(count) } }
    .onChange(of: text) { isWrong = false }
  }

  private func save() {
    guard let count = Int(text.trimmingCharacters(in: .whitespaces)), AudioLimit.allowed.contains(count) else {
      isWrong = true
      return AccessibilityNotification.Announcement(String(localized: "Введите от 1 до 2000 ГБ")).post()
    }
    app.router.sheet = nil
    Task { await app.setLimit(.gigabytes(count)) }
  }
}

/// What `StorageKeeper` and `AutoDownloads` do, in words. The order is that of `StoragePlanner`.
private struct HowItWorks: View {
  var body: some View {
    PageSection(
      "Как работает кэш",
      footer: "Сохранённые и текущий выпуски при этом остаются. Выпуски из «Загрузить выпуски» тоже, пока вы их не прослушаете."
    ) {
      Note(
        "Выпуск загружается на iPhone, пока вы слушаете, и потом играет без сети. Через сутки после прослушивания он удаляется. Если лимит заполнен раньше, выпуски удаляются в таком порядке:"
      )
      .padding(.bottom, 10)
      Card {
        OrderRow(1, "Прослушанные")
        OrderRow(2, "Загруженные автоматически", subtitle: "Те, что вы не включали, сначала самые старые")
        OrderRow(3, "Начатые и загруженные вручную", subtitle: "Сначала те, что вы давно не слушали")
        OrderRow(4, "Следующий выпуск")
      }
    }
  }
}

/// «Вне лимита»: the speech model and the transcripts.
private struct BesidesAudio: View {
  @Environment(AppModel.self) private var app
  @State private var texts: Int64 = 0

  var body: some View {
    PageSection("Вне лимита", footer: "Расшифровки остаются после удаления аудио.") {
      Card {
        Row("Модель речи", icon: .disk, value: Format.size(bytes: app.transcription.model.loadedByteCount)) { app.router.push(.speechModel) }
        Row("Расшифровки", icon: .transcript, value: Format.size(bytes: texts)) { app.router.push(.transcripts) }
      }
    }
    .task { for await rows in app.library.transcriptRows() { texts = rows.reduce(0) { $0 + $1.byteCount } } }
  }
}

private struct StoredShow: View {
  var id: ShowID
  var bytes: Int64
  @Environment(AppModel.self) private var app
  @State private var show: Show?

  var body: some View {
    StoredShowRow(name: show?.title ?? " ", size: Format.size(bytes: bytes), cover: app.covers.image(show?.artworkURL)) {
      app.router.push(.storedEpisodes(id))
    }
    .task { for await new in app.library.show(id) { show = new } }
  }
}

/// «Загруженные» of one podcast.
struct StoredEpisodesPage: View {
  var id: ShowID
  @Environment(AppModel.self) private var app
  @State private var show: Show?
  @State private var rows: [EpisodeItem]?

  var body: some View {
    let stored = Set(app.downloads.stored.keys)
    let mine = (rows ?? []).filter { $0.showID == id && stored.contains($0.id) }
    let clearable = app.bytes(of: mine.map(\.id).filter { !app.isKept($0) })
    Page(.large(.verbatim(show?.title ?? ""))) {
      PageSection("Загруженные") {
        if clearable > 0 {
          ActionButton("Удалить загрузки · \(Format.size(bytes: clearable))", icon: .trash, kind: .danger, isWide: true) {
            app.clear(Set(mine.map(\.id)), isAll: false)
          }
        }
        if rows != nil, mine.isEmpty { Note("Загрузок нет.") }
        EpisodeRows(mine) { StoredEpisode(item: $0) }
      }
    }
    .task { for await new in app.library.show(id) { show = new } }
    .task(id: stored) {
      // Of a book each file, and not the one that stands for it.
      for await new in app.isBook(id) ? app.library.episodes(of: id) : app.library.episodes(among: stored) { rows = new }
    }
  }
}

private struct StoredEpisode: View {
  var item: EpisodeItem
  @Environment(AppModel.self) private var app

  var body: some View {
    let manage = { app.router.sheet = .storedActions(item.id) }
    EpisodeRow(
      app.rowData(item, isFile: true), variant: .storage(size: Format.size(bytes: app.downloads.stored[item.id]?.bytes ?? 0)), open: manage,
      action: manage)
  }
}

/// «Управление выпуском»
struct StoredActionsSheet: View {
  var id: EpisodeID
  @Environment(AppModel.self) private var app
  @State private var item: EpisodeItem?

  var body: some View {
    Sheet(.verbatim(item?.title ?? "")) {
      Rows {
        Row("О выпуске", icon: .info) { app.router.push(.episode(id)) }
        if let item, item.book == nil { SavedRow(item: item) }
        if app.downloads.canDelete(id) {
          Row(
            "Удалить загрузку", icon: .trash, value: Format.size(bytes: app.downloads.stored[id]?.bytes ?? 0), accessory: .none
          ) {
            app.router.sheet = nil
            app.deleteDownload(id)
          }
        }
      }
      if !app.downloads.canDelete(id) {
        Note("Этот выпуск сейчас играет. Его загрузку удалить нельзя.").padding(.top, 8)
      }
    }
    .task { for await new in app.library.row(id) { item = new } }
  }
}
