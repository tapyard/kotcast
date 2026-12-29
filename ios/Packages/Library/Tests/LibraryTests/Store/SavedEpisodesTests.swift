import AudioCore
import Foundation
import GRDB
import Testing

@testable import Library

struct SavedEpisodesTests {
  let test: TestLibrary
  var library: Library { test.library }

  init() throws { test = try TestLibrary() }

  @Test func theMarkIsKeptWithItsDate() async throws {
    try await library.merge(feed([item(1), item(2), item(3)]), from: mainURL)
    let day = Date(timeIntervalSinceReferenceDate: 1000)
    try await library.setSaved(episodeID(2), true, at: day)
    try await library.setSaved(episodeID(1), true, at: day + 10)
    // Again: nothing changes. One that is not known: nothing happens.
    try await library.setSaved(episodeID(2), true, at: day + 20)
    try await library.setSaved(episodeID(9), true)
    #expect(await library.saved().current.map(\.id) == [episodeID(1), episodeID(2)])
    #expect(await library.saved().current.last?.savedAt == day)
    #expect(await library.savedIDs().current == [episodeID(1), episodeID(2)])

    // The feed again, or another database connection: the mark stays.
    try await library.merge(feed([item(1), item(2), item(3)]), from: mainURL)
    let again = try Library(directory: test.directory)
    #expect(try await again.currentSavedIDs() == [episodeID(1), episodeID(2)])
    #expect(await again.row(episodeID(3)).current?.savedAt == nil)

    try await library.setSaved(episodeID(1), false)
    #expect(await library.saved().current.map(\.id) == [episodeID(2)])
  }

  @Test func aLibraryOfTheFirstVersionIsBroughtUpToDate() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "library-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let old = try DatabasePool(path: directory.appending(path: "library.sqlite").path)
    try Schema.migrator.migrate(old, upTo: "v1")
    try old.write { try $0.execute(sql: "INSERT INTO setting (key, value) VALUES ('rate', '1.5')") }
    try old.close()
    let library = try Library(directory: directory)
    #expect(try library.currentSettings().rate == 1.5)
    #expect(try library.pool.read { try $0.tableExists("savedEpisode") })
  }
}
