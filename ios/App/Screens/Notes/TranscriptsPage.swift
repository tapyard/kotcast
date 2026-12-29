import DesignSystem
import Library
import SwiftUI

/// «Расшифровки» in the storage: each with the size of its text, a press asks to delete it.
struct TranscriptsPage: View {
  @Environment(AppModel.self) private var app
  @State private var rows: [TranscriptRow]?

  var body: some View {
    Page(.large("Расшифровки")) {
      if let rows {
        if rows.isEmpty {
          EmptyState("Нет расшифровок", text: "Расшифровать можно любой выпуск.")
        } else {
          Rows {
            ForEach(rows) { row in
              Row(
                .verbatim(row.title), subtitle: .verbatim(row.showTitle), icon: .lines, value: Format.smallSize(bytes: row.byteCount),
                accessory: .none
              ) { app.askToDeleteTranscript(row) }
              .accessibilityHint("Удалить расшифровку")
            }
          }
          .padding(.top, 8)
          Note("Нажмите на расшифровку, чтобы удалить её. Аудио останется.").padding(.top, 8)
        }
      } else {
        LoadingState()
      }
    }
    .task { for await new in app.library.transcriptRows() { rows = new } }
  }
}
