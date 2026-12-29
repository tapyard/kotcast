import DesignSystem
import Library
import SwiftUI

/// Podcasts of the directories: what was asked for, or without words the most popular ones of the country.
struct DirectoryResults: View {
  private struct Question: Equatable {
    var words: String
    var country: String
    /// Only the popular ones are asked for by genre; what was found is sifted here.
    var genre: Int?
    var attempt: Int
  }

  private enum Failure { case offline, failed }

  @Bindable var search: SearchState
  @Environment(AppModel.self) private var app
  @State private var attempt = 0
  @State private var answer: DirectoryAnswer?
  @State private var failure: Failure?
  @State private var isLoading = false
  /// What `answer` and `failure` belong to; an answer may still grow.
  @State private var shown: Question?
  /// Answered to the end; the task below starts again whenever the page comes back.
  @State private var answered: Question?
  /// «Ваши подкасты»: followed shows with these words in their names.
  @State private var own: [Show] = []

  var body: some View {
    let words = search.trimmed.count > 1 ? search.trimmed : ""
    let question = Question(
      words: words, country: app.country.id, genre: words.isEmpty ? search.genre : nil, attempt: attempt)
    let genre = Genre.all.first { $0.id == search.genre }
    Filters {
      FilterButton("Жанр", genre?.name ?? String(localized: "Все жанры"), .genre) { open(.genres(search)) }
      FilterButton("Страна", app.country.name, .globe) { open(.countries) }
    }
    if !words.isEmpty { OwnShows(words: words, shows: $own) }
    results(isSearch: !(shown ?? question).words.isEmpty)
    Row("Добавить по ссылке", icon: .link) { open(.addByLink) }.padding(.top, 8)
      .task(id: question) { await ask(question) }
      .onChange(of: app.network.isOnline) { if app.network.isOnline, failure == .offline { attempt += 1 } }
  }

  private func open(_ sheet: SheetRoute) {
    search.isTyping = false
    app.router.sheet = sheet
  }

  @ViewBuilder private func results(isSearch: Bool) -> some View {
    if isLoading {
      LoadingState()
    } else if failure == .offline {
      EmptyState(
        app.network.isOff ? "Включён офлайн-режим" : "Нет сети",
        text: app.network.isOff ? "Каталоги откроются, когда вы его выключите." : "Каталоги откроются, когда вернётся связь.", mood: .waiting
      ) {
        ActionButton("Искать в библиотеке", kind: .soft) { search.scope = .library }
        TextButton("Повторить") { attempt += 1 }
      }
    } else if failure == .failed {
      FailureState("Не удалось открыть каталоги") { attempt += 1 }
    } else if let answer {
      if answer.isPartial { Notice("Один из каталогов недоступен", button: "Повторить") { attempt += 1 } }
      let shows = answer.shows.filter { show in !isSearch || search.genre.map(show.genres.contains) ?? true }
      if !shows.isEmpty {
        FoundRows(
          title: isSearch ? "Результаты поиска" : "Популярные подкасты", shows: shows, isRanked: !isSearch,
          above: isSearch ? Set(own.map(\.id)) : [])
      } else if search.genre != nil {
        EmptyState("Ничего не нашлось", text: "В этом жанре ничего нет.") {
          TextButton("Все жанры") { search.genre = nil }
        }
      } else if !isSearch || own.isEmpty {
        EmptyState("Ничего не нашлось", text: "Проверьте написание или измените запрос.")
      }
    }
  }

  /// Cancelled as soon as something else is asked, so an old answer never comes over a newer one.
  private func ask(_ question: Question) async {
    guard question != answered else {
      isLoading = false
      return
    }
    if !question.words.isEmpty, question.words != answered?.words {
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled else { return }
    }
    // The rows of the last answer stay for a moment, so that the list does not blink at every word.
    let spinner = Task {
      if answer != nil { try? await Task.sleep(for: .seconds(1)) }
      if !Task.isCancelled { isLoading = true }
    }
    defer {
      spinner.cancel()
      // Else the one that came after it has a spinner of its own.
      if !Task.isCancelled { isLoading = false }
    }
    func show(_ new: DirectoryAnswer?, _ error: Failure? = nil) {
      spinner.cancel()
      (answer, failure, isLoading) = (new, error, false)
      (shown, answered) = (question, nil)
    }
    do {
      if question.words.isEmpty {
        let shows = try await app.directory.popular(country: question.country, genre: question.genre)
        guard !Task.isCancelled else { return }
        show(DirectoryAnswer(shows: shows))
      } else {
        for try await new in app.directory.search(question.words, country: question.country) {
          guard !Task.isCancelled else { return }
          show(new)
        }
      }
      if !Task.isCancelled { answered = question }
    } catch let error as DirectoryError {
      guard !Task.isCancelled else { return }
      show(nil, error == .offline ? .offline : .failed)
      answered = question
    } catch {}
  }
}

/// «Ваши подкасты»: those of the words that the listener follows already.
private struct OwnShows: View {
  var words: String
  @Binding var shows: [Show]
  @State private var latest: [ShowID: EpisodeItem] = [:]
  @Environment(AppModel.self) private var app

  var body: some View {
    Color.clear.frame(height: 0)
      .task(id: words) { for await new in app.library.shows(matching: words) { shows = new } }
      .task { for await new in app.library.latestEpisodes() { latest = new } }
    if !shows.isEmpty {
      PageSection("Ваши подкасты") {
        Rows {
          ForEach(shows) { show in
            FollowedShowCell(show: show, latest: latest[show.id])
          }
        }
      }
    }
  }
}

/// Lazy: there may be hundreds, each with a cover to load.
private struct FoundRows: View {
  private struct Found: Identifiable {
    var show: DirectoryShow
    var rank: Int
    var id: URL { show.feedURL }
  }
  private struct Marks: Equatable {
    var found: [DirectoryShow]
    var followed: [ShowID]
  }

  var title: LocalizedStringResource
  var shows: [DirectoryShow]
  var isRanked: Bool
  /// Those that stand above in a list of their own.
  var above: Set<ShowID>
  @Environment(AppModel.self) private var app
  @State private var shown: [Show] = []
  private var followed: [ShowID] { shown.map(\.id) }
  /// Of the shows the listener follows.
  @State private var marked: [URL: ShowID] = [:]

  var body: some View {
    // One view of no height: a modifier of the rows would run once for each of them.
    Color.clear.frame(height: 0)
      .task { for await all in app.library.shows() { shown = all } }
      .task(id: Marks(found: shows, followed: followed)) {
        var new: [URL: ShowID] = [:]
        if !followed.isEmpty {
          for show in shows {
            if let id = try? await app.library.showID(at: show.feedURL), followed.contains(id) { new[show.feedURL] = id }
          }
        }
        if !Task.isCancelled { marked = new }
      }
    let found = shows.enumerated().map { Found(show: $1, rank: $0 + 1) }
      .filter { marked[$0.id].map(above.contains) != true }
    if !found.isEmpty {
      PageSection(title) {
        EpisodeRows(found, hasFullLines: true) { item in
          let show = item.show
          ShowRow(
            name: show.title, subtitle: marked[item.id] != nil ? String(localized: "Вы подписаны") : subtitle(of: show),
            cover: app.covers.image(show.artworkURL), rank: isRanked ? item.rank : nil
          ) { app.router.push(.found(show)) }
          .heldMenu(FoundMenu(show: show, own: shown.first { $0.id == marked[item.id] }, app: app))
        }
      }
    }
  }

  private func subtitle(of show: DirectoryShow) -> String {
    let genres = Genre.names(of: show.genres).prefix(2)
    return genres.isEmpty ? show.author : genres.joined(separator: " · ")
  }
}
