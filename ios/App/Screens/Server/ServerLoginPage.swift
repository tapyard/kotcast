import DesignSystem
import Library
import SwiftUI

/// «Audiobookshelf»: the way in, also after a move of the server or when the session has ended.
struct ServerLoginPage: View {
  @Environment(AppModel.self) private var app
  @State private var draft: ServerDraft?
  /// What the server is being asked with. Leaving the page gives it up.
  @State private var asked: ServerDraft?
  /// Below the card it is about.
  @State private var addressError: LocalizedStringResource?
  @State private var loginError: LocalizedStringResource?

  var body: some View {
    let isExpired = app.server.state == .needsLogin
    let isWorking = asked != nil
    Page(.large(.verbatim(ServerAccount.title)), isGrouped: true, spacing: 20) {
      if isExpired { Note("Сеанс завершён. Войдите снова.").padding(.top, 12) }
      PageSection {
        Card { FieldRow("Адрес", text: text(\.address), kind: .url) }
        if let addressError { InlineError(addressError) }
      }
      .disabled(isWorking)
      PageSection {
        Card {
          FieldRow("Пользователь", text: text(\.user))
          FieldRow("Пароль", text: text(\.password), kind: .secure)
        }
        if let loginError { InlineError(loginError) }
      }
      .disabled(isWorking)
    } actions: {
      BarButton("Войти") {
        if current.hasAddress { asked = current } else { say(address: "Проверьте адрес сервера.") }
      }
      .disabled(isWorking || !current.isComplete)
    }
    .task(id: asked) {
      guard let asked else { return }
      await connect(asked)
      self.asked = nil
    }
    // A secure field that goes away with text in it makes iOS offer to save the password in the shared keychain.
    .onDisappear { draft?.password = "" }
  }

  /// Until something is typed: as the server is known.
  private var current: ServerDraft {
    draft ?? ServerDraft(address: app.server.address?.absoluteString ?? "", user: app.server.userName ?? "")
  }

  private func text(_ path: WritableKeyPath<ServerDraft, String>) -> Binding<String> {
    Binding {
      current[keyPath: path]
    } set: { new in
      guard new != current[keyPath: path] else { return }
      var changed = current
      changed[keyPath: path] = new
      draft = changed
      (addressError, loginError) = (nil, nil)
    }
  }

  private func connect(_ draft: ServerDraft) async {
    do {
      try await app.connect(draft)
      self.draft?.password = ""
      if !Task.isCancelled { app.router.popAll() }
    } catch {
      switch error as? ServerError {
      case .wrongLogin: say(login: "Неверное имя пользователя или пароль.")
      case .notReached: say(address: "Сервер не отвечает.")
      case .notAServer: say(address: "По этому адресу нет сервера Audiobookshelf.")
      default: say(address: app.words(for: error, else: "Не удалось войти."))
      }
    }
  }

  private func say(address: LocalizedStringResource? = nil, login: LocalizedStringResource? = nil) {
    (addressError, loginError) = (address, login)
    if let text = address ?? login { AccessibilityNotification.Announcement(String(localized: text)).post() }
  }
}

/// «Сервер»: which one it is, and the way out.
struct ServerPage: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    Page(.large("Сервер"), isGrouped: true, spacing: 20) {
      PageSection {
        Card {
          InfoRow("Адрес", app.server.address?.absoluteString ?? "")
          InfoRow("Пользователь", app.server.userName ?? "")
          Row("Изменить адрес", icon: .edit) { app.router.push(.serverLogin) }
        }
      }
      PageSection {
        ActionButton("Выйти", kind: .danger, isWide: true) { app.askToLeaveServer() }
      }
    }
  }
}
