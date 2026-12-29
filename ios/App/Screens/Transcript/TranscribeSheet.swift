import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Расшифровать выпуск?»: comes when something must be loaded first.
struct TranscribeSheet: View {
  var id: EpisodeID
  @Environment(AppModel.self) private var app
  @State private var item: EpisodeItem?

  var body: some View {
    let model = app.transcription.model
    let needsModel = model.state != .ready
    let needsEpisode = app.downloadState(of: id) != .downloaded
    Sheet("Расшифровать выпуск?") {
      VStack(alignment: .leading, spacing: 8) {
        Text("Весь выпуск будет расшифрован на этом iPhone. Аудио никуда не отправляется.").textRole(.prose)
        if needsEpisode {
          Note(episodeSize.map { "Сначала загрузится выпуск · \($0)" } ?? "Сначала загрузится выпуск")
        }
        if needsModel { Note("Модель речи \(model.title) · \(Format.size(bytes: model.byteCount))") }
        if let seconds = app.transcription.firstStart, seconds > 90 {
          Note("Первая подготовка модели займёт около \(Format.spent(seconds)).")
        }
      }
      EpisodeLanguageRow(id: id, goesOn: true).padding(.vertical, 10)
      VStack(spacing: 8) {
        ActionButton(
          needsModel || needsEpisode ? "Загрузить и расшифровать" : "Расшифровать", icon: needsModel || needsEpisode ? .download : .transcript,
          kind: .primary, isWide: true
        ) { app.startTranscript(id) }
        ActionButton("Отмена", isWide: true) { app.router.sheet = nil }
      }
    }
    .task { for await new in app.library.row(id) { item = new } }
  }

  /// What is still missing of it.
  private var episodeSize: String? {
    let stored = app.downloads.stored[id]
    guard let total = stored?.total ?? item?.byteCount, total > 0 else { return nil }
    return Format.size(bytes: max(total - (stored?.bytes ?? 0), 0))
  }
}
