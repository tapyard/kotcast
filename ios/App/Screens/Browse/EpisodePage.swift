import AudioCore
import DesignSystem
import Library
import SwiftUI

struct EpisodePage: View {
  var id: EpisodeID
  @Environment(AppModel.self) private var app
  @State private var item: EpisodeItem?
  @State private var notes = AttributedString()
  @State private var chapters: [Chapter] = []

  var body: some View {
    let isQueued = app.isQueued(id)
    Page(.none, spacing: 20) {
      if let item {
        // One piece in the lazy column: made in parts, the page hung in endless layout when a sheet opened over it scrolled.
        VStack(alignment: .leading, spacing: 0) {
          EpisodeHeader(
            title: item.title, show: item.overTitle, cover: app.covers.image(item.artworkURL), date: item.publishedAt,
            duration: item.duration
          ) { app.router.push(app.page(of: item.showID)) }
          MainAction {
            PlayButton(item: item)
          } beside: {
            // In words: a picture alone was not found.
            if app.isCurrent(id) {
              ActionButton("Очередь", icon: .queue, kind: .soft, isWide: true) { app.router.push(.queue) }
            } else {
              ActionButton(isQueued ? "В очереди" : "В очередь", icon: isQueued ? .check : .queue, kind: .soft, isWide: true) {
                app.toggleQueue(id, isQueued: isQueued)
              }
              .accessibilityHint(isQueued ? Text("Убрать из очереди") : Text(verbatim: ""))
            }
          }
          PageSection { DownloadBlock(item: item) }
          TranscriptSection(id: id)
          NoteEntry(id: id)
          if !notes.characters.isEmpty { PageSection("Описание") { Prose(notes) } }
          // Of the open episode the player knows more: those in its file.
          let chapters = app.isOpen(file: id) ? app.playback.chapters : chapters
          if !chapters.isEmpty { PageSection("Главы") { ChapterRows(id: id, chapters: chapters) } }
          HistoryBlock(id: id)
          FinishedRow(item: item)
        }
      } else {
        LoadingState()
      }
    } actions: {
      BarButton(.more, "Действия") { app.router.sheet = .episodeActions(id) }
    }
    .task { for await new in app.library.row(id) { item = new } }
    .task { await app.readChapters(of: id) }
    .task {
      for await new in app.library.episode(id) {
        guard let new else { continue }
        (notes, chapters) = await Self.read(new)
      }
    }
  }

  /// A description may be a whole page of HTML.
  @concurrent private nonisolated static func read(_ episode: Episode) async -> (AttributedString, [Chapter]) {
    (NotesText.attributed(episode.notes), ChapterResolver.resolve(episode))
  }
}

private struct PlayButton: View {
  var item: EpisodeItem
  @Environment(AppModel.self) private var app

  var body: some View {
    // Of a book this one part, whatever else of it plays.
    let isPlaying = app.isPlaying(file: item.id)
    let isBegun = item.listedPosition > 30 && !item.isFinished
    ActionButton(
      isPlaying ? "Пауза" : isBegun ? "Продолжить" : "Слушать", icon: isPlaying ? .pause : .play, kind: .primary,
      isWide: true
    ) { app.play(file: item.id) }
  }
}

/// A view of its own: a download changes it every second.
private struct DownloadBlock: View {
  var item: EpisodeItem
  @Environment(AppModel.self) private var app

  var body: some View {
    let id = item.id
    let stored = app.downloads.stored[id]
    let size = (stored?.total ?? item.byteCount).flatMap { $0 > 0 ? Format.size(bytes: $0) : nil }
    VStack(alignment: .leading, spacing: 0) {
      if app.isGone(id) {
        InlineError("Выпуск недоступен")
      } else {
        // «Загружено» opens «Загрузка», with «Удалить из кэша».
        Button {
          app.router.sheet = .loaded(id)
        } label: {
          VStack(alignment: .leading, spacing: 0) {
            DownloadStatus(app.downloadState(of: id), size: stored.map { Format.size(bytes: $0.bytes) } ?? size)
            DownloadPace(id: id, showsSize: false)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(stored == nil)
        .accessibilityHint("Сведения о загрузке")
      }
      Rows {
        // A book is saved as a whole, on its own page.
        if item.book == nil { SavedRow(item: item) }
        switch app.downloadAction(for: id) {
        case .load: row("Загрузить", .download, size)
        case .resume: row("Продолжить загрузку", .download, size)
        case .pause: row("Приостановить загрузку", .pause, size)
        case .details: row("Сведения о загрузке", .download, size)
        // In «Загрузка», behind «Загружено».
        case .delete: EmptyView()
        }
      }
    }
  }

  private func row(_ title: LocalizedStringResource, _ icon: Icon.Name, _ size: String?) -> some View {
    Row(title, icon: icon, value: size, accessory: .none) { app.performDownloadAction(for: item.id) }
  }
}
