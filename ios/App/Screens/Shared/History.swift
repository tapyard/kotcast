import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «История прослушивания» with its last three stretches and «Всё», on the page of an episode and in the player.
struct HistoryBlock: View {
  var id: EpisodeID
  @Environment(AppModel.self) private var app

  var body: some View {
    HistoryReader(id: id) { history, item in
      // One view for the lazy column of a page, or the readers would start once for each part.
      VStack(alignment: .leading, spacing: 0) {
        PageSection("История прослушивания") {
          if let history {
            if !history.segments.isEmpty { Note(total(history, item)) }
            HistoryRows(history: history, limit: 3, duration: item?.duration)
          }
        } trailing: {
          if let history, history.segments.count > 3 {
            TextButton("Всё", isSmall: true) { app.router.sheet = .history(id) }
          }
        }
      }
    }
  }

  private func total(_ history: ListeningHistory, _ item: EpisodeItem?) -> LocalizedStringResource {
    let heard = Format.spent(history.heardSeconds)
    guard let duration = item?.duration else { return "Всего \(heard)" }
    return "Всего \(heard) из \(Format.duration(duration))"
  }
}

struct HistorySheet: View {
  var id: EpisodeID

  var body: some View {
    HistoryReader(id: id) { history, item in
      Sheet("История прослушивания") {
        if let history, let item {
          Note(total(history, item))
          HistoryRows(history: history, duration: item.duration)
        }
      }
    }
  }

  private func total(_ history: ListeningHistory, _ item: EpisodeItem) -> LocalizedStringResource {
    let heard = Format.spent(history.heardSeconds)
    guard let duration = item.duration else { return "\(item.title) · \(heard)" }
    return "\(item.title) · \(heard) из \(Format.duration(duration))"
  }
}

private struct HistoryRows: View {
  var history: ListeningHistory
  var limit = Int.max
  var duration: TimeInterval?
  @Environment(AppModel.self) private var app

  var body: some View {
    if history.segments.isEmpty {
      Note("Здесь появится, когда и что вы слушали.")
    } else {
      Rows {
        ForEach(history.segments.prefix(limit), id: \.startedAt) { segment in
          HistoryRow(date: segment.startedAt, from: segment.from, to: segment.to) { goOn(from: segment) }
        }
      }
    }
  }

  private func goOn(from segment: ListeningSegment) {
    // The end of the episode would only call up the next one; its last half a minute is still something to hear.
    let last = duration.map { max(segment.from, $0 - 30) } ?? .infinity
    app.play(history.id, at: min(segment.to, last))
  }
}

/// Reads the history of one episode: from the library, and of the open one from the player, which knows more. That is looked at once a
/// second, so that a long history is not drawn at every tick.
private struct HistoryReader<Content: View>: View {
  var id: EpisodeID
  @ViewBuilder var content: (ListeningHistory?, EpisodeItem?) -> Content
  @Environment(AppModel.self) private var app
  @State private var stored: ListeningHistory?
  @State private var live: ListeningHistory?
  @State private var item: EpisodeItem?

  var body: some View {
    let isOpen = app.isOpen(file: id) && app.playback.isOpen
    content(live ?? stored, item)
      .task(id: id) { for await new in app.library.history(of: id) { stored = new } }
      .task(id: id) { for await new in app.library.row(id) { item = new } }
      .task(id: isOpen) {
        while isOpen, !Task.isCancelled, app.isOpen(file: id) {
          let new = ListeningHistory(id: id, of: app.playback.listening)
          if new != live { live = new }
          try? await Task.sleep(for: .seconds(1))
        }
        // The library has it by now.
        if !Task.isCancelled { live = nil }
      }
  }
}

extension ListeningHistory {
  /// Of the episode that is open in the player.
  init(id: EpisodeID, of listening: ListeningState) {
    self.init(
      id: id, segments: listening.segments.filter { $0.to - $0.from >= 5 }.reversed(),
      heardSeconds: listening.heard.reduce(0) { $0 + $1.to - $1.from })
  }
}
