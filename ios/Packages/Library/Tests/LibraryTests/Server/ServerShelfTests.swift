import AudioCore
import Foundation
import Testing

@testable import Library

@Suite struct ServerShelfTests {
  private func item(
    _ id: String, _ title: String, _ author: String = "", narrator: String? = nil, series: String? = nil, day: Double? = nil
  ) -> ServerItem {
    var item = ServerItem(id: id, libraryID: "l", kind: .books, title: title)
    (item.author, item.narrator, item.series) = (author, narrator, series)
    item.addedAt = day.map { Date(timeIntervalSinceReferenceDate: $0 * 86400) }
    return item
  }

  private func ids(_ items: [ServerItem], _ order: ServerOrder, _ query: String = "") -> [String] {
    ServerShelf(items, by: order).items(matching: query).map(\.id)
  }

  @Test func theOrders() {
    let items = [
      item("a", "Яма", "Куприн", day: 3), item("b", "", "Чехов", day: 5), item("c", "дуэль", "Чехов", day: 5), item("d", "Дуэль", "", day: nil),
      item("e", "Азбука 10", "Толстой", day: 1), item("f", "Азбука 2", "Толстой", day: 1),
    ]
    #expect(ids(items, .added) == ["c", "b", "a", "f", "e", "d"])
    // The same title goes by the id; without a title last.
    #expect(ids(items, .title) == ["f", "e", "c", "d", "a", "b"])
    #expect(ids(items, .author) == ["a", "f", "e", "c", "b", "d"])
    #expect(ids(items.reversed(), .title) == ids(items, .title))
  }

  @Test func theSearchLooksAsPeopleType() {
    let items = [
      item("a", "Остров сокровищ", "Роберт Льюис Стивенсон", narrator: "Игорь Ильин"), item("b", "Белый Клык", "Джек Лондон", series: "Север #2"),
      item("c", "Treasure Island", "Robert Louis Stevenson"), item("d", "Вокруг света за 80 дней", "Жюль Верн"),
    ]
    #expect(ids(items, .title, "сокров") == ["a"])
    #expect(ids(items, .title, "ильин") == ["a"])
    #expect(ids(items, .title, "север 2") == ["b"])
    // From two names, on the other keyboard, in the other alphabet.
    #expect(ids(items, .title, "остров стивенсон") == ["a"])
    #expect(ids(items, .title, "jcnhjd") == ["a"])
    #expect(ids(items, .title, "ostrov") == ["a"])
    #expect(ids(items, .title, "остров лондон").isEmpty)
    #expect(ids(items, .title, "80дней") == ["d"])
    #expect(ids(items, .title, "  ").count == 4 && ids(items, .title, "???").isEmpty)
  }

  @Test func thousandsAreQuick() {
    let items = (0..<5000).map { item("\($0)", "Книга \($0 * 7919 % 5000)", "Автор \($0 % 300)", day: Double($0 % 900)) }
    let start = ContinuousClock.now
    let shelf = ServerShelf(items, by: .author)
    #expect(shelf.items(matching: "книга 4999").count == 1)
    #expect(ContinuousClock.now - start < .seconds(3))
  }

  @Test func whatTheFormTakesForAnAddress() {
    for good in ["books.example.org", " https://books.example.org/ ", "http://192.168.1.5:13378/shelf", "nas:13378", "книги.рф", "HTTPS://a.b"] {
      #expect(ServerDraft(address: good).hasAddress, "\(good)")
    }
    for bad in ["", "https://", "books example", "ftp://books.example.org", "://", "http://:80"] {
      #expect(!ServerDraft(address: bad).hasAddress, "\(bad)")
    }
    var draft = ServerDraft(address: "a.b", user: "anna")
    #expect(!draft.isComplete)
    draft.password = "x"
    #expect(draft.isComplete)
  }

  // MARK: - On the phone

  @Test func theShareOfABookOnThePhone() {
    let files = (1...4).map { BookFiles.File(id: partID($0), bytes: 100) }
    #expect(BookOnDisk(files, stored: [:]).share == 0 && BookOnDisk(files, stored: [:]).total == 400)
    var stored = [partID(1): StoredEpisode(bytes: 120, total: 120, isComplete: true), partID(2): StoredEpisode(bytes: 60, total: nil, isComplete: false)]
    var disk = BookOnDisk(files, stored: stored)
    #expect(disk.bytes == 180 && disk.total == 420 && disk.complete == 1 && disk.share == 180.0 / 420)
    for number in 1...4 { stored[partID(number)] = StoredEpisode(bytes: 90, total: 90, isComplete: true) }
    disk = BookOnDisk(files, stored: stored)
    #expect(disk.isComplete && disk.share == 1 && disk.total == 360)
    // All bytes of the list are here and still something is missing.
    stored[partID(4)] = StoredEpisode(bytes: 100, total: 100, isComplete: false)
    #expect(BookOnDisk(files, stored: stored).share < 1)
    // Without sizes the files are counted.
    let unknown = files.map { BookFiles.File(id: $0.id, bytes: nil) }
    stored[partID(4)] = nil
    disk = BookOnDisk(unknown, stored: stored)
    #expect(disk.total == nil && disk.share == 0.75)
    #expect(BookOnDisk([], stored: stored).share == 0)
  }

  // MARK: - Titles

  @Test func aTitleThatIsOnlyANumberIsThePart() async throws {
    let test = try TestLibrary()
    var book = serverBook(parts: 5)
    for (index, title) in ["02_03_01", "4.", "1984", " – 7 ", "13 друзей"].enumerated() { book.parts[index].title = title }
    try await test.library.take(book)
    let parts = try #require(await test.library.book(book.item.showID).current).parts
    #expect(parts.map(\.title) == ["Часть 1", "Часть 2", "Часть 3", "Часть 4", "13 друзей"])

    // A book in one file has only one name, and the author stands over it.
    try await test.library.take(serverBook("b2", "Нос", parts: 1))
    let row = try #require(await test.library.row(partID(1, of: "b2")).current)
    #expect(row.title == "Нос" && row.overTitle == "Автор")
    #expect(await test.library.row(partID(5)).current?.overTitle == "Книга")
  }
}
