import AudioCore
import DesignSystem
import Library
import SwiftUI
import Transcription

/// «Автоматическая расшифровка» on the page «Расшифровка»: of what, and when.
struct AutomaticSection: View {
  @Environment(AppModel.self) private var app
  @State private var speeches: [ShowID: ShowSpeech] = [:]

  var body: some View {
    let settings = app.settings
    PageSection("Автоматическая расшифровка", footer: footer) {
      Card {
        SwitchRow("Все загруженные выпуски", isOn: Binding(get: { settings.transcribesAll }, set: { app.setTranscribesAll($0) }))
        Row("Подкасты", subtitle: settings.transcribesAll ? nil : "Новые выпуски", value: chosen) { app.router.push(.transcribedShows) }
        SwitchRow("Только на зарядке", isOn: Binding(get: { settings.transcribesOnCharger }, set: { app.setTranscribesOnCharger($0) }))
      }
    }
    .task { for await new in app.library.speeches() { speeches = new } }
  }

  /// «Все», «3 из 9», «Нет»
  private var chosen: String {
    let count = speeches.values.count { $0.goesByItself(all: app.settings.transcribesAll) }
    return count == 0 ? String(localized: "Нет") : count == speeches.count ? String(localized: "Все") : String(localized: "\(count) из \(speeches.count)")
  }

  private var footer: LocalizedStringResource {
    app.settings.transcribesOnCharger
      ? "На зарядке расшифровка идёт и в фоне, когда это разрешает iOS."
      : "Без зарядки расшифровка идёт, пока открыто приложение или играет выпуск. iPhone может нагреться и быстрее разрядиться. В режиме энергосбережения нужна зарядка."
  }
}

/// «Подкасты»: whose episodes are transcribed by themselves.
struct TranscribedShowsPage: View {
  @Environment(AppModel.self) private var app
  @State private var shows: [Show]?
  @State private var speeches: [ShowID: ShowSpeech] = [:]

  var body: some View {
    let all = app.settings.transcribesAll
    Page(.large("Подкасты"), isGrouped: true) {
      if let shows {
        PageSection(footer: footer(all)) {
          if shows.isEmpty {
            Note("Пока нет подписок.")
          } else {
            Card {
              ForEach(shows) { show in
                SwitchRow(
                  .verbatim(show.title),
                  isOn: Binding(get: { speeches[show.id]?.goesByItself(all: all) ?? all }, set: { set($0, show.id) }))
              }
            }
          }
        }
      } else {
        LoadingState()
      }
    }
    .task { for await new in app.library.speeches() { speeches = new } }
    .task { for await new in app.library.shows() { shows = new } }
  }

  private func footer(_ all: Bool) -> LocalizedStringResource {
    if all { return "Загруженные выпуски этих подкастов расшифровываются автоматически." }
    return app.newEpisodes == .never
      ? "Новые выпуски расшифруются, когда вы их загрузите: автозагрузка выключена в настройках."
      : "Новые выпуски этих подкастов загрузятся и расшифруются автоматически."
  }

  private func set(_ isOn: Bool, _ id: ShowID) {
    app.setTranscribes(isOn, id)
    // Without a language nobody can begin.
    if isOn, speeches[id]?.used == nil { app.router.sheet = .speechLanguage(id, then: nil) }
    if isOn { app.offerSpeechModel() }
  }
}

/// «Ход расшифровки» at the top of the page «Расшифровка», while there is something to say.
struct TranscribingRow: View {
  @Environment(AppModel.self) private var app
  @State private var title: String?

  var body: some View {
    let center = app.transcription
    let count = center.unfinished.count + center.waitingByThemselves.count
    // Not a `Group`: while that is empty its task never starts.
    VStack(spacing: 0) {
      if count > 0 {
        PageSection {
          Card {
            Row("Ход расшифровки", subtitle: subtitle, icon: .transcript, value: String(count)) { app.router.push(.transcribing) }
          }
        }
      }
    }
    .task(id: center.current) {
      title = nil
      guard let id = center.current else { return }
      for await row in app.library.row(id) { title = row?.title }
    }
  }

  private var subtitle: LocalizedStringResource? {
    let center = app.transcription
    guard let id = center.current, let title else { return center.automaticReason.map { .verbatim($0.text) } }
    return .verbatim([title, center.state(of: id).share.map(Format.percent)].compactMap(\.self).joined(separator: " · "))
  }
}

/// «Ход расшифровки»: what is being done, what waits and why, what was stopped.
struct TranscribingPage: View {
  @Environment(AppModel.self) private var app
  @State private var items: [EpisodeID: EpisodeItem] = [:]

  var body: some View {
    let center = app.transcription
    let unfinished = center.unfinished
    let waiting = center.waitingByThemselves
    let states = Dictionary(uniqueKeysWithValues: unfinished.map { ($0, center.state(of: $0)) })
    let line = unfinished.filter { $0 != center.current && states[$0]?.isRunning == true }
    let paused = unfinished.filter { if case .paused = states[$0] { true } else { false } }
    let failed = unfinished.filter { if case .failed = states[$0] { true } else { false } }
    Page(.large("Ход расшифровки"), isGrouped: true) {
      if unfinished.isEmpty, waiting.isEmpty { Note("Нет незавершённых расшифровок.").padding(.top, 12) }
      if let id = center.current, let state = states[id], state != .complete {
        PageSection("Сейчас") {
          Card {
            VStack(alignment: .leading, spacing: 0) {
              Text(verbatim: items[id]?.title ?? " ").textRole(.strong)
              if let text = state.text { TranscriptStatus(text, share: state.share) }
            }
            .padding(.top, 13)
            Row("Приостановить", icon: .pause, accessory: .none) { center.pause(id) }
          }
        }
      }
      if !line.isEmpty || !waiting.isEmpty {
        PageSection("Ожидают") {
          if center.model.state != .ready {
            Card { Row("Нужна модель речи", icon: .transcript) { app.router.push(.speechModel) } }
          } else if let reason = center.automaticReason, !waiting.isEmpty {
            Note(.verbatim(reason.text))
          }
          Card {
            ForEach(line, id: \.self) { row($0, states[$0]?.text) }
            // As many as anybody reads; the number stands above.
            ForEach(waiting.prefix(50)) { item in
              Row(.verbatim(item.title), subtitle: .verbatim(item.showTitle)) { app.router.push(.episode(item.id)) }
            }
          }
          if waiting.count > 50 { Note("И ещё \(waiting.count - 50).") }
        }
      }
      if !paused.isEmpty { PageSection("На паузе") { Card { ForEach(paused, id: \.self) { row($0, states[$0]?.text) } } } }
      if !failed.isEmpty { PageSection("Не удалось расшифровать") { Card { ForEach(failed, id: \.self) { row($0, states[$0]?.text) } } } }
    }
    .task(id: unfinished) {
      for await new in app.library.episodes(among: Set(unfinished)) { items = Dictionary(uniqueKeysWithValues: new.map { ($0.id, $0) }) }
    }
  }

  private func row(_ id: EpisodeID, _ text: String?) -> some View {
    Row(.verbatim(items[id]?.title ?? " "), subtitle: text.map { .verbatim($0) }) { app.router.push(.episode(id)) }
  }
}

extension AppModel {
  /// «Все загруженные выпуски». What is there already may take hours: it is said before.
  func setTranscribesAll(_ isOn: Bool) {
    guard isOn else { return playback.change { $0.transcribesAll = false } }
    Task {
      var count = 0
      for await new in library.automaticTranscripts(stored: completeDownloads) {
        count = new.waiting.count
        break
      }
      let model = transcription.model
      guard count > 0 else {
        playback.change { $0.transcribesAll = true }
        return offerSpeechModel()
      }
      let how = settings.transcribesOnCharger 
        ? String(localized: "Kotcast расшифрует их по одному, только на зарядке.") : String(localized: "Kotcast расшифрует их по одному, в том числе без зарядки.")
      let first = model.state == .ready ? "" : " " + String(localized: "Сначала загрузится модель речи, \(Format.size(bytes: model.byteCount)).")
      router.confirmation = Confirmation(
        "Расшифровать \(Format.plural(count, "загруженный выпуск", "загруженных выпуска", "загруженных выпусков", english: "downloaded episode"))?",
        message: "\(how)\(first) Выпуски, которые вы загрузите позже, тоже расшифруются.", button: "Включить", isDangerous: false
      ) { [playback] in
        playback.change { $0.transcribesAll = true }
        if model.state != .ready { model.load() }
      }
    }
  }

  func setTranscribesOnCharger(_ isOn: Bool) { playback.change { $0.transcribesOnCharger = isOn } }

  /// For one show: new episodes, or, while «Все загруженные выпуски» is on, all of its own.
  func setTranscribes(_ isOn: Bool, _ id: ShowID) {
    let all = settings.transcribesAll
    Task {
      if all { try? await library.setLeftOut(!isOn, for: id) } else { try? await library.setTranscribesNew(isOn, for: id) }
    }
  }
}
