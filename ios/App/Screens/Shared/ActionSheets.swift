import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «…» on the page of an episode and in the player.
struct EpisodeActionsSheet: View {
  var id: EpisodeID
  @Environment(AppModel.self) private var app
  @State private var item: EpisodeItem?

  var body: some View {
    let isQueued = app.isQueued(id)
    Sheet(.verbatim(item?.title ?? "")) {
      Rows {
        if let book = app.book(of: id) {
          Row("Подробнее о книге", icon: .info) { app.router.push(.book(book)) }
        } else {
          Row("О выпуске", icon: .info) { app.router.push(.episode(id)) }
        }
        if app.isCurrent(id) {
          Row("Очередь", icon: .queue) { app.router.push(.queue) }
        } else {
          Row(isQueued ? "Убрать из очереди" : "В очередь", icon: .queue, accessory: .none) {
            app.toggleQueue(id, isQueued: isQueued)
          }
        }
        if let item {
          SavedRow(item: item)
          FinishedRow(item: item)
        }
        if app.transcription.state(of: id) == .complete {
          Row("Поделиться расшифровкой", icon: .transcript, accessory: .none) { app.shareTranscript(of: id) }
        }
      }
    }
    .task { for await new in app.library.row(id) { item = new } }
  }
}

/// «Сохранить», «Не сохранять»
struct SavedRow: View {
  var item: EpisodeItem
  @Environment(AppModel.self) private var app

  var body: some View {
    let isSaved = item.savedAt != nil
    Row(isSaved ? "Не сохранять" : "Сохранить", icon: isSaved ? .marked : .bookmark, accessory: .none, isOn: isSaved) {
      app.toggleSaved(item.id, isSaved: isSaved)
    }
  }
}

/// «Отметить прослушанным», «Отметить непрослушанным»
struct FinishedRow: View {
  var item: EpisodeItem
  @Environment(AppModel.self) private var app

  var body: some View {
    Row(item.isFinished ? "Отметить непрослушанным" : "Отметить прослушанным", icon: .check, accessory: .none) {
      app.setFinished(item.id, !item.isFinished)
    }
  }
}

/// «…» on the page of a show.
struct ShowActionsSheet: View {
  var id: ShowID
  @Environment(AppModel.self) private var app
  @State private var show: Show?
  @State private var hasArchive = false

  var body: some View {
    Sheet(.verbatim(show?.title ?? "")) {
      Rows {
        if let show {
          Row(show.isSubscribed ? "Отписаться" : "Подписаться", icon: .shelf, accessory: .none) {
            app.toggleSubscription(show)
          }
        }
        if hasArchive { Row("Архив", icon: .archive) { app.router.push(.archive(id)) } }
        // Last: the row that comes a moment later pushes those above it up, not this one from under the finger.
        Row("Загрузить выпуски", icon: .download) { app.router.push(.many(id)) }
      }
    }
    .task { for await new in app.library.show(id) { show = new } }
    .task { for await new in app.library.episodes(of: id) { hasArchive = new.count > Show.recentCount } }
  }
}

extension Show {
  /// So many episodes stand on the page of a show; the older ones are in «Архив подкаста».
  static let recentCount = 8
}
