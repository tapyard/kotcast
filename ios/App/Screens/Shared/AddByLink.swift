import DesignSystem
import Library
import SwiftUI

/// Closing the sheet gives up the search for the podcast.
struct AddByLinkSheet: View {
  @Environment(AppModel.self) private var app
  @State private var text = ""
  @State private var error: String?
  /// The address that is being asked.
  @State private var address: String?

  var body: some View {
    Sheet("Добавить по ссылке") {
      Field("Вставьте ссылку", text: $text, kind: .url) { go() }.disabled(address != nil).padding(.bottom, 8)
      if let error { InlineError(.verbatim(error)) } else { Note("Подойдёт RSS, страница подкаста, Apple Podcasts или личная ссылка с Boosty и Patreon.") }
      Group {
        if address == nil {
          ActionButton("Продолжить", kind: .primary, isWide: true, action: go)
        } else {
          // A feed may take a minute behind a bad line.
          ProgressView().accessibilityLabel("Загрузка").frame(maxWidth: .infinity, minHeight: 48)
        }
      }
      .padding(.top, 18)
    }
    .onChange(of: text) { error = nil }
    .task(id: address) { await find() }
  }

  private func go() {
    error = nil
    address = text
  }

  private func find() async {
    guard let address else { return }
    do {
      let id = try await app.add(address)
      if !Task.isCancelled { app.router.sheet = .linkFound(id) }
    } catch {
      if !(error is CancellationError) { self.error = app.words(for: error) }
      self.address = nil
    }
  }
}

struct LinkFoundSheet: View {
  var id: ShowID
  @Environment(AppModel.self) private var app
  @State private var show: Show?

  var body: some View {
    Sheet("Нашёлся подкаст") {
      if let show {
        ShowRow(
          name: show.title, subtitle: show.isSubscribed ? String(localized: "Вы подписаны") : show.summary,
          cover: app.covers.image(show.artworkURL)
        ) { app.router.push(.show(id)) }
        ActionButton(show.isSubscribed ? "Открыть подкаст" : "Подписаться", kind: .primary, isWide: true) {
          app.router.push(.show(id))
          if !show.isSubscribed { Task { await app.subscribe(id, title: show.title) } }
        }
        .padding(.top, 18)
      }
    }
    .task { for await new in app.library.show(id) { show = new } }
  }
}
