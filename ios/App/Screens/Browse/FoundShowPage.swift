import DesignSystem
import Library
import SwiftUI

/// A result of the search. Its episodes are loaded into the library, without following the show; then it is a page like any other.
struct FoundShowPage: View {
  var show: DirectoryShow
  @Environment(AppModel.self) private var app
  @State private var id: ShowID?
  /// What the library had of it when the page changed over.
  @State private var known: Show?
  @State private var error: LocalizedStringResource?
  @State private var attempt = 0
  /// Pressed before the show was there.
  @State private var wantsSubscription = false

  var body: some View {
    Group {
      if let id {
        ShowPage(id: id, show: known, found: show)
      } else {
        Page(.none) {
          ShowTop(name: show.title, about: show.author, artworkURL: show.artworkURL, isSubscribed: wantsSubscription) {
            wantsSubscription.toggle()
          }
          if let error { FailureState(error) { attempt += 1 } } else { LoadingState() }
        }
      }
    }
    .task(id: attempt) { await load() }
    .onChange(of: id) { app.router.foundShows[show.feedURL] = id }
    .onDisappear {
      guard id == nil, wantsSubscription else { return }
      Task { [app, show] in
        do { await app.subscribe(try await app.add(show.feedURL.absoluteString), title: show.title) } catch {
          app.router.toast = String(localized: "Не удалось загрузить подкаст")
        }
      }
    }
  }

  private func load() async {
    guard id == nil else { return }
    error = nil
    // One that is known shows at once what is there; `add` still brings it up to date.
    if let there = try? await app.library.showID(at: show.feedURL) { await turn(to: there) }
    do {
      let added = try await app.add(show.feedURL.absoluteString)
      if wantsSubscription { await app.subscribe(added, title: show.title) }
      if id != added { await turn(to: added) }
    } catch is CancellationError {
    } catch where id == nil {
      wantsSubscription = false
      self.error =
        error as? LinkError != .offline
        ? "Не удалось загрузить подкаст" : app.network.isOff ? "Включён офлайн-режим" : "Нет сети. Проверьте соединение и попробуйте снова."
    } catch {}
  }

  /// With its header and its cover at once, or both would blink.
  private func turn(to new: ShowID) async {
    for await show in app.library.show(new) {
      known = show
      break
    }
    app.covers.show(show.artworkURL, insteadOf: known?.artworkURL)
    id = new
  }
}
