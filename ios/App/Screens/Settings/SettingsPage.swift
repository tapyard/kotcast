import AudioCore
import DesignSystem
import Library
import SwiftUI
import Transcription

struct SettingsPage: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let (settings, router) = (app.settings, app.router)
    // By how often they are needed: what plays, what loads, how it sounds, how it looks, and what is rarely touched.
    Page(.large("Настройки"), isGrouped: true) {
      PageSection("Воспроизведение") {
        Card {
          Row("Когда выпуск закончился", subtitle: settings.endRule.title, icon: .queue) {
            router.sheet = .endRule(.everywhere)
          }
          Row(
            "Перемотка",
            value: "\(Format.seconds(settings.skipSteps.back)) · \(Format.seconds(settings.skipSteps.forward))"
          ) { router.push(.skipSteps) }
          ShowSpeedsRow()
        }
      }
      PageSection("Автозагрузка", footer: "Новые выпуски, в том числе для расшифровки.") {
        Card {
          SegmentedControl(
            [Choice(.never, "Выкл."), Choice(.wifi, "Только Wi-Fi"), Choice(.anywhere, "Любая сеть")],
            selection: Binding(get: { app.newEpisodes }, set: { app.setNewEpisodes($0) }))
        }
      }
      PageSection("Хранилище и сеть") {
        Card {
          Row("Хранилище", icon: .disk, value: Format.size(bytes: app.bytes(of: app.downloads.stored.keys))) {
            router.push(.storage)
          }
          SwitchRow(
            "Мобильная сеть", subtitle: "Текущий и следующий выпуск",
            isOn: Binding(get: { settings.usesMobileData }, set: { app.setMobileData($0) }))
          SwitchRow(
            "Офлайн-режим", subtitle: "Играют только загруженные выпуски",
            isOn: Binding(get: { settings.isOffline }, set: { app.setOffline($0) }))
        }
      }
      PageSection("Звук") {
        Card { Row("Эквалайзер", value: String(localized: settings.equalizer.title)) { router.push(.equalizer) } }
      }
      PageSection("Деэссер", footer: settings.deesser == .off ? Self.deesserNote : Self.meterNote) {
        Card {
          SegmentedControl(Self.deessers, selection: Binding(get: { settings.deesser }, set: { new in app.playback.change { $0.deesser = new } }))
          if settings.deesser != .off { DeesserMeter() }
        }
      }
      PageSection {
        Card {
          Row("Расшифровка", subtitle: Self.transcribing(app), icon: .transcript) { router.push(.speechModel) }
        }
      }
      PageSection("Оформление") {
        Card {
          SegmentedControl(Self.appearances, selection: Binding(get: { app.appearance }, set: { app.setAppearance($0) }))
          ThemeRows(
            Self.themes, selection: app.theme, unavailable: "Стекло доступно с iOS 26. Сейчас iOS \(Self.system)."
          ) {
            if Theme.available.contains($0) {
              app.setTheme($0)
            } else {
              router.toast = String(localized: "Для Стекла нужна iOS 26")
            }
          }
          AccentRow("Цвет акцента", Self.accents, selection: app.accent) { app.setAccent($0) }
          // iOS keeps the language of an app and offers it only to those who have more than one.
          if Locale.preferredLanguages.count > 1, let settings = URL(string: UIApplication.openSettingsURLString) {
            Row("Язык", value: InterfaceLanguage.isEnglish ? "English" : "Русский") { UIApplication.shared.open(settings) }
          }
        }
      }
      PageSection("Прокси") {
        Card {
          Row("Настройка прокси", value: Self.proxy(settings.proxy)) { router.push(.proxy) }
        }
        if let error = app.network.proxy.error { InlineError(error) }
      }
      PageSection {
        Card {
          Row("Импорт и экспорт", icon: .archive) { router.push(.transfer) }
          Row("Журнал", icon: .lines, value: JournalKeeper.shared.isOn ? String(localized: "Вкл.") : nil) { router.push(.journal) }
        }
      }
    }
  }

  private static let appearances: [Choice<Appearance?>] = [Choice(nil, "Авто"), Choice(.light, "Светлая"), Choice(.dark, "Тёмная")]

  private static let accents: [Choice<Accent?>] = [
    Choice(nil, "Стандартный"), Choice(.blue, "Синий"), Choice(.teal, "Бирюзовый"), Choice(.green, "Зелёный"), Choice(.orange, "Оранжевый"),
    Choice(.pink, "Розовый"), Choice(.purple, "Фиолетовый"),
  ]

  private static let themes: [Choice<Theme>] = [
    Choice(.glass, "Стекло"), Choice(.classic, "Классика"), Choice(.terminal, "Терминал"), Choice(.pixel, "Пиксель-арт"),
  ]

  // Apart: of `a ? "…" : "…"` the compiler would leave the second text out of the catalog.
  private static let deesserNote: LocalizedStringResource = "Смягчает свистящие «с», «ш» и «ц»."
  private static let meterNote: LocalizedStringResource = "Смягчает свистящие «с», «ш» и «ц». Полоска показывает, насколько он приглушает их сейчас."

  private static let deessers: [Choice<SoundShape.Deesser>] = [
    Choice(.off, "Выкл."), Choice(.light, "Слабый"), Choice(.medium, "Средний"), Choice(.strong, "Сильный"),
  ]

  /// What is being done now.
  private static func transcribing(_ app: AppModel) -> LocalizedStringResource? {
    app.transcription.current.flatMap { app.transcription.state(of: $0).inList }.map { .verbatim($0) }
  }

  private static var system: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }

  private static func proxy(_ proxy: ProxySettings?) -> String {
    guard let proxy, proxy.isOn else { return String(localized: "Выкл.") }
    return proxy.kind.title
  }
}

/// How far the de-esser turns the episode down now. A view of its own: it changes ten times a second, and only while the page is open.
private struct DeesserMeter: View {
  @Environment(AppModel.self) private var app
  /// In decibels down: it follows a «с» at once and sinks slowly, so that the eye catches it.
  @State private var shown = 0.0
  /// Of the strongest de-esser.
  private static let deepest = 16.0

  var body: some View {
    let isPlaying = [.playing, .starting].contains(app.player.status)
    SofteningMeter("Приглушает сейчас", value: isPlaying ? Format.decibels(-shown.rounded()) : nil, share: shown / Self.deepest)
      .task {
        while !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(100))
          shown = max(app.takeSoftening(), shown - 1.5)
        }
      }
  }
}

extension ProxySettings.Kind {
  var title: String { self == .http ? "HTTP" : "HTTPS" }
}

extension AppNetwork.State.Proxy {
  var error: LocalizedStringResource? {
    switch self {
    case .off, .works: nil
    case .wrongPassword: "Неверный пароль"
    case .notAnswering: "Прокси-сервер не отвечает"
    }
  }
}
