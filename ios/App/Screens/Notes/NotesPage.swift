import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Заметки»: all fragments saved from transcripts, by episode.
struct NotesPage: View {
  @Environment(AppModel.self) private var app
  @State private var query = ""
  @State private var notes: [EpisodeNote]?
  /// What `notes` answers.
  @State private var answered = ""

  var body: some View {
    Page(.large("Заметки")) {
      if let notes {
        if notes.isEmpty, answered.isEmpty, query.isEmpty {
          EmptyState("Нет заметок", text: "Выделите текст в расшифровке и нажмите «В заметку».")
        } else {
          Field("Поиск", text: $query, kind: .search).padding(.top, 18)
          if notes.isEmpty { EmptyState("Ничего не нашлось", text: "Попробуйте другие слова.") }
          NoteGroups(notes: notes)
        }
      } else {
        LoadingState()
      }
    }
    .task(id: query) {
      let asked = query.trimmingCharacters(in: .whitespacesAndNewlines)
      for await new in app.library.notes(matching: asked) { (notes, answered) = (new, asked) }
    }
  }
}

/// Fragments under their episodes; also for the search in «Библиотека».
struct NoteGroups: View {
  var notes: [EpisodeNote]
  @Environment(AppModel.self) private var app

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(notes) { note in
        VStack(alignment: .leading, spacing: 0) {
          ClipsHeader(title: note.title, cover: app.covers.image(note.artworkURL)) {
            app.router.push(.note(note.id, clip: nil))
          }
          ForEach(note.clips) { ClipCell(note: note, clip: $0, isInNote: false) }
        }
        .padding(.top, 19)
      }
    }
  }
}

private struct ClipCell: View {
  var note: EpisodeNote
  var clip: Clip
  var isInNote: Bool
  @Environment(AppModel.self) private var app

  var body: some View {
    ClipRow(
      clip.text, start: clip.start, voices: clip.voices, date: clip.createdAt, comment: clip.comment,
      hasTranscript: note.hasTranscript, hasEditButton: isInNote
    ) {
      app.playClip(clip)
    } openTranscript: {
      app.router.push(note.hasTranscript ? .transcript(note.id, at: clip.start) : .episode(note.id))
    } edit: {
      app.router.sheet = .clipComment(note.id, clip.id)
    } more: {
      app.router.sheet = .clipActions(note.id, clip.id, inNote: isInNote)
    }
  }
}

/// «Заметка» of one episode. `clip` is scrolled to.
struct NotePage: View {
  var id: EpisodeID
  var clip: Clip.ID?
  @Environment(AppModel.self) private var app
  @State private var note: EpisodeNote?
  @State private var isLoaded = false

  var body: some View {
    ScrollViewReader { reader in
      Page(.inline("Заметка")) {
        if let note {
          ClipsHeader(title: note.title, subtitle: subtitle(note), cover: app.covers.image(note.artworkURL)) {
            app.router.push(.episode(id))
          }
          ForEach(note.clips) { ClipCell(note: note, clip: $0, isInNote: true).id($0.id) }
        } else if isLoaded {
          EmptyState("Нет фрагментов", text: "Выделите текст в расшифровке и нажмите «В заметку».") {
            ActionButton("К выпуску", icon: .lines) { app.router.push(.episode(id)) }
          }
        } else {
          LoadingState()
        }
      } actions: {
        if let note { BarButton(.trash, "Удалить заметку") { app.askToDeleteNote(note) { app.router.pop() } } }
      }
      .onChange(of: isLoaded) {
        guard let clip else { return }
        // Once the rows are laid out.
        Task { reader.scrollTo(clip, anchor: .top) }
      }
    }
    .task { for await new in app.library.note(of: id) { (note, isLoaded) = (new, true) } }
  }

  private func subtitle(_ note: EpisodeNote) -> String {
    [note.showTitle, note.publishedAt.map { Format.date($0) }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

/// The row «Заметка» on the page of an episode; nothing when nothing was saved from it.
struct NoteEntry: View {
  var id: EpisodeID
  @Environment(AppModel.self) private var app
  @State private var text: String?

  var body: some View {
    VStack(spacing: 0) {
      if let text {
        Row("Заметка", subtitle: .verbatim(text), icon: .notes) { app.router.push(.note(id, clip: nil)) }.lineLimit(2)
      }
    }
    .task(id: id) { for await new in app.library.note(of: id) { text = new?.clips.first?.text } }
  }
}
