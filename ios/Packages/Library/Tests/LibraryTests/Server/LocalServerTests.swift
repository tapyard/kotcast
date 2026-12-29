import AudioCore
import Foundation
import Testing

@testable import Library

/// The address of a local server with what its `local.sh reset` makes: `KOTCAST_ABS_LOCAL=http://127.0.0.1:13399`; any other text stands
/// for that one. Never a real server: places are written there.
private let local = ProcessInfo.processInfo.environment["KOTCAST_ABS_LOCAL"].map { $0.hasPrefix("http") ? $0 : "http://127.0.0.1:13399" }

@MainActor @Suite(.serialized, .enabled(if: local != nil), .timeLimit(.minutes(2))) struct LocalServerTests {
  private func login() async throws -> ServerBench {
    let bench = ServerBench(URLSessionTransport())
    try await bench.account.connect(address: local ?? "", user: "kotcast", password: "local-only")
    return bench
  }

  /// As after a restart, but with a key that nobody takes.
  private func restarted(_ bench: ServerBench) throws -> ServerBench {
    var key = try #require(ServerKey(stored: bench.secret))
    key.access = jwt("nobody", life: 3600)
    return ServerBench(URLSessionTransport(), settings: bench.settings, secret: key.stored)
  }

  private func item(_ title: String, _ bench: ServerBench) async throws -> ServerItem {
    let libraries = try await bench.account.client.libraries()
    for library in libraries {
      if let item = try await bench.account.client.items(of: library).first(where: { $0.title == title }) { return item }
    }
    throw ServerError.notFound
  }

  private func load(_ range: Range<Int64>, of url: URL, _ network: AppNetwork) async throws -> (ResponseHead, Data) {
    var (head, data) = (ResponseHead?.none, Data())
    for try await event in network.episodes.send(RangeRequest(url: url, range: range)) {
      switch event {
      case .head(let new): head = new
      case .data(let new): data += new
      }
    }
    return (try #require(head), data)
  }

  @Test func logsIn() async throws {
    let bench = try await login()
    #expect(bench.account.state == .ready && bench.account.userName == "kotcast")
    #expect(bench.settings?.address.absoluteString == local)
    #expect(bench.secret?.contains("local-only") == false)
    #expect(ServerKey(stored: bench.secret)?.refresh != nil)
  }

  @Test func findsTheServerAsItIsTyped() async throws {
    let place = try #require(URL(string: local ?? "")).absoluteString.replacing("http://", with: "")
    for (typed, found) in [place: "http://\(place)", " \(place)/ ": "http://\(place)", "http://\(place)/audiobookshelf/login": "http://\(place)/audiobookshelf"] {
      let bench = ServerBench(URLSessionTransport())
      try await bench.account.connect(address: typed, user: "kotcast", password: "local-only")
      #expect(bench.account.address?.absoluteString == found)
      #expect(try await bench.account.client.libraries().count == 2)
      await bench.account.disconnect()
    }
  }

  @Test func saysWhyItDoesNotLogIn() async throws {
    let bench = ServerBench(URLSessionTransport())
    await #expect(throws: ServerError.wrongLogin) { try await bench.account.connect(address: local!, user: "kotcast", password: "x") }
    await #expect(throws: ServerError.wrongLogin) { try await bench.account.connect(address: local!, user: "", password: "") }
    await #expect(throws: ServerError.notReached) { try await bench.account.connect(address: "127.0.0.1:9", user: "a", password: "b") }
    #expect(bench.account.state == .none && bench.secret == nil && bench.settings == nil)
  }

  @Test func listsWhatIsThere() async throws {
    let bench = try await login()
    let libraries = try await bench.account.client.libraries()
    #expect(libraries.map(\.name) == ["Книги", "Подкасты"] && libraries.map(\.kind) == [.books, .podcasts])
    let books = try await bench.account.client.items(of: libraries[0])
    #expect(Set(books.map(\.title)) == ["Пять вечеров", "Три части", "Без тегов", "Калоши счастья"])
    let evenings = try #require(books.first { $0.title == "Пять вечеров" })
    #expect(evenings.author == "Анна Северова" && evenings.narrator == "Пётр Чтецов" && evenings.series == "Тихие вечера #1")
    #expect(evenings.count == 5 && evenings.duration == 300 && !evenings.hasCover && evenings.libraryID == libraries[0].id)
    let podcasts = try await bench.account.client.items(of: libraries[1])
    #expect(podcasts.map(\.title) == ["Местный подкаст"] && podcasts.map(\.count) == [3] && podcasts.map(\.author) == ["Студия у дома"])
  }

  @Test func readsBooksAndAPodcast() async throws {
    let bench = try await login()
    let client = bench.account.client
    let evenings = try await client.book(item("Пять вечеров", bench).id)
    #expect(evenings.parts.map(\.title) == ["Туман над рекой", "Старый причал", "Письмо без адреса", "Последний паром", "Утро"])
    #expect(evenings.parts.map(\.path) == ["01.mp3", "02.mp3", "03.mp3", "04.mp3", "05.mp3"] && evenings.year == "2019")
    #expect(evenings.summary == "Пять коротких вечеров у реки.\n\nВторая строка & конец." && evenings.item.series == "Тихие вечера #1")
    let shoes = try await client.book(item("Калоши счастья", bench).id)
    #expect(shoes.item.author == "Андерсен Ганс" && shoes.item.narrator == "Мария Голосова")
    #expect(shoes.parts.map(\.title) == ["Начало", "Что случилось с советником", "Приключения сторожа", "Лучшее, что принесли калоши"])
    let three = try await client.book(item("Три части", bench).id)
    #expect(three.parts.map(\.title) == ["Три части"] && three.chapters.map(\.title) == ["Начало", "Середина", "Конец"])
    #expect(try await client.book(item("Без тегов", bench).id).parts.map(\.title).first == "01_01")
    let podcast = try await client.podcast(item("Местный подкаст", bench).id)
    #expect(Set(podcast.episodes.map(\.title)) == ["Выпуск 1. Проверка", "Выпуск 2. Проверка", "Выпуск 3. Проверка"])
    #expect(podcast.episodes.allSatisfy { $0.publishedAt != nil && $0.duration ?? 0 > 0 && $0.bytes ?? 0 > 0 && $0.notes.contains("<a") })
    await #expect(throws: ServerError.notFound) { try await client.book("00000000-0000-4000-8000-000000000000") }
    await #expect(throws: ServerError.notFound) { try await client.book(podcast.item.id) }
  }

  @Test func givesAudioInRangesAndCovers() async throws {
    let bench = try await login()
    let book = try await bench.account.client.book(item("Без тегов", bench).id)
    let url = ServerURL.file(book.item.id, book.parts[2].file)
    let (head, data) = try await load(1000..<5000, of: url, bench.network)
    #expect(head.status == 206 && head.info.total == book.parts[2].bytes && head.rangeStart == 1000 && data.count == 4000)
    #expect(head.finalURL == url && head.info.mimeType == "audio/mpeg")
    let cover = try await bench.network.bodies.load(#require(book.item.artworkURL), as: .cover)
    #expect(cover.data.starts(with: [0xFF, 0xD8]) && cover.finalURL == book.item.artworkURL)
    // Without the key.
    await bench.account.disconnect()
    #expect(try await load(0..<10, of: url, bench.network).0.status == 401)
  }

  @Test func aFetcherLoadsOnWithARenewedKey() async throws {
    let first = try await login()
    let part = try await first.account.client.book(item("Без тегов", first).id)
    let bench = try restarted(first)
    let url = ServerURL.file(part.item.id, part.parts[0].file)
    #expect(try await load(0..<10, of: url, bench.network).0.status == 401)

    struct Source: AudioSource {
      var id = EpisodeID(rawValue: "part"), url: URL, server: any ServerAsking
      func url(refresh: Bool) async throws -> URL {
        if refresh { try await server.renewKey() }
        return url
      }
    }
    let folder = URL.temporaryDirectory.appending(path: "LocalServerTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = try EpisodeFile(directory: folder, id: EpisodeID(rawValue: "part"))
    let fetcher = Fetcher(
      file: file, source: Source(url: url, server: bench.account.client), transport: bench.network.episodes, policy: HostPolicyStore(),
      network: bench.network.episodesStatus, clock: ContinuousClock())
    await fetcher.start()
    for await state in fetcher.states() where state != .running && state != .idle {
      #expect(state == .complete)
      break
    }
    #expect(file.info?.total == part.parts[0].bytes)
    await fetcher.stop()
  }

  @Test func renewsTheKeyOnceForAll() async throws {
    let bench = try restarted(await login())
    let client = bench.account.client
    async let (a, b, c) = (client.libraries(), client.places(), client.libraries())
    _ = try await (a, b, c)
    #expect(bench.secrets.count == 1 && bench.account.state == .ready)
    // The new one, from what was kept.
    let next = ServerBench(URLSessionTransport(), settings: bench.settings, secret: bench.secret)
    #expect(try await next.account.client.libraries().count == 2)
    #expect(next.secrets.isEmpty)
  }

  @Test func aKeyThatWasEndedAsksForALogin() async throws {
    let first = try await login()
    let copy = try restarted(first)
    await first.account.disconnect()
    #expect(first.account.state == .none && first.secret == nil && first.settings == nil)
    await #expect(throws: ServerError.needsLogin) { try await copy.account.client.libraries() }
    #expect(copy.account.state == .needsLogin && copy.settings?.needsLogin == true && copy.secret == nil)
    try await copy.account.connect(address: local!, user: "kotcast", password: "local-only")
    #expect(copy.account.state == .ready && copy.settings?.needsLogin == false)
  }

  @Test func sessionsAndPlacesGoBothWays() async throws {
    let bench = try await login()
    let client = bench.account.client
    let (book, podcast) = (try await item("Пять вечеров", bench), try await client.podcast(item("Местный подкаст", bench).id))
    let episode = podcast.episodes[0].id
    func place(_ item: String, _ episode: String? = nil) async throws -> ServerPlace? {
      try await client.places().first { $0.item == item && $0.episode == episode }
    }
    for (item, episode) in [(book.id, nil), (podcast.item.id, episode)] {
      try await client.setFinished(false, item: item, episode: episode, duration: 90)
    }
    // The server takes the time of the phone. By milliseconds, as it keeps them.
    let now = Date(milliseconds: Double(Date.now.milliseconds + 1000))
    var session = ServerSession(
      item: book.id, startedAt: now - 30, updatedAt: now, from: 60, position: 90, listened: 30, duration: 300)
    let ofEpisode = ServerSession(
      item: podcast.item.id, episode: episode, startedAt: now - 10, updatedAt: now, from: 0, position: 10, listened: 10, duration: 90)
    let unknown = ServerSession(item: "gone", startedAt: now, updatedAt: now, from: 0, position: 1, listened: 1, duration: 9)
    #expect(try await client.send([session, ofEpisode, unknown]) == [session.id, ofEpisode.id])
    #expect(try await place(book.id) == ServerPlace(item: book.id, position: 90, duration: 300, updatedAt: now))
    #expect(try await place(podcast.item.id, episode)?.position == 10)

    // The same one has grown.
    (session.position, session.listened, session.updatedAt) = (120, 60, now + 30)
    #expect(try await client.send([session]) == [session.id])
    #expect(try await place(book.id)?.position == 120)
    // An older one is taken, but not its place.
    let old = ServerSession(item: book.id, startedAt: now - 900, updatedAt: now - 800, from: 0, position: 5, listened: 5, duration: 300)
    #expect(try await client.send([old]) == [old.id])
    #expect(try await place(book.id)?.position == 120)

    try await client.setFinished(true, item: book.id, episode: nil, duration: 300)
    #expect(try await place(book.id)?.isFinished == true)
    try await client.setFinished(false, item: book.id, episode: nil, duration: 300)
    let begun = try await place(book.id)
    #expect(begun?.isFinished == false && begun?.position == 0)
    await #expect(throws: ServerError.notFound) { try await client.setFinished(true, item: "gone", episode: nil, duration: 1) }
  }
}
