import DesignSystem
import Library
import SwiftUI

/// The books or podcasts of a library on the server.
struct ServerLibraryPage: View {
  private struct Question: Equatable {
    var words: String
    var order: ServerOrder
    /// Which of the lists that came it is asked of.
    var version: Int
  }

  var library: ServerLibrary
  @Environment(AppModel.self) private var app
  @State private var items: [ServerItem]?
  @State private var version = 0
  @State private var places: [String: ServerPlace] = [:]
  @State private var query = ""
  /// Sorted, for as long as the list and the order are the same.
  @State private var shelf: (order: ServerOrder, version: Int, shelf: ServerShelf)?
  /// The answer, and its words.
  @State private var shown: (items: [ServerItem], words: String)?

  var body: some View {
    let order = app.order(of: library.id)
    let question = Question(words: query.trimmingCharacters(in: .whitespacesAndNewlines), order: order, version: version)
    Page(.large(.verbatim(library.name)), refresh: { [sync = app.sync] in await sync.refresh() }) {
      if let items, items.isEmpty {
        if app.sync.isRefreshing {
          LoadingState()
        } else if let error = app.sync.error {
          FailureState(app.words(for: error, else: "Не удалось обновить библиотеку")) { Task { await app.sync.refresh() } }
        } else {
          EmptyState("Библиотека пуста")
        }
      } else if let shown {
        ServerNotice()
        Field("Поиск", text: $query, kind: .search).padding(.top, 20)
        SortLine(count(shown.items.count), order: order.title) { app.router.sheet = .serverOrder(library.id) }
        if shown.items.isEmpty, !shown.words.isEmpty { EmptyState("Ничего не нашлось") }
        EpisodeRows(shown.items, hasFullLines: true) { ServerItemCell(item: $0, place: places[$0.id]) }
      } else {
        LoadingState()
      }
    }
    .task {
      for await new in app.library.serverItems(of: library.id) {
        items = new
        version += 1
      }
    }
    .task { for await new in app.library.bookPlaces() { places = new } }
    .task(id: question) { await answer(question) }
  }

  private func answer(_ question: Question) async {
    guard let items else { return }
    if shown != nil, shown?.words != question.words { try? await Task.sleep(for: .milliseconds(120)) }
    if shelf?.order != question.order || shelf?.version != question.version {
      let new = await Self.sort(items, question.order)
      guard !Task.isCancelled else { return }
      shelf = (question.order, question.version, new)
    }
    guard let shelf = shelf?.shelf, !Task.isCancelled else { return }
    let found = await Self.find(question.words, shelf)
    if !Task.isCancelled { shown = (found, question.words) }
  }

  // Thousands of names: not on the main thread.
  @concurrent private nonisolated static func sort(_ items: [ServerItem], _ order: ServerOrder) async -> ServerShelf { ServerShelf(items, by: order) }
  @concurrent private nonisolated static func find(_ words: String, _ shelf: ServerShelf) async -> [ServerItem] { shelf.items(matching: words) }

  private func count(_ number: Int) -> String {
    switch library.kind {
    case .books: Format.plural(number, "книга", "книги", "книг", english: "book")
    case .podcasts: Format.plural(number, "подкаст", "подкаста", "подкастов", english: "podcast")
    }
  }
}

private struct ServerItemCell: View {
  var item: ServerItem
  var place: ServerPlace?
  @Environment(AppModel.self) private var app

  var body: some View {
    ShowRow(name: item.title, subtitle: subtitle, cover: app.covers.image(item.artworkURL)) { app.router.push(.serverItem(item)) }
      .modifier(HeldBook(item: item.kind == .books ? item : nil, place: place))
  }

  /// The author, and the length in the same line or how far it was heard in a line of its own.
  private var subtitle: String {
    let author = item.author
    guard item.kind == .books else { return author }
    let state: String? =
      place?.isFinished == true
      ? String(localized: "прослушано")
      : place.flatMap { $0.position > 0 && $0.duration > 0 ? Format.left(max(0, $0.duration - $0.position)) : nil }
    if let state { return [author, state].filter { !$0.isEmpty }.joined(separator: "\n") }
    return [author, item.duration.map(Format.duration) ?? ""].filter { !$0.isEmpty }.joined(separator: "\u{A0}· ")
  }
}

/// «Сортировка»
struct ServerOrderSheet: View {
  var library: String
  @Environment(AppModel.self) private var app

  var body: some View {
    Sheet("Сортировка") {
      Rows {
        ForEach(ServerOrder.allCases, id: \.self) { order in
          Row(order.title, accessory: .check(order == app.order(of: library))) {
            app.setOrder(order, of: library)
            app.router.sheet = nil
          }
        }
      }
    }
  }
}

/// A podcast of the server: loaded into the library, then a page like any other.
struct ServerPodcastPage: View {
  var item: ServerItem
  @Environment(AppModel.self) private var app
  @State private var isThere = false
  @State private var known: Show?
  @State private var error: ServerError?
  @State private var attempt = 0

  var body: some View {
    Group {
      if isThere {
        ShowPage(id: item.showID, show: known)
      } else {
        Page(.none) {
          if error == .notFound {
            EmptyState("Подкаст недоступен", text: .verbatim(item.title))
          } else {
            BookHeader(title: item.title, author: item.author, facts: [], cover: app.covers.image(item.artworkURL))
            if let error {
              FailureState(app.words(for: error, else: "Не удалось загрузить подкаст")) { attempt += 1 }
            } else {
              LoadingState()
            }
          }
        }
      }
    }
    .task(id: attempt) { await load() }
  }

  private func load() async {
    guard !isThere else { return }
    error = nil
    // What was read before is shown at once; `open` brings it up to date.
    await look()
    do {
      _ = try await app.sync.open(item)
      if !isThere { await look() }
    } catch is CancellationError {
    } catch { self.error = error as? ServerError ?? .failed }
  }

  private func look() async {
    for await show in app.library.show(item.showID) {
      if let show { (known, isThere) = (show, true) }
      return
    }
  }
}
