import AudioCore
import DesignSystem
import Library
import SwiftUI

/// The menu of a saved fragment. `inNote`: opened from the page of the note itself.
struct ClipActionsSheet: View {
  var id: EpisodeID
  var clip: Clip.ID
  var inNote: Bool
  @Environment(AppModel.self) private var app
  @State private var found: Clip?

  var body: some View {
    Sheet(.verbatim(title)) {
      if let found {
        ClipExcerpt(found.text).padding(.bottom, 8)
        Rows {
          if !inNote { Row("Открыть заметку", icon: .notes) { app.router.push(.note(id, clip: clip)) } }
          Row(found.comment == nil ? "Добавить текст" : "Изменить текст", icon: .edit, accessory: .none) {
            app.router.sheet = .clipComment(id, clip)
          }
          Row("Удалить фрагмент", icon: .trash, accessory: .none) { app.askToDeleteClip(found) }
        }
      }
    }
    .task { for await new in app.library.note(of: id) { found = new?.clips.first { $0.id == clip } } }
  }

  private var title: String {
    found.map { [Format.clock($0.start), $0.voices].compactMap { $0 }.joined(separator: " · ") } ?? ""
  }
}

/// «Добавить текст», «Изменить текст». What was typed is kept however the sheet goes away, as in Notes.
struct ClipCommentSheet: View {
  var id: EpisodeID
  var clip: Clip.ID
  @Environment(AppModel.self) private var app
  @State private var found: Clip?
  @State private var text = ""
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    Sheet(found?.comment == nil ? "Добавить текст" : "Изменить текст") {
      if let found { ClipExcerpt(found.text) }
      TextBox("Текст заметки", text: $text).padding(.vertical, 17)
      ActionButton("Готово", kind: .primary, isWide: true) {
        app.router.sheet = nil
      }
      .disabled(found == nil)
    }
    .task {
      for await note in app.library.note(of: id) {
        found = note?.clips.first { $0.id == clip }
        // Only once: what is typed now is newer.
        text = found?.comment ?? ""
        break
      }
    }
    .onDisappear(perform: save)
    .onChange(of: scenePhase) { if scenePhase != .active { save() } }
  }

  private func save() {
    // Nothing before the old text is read, or it would be wiped.
    guard let found, text != found.comment ?? "" else { return }
    self.found?.comment = text
    Task { [library = app.library, text] in try? await library.setComment(text, for: clip) }
  }
}
