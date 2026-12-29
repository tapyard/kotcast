import AudioCore
import Foundation
import Testing

@testable import Library

struct BookStoreTests {
  private let test: TestLibrary
  private var library: Library { test.library }
  private let book = serverBook().item.showID

  init() throws { test = try TestLibrary() }

  private func hear(_ id: EpisodeID, at position: TimeInterval, on day: Double) async throws {
    let start = Date(timeIntervalSinceReferenceDate: day * 86400)
    try await library.listening.save(
      ListeningState(position: position, segments: [ListeningSegment(startedAt: start, from: 0, to: position)]), for: id)
    try await library.updateListedPosition(of: id)
  }

  @Test func aBookIsAShowOfItsFiles() async throws {
    let chapters = [(0, "Раз"), (30, "Два"), (100, "Три"), (200.2, "Четыре"), (260, "Пять")].map { Chapter(start: $0, title: $1) }
    #expect(try await library.take(serverBook(chapters: chapters)) == book)
    let shown = try #require(await library.book(book).current)
    #expect(shown.parts.map(\.id) == (1...4).map { partID($0) } && shown.parts.map(\.start) == [0, 100, 200, 300])
    #expect(shown.item.title == "Книга" && shown.duration == 400 && shown.position == 0 && !shown.isFinished && shown.partID == partID(1))
    let first = try #require(await library.episode(partID(1)).current)
    #expect(first.chapters == [Chapter(start: 0, title: "Раз"), Chapter(start: 30, title: "Два")])
    #expect(first.audioURL.absoluteString == "audiobookshelf://file/b1/1001")
    // One chapter alone divides nothing.
    #expect(await library.episode(partID(2)).current?.chapters == [])
    let third = await library.episode(partID(3)).current?.chapters ?? []
    #expect(third.map(\.title) == ["Четыре", "Пять"] && abs(third[0].start - 0.2) < 0.001 && third[1].start == 60)
    // Not in «Новое», and not among the podcasts.
    #expect(await library.timeline(limit: 10).current.isEmpty)
    #expect(await library.shows().current.isEmpty)
    #expect(await library.episodes(of: book).current.map(\.id) == (1...4).map { partID($0) })
    let row = try #require(await library.row(partID(3)).current)
    #expect(row.book == BookRow(number: 3, count: 4, start: 200, duration: 400, position: 200, isFinished: false, author: "Автор"))
    #expect(row.showTitle == "Книга" && row.title == "Глава 3")
  }

  @Test func aBookIsOneRowInEveryList() async throws {
    try await library.take(serverBook())
    let show = try await library.merge(feed([item(1)]), from: mainURL)
    try await library.subscribe(show)
    try await hear(partID(1), at: 90, on: 1)
    try await hear(episodeID(1), at: 90, on: 2)
    try await hear(partID(3), at: 40, on: 3)
    try await library.opened(partID(3))

    #expect(await library.recent().current.map(\.id) == [partID(3), episodeID(1)])
    // On disk are other files of it than the one where the listener is.
    #expect(await library.episodes(among: [partID(1), partID(2), episodeID(1)]).current.map(\.id) == [episodeID(1), partID(3)])
    #expect(await library.episodes(among: []).current.isEmpty)
    #expect(await library.find("книга", in: .library(stored: [partID(4)])).current.map(\.id) == [partID(3)])
    // For «Добавить в очередь»: begun is what the server would call so.
    #expect(await library.picks(stored: [partID(1)]).current.stored.map(\.id) == [partID(3)])
    try await library.take([ServerPlace(item: "b1", position: 240, duration: 400, updatedAt: .now)])
    let picks = await library.picks(stored: []).current
    #expect(picks.begun.map(\.id) == [episodeID(1), partID(3)] && picks.stored.isEmpty && picks.rest.isEmpty)
    #expect(await library.picks(matching: "книга", stored: []).current.found.map(\.id) == [partID(3)])

    // Any file means the whole.
    try await library.setSaved(partID(2), true)
    #expect(await library.saved().current.map(\.id) == [partID(3)])
    #expect(try await library.currentSavedIDs().count == 4)
    #expect(await library.book(book).current?.savedAt != nil)
    try await library.setSaved(partID(3), false)
    #expect(try await library.currentSavedIDs().isEmpty)
    #expect(try await library.wholeBooks(of: [episodeID(1), partID(2)]) == [episodeID(1)] + (1...4).map { partID($0) })
  }

  @Test func theQueueHoldsTheBookWhereTheListenerIs() async throws {
    try await library.take(serverBook())
    try await library.take(serverBook("b2", "Другая"))
    try await library.opened(partID(2))
    for id in [partID(4), partID(1), partID(1, of: "b2")] { try await library.enqueue(id) }
    #expect(await library.queue().current.map(\.id) == [partID(2), partID(1, of: "b2")])
    // The listener goes on elsewhere, for example in a browser.
    try await library.take([ServerPlace(item: "b1", position: 330, duration: 400, updatedAt: .now)])
    let row = try #require(await library.queue().current.first)
    #expect(row.id == partID(4) && row.book?.position == 330 && row.listedPosition == 30)
    try await library.move(partID(1, of: "b2"), to: 0)
    #expect(await library.queue().current.map(\.id) == [partID(1, of: "b2"), partID(4)])
    try await library.remove(partID(1))
    #expect(await library.queue().current.map(\.id) == [partID(1, of: "b2")])
  }

  @Test func aBookIsNotTranscribedByItself() async throws {
    try await library.take(serverBook())
    let show = try await library.merge(feed([item(1)]), from: mainURL)
    for id in [show, book] { try await library.setSpeechLanguage("ru", for: id) }
    let stored = Set((1...4).map { partID($0) } + [episodeID(1)])
    #expect(await library.automaticTranscripts(stored: stored).current.waiting.map(\.id) == [episodeID(1)])
  }

  @Test func whatLiesOnTheSameServer() async throws {
    for id in ["b1", "b2"] { try await library.take(serverBook(id, id)) }
    try await library.merge(feed([item(1), item(2), item(3, audio: "https://other.example/3.mp3")]), from: mainURL)
    let all = [partID(1), partID(2), partID(1, of: "b2")] + (1...3).map { episodeID($0) }
    #expect(try await library.onSameServer(as: partID(1), among: all) == Set(all.prefix(3)))
    #expect(try await library.onSameServer(as: episodeID(1), among: all) == [episodeID(1), episodeID(2)])
  }

  @Test func theNextFileFollowsAlsoWhenItWasHeard() async throws {
    try await library.take(serverBook())
    try await library.setFinished(partID(3), true)
    let rows = await library.followUps(of: partID(2)).current
    #expect(rows.isBook && rows.nextPart?.id == partID(3) && rows.sameShow.isEmpty)
    #expect(await library.followUps(of: partID(4)).current.nextPart == nil)
    try await library.merge(feed([item(1), item(2)]), from: mainURL)
    let others = await library.followUps(of: episodeID(1)).current
    #expect(!others.isBook && others.nextPart == nil && !others.sameShow.isEmpty)
  }

  @Test func afterTheLastFileTheBookIsFinishedAndBeginsAnew() async throws {
    try await library.take(serverBook())
    try await library.opened(partID(3))
    try await hear(partID(4), at: 50, on: 1)
    try await library.ended(partID(3))
    var shown = try #require(await library.book(book).current)
    // The old place in the next file does not count.
    #expect(shown.partID == partID(4) && shown.position == 300 && !shown.isFinished)
    try await library.ended(partID(4))
    shown = try #require(await library.book(book).current)
    #expect(shown.partID == partID(1) && shown.isFinished && shown.position == 400)
    #expect(await library.row(partID(1)).current?.listedPosition == 0)
    #expect(await library.serverBegun().current.isEmpty)
    // An episode of a podcast is none of its business.
    try await library.ended(episodeID(1))

    try await library.setBookFinished(book, false)
    shown = try #require(await library.book(book).current)
    #expect(!shown.isFinished && shown.position == 0)
    try await library.setBookFinished(book, true)
    #expect(await library.book(book).current?.isFinished == true)
  }

  @Test func theFilesOfABookAreKnownTogether() async throws {
    try await library.take(serverBook())
    try await library.take(serverBook("b2", "Другая", parts: 1))
    try await library.opened(partID(2))
    var books = await library.bookFiles().current
    #expect(books.count == 2 && books[book]?.partID == partID(2) && books[book]?.isSaved == false)
    #expect(books[book]?.files == (1...4).map { BookFiles.File(id: partID($0), bytes: 1_000_000) })
    try await library.setSaved(partID(4), true)
    books = await library.bookFiles().current
    #expect(books[book]?.isSaved == true && books.count { $0.value.isSaved } == 1)
  }

  @Test func onlyWhatWasHeardHereIsTicked() async throws {
    try await library.take(serverBook())
    // From elsewhere: nobody knows what was heard before that place.
    try await library.take([ServerPlace(item: "b1", position: 350, duration: 400, updatedAt: .now)])
    #expect(try #require(await library.book(book).current).parts.allSatisfy { !$0.isFinished })
    try await library.setFinished(partID(2), true)
    #expect(await library.book(book).current?.parts.map(\.isFinished) == [false, true, false, false])
    try await library.setBookFinished(book, false)
    #expect(try #require(await library.book(book).current).parts.allSatisfy { !$0.isFinished })
  }

  @Test func aNewVersionOfABookKeepsThePlace() async throws {
    try await library.take(serverBook())
    try await library.setSaved(partID(1), true)
    try await library.opened(partID(2))
    try await library.take(serverBook(parts: 6))
    var shown = try #require(await library.book(book).current)
    #expect(shown.parts.count == 6 && shown.partID == partID(2) && shown.duration == 600)
    #expect(try await library.currentSavedIDs().count == 6)
    // The file where the listener was is gone: the place in the whole says where.
    try await library.take([ServerPlace(item: "b1", position: 120, duration: 600, updatedAt: .now)])
    var other = serverBook(parts: 6)
    other.parts[1].path = "2-new.mp3"
    try await library.take(other)
    shown = try #require(await library.book(book).current)
    #expect(shown.partID == EpisodeID(hashing: "audiobookshelf://book/b1\n2-new.mp3") && shown.position == 120)
    await #expect(throws: ServerError.notFound) { try await library.take(ServerBook(item: serverBook().item, parts: [])) }
  }

  // MARK: - Places

  @Test func theLaterPlaceWins() async throws {
    try await library.take(serverBook())
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func session(_ position: TimeInterval, _ seconds: Double) -> ServerSession {
      ServerSession(item: "b1", startedAt: start, updatedAt: start + seconds, from: 0, position: position, listened: 5, duration: 400)
    }
    try await library.opened(partID(2))
    try await library.note(session(150, 10), isKept: true)
    #expect(try await library.take([ServerPlace(item: "b1", position: 20, duration: 400, updatedAt: start)]).isEmpty)
    #expect(await library.book(book).current?.partID == partID(2))
    // Its own words come back.
    #expect(try await library.take([ServerPlace(item: "b1", position: 150, duration: 400, updatedAt: start + 10)]).isEmpty)
    let later = ServerPlace(item: "b1", position: 250, duration: 400, updatedAt: start + 20)
    // Not while it plays, whichever file that is.
    #expect(try await library.take([later], playing: partID(4)).isEmpty)
    #expect(await library.book(book).current?.partID == partID(2))
    #expect(try await library.take([later]) == [partID(3): 50])
    #expect(await library.book(book).current?.position == 250)
    #expect(try await library.take([ServerPlace(item: "b1", position: 400, duration: 400, isFinished: true, updatedAt: start + 30)]) == [partID(1): 0])
    #expect(await library.book(book).current?.isFinished == true)
  }

  @Test func aPlaceIsKeptForWhatWasNeverOpened() async throws {
    try await library.take([serverBook().item], of: "l1")
    try await library.take([serverPodcast().item], of: "l2")
    try await library.take([
      ServerPlace(item: "b1", position: 210, duration: 400, updatedAt: .now), ServerPlace(item: "gone", position: 5, duration: 9, updatedAt: .now),
      ServerPlace(item: "p1", episode: "e2", position: 60, duration: 600, updatedAt: .now + 1),
    ])
    #expect(await library.serverBegun().current.map(\.item.id) == ["b1"])
    #expect(try await library.unknownBegunPodcasts() == ["p1"])
    try await library.take(serverPodcast())
    let begun = await library.serverBegun().current
    #expect(begun.map(\.item.id) == ["p1", "b1"] && begun[0].episode?.title == "Выпуск 2" && begun[1].position == 210)
    #expect(await library.row(serverEpisodeID(2)).current?.listedPosition == 60)
    #expect(try await library.unknownBegunPodcasts().isEmpty)
    try await library.take(serverBook())
    #expect(await library.book(book).current?.partID == partID(3))
    #expect(await library.bookPlaces().current["b1"]?.position == 210)
  }

  /// SQLite says nothing of what changes in a table without rowids: «Продолжить» stayed away until the page was opened anew.
  @Test(.timeLimit(.minutes(1))) func anOpenPageSeesNewPlaces() async throws {
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    try await library.take(serverBook())
    try await library.take([serverBook().item], of: "l1")
    var begun = library.serverBegun().makeAsyncIterator()
    var places = library.bookPlaces().makeAsyncIterator()
    #expect(await begun.next()?.isEmpty == true)
    #expect(await places.next()?.isEmpty == true)
    try await library.take([ServerPlace(item: "b1", position: 210, duration: 400, updatedAt: start)])
    #expect(await begun.next()?.map(\.position) == [210])
    #expect(await places.next()?["b1"]?.position == 210)
    // While it plays the lists sleep; what comes next brings it along.
    var session = ServerSession(item: "b1", episode: nil, startedAt: start, updatedAt: start + 1, from: 210, position: 220, listened: 10, duration: 400)
    try await library.note(session, isKept: false, isListed: false)
    (session.position, session.updatedAt) = (230, start + 2)
    try await library.note(session, isKept: false)
    #expect(await begun.next()?.map(\.position) == [230])
  }

  @Test func theListsAreThoseLastSeen() async throws {
    let libraries = [ServerLibrary(id: "l2", name: "Подкасты", kind: .podcasts), ServerLibrary(id: "l1", name: "Книги", kind: .books)]
    try await library.take(libraries)
    try await library.take([serverBook("b2", "Ящик").item, serverBook("b1", "Азбука").item], of: "l1")
    #expect(await library.serverLibraries().current == libraries)
    #expect(await library.serverItems(of: "l1").current.map(\.title) == ["Азбука", "Ящик"])
    #expect(await library.serverCounts().current == ["l1": 2])
    try await library.updateSettings { $0.serverOrders["l1"] = .author }
    #expect(try library.currentSettings().serverOrders == ["l1": .author])
    test.statements.clear()
    try await library.take([serverBook("b2", "Ящик").item, serverBook("b1", "Азбука").item], of: "l1")
    #expect(test.statements.containing("INSERT INTO serverItem").isEmpty)
    try await library.take([serverBook("b2", "Ящик").item], of: "l1")
    #expect(await library.serverItems(of: "l1").current.map(\.id) == ["b2"])
    try await library.take([libraries[0]])
    #expect(await library.serverItems(of: "l1").current.isEmpty)
    try await library.take(serverBook())
    try await library.forgetServer()
    #expect(await library.serverLibraries().current.isEmpty)
    #expect(await library.book(book).current != nil)
  }

  @Test func sessionsWaitUntilTheyAreTaken() async throws {
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var session = ServerSession(item: "b1", startedAt: start, updatedAt: start + 5, from: 0, position: 5, listened: 5, duration: 400)
    try await library.note(session, isKept: false)
    #expect(try await library.unsentSessions().isEmpty)
    try await library.note(session, isKept: true)
    let sent = try await library.unsentSessions()
    #expect(sent == [session])
    // It has grown while it was on its way.
    (session.updatedAt, session.position) = (start + 9, 9)
    try await library.note(session, isKept: true)
    try await library.markSent(sent)
    #expect(try await library.unsentSessions() == [session])
    try await library.markSent([session])
    #expect(try await library.unsentSessions().isEmpty)
  }

  @Test func whatTheListenerMadeOfABookGoesIntoTheFile() async throws {
    try await library.take(serverBook())
    try await hear(partID(2), at: 40, on: 1)
    let file = test.directory.appending(path: "all.kotcast")
    try await library.exportBackup(to: file)
    let other = try TestLibrary()
    let backup = try BackupLine.read(Data(contentsOf: file))
    _ = try await other.library.add(backup)
    #expect(await other.library.row(partID(2)).current?.listedPosition == 40)
    // The server gives the rest.
    try await other.library.take(serverBook())
    #expect(await other.library.book(book).current?.parts.count == 4)
    let list = test.directory.appending(path: "list.opml")
    try await library.subscribe(book)
    #expect(try await library.exportSubscriptions(to: list) == 0)
  }
}
