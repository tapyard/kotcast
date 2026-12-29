import AudioCore
import DesignSystem
import Library
import SwiftUI
import Transcription

/// «Расшифровка» on the page of an episode. A view of its own: the work changes it every second.
struct TranscriptSection: View {
  var id: EpisodeID
  @Environment(AppModel.self) private var app

  private func hint(_ state: TranscriptionCenter.State) -> LocalizedStringResource? {
    guard case .preparing = state, let seconds = app.transcription.firstStart else { return nil }
    let time = Format.spent(max(seconds, 60))
    return "В первый раз это занимает около \(time). Не закрывайте приложение."
  }

  var body: some View {
    let state = app.transcription.state(of: id)
    PageSection("Расшифровка") {
      VStack(alignment: .leading, spacing: 0) {
        if let text = state.text { TranscriptStatus(text, share: state.share, hint: hint(state)) }
        if state == .complete || state.share ?? 0 > 0 { ReadRow(id: id, isComplete: state == .complete) }
        if state == .none {
          ActionButton("Расшифровать", icon: .transcript, kind: .soft, isWide: true) { app.transcribe(id) }
          Note("На iPhone. Аудио никуда не отправляется.").padding(.top, 8)
          EpisodeLanguageRow(id: id)
        } else if state.isRunning {
          Row("Остановить", icon: .pause, accessory: .none) { app.transcription.pause(id) }
        } else if state != .complete {
          let isFailed = if case .failed = state { true } else { false }
          Row(isFailed ? "Повторить" : "Продолжить", icon: isFailed ? .restore : .play, accessory: .none) { app.transcribe(id) }
        }
        if state != .none {
          Row("Удалить расшифровку", icon: .trash, accessory: .none) { app.deleteTranscript(id) }
        }
      }
    }
  }
}

/// «Язык подкаста» of the show of an episode: what it will be transcribed in, and the way to another one.
struct EpisodeLanguageRow: View {
  var id: EpisodeID
  /// Transcribes it after a choice.
  var goesOn = false
  @Environment(AppModel.self) private var app
  @State private var show: ShowID?
  @State private var speech: ShowSpeech?

  var body: some View {
    VStack(spacing: 0) {
      if let show, let speech {
        Row("Язык подкаста", subtitle: speech.label, icon: .globe) { app.router.sheet = .speechLanguage(show, then: goesOn ? id : nil) }
      }
    }
    .task(id: id) {
      guard let show = try? await app.library.currentEpisode(id)?.showID else { return }
      self.show = show
      for await new in app.library.speech(of: show) { speech = new }
    }
  }
}

extension ShowSpeech {
  /// «Русский», «Русский, определён автоматически»
  var label: LocalizedStringResource {
    guard let title = used.flatMap(SpeechLanguage.init(code:))?.title else { return "Не выбран" }
    return language == nil ? "\(title), определён автоматически" : .verbatim(title)
  }
}

/// The share of the work may be that of a download: only a text that is there can be read.
private struct ReadRow: View {
  var id: EpisodeID
  var isComplete: Bool
  @Environment(AppModel.self) private var app
  @State private var hasText = false

  var body: some View {
    VStack(spacing: 0) {
      if isComplete || hasText {
        Row("Читать расшифровку", subtitle: "Поиск по тексту и переход к записи", icon: .lines) {
          app.router.push(.transcript(id, at: nil))
        }
      }
    }
    .task(id: isComplete) {
      guard !isComplete else { return }
      for await phrases in app.library.phrases(of: id) where !phrases.isEmpty {
        hasText = true
        return
      }
    }
  }
}
