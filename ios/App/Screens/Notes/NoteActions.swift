import AudioCore
import DesignSystem
import Foundation
import Library
import SwiftUI

/// What the buttons of notes and transcripts do.
extension AppModel {
  /// A press on a fragment: from its place; where the listener was gets the flag.
  func playClip(_ clip: Clip) { playPhrase(of: clip.episode, at: clip.start) }

  func playPhrase(of id: EpisodeID, at place: TimeInterval) {
    Task {
      // A note outlives its episode.
      guard (try? await library.currentEpisode(id)) != nil else {
        router.toast = String(localized: "Выпуск недоступен")
        return
      }
      jump(to: place, in: id)
      router.openPlayer()
    }
  }

  func askToDeleteClip(_ clip: Clip) {
    router.sheet = nil
    router.confirmation = Confirmation("Удалить фрагмент?", message: .verbatim(clip.text), button: "Удалить") { [library] in
      Task { try? await library.deleteClip(clip.id) }
    }
  }

  /// `after`: the page of the note goes away with it.
  func askToDeleteNote(_ note: EpisodeNote, after: @escaping @MainActor () -> Void) {
    router.confirmation = Confirmation("Удалить заметку?", message: .verbatim(note.title), button: "Удалить") { [library] in
      Task {
        try? await library.deleteNote(of: note.id)
        after()
      }
    }
  }

  func askToDeleteTranscript(_ row: TranscriptRow) {
    router.confirmation = Confirmation(
      "Удалить расшифровку?", message: "\(row.title). Аудио останется.", button: "Удалить"
    ) { [transcription] in transcription.delete(row.id) }
  }

  /// Saved before the sheet closes: who opened it may go on with the language.
  /// `nil`: «Автоматически».
  func setSpeechLanguage(_ code: String?, for id: ShowID, then episode: EpisodeID?) {
    Task {
      if let code {
        guard (try? await library.setSpeechLanguage(code, for: id)) != nil else { return }
      } else {
        guard (try? await library.resetSpeechLanguage(for: id)) != nil else { return }
      }
      router.sheet = nil
      guard let episode else { return }
      // Begun in another language: from the start.
      let used = try? await library.currentSpeech(of: id).used
      if let now = transcription.language(of: episode), now != used, transcription.state(of: episode) != .complete {
        transcription.delete(episode)
      }
      transcribe(episode)
    }
  }
}
