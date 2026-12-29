import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Автозагрузка» of one podcast.
struct AutoDownloadSheet: View {
  var id: ShowID
  @Environment(AppModel.self) private var app
  @State private var show: Show?

  var body: some View {
    Sheet("Автозагрузка") {
      Rows {
        ForEach(AutoDownload.allCases, id: \.self) { rule in
          Row(rule.title, subtitle: rule.explanation, accessory: .check(show?.autoDownload == rule)) {
            app.setAutoDownload(rule, for: id)
          }
        }
      }
      Note("После двух непрослушанных выпусков автозагрузка приостановится. Текущий и следующий выпуск загружаются всегда.")
        .padding(.top, 8)
      if !app.settings.loadsNew { Note("Сейчас автозагрузка выключена в настройках.").padding(.top, 8) }
    }
    .task { for await new in app.library.show(id) { show = new } }
  }
}

/// Only on a network that lets the audio through in small pieces.
struct PiecesNote: View {
  var id: EpisodeID?
  @Environment(AppModel.self) private var app
  @State private var isShown = false

  var body: some View {
    // Always there, or the task would not run.
    VStack(spacing: 0) {
      if isShown {
        Note("Сервер отдаёт звук по частям. Для загрузки в фоне включите VPN или оставьте приложение открытым.").padding(.top, 8)
      }
    }
    .frame(maxWidth: .infinity)
    .task(id: id) {
      guard let id else { return }
      while !Task.isCancelled {
        let isInPieces = await app.isInPieces(id)
        if isInPieces != isShown { isShown = isInPieces }
        try? await Task.sleep(for: .seconds(5))
      }
    }
  }
}
