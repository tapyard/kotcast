import AudioCore
import Foundation
import Testing

@testable import Library

/// Answers captured from Audiobookshelf 2.39.0 and cut to what is needed.
@MainActor @Suite struct AudiobookshelfClientTests {
  private static let address = link("https://home.example/abs")
  private let library = ServerLibrary(id: "L", name: "Книги", kind: .books)

  /// `answer`: by the path after `/abs/api/`.
  private func make(_ answer: @escaping @Sendable (String) -> ScriptedAudiobookshelf.Reply) throws -> (ServerBench, ScriptedAudiobookshelf) {
    let server = ScriptedAudiobookshelf { answer($0.url.path().replacing("/abs/api/", with: "")) }
    let key = try #require(ServerKey(ServerAnswer.Login.User(token: "key"), now: .now))
    return (ServerBench(server, settings: ServerSettings(address: Self.address, userName: "a"), secret: key.stored), server)
  }

  private func make(fixture name: String) throws -> (ServerBench, ScriptedAudiobookshelf) {
    let text = String(decoding: fixture(name), as: UTF8.self)
    return try make { _ in .json(text) }
  }

  @Test func readsTheLibraries() async throws {
    let (bench, server) = try make(fixture: "abs-libraries.json")
    let libraries = try await bench.account.client.libraries()
    #expect(libraries.map(\.name) == ["Книги", "Подкасты"] && libraries.map(\.kind) == [.books, .podcasts])
    let request = try #require(server.requests.first)
    #expect(request.url.absoluteString == "https://home.example/abs/api/libraries" && request.method == "GET" && request.body == nil)
    #expect(request.token == "Bearer key")
  }

  @Test func readsTheItems() async throws {
    let (bench, server) = try make(fixture: "abs-items-books.json")
    let items = try await bench.account.client.items(of: library)
    #expect(server.requests.first?.url.absoluteString == "https://home.example/abs/api/libraries/L/items?limit=0&minified=1")
    #expect(items.count == 4)
    let evenings = try #require(items.first { $0.title == "Пять вечеров" })
    var expected = ServerItem(id: evenings.id, libraryID: evenings.libraryID, kind: .books, title: "Пять вечеров")
    (expected.author, expected.narrator, expected.series) = ("Анна Северова", "Пётр Чтецов", "Тихие вечера #1")
    (expected.duration, expected.count, expected.bytes) = (300, 5, 2_404_302)
    (expected.addedAt, expected.updatedAt) = (Date(milliseconds: 1_798_315_215_929), Date(milliseconds: 1_798_315_215_929))
    #expect(evenings == expected)
    let shoes = try #require(items.first { $0.title == "Калоши счастья" })
    #expect(shoes.author == "Андерсен Ганс" && shoes.narrator == "Мария Голосова" && shoes.series == nil)
    let plain = try #require(items.first { $0.title == "Без тегов" })
    #expect(plain.hasCover && plain.author == "" && plain.narrator == nil && plain.artworkURL?.absoluteString.hasSuffix("?at=1798315215") == true)
  }

  @Test func readsTheItemsOfPodcasts() async throws {
    let (bench, _) = try make(fixture: "abs-items-podcasts.json")
    let items = try await bench.account.client.items(of: ServerLibrary(id: "P", name: "", kind: .podcasts))
    #expect(items.map(\.title) == ["Местный подкаст"] && items.map(\.author) == ["Студия у дома"] && items.map(\.count) == [3])
    #expect(items[0].duration == nil && items[0].kind == .podcasts && items[0].bytes == 2_882_545)
  }

  /// One odd thing does not take the others away. What cannot be listened to is left out.
  @Test func itemsThatAreOddOrSilent() async throws {
    let (bench, _) = try make { _ in
      .json(
        """
        {"results": [
          {"id": "1", "mediaType": "book", "media": {"metadata": {"title": null}, "numTracks": 2}, "relPath": "Автор/Книга без имени"},
          {"id": "2", "mediaType": "book", "media": {"metadata": {"title": "E-book"}, "numTracks": 0}},
          {"id": "3", "mediaType": "book", "isMissing": true, "media": {"metadata": {"title": "Missing"}, "numTracks": 1}},
          {"id": "4", "mediaType": "game", "media": {"metadata": {"title": "Game"}, "numTracks": 1}},
          {"id": 5}, null, "x",
          {"id": "6", "mediaType": "book", "media": {"metadata": {"title": " A &amp; B\\n", "authorName": "Àíäåðñåí Ãàíñ, John Smith"}, "numTracks": 1}},
          {"id": "7", "mediaType": "podcast", "media": {"metadata": {}, "numEpisodes": 0}, "relPath": ""}
        ]}
        """)
    }
    let items = try await bench.account.client.items(of: library)
    #expect(items.map(\.id) == ["1", "6", "7"])
    #expect(items.map(\.title) == ["Книга без имени", "A & B", "7"] && items.allSatisfy { $0.libraryID == "L" })
    #expect(items[1].author == "Андерсен Ганс, John Smith")
  }

  @Test func readsABook() async throws {
    let (bench, server) = try make(fixture: "abs-book.json")
    let book = try await bench.account.client.book("B 1")
    #expect(server.requests.first?.url.absoluteString == "https://home.example/abs/api/items/B%201?expanded=1")
    #expect(book.item.title == "Пять вечеров" && book.item.count == 5 && book.item.duration == 300 && book.item.series == "Тихие вечера #1")
    #expect(book.summary == "Пять коротких вечеров у реки.\n\nВторая строка & конец." && book.year == "2019")
    #expect(book.parts.map(\.title) == ["Туман над рекой", "Старый причал", "Письмо без адреса", "Последний паром", "Утро"])
    #expect(book.parts[0] == ServerBook.Part(
      path: "01.mp3", file: "17344130", title: "Туман над рекой", duration: 60, bytes: 480_864, mimeType: "audio/mpeg"))
    #expect(book.chapters.map(\.start) == [0, 60, 120, 180, 240] && book.chapters.map(\.title) == book.parts.map(\.title))
  }

  @Test func repairsABookWithOldTags() async throws {
    let (bench, _) = try make(fixture: "abs-book-1251.json")
    let book = try await bench.account.client.book("B")
    #expect(book.item.title == "Калоши счастья" && book.item.author == "Андерсен Ганс" && book.item.narrator == "Мария Голосова")
    let titles = ["Начало", "Что случилось с советником", "Приключения сторожа", "Лучшее, что принесли калоши"]
    #expect(book.parts.map(\.title) == titles && book.chapters.map(\.title) == titles)
  }

  @Test func aFileWithManyChaptersIsNotNamedAfterTheFirst() async throws {
    let (bench, _) = try make(fixture: "abs-book-one-file.json")
    let book = try await bench.account.client.book("B")
    #expect(book.parts.map(\.title) == ["Три части"] && book.chapters == [
      Chapter(start: 0, title: "Начало"), Chapter(start: 50, title: "Середина"), Chapter(start: 100, title: "Конец"),
    ])
  }

  private static func file(_ name: String, tag: String? = nil, exclude: Bool = false) -> String {
    let tags = tag.map { "\"tagTitle\": \"\($0)\"" } ?? ""
    return "{\"ino\": \"\(name)\", \"duration\": 10, \"exclude\": \(exclude), \"metadata\": {\"filename\": \"\(name)\", \"relPath\": \"CD1/\(name)\"}, \"metaTags\": {\(tags)}}"
  }

  @Test(arguments: [
    // The tags, where the chapters do not begin with the files.
    (["a.mp3", "b.mp3"], ["Один", "Два"], [0.0, 7], ["Один", "Два"]),
    // One without a tag.
    (["a.mp3", "b c.v2.mp3"], ["Один", nil], [], ["Один", "b c.v2"]),
    // The title of the book in every file says nothing.
    (["01.mp3", "02.mp3"], ["Книга", "Книга"], [], ["01", "02"]),
    (["book.m4b"], ["Книга"], [], ["Книга"]),
    // The chapters, a little beside the files.
    (["a.mp3", "b.mp3"], ["Один", "Два"], [0, 10.4], ["Глава 1", "Глава 2"]),
    ([".mp3", "Êàëîøè.mp3"], [nil, nil], [], [".mp3", "Калоши"]),
  ] as [([String], [String?], [Double], [String])])
  func everyPartHasATitle(names: [String], tags: [String?], chapters: [Double], titles: [String]) async throws {
    let files = zip(names, tags).map { Self.file($0, tag: $1) } + [Self.file("left-out.mp3", exclude: true)]
    let starts = chapters.map { "{\"id\": 1, \"start\": \($0), \"end\": 0, \"title\": \"\"}" }
    let text = """
      {"id": "B", "mediaType": "book", "media": {"metadata": {"title": "Книга", "publishedYear": 1999},
      "audioFiles": [\(files.joined(separator: ","))], "chapters": [\(starts.joined(separator: ","))]}}
      """
    let (bench, _) = try make { _ in .json(text) }
    let book = try await bench.account.client.book("B")
    #expect(book.parts.map(\.title) == titles && book.year == "1999" && book.item.count == names.count)
    #expect(book.parts.map(\.path) == names.map { "CD1/\($0)" })
  }

  @Test func readsAPodcast() async throws {
    let (bench, _) = try make(fixture: "abs-podcast.json")
    let podcast = try await bench.account.client.podcast("P")
    #expect(podcast.item.title == "Местный подкаст" && podcast.item.count == 3 && podcast.episodes.count == 3)
    let episode = try #require(podcast.episodes.first { $0.title == "Выпуск 1. Проверка" })
    #expect(episode.file == "17344161" && episode.duration == 90 && episode.bytes == 720_870 && episode.mimeType == "audio/mpeg")
    #expect(episode.publishedAt == Date(milliseconds: 1_796_108_400_000) && episode.chapters == [])
    #expect(episode.notes == "<p>Заметки к выпуску 1: <a href=\"https://example.com/\">ссылка</a></p>")
    await #expect(throws: ServerError.notFound) { try await bench.account.client.book("P") }
  }

  @Test func readsThePlaces() async throws {
    let (bench, server) = try make(fixture: "abs-me.json")
    let places = try await bench.account.client.places()
    #expect(server.requests.first?.url.path() == "/abs/api/me" && places.count == 2)
    let place = try #require(places.last)
    #expect(place.episode != nil && place.position == 10 && place.duration == 90 && !place.isFinished && !place.isHidden)
    #expect(place.updatedAt == Date(milliseconds: 1_798_315_912_608) && places[0].episode == nil)
    // Of an e-book, and one that nobody knows any more.
    let (other, _) = try make { _ in
      .json(
        """
        {"mediaProgress": [{"libraryItemId": "a", "ebookProgress": 0.5, "currentTime": 0, "duration": 0, "lastUpdate": 1},
        {"libraryItemId": null, "currentTime": 5, "lastUpdate": 1},
        {"libraryItemId": "b", "currentTime": 5.5, "duration": 9, "isFinished": true, "hideFromContinueListening": true, "lastUpdate": 1500}]}
        """)
    }
    #expect(try await other.account.client.places() == [
      ServerPlace(item: "b", position: 5.5, duration: 9, isFinished: true, isHidden: true, updatedAt: Date(timeIntervalSince1970: 1.5))
    ])
  }

  @Test func sendsSessions() async throws {
    let begin = Date(timeIntervalSince1970: 1_800_000_000)
    let taken = ServerSession(item: "B", startedAt: begin, updatedAt: begin + 90.5, from: 10, position: 145, listened: 90, duration: 300)
    let gone = ServerSession(item: "P", episode: "E", startedAt: begin, updatedAt: begin, from: 0, position: 1, listened: 1, duration: 9)
    let (bench, server) = try make { _ in
      .json(
        """
        {"results": [{"id": "\(taken.id.uuidString.lowercased())", "success": true, "progressSynced": false},
        {"id": "\(gone.id.uuidString.lowercased())", "success": false, "error": "Media item not found"}]}
        """)
    }
    #expect(try await bench.account.client.send([]) == [] && server.requests.isEmpty)
    #expect(try await bench.account.client.send([taken, gone]) == [taken.id])
    let request = try #require(server.requests.first)
    #expect(request.url.path() == "/abs/api/session/local-all" && request.method == "POST" && request.headers["Content-Type"] == "application/json")
    let sessions = try #require(request.json?["sessions"] as? [[String: Any]])
    #expect(sessions[0]["id"] as? String == taken.id.uuidString.lowercased() && sessions[0]["libraryItemId"] as? String == "B")
    #expect(sessions[0]["episodeId"] == nil && sessions[0]["mediaType"] as? String == "book" && sessions[0]["playMethod"] as? Int == 3)
    #expect(sessions[0]["startedAt"] as? Int == 1_800_000_000_000 && sessions[0]["updatedAt"] as? Int == 1_800_000_090_500)
    #expect(["startTime", "currentTime", "timeListening", "duration"].map { sessions[0][$0] as? Double } == [10, 145, 90, 300])
    #expect(sessions[1]["episodeId"] as? String == "E" && sessions[1]["mediaType"] as? String == "podcast")
    #expect((request.json?["deviceInfo"] as? [String: Any])?["deviceId"] as? String == ServerKey(stored: bench.secret)?.device.uuidString.lowercased())
  }

  @Test func marksAsFinished() async throws {
    let (bench, server) = try make { _ in .status(200, "OK") }
    try await bench.account.client.setFinished(true, item: "B", episode: nil, duration: 300)
    try await bench.account.client.setFinished(false, item: "P", episode: "E", duration: 0)
    #expect(server.requests.map(\.method) == ["PATCH", "PATCH"])
    #expect(server.requests.map { $0.url.path() } == ["/abs/api/me/progress/B", "/abs/api/me/progress/P/E"])
    #expect(server.requests[0].json?["isFinished"] as? Bool == true && server.requests[0].json?["duration"] as? Double == 300)
    #expect(server.requests[1].json?["isFinished"] as? Bool == false && server.requests[1].json?["duration"] == nil)
  }

  @Test(arguments: [
    (ScriptedAudiobookshelf.Reply.status(404), ServerError.notFound), (.status(403), .notFound), (.status(500), .failed), (.status(429), .failed),
    (.json("<html>"), .failed), (.json("{}"), .failed), (.fail(.notConnectedToInternet), .offline), (.fail(.timedOut), .notReached),
    (.fail(.cannotConnectToHost), .notReached), (.fail(.networkConnectionLost), .notReached),
  ]) func whatWentWrongIsSaid(reply: ScriptedAudiobookshelf.Reply, error: ServerError) async throws {
    let (bench, _) = try make { _ in reply }
    await #expect(throws: error) { try await bench.account.client.libraries() }
    #expect(bench.account.state == .ready)
  }

  /// `AudioCore` knows the scheme by itself: both must mean the same.
  @Test func theAddressesOfTheLibraryLeadToTheServer() async throws {
    let (bench, server) = try make { _ in .json("x") }
    let urls = [ServerURL.file("item 1", "42"), ServerURL.cover("item", at: .now), ServerURL.cover("item", at: nil)]
    for url in urls { #expect(try await bench.network.ask(RangeRequest(url: url)).status == 200) }
    #expect(server.requests.map(\.url.absoluteString) == [
      "https://home.example/abs/api/items/item%201/file/42", "https://home.example/abs/api/items/item/cover?raw=1",
      "https://home.example/abs/api/items/item/cover?raw=1",
    ])
    #expect(server.requests.allSatisfy { $0.token == "Bearer key" })
  }
}
