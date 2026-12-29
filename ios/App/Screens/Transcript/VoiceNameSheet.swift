import AudioCore
import DesignSystem
import Library
import SwiftUI

struct VoiceNameSheet: View {
  var id: EpisodeID
  var voice: Int
  @Environment(AppModel.self) private var app
  @State private var name = ""

  var body: some View {
    Sheet("Чей это голос?") {
      Field("Имя", text: $name, submit: save)
      Note("Имя появится во всей расшифровке этого выпуска.").padding(.vertical, 8)
      ActionButton("Сохранить", kind: .primary, isWide: true, action: save).padding(.top, 8)
    }
    .task {
      for await names in app.library.voiceNames(of: id) {
        name = names[voice] ?? ""
        return
      }
    }
  }

  private func save() {
    app.router.sheet = nil
    Task { [name] in
      try? await app.library.setVoiceName(name.trimmingCharacters(in: .whitespacesAndNewlines), voice: voice, of: id)
    }
  }
}
