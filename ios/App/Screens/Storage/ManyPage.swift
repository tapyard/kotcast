import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Загрузить выпуски»: all of a podcast, those of some days, or from one episode to another.
struct ManyPage: View {
  private enum Part { case all, days, episodes }
  private enum End { case first, last }

  /// What the room is asked for.
  private struct Question: Equatable {
    var ids: [EpisodeID]
    var limit: AudioLimit
  }

  var id: ShowID
  @Environment(AppModel.self) private var app
  /// The newest first.
  @State private var all: [EpisodeItem]?
  @State private var part = Part.all
  @State private var days: (first: Date, last: Date)?
  @State private var ends: (first: EpisodeID, last: EpisodeID)?
  @State private var withFinished = false
  @State private var choosing: End?
  @State private var query = ""
  @State private var room: AppModel.Room?

  var body: some View {
    Page(.large("Загрузить выпуски"), isGrouped: true) {
      if let all {
        if all.isEmpty {
          Note("Пока нет выпусков.")
        } else if let choosing {
          list(all, choosing)
        } else {
          let waiting = app.waiting(of: all)
          let many = many(all, waiting)
          if !waiting.isEmpty { progress(waiting) }
          choice(all)
          summary(many)
            .task(id: Question(ids: many.episodes.map(\.id), limit: app.settings.audioLimit)) { room = await app.room(for: many) }
        }
      } else {
        LoadingState()
      }
    }
    .task { for await new in app.library.loadable(of: id) { all = new } }
  }

  private func many(_ all: [EpisodeItem], _ waiting: [EpisodeID]) -> ManyEpisodes {
    let chosen: ManyEpisodes.Part =
      switch part {
      case .all: .all
      case .days: .days(day(.first, all), day(.last, all))
      case .episodes: .between(end(.first, all).id, end(.last, all).id)
      }
    return ManyEpisodes(
      all, part: chosen, withFinished: withFinished, asked: Set(waiting).union(app.downloads.queue.wishes),
      stored: app.downloads.stored.mapValues { ($0.bytes, $0.isComplete) })
  }

  // MARK: - The choice

  private func choice(_ all: [EpisodeItem]) -> some View {
    PageSection {
      Card {
        SegmentedControl([Choice(.all, "Все"), Choice(.days, "По датам"), Choice(.episodes, "По выпускам")], selection: $part)
        if part == .days {
          let (oldest, newest) = (published(all).min() ?? .now, max(published(all).max() ?? .now, .now))
          DateRow("С", date: Binding(get: { day(.first, all) }, set: { days = ($0, day(.last, all)) }), in: oldest...newest)
          DateRow("По", date: Binding(get: { day(.last, all) }, set: { days = (day(.first, all), $0) }), in: oldest...newest)
        } else if part == .episodes {
          Row("С выпуска", subtitle: .verbatim(name(end(.first, all)))) { choosing = .first }
          Row("По выпуск", subtitle: .verbatim(name(end(.last, all)))) { choosing = .last }
        }
        SwitchRow("Включая прослушанные", isOn: $withFinished)
      }
    }
  }

  private func published(_ all: [EpisodeItem]) -> [Date] { all.compactMap(\.publishedAt) }

  private func day(_ end: End, _ all: [EpisodeItem]) -> Date {
    if let days { return end == .first ? days.first : days.last }
    return end == .first ? published(all).min() ?? .now : .now
  }

  /// Until something is chosen: from the oldest to the newest.
  private func end(_ end: End, _ all: [EpisodeItem]) -> EpisodeItem {
    let id = ends.map { end == .first ? $0.first : $0.last }
    return all.first { $0.id == id } ?? (end == .first ? all[all.count - 1] : all[0])
  }

  private func name(_ item: EpisodeItem) -> String { item.title + (item.publishedAt.map { " · " + Format.shortDate($0) } ?? "") }

  private func list(_ all: [EpisodeItem], _ choosing: End) -> some View {
    let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let found = words.isEmpty ? all : all.filter { $0.title.localizedStandardContains(words) }
    return PageSection(choosing == .first ? "С выпуска" : "По выпуск") {
      Field("Поиск", text: $query, kind: .search)
      if found.isEmpty { Note("Ничего не нашлось").padding(.top, 16) }
      EpisodeRows(found, hasFullLines: true) { item in
        Row(
          .verbatim(item.title), subtitle: item.publishedAt.map { .verbatim(Format.shortDate($0)) },
          accessory: .check(item.id == end(choosing, all).id)
        ) {
          ends = choosing == .first ? (item.id, end(.last, all).id) : (end(.first, all).id, item.id)
          close()
        }
      }
    } trailing: {
      TextButton("Отменить", isSmall: true, action: close)
    }
  }

  private func close() {
    choosing = nil
    query = ""
  }

  // MARK: - How much, and the load

  @ViewBuilder private func summary(_ many: ManyEpisodes) -> some View {
    let count = many.episodes.count
    VStack(alignment: .leading, spacing: 0) {
      if count == 0 {
        Note(withFinished ? "Все эти выпуски уже загружены или загружаются." : "Все непрослушанные выпуски уже загружены или загружаются.")
      } else {
        let size = Format.size(bytes: many.bytes)
        Text("\(Format.plural(count, "выпуск", "выпуска", "выпусков", english: "episode")), около \(size)").textRole(.strong)
        switch room {
        case .phone(let free):
          InlineError("Не хватит места: для загрузки свободно \(Format.size(bytes: free)).").padding(.top, 6)
          Row("Хранилище", icon: .disk) { app.router.push(.storage) }
        case .limit:
          Note("Это больше лимита кэша (\(Format.size(bytes: app.settings.audioLimit.bytes ?? 0))).").padding(.top, 6)
          button("Убрать лимит и загрузить", many) { await app.setLimit(.none) }
        case .fits, nil:
          Note(app.newEpisodes == .anywhere ? "Выпуски останутся, пока вы их не прослушаете." : "Загрузим по Wi-Fi. Выпуски останутся, пока вы их не прослушаете.")
            .padding(.top, 6)
          button("Загрузить", many) {}.disabled(room == nil)
        }
      }
    }
    .padding(.horizontal, 4).padding(.top, 20)
  }

  private func button(_ title: LocalizedStringResource, _ many: ManyEpisodes, before: @escaping () async -> Void) -> some View {
    ActionButton(title, icon: .download, kind: .primary, isWide: true) {
      Task {
        await before()
        await app.loadMany(many.episodes)
      }
    }
    .padding(.top, 14)
  }

  private var status: LocalizedStringResource {
    app.network.isOff ? "Включён офлайн-режим" : !app.network.isOnline ? "Ожидание сети" : app.downloads.mayLoadMany ? "Загружаем выпуски" : "Ожидание Wi-Fi"
  }

  private func progress(_ waiting: [EpisodeID]) -> some View {
    PageSection {
      Card {
        VStack(alignment: .leading, spacing: 4) {
          Text(status).textRole(.body)
          Text("Осталось: \(waiting.count)").textRole(.note).foregroundStyle(.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        Row("Остановить загрузку", icon: .close, accessory: .none) { app.stopMany(waiting) }
      }
    }
  }
}
