import DesignSystem
import Library
import SwiftUI

/// The first podcasts: the popular ones of the country, or what is asked for. The most popular one ticks itself, so that it is seen how it
/// goes; one button follows all that are ticked.
struct FirstShowsPage: View {
  private struct Question: Equatable {
    var words: String
    var country: String
    /// Only the popular ones are asked for by genre; what was found is sifted here.
    var genre: Int?
    var attempt: Int
  }

  @Bindable var welcome: Welcome
  @Environment(AppModel.self) private var app
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var attempt = 0
  @State private var shows: [DirectoryShow]?
  /// What `shows` are the answer to.
  @State private var answered: Question?
  @State private var hasFailed = false
  /// The one that has just ticked itself.
  @State private var lit: URL?

  private struct Found: Identifiable {
    var show: DirectoryShow
    var rank: Int?
    var id: URL { show.feedURL }
  }

  var body: some View {
    @Bindable var search = welcome.search
    let words = search.trimmed.count > 1 ? search.trimmed : ""
    let question = Question(words: words, country: app.country.id, genre: words.isEmpty ? search.genre : nil, attempt: attempt)
    let genre = Genre.all.first { $0.id == search.genre }
    WelcomePage(steps: [0.65, 0, 0], back: { welcome.go(to: .move) }) {
      WelcomeTitle("С чего начнём?", text: "Отметьте подкасты, и их новые выпуски появятся на первой странице.")
      Field("Название подкаста", text: $search.words, kind: .search).padding(.top, 16)
      Filters {
        FilterButton("Жанр", genre?.name ?? String(localized: "Все жанры"), .genre) { open(.genres(search)) }
        FilterButton("Страна", app.country.name, .globe) { open(.countries) }
      }
      .padding(.top, 9)
      results(isSearch: answered?.words.isEmpty == false)
        .task(id: question) { await ask(question) }
        .onChange(of: app.network.isOnline) { if app.network.isOnline, hasFailed { attempt += 1 } }
    } actions: {
      let count = welcome.chosen.count
      if count > 0 {
        ActionButton(
          "Подписаться на \(Format.plural(count, "подкаст", "подкаста", "подкастов", english: "podcast"))", kind: .primary, isWide: true, action: follow)
      } else {
        ActionButton("Продолжить без подписок", kind: .soft, isWide: true) { welcome.go(to: .value) }
      }
    }
  }

  private func open(_ sheet: SheetRoute) {
    // The keyboard would stand over the sheet.
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    app.router.sheet = sheet
  }

  private func results(isSearch: Bool) -> some View {
    // One view that is always there, or the task would not run.
    VStack(alignment: .leading, spacing: 0) {
      if hasFailed {
        EmptyState(
          app.network.isOnline ? "Не удалось открыть каталоги" : LocalizedStringResource.verbatim(app.noNetwork),
          text: "Подкасты можно выбрать и позже, в поиске.", mood: .waiting
        ) { TextButton("Повторить") { attempt += 1 } }
      } else if let all = shows {
        let genre = welcome.search.genre
        let shows = all.filter { show in !isSearch || genre.map(show.genres.contains) ?? true }
        // Ticked in a search, they must not be lost from sight.
        let others = isSearch ? [] : welcome.chosen.filter { one in !shows.contains { $0.feedURL == one.feedURL } }
        if !others.isEmpty { PageSection("Вы выбрали") { rows(others.map { Found(show: $0) }) } }
        if shows.isEmpty, genre != nil {
          EmptyState("Ничего не нашлось", text: "В этом жанре ничего нет.") { TextButton("Все жанры") { welcome.search.genre = nil } }
        } else if shows.isEmpty {
          EmptyState("Ничего не нашлось", text: "Проверьте написание или измените запрос.")
        } else {
          PageSection(isSearch ? "Результаты поиска" : "Популярные подкасты") {
            rows(shows.enumerated().map { Found(show: $1, rank: isSearch ? nil : $0 + 1) })
          }
        }
      } else {
        LoadingState()
      }
    }
    .frame(maxWidth: .infinity)
  }

  private func rows(_ found: [Found]) -> some View {
    EpisodeRows(found, hasFullLines: true) { item in
      PickShowRow(
        name: item.show.title, subtitle: item.id == lit ? String(localized: "Самый популярный в вашей стране") : subtitle(of: item.show),
        cover: app.covers.image(item.show.artworkURL), rank: item.rank, isChosen: welcome.isChosen(item.show), isLit: item.id == lit
      ) { welcome.toggle(item.show) }
    }
  }

  private func subtitle(of show: DirectoryShow) -> String {
    let genres = Genre.names(of: show.genres).prefix(2)
    return genres.isEmpty ? show.author : genres.joined(separator: " · ")
  }

  /// Cancelled as soon as something else is asked.
  private func ask(_ question: Question) async {
    guard question != answered else { return }
    if !question.words.isEmpty {
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled else { return }
    }
    // The rows of the last answer stay for a moment, so that the list does not blink.
    let spinner = Task {
      try? await Task.sleep(for: .seconds(1))
      if !Task.isCancelled { (hasFailed, shows, answered) = (false, nil, nil) }
    }
    defer { spinner.cancel() }
    do {
      if question.words.isEmpty {
        let popular = try await app.directory.popular(country: question.country, genre: question.genre)
        spinner.cancel()
        show(popular, for: question)
        // Of one genre it would not be the most popular of all.
        if question.genre == nil { await offer() }
      } else {
        for try await new in app.directory.search(question.words, country: question.country) {
          spinner.cancel()
          show(new.shows, for: question)
        }
      }
    } catch is CancellationError {
    } catch {
      guard !Task.isCancelled else { return }
      (hasFailed, shows, answered) = (true, nil, nil)
    }
  }

  private func show(_ new: [DirectoryShow], for question: Question) {
    guard !Task.isCancelled else { return }
    (hasFailed, shows, answered) = (false, new, question)
  }

  /// Once the list was seen for a moment.
  private func offer() async {
    guard !welcome.hasOffered, welcome.chosen.isEmpty else { return }
    try? await Task.sleep(for: .milliseconds(900))
    guard !Task.isCancelled, !welcome.hasOffered, let first = shows?.first else { return }
    welcome.toggle(first)
    AccessibilityNotification.Announcement(String(localized: "Отмечен подкаст \(first.title)")).post()
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { lit = first.feedURL }
    try? await Task.sleep(for: .seconds(2.6))
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.5)) { lit = nil }
  }

  private func follow() {
    app.add(welcome.chosen.map { OPML.Feed(title: $0.title, url: $0.feedURL.absoluteString) })
    welcome.go(to: .value)
  }
}
