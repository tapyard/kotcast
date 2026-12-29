import DesignSystem
import Library
import SwiftUI

struct GenreSheet: View {
  var search: SearchState
  @Environment(AppModel.self) private var app

  var body: some View {
    Sheet("Жанр") {
      Rows {
        Row("Все жанры", accessory: .check(search.genre == nil)) { choose(nil) }
        ForEach(Genre.all) { genre in
          Row(.verbatim(genre.name), accessory: .check(search.genre == genre.id)) { choose(genre.id) }
        }
      }
    }
  }

  private func choose(_ genre: Int?) {
    search.genre = genre
    app.router.sheet = nil
  }
}

struct CountrySheet: View {
  @Environment(AppModel.self) private var app
  @State private var query = ""

  var body: some View {
    let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
    Sheet("Страна") {
      Field("Поиск", text: $query, kind: .search)
      if words.isEmpty {
        let recent = [app.country] + app.settings.recentCountries.filter { $0 != app.country.id }.map { DirectoryCountry($0) }
        PageSection("Недавние") { rows(recent) }
        PageSection("Все страны") { rows(DirectoryCountry.all.filter { !recent.contains($0) }) }
      } else {
        let found = DirectoryCountry.matching(words)
        if found.isEmpty { Note("Ничего не нашлось").padding(.top, 16) }
        rows(found)
      }
    }
  }

  private func rows(_ countries: [DirectoryCountry]) -> some View {
    EpisodeRows(countries, hasFullLines: true) { country in
      Row(.verbatim(country.name), accessory: .check(country == app.country)) {
        app.setCountry(country)
        app.router.sheet = nil
      }
    }
  }
}
