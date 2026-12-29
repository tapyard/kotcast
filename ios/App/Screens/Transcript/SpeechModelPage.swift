import AudioCore
import DesignSystem
import Library
import SwiftUI
import Transcription

/// «Расшифровка» in the settings.
struct SpeechModelPage: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let model = app.transcription.model
    Page(.large("Расшифровка"), isGrouped: true) {
      TranscribingRow()
      AutomaticSection()
      PageSection("Модель речи", footer: "Аудио остаётся на телефоне.") {
        Card {
          VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: model.title).textRole(.strong)
            TranscriptStatus(model.state.text ?? Format.size(bytes: model.byteCount), share: model.state.share)
          }
          .padding(.top, 13)
          switch model.state {
          case .absent: Row("Загрузить", icon: .download, accessory: .none, action: model.load)
          case .loading, .waitingForNetwork: Row("Приостановить загрузку", icon: .pause, accessory: .none, action: model.pause)
          case .paused: Row("Продолжить загрузку", icon: .download, accessory: .none, action: model.load)
          case .noSpace, .failed: Row("Повторить", icon: .restore, accessory: .none, action: model.load)
          case .ready: EmptyView()
          }
          if model.state != .absent { Row("Удалить модель", icon: .trash, accessory: .none, action: askToDelete) }
        }
      }
      if model.options.count > 1 {
        PageSection("Выбор модели", footer: "На телефоне хранится одна модель. Готовые расшифровки не изменятся.") {
          Card {
            Row("Автоматически", subtitle: .verbatim(model.automatic.title), accessory: .check(model.choice == nil)) { choose(nil) }
            ForEach(model.options, id: \.id) { option in
              Row(.verbatim(option.title), subtitle: about(option), accessory: .check(model.choice == option.id)) { choose(option) }
            }
          }
        }
      }
      PageSection {
        Card { Row("Расшифровки", icon: .transcript) { app.router.push(.transcripts) } }
      }
    }
  }

  private func about(_ option: SpeechModel) -> LocalizedStringResource {
    let size = Format.size(bytes: option.byteCount)
    return switch option.id {
    case SpeechModel.large: "\(size). Самая точная, но медленная: первая подготовка до 12 минут"
    case SpeechModel.small: "\(size). Быстрая и достаточно точная"
    default: "\(size). Самая быстрая, ошибок больше всего"
    }
  }

  /// Asks before the model that is here goes.
  private func choose(_ option: SpeechModel?) {
    let model = app.transcription.model
    guard option?.id != model.choice else { return }
    // «Автоматически» keeps the one that is here, unless that is the big one.
    let new = option ?? (model.title == SpeechModel.largeTitle ? model.automatic : nil)
    guard model.state != .absent, let new, new.title != model.title else { return model.choose(option?.id) }
    app.router.confirmation = Confirmation(
      "Сменить модель?", message: "\(model.title) удалится, вместо неё загрузится \(new.title), \(Format.size(bytes: new.byteCount)).",
      button: "Сменить", isDangerous: false
    ) { model.choose(option?.id) }
  }

  private func askToDelete() {
    app.router.confirmation = Confirmation(
      "Удалить модель?", message: "Записи и готовые тексты сохранятся.", button: "Удалить"
    ) { [model = app.transcription.model] in model.delete() }
  }
}

extension SpeechModelStore.State {
  fileprivate var share: Double? {
    switch self {
    case .absent, .ready: nil
    case .loading(let share), .paused(let share), .waitingForNetwork(let share), .noSpace(let share), .failed(let share): share
    }
  }

  fileprivate var text: String? {
    switch self {
    case .absent: nil
    case .loading(let share): String(localized: "Загрузка · \(Format.percent(share))")
    case .paused(let share): String(localized: "На паузе · \(Format.percent(share))")
    case .waitingForNetwork: String(localized: "Ожидание сети")
    case .noSpace: String(localized: "Недостаточно места на iPhone")
    case .failed: String(localized: "Не удалось загрузить модель")
    case .ready: String(localized: "Загружено")
    }
  }
}
