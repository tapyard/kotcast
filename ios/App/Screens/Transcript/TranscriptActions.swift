import AudioCore
import DesignSystem
import Foundation
import Library
import Transcription

/// Where the listener was before a jump from a transcript or a note, for «Вы были на …». The flag of the player marks only the furthest
/// place, so that a short jump forward would leave none.
struct FormerPlace: Equatable {
  var episode: EpisodeID
  var place: TimeInterval
  var jumpedTo: TimeInterval

  /// Until the sound has got there again.
  func isAhead(of position: TimeInterval) -> Bool { place < jumpedTo || position < place - 0.5 }
}

extension AppModel {
  // MARK: - Jumps

  /// A press on a phrase or on a fragment: plays that episode from there. What is on the screen stays.
  func jump(to place: TimeInterval, in id: EpisodeID) {
    Task {
      let before = isOpen(file: id) ? playback.position : await savedPlace(of: id)
      if abs(before - place) > 1, before > 1 { former = FormerPlace(episode: id, place: before, jumpedTo: place) }
      playback.play(id, at: place, showFlag: .always)
    }
  }

  private func savedPlace(of id: EpisodeID) async -> TimeInterval {
    for await row in library.row(id) { return row?.listedPosition ?? 0 }
    return 0
  }

  /// Of the episode in the player. Reads the position.
  var flag: TimeInterval? {
    if let former, former.episode == playback.item?.id, former.isAhead(of: playback.position) { return former.place }
    return playback.listening.flag
  }

  func returnToFlag() {
    if let former, former.episode == playback.item?.id, former.isAhead(of: playback.position) {
      seek(to: former.place)
    } else {
      playback.returnToFlag()
    }
  }

  /// By hand, on the bar of the player.
  func seek(to place: TimeInterval) {
    former = nil
    playback.seek(to: place)
  }

  // MARK: - Making a transcript

  /// «Расшифровать», «Продолжить», «Повторить». Asks for the language of the show, if nobody has said it yet, then once more, if something
  /// large must be loaded first; after either answer it comes here again or goes on.
  func transcribe(_ id: EpisodeID) {
    Task {
      guard let show = try? await library.currentEpisode(id)?.showID else { return }
      guard let speech = try? await library.currentSpeech(of: show), let language = speech.used else {
        router.sheet = .speechLanguage(show, then: id)
        return
      }
      if transcription.model.state == .absent || transcription.state(of: id) == .none && downloadState(of: id) != .downloaded {
        router.sheet = .transcribe(id)
      } else {
        let isNew = transcription.state(of: id) == .none
        startTranscript(id, language: language)
        // Nobody was asked: it is said, and can still be put right.
        if isNew, speech.language == nil, let title = SpeechLanguage(code: language)?.title {
          router.showToast(String(localized: "Язык: \(title)"), action: ToastAction("Изменить", icon: .edit) { [router] in
            router.sheet = .speechLanguage(show, then: id)
          })
        }
      }
    }
  }

  /// The button of the sheet «Расшифровать выпуск?».
  func startTranscript(_ id: EpisodeID) {
    Task {
      guard let show = try? await library.currentEpisode(id)?.showID,
        let language = try? await library.currentSpeech(of: show).used
      else { return }
      startTranscript(id, language: language)
    }
  }

  private func startTranscript(_ id: EpisodeID, language: String) {
    router.sheet = nil
    transcription.start(id, language: language)
    Task {
      guard let episode = try? await library.currentEpisode(id) else { return }
      transcriptionTime.follow(id, title: episode.title)
    }
  }

  /// «Расшифровывать новые выпуски» was switched on: without the model nothing would happen.
  func offerSpeechModel() {
    let model = transcription.model
    switch model.state {
    case .ready, .loading, .waitingForNetwork: return
    case .absent, .paused, .noSpace, .failed: break
    }
    router.confirmation = Confirmation(
      "Загрузить модель речи?", message: "Для расшифровки нужно \(Format.size(bytes: model.byteCount)).", button: "Загрузить"
    ) { model.load() }
  }

  func deleteTranscript(_ id: EpisodeID) {
    router.confirmation = Confirmation(
      "Удалить расшифровку?", message: "Аудио и заметки останутся.", button: "Удалить"
    ) { [transcription] in transcription.delete(id) }
  }

  /// The button in the player.
  func transcriptTool(_ id: EpisodeID) -> TranscriptTool {
    let state = transcription.state(of: id)
    return switch state {
    case .complete: TranscriptTool(.ready) { [router] in router.push(.transcript(id, at: nil)) }
    case .none: TranscriptTool(.none) { self.transcribe(id) }
    case .paused(let share): TranscriptTool(.paused(share: share)) { self.transcribe(id) }
    case .failed: TranscriptTool(.failed) { self.transcribe(id) }
    default: TranscriptTool(.running(share: state.share ?? 0, text: state.inButton)) { self.transcription.pause(id) }
    }
  }

  // MARK: - Notes

  /// «В заметку»
  func saveClip(_ range: Range<TranscriptPlace>, of id: EpisodeID) {
    let (start, end) = (range.lowerBound, range.upperBound)
    Task {
      let places = TextPlace(phrase: start.phrase, offset: start.offset)..<TextPlace(phrase: end.phrase, offset: end.offset)
      guard let saved = try? await library.saveClip(places, of: id) else { return }
      router.showToast(
        saved.isNew ? String(localized: "Добавлено в заметку") : String(localized: "Уже в заметке"),
        action: ToastAction("Открыть", icon: .notes) { [router] in router.push(.note(id, clip: saved.id)) })
    }
  }
}

extension TranscriptionCenter.State {
  /// 0...1; `nil` when there is nothing to measure.
  var share: Double? {
    switch self {
    case .none, .complete: nil
    case .waiting(_, let share), .loadingModel(let share), .loadingEpisode(let share), .preparing(let share), .recognizing(let share),
      .paused(let share), .failed(_, let share):
      share
    }
  }

  var text: String? {
    switch self {
    case .none, .complete: nil
    case .waiting(let reason, _): reason.text
    case .loadingModel(let share): String(localized: "Загрузка модели · \(Format.percent(share))")
    case .loadingEpisode(let share): String(localized: "Загрузка · \(Format.percent(share))")
    case .preparing(let share): String(localized: "Готовим модель · \(Format.percent(share))")
    case .recognizing(let share): String(localized: "Распознаём речь · \(Format.percent(share))")
    case .paused(let share): String(localized: "На паузе · \(Format.percent(share))")
    case .failed(.noSpace, _): String(localized: "Недостаточно места на iPhone")
    case .failed(.episodeGone, _): String(localized: "Выпуск недоступен")
    case .failed(.modelGone, _): String(localized: "Не удалось загрузить модель")
    case .failed(.other, _): String(localized: "Не удалось расшифровать")
    }
  }

  /// Under the title in a list. A load of the episode has its ring; why something waits stands on its page and in «Ход расшифровки».
  var inList: String? {
    switch self {
    case .recognizing(let share): String(localized: "Расшифровка · \(Format.percent(share))")
    case .loadingModel, .preparing: text
    default: nil
    }
  }

  /// In the button of the player, on one line.
  fileprivate var inButton: String {
    switch self {
    case .loadingModel(let share): String(localized: "Модель · \(Format.percent(share))")
    case .recognizing(let share): String(localized: "Расшифровка \(Format.percent(share))")
    case .preparing(let share): String(localized: "Подготовка · \(Format.percent(share))")
    default: text ?? ""
    }
  }


  var isRunning: Bool {
    switch self {
    case .waiting, .loadingModel, .loadingEpisode, .preparing, .recognizing: true
    case .none, .paused, .failed, .complete: false
    }
  }
}

extension TranscriptionCenter.Reason {
  var text: String {
    switch self {
    case .line: String(localized: "Ждёт очереди")
    case .network: String(localized: "Ожидание сети")
    case .charger: String(localized: "Продолжим на зарядке")
    case .power: String(localized: "В режиме энергосбережения нужна зарядка")
    case .heat: String(localized: "iPhone нагрелся, продолжим позже")
    case .screen: String(localized: "Продолжим, когда вы откроете приложение")
    }
  }
}
