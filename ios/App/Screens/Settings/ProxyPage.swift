import AudioCore
import DesignSystem
import SwiftUI

/// «Настройка прокси»
struct ProxyPage: View {
  @Environment(AppModel.self) private var app
  var body: some View { ProxyForm(saved: ProxyDraft(app.settings.proxy, hasPassword: app.hasProxyPassword)) }
}

private struct ProxyForm: View {
  /// Of the moment the page was opened.
  @State private var saved: ProxyDraft
  @State private var draft: ProxyDraft
  @Environment(AppModel.self) private var app

  init(saved: ProxyDraft) {
    _saved = State(initialValue: saved)
    _draft = State(initialValue: saved)
  }

  var body: some View {
    let settings = draft.settings
    Page(.large("Настройка прокси"), isGrouped: true, spacing: 20) {
      PageSection {
        Card { SwitchRow("Прокси", isOn: $draft.isOn) }
      }
      if draft.isOn {
        PageSection {
          Card {
            SegmentedControl(ProxySettings.Kind.allCases.map { Choice($0, .verbatim($0.title)) }, selection: $draft.kind)
            FieldRow("Сервер", text: Binding(get: { draft.host }, set: { draft.type(host: $0) }), kind: .url)
            FieldRow("Порт", text: $draft.port, kind: .number)
          }
          if error == .notAnswering, let text = error.error { InlineError(text) }
        }
        PageSection {
          Card {
            SwitchRow("Аутентификация", isOn: $draft.hasLogin)
            if draft.hasLogin {
              FieldRow("Пользователь", text: $draft.login)
              FieldRow("Пароль", text: Binding(get: { draft.password }, set: { draft.type(password: $0) }), kind: .secure)
            }
          }
          if error == .wrongPassword, let text = error.error { InlineError(text) }
        }
      }
    } actions: {
      BarButton("Сохранить") {
        guard let settings else { return }
        app.setProxy(settings, password: draft.newPassword)
        draft.password = ""
        app.router.pop()
      }
      .disabled(settings == nil)
    }
    // A secure field that goes away with text in it makes iOS offer to save the password in the shared keychain.
    .onDisappear { draft.password = "" }
  }

  /// What the app says of the saved proxy counts only while the fields it is about are as they were saved.
  private var error: AppNetwork.State.Proxy {
    guard saved.isOn, (draft.kind, draft.host, draft.port) == (saved.kind, saved.host, saved.port) else { return .off }
    if app.network.proxy == .wrongPassword {
      return (draft.hasLogin, draft.login, draft.password) == (saved.hasLogin, saved.login, saved.password)
        ? .wrongPassword : .off
    }
    return app.network.proxy
  }
}
