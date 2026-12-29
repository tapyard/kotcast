import Foundation
import Testing

@testable import AudioCore

private func item(
  _ id: String, _ bytes: Int64, finished: Bool = false, saved: Bool = false, automatic: Bool = false, day: Double = 0
) -> StoragePlanner.Item {
  StoragePlanner.Item(
    id: EpisodeID(rawValue: id), bytes: bytes,
    facts: AudioFacts(
      isFinished: finished, isSaved: saved, isAutomatic: automatic, lastUsed: Date(timeIntervalSinceReferenceDate: day * 86400)))
}

@Suite struct StoragePlannerTests {
  private let all = [
    item("played late", 10, day: 5), item("played early", 10, day: 1), item("auto new", 10, automatic: true, day: 4),
    item("auto old", 10, automatic: true, day: 3), item("next", 10, finished: true, day: 0), item("finished", 10, finished: true, day: 9),
    item("saved", 10, finished: true, saved: true), item("open", 10, finished: true),
  ]
  private let next = EpisodeID(rawValue: "next"), open = EpisodeID(rawValue: "open")

  private func plan(_ limit: Int64?, room: Int64 = 0) -> StoragePlanner.Plan {
    StoragePlanner.plan(all, limit: limit, room: room, next: next, spared: [open])
  }

  @Test func theOrderOfTheSpec() {
    let plan = plan(0)
    #expect(plan.removed.map(\.rawValue) == ["finished", "auto old", "auto new", "played early", "played late", "next"])
    #expect(plan.freed == 60 && !plan.fits)
  }

  /// Loaded with many others: a later one does not push out an earlier one.
  @Test func theKeptOnesStay() {
    var kept = item("kept", 10, day: 0)
    kept.facts.isKept = true
    let plan = StoragePlanner.plan([kept, item("other", 10, day: 5)], limit: 20, room: 10)
    #expect(plan.removed.map(\.rawValue) == ["other"] && plan.fits)
    #expect(!StoragePlanner.plan([kept], limit: 10, room: 1).fits)
  }

  @Test func onlyAsMuchAsIsNeeded() {
    #expect(plan(80) == StoragePlanner.Plan())
    #expect(plan(80, room: 1).removed.map(\.rawValue) == ["finished"])
    #expect(plan(75, room: 10).removed.map(\.rawValue) == ["finished", "auto old"])
    #expect(plan(nil, room: 1 << 50) == StoragePlanner.Plan())
    #expect(plan(20).fits && !plan(19).fits)
  }
}

/// Files of a real folder, facts and a phone of the test.
@MainActor @Suite struct StorageKeeperTests {
  private final class Facts: Sendable {
    let all: [EpisodeID: AudioFacts]
    init(_ all: [EpisodeID: AudioFacts]) { self.all = all }
  }

  private let files = EpisodeFiles(directory: .temporaryDirectory.appending(path: "Keeper-\(UUID().uuidString)"))
  private func id(_ name: String) -> EpisodeID { EpisodeID(rawValue: name) }

  private func keeper(limit: Int64?, facts: [EpisodeID: AudioFacts] = [:], free: Int64 = .max) -> StorageKeeper {
    let keeper = StorageKeeper(files: files, limit: limit, facts: { _ in facts }, freeSpace: { free })
    keeper.remove = { [files] in for id in $0 { try? await files.remove(id) } }
    return keeper
  }

  private func write(_ id: EpisodeID, _ bytes: Int, of total: Int64) async throws {
    let file = try await files.file(for: id)
    try file.begin(RemoteInfo(total: total, validator: "1", mimeType: "audio/mpeg", acceptsRanges: true))
    try file.write(Data(count: bytes), at: file.ranges.byteCount, version: file.version)
    try file.flush()
  }

  @Test func roomIsMadeBeforeAndCountsWhatIsStillToCome() async throws {
    try await write(id("old"), 400, of: 400)
    try await write(id("half"), 100, of: 500)
    let keeper = keeper(limit: 1000)
    keeper.now = { .init(loading: [EpisodeID(rawValue: "half")]) }
    #expect(await keeper.makeRoom(for: id("a"), total: 100))
    #expect(await files.stored().count == 2)
    #expect(await keeper.makeRoom(for: id("a"), total: 101))
    #expect(await files.stored(id("old")) == nil)
    // What loads stays: there is no room without it, and nothing goes in vain.
    #expect(await keeper.makeRoom(for: id("a"), total: 501) == false)
    #expect(await files.stored(id("half")) != nil)
  }

  @Test func twoAtOnceDoNotCountOnTheSameRoom() async throws {
    let keeper = keeper(limit: 1000)
    keeper.now = { .init(loading: [EpisodeID(rawValue: "a"), EpisodeID(rawValue: "b")]) }
    async let a = keeper.makeRoom(for: id("a"), total: 600)
    async let b = keeper.makeRoom(for: id("b"), total: 600)
    let both = await [a, b]
    #expect(both.count { $0 } == 1)
  }

  /// Refused by its real length, and asked about again without one: still no room, or it would look as if the phone were full.
  @Test func aLengthNobodyKnewIsRemembered() async {
    let keeper = keeper(limit: 1000)
    #expect(await keeper.makeRoom(for: id("a"), total: nil))
    #expect(await keeper.makeRoom(for: id("a"), total: 1001) == false)
    #expect(await keeper.makeRoom(for: id("a"), total: nil) == false)
  }

  @Test func theOpenEpisodeIsNeverRefused() async throws {
    try await write(id("loading"), 100, of: 500)
    try await write(id("saved"), 300, of: 300)
    let keeper = keeper(limit: 600, facts: [id("saved"): AudioFacts(isSaved: true)])
    keeper.now = { .init(open: [EpisodeID(rawValue: "open")], loading: [EpisodeID(rawValue: "loading"), EpisodeID(rawValue: "open")]) }
    #expect(await keeper.makeRoom(for: id("open"), total: 2000))
    #expect(await Set(files.stored().keys) == [id("saved")])
  }

  @Test func whatLoadsByItselfLeavesThePhoneAGigabyte() async throws {
    let keeper = keeper(limit: nil, free: 1_000_000_500)
    #expect(await keeper.makeRoom(for: id("a"), total: 500, isAutomatic: true))
    #expect(await keeper.makeRoom(for: id("a"), total: 501, isAutomatic: true) == false)
    #expect(await keeper.makeRoom(for: id("a"), total: 501))
  }

  @Test func aLowerLimitDeletesWhatItSaid() async throws {
    for name in ["a", "b", "c"] { try await write(id(name), 100, of: 100) }
    let keeper = keeper(limit: 300, facts: [id("a"): AudioFacts(isSaved: true), id("b"): AudioFacts(isFinished: true)])
    let plan = await keeper.plan(limit: 250)
    #expect(plan.removed == [id("b")] && plan.freed == 100 && plan.fits)
    await keeper.setLimit(250)
    #expect(await Set(files.stored().keys) == [id("a"), id("c")])
  }

  @Test func theTransportAsksOnceForEachLengthAndEndsWithoutRoom() async throws {
    let clock = ManualClock()
    let line = LineTransport(total: 2000, latency: .zero, bytesPerSecond: 1e9, clock: clock)
    func load(_ limit: Int64) async -> Result<Int, any Error> {
      let transport = RoomTransport(line, id: id("a"), keeper: keeper(limit: limit))
      let task = Task {
        var bytes = 0
        for try await event in transport.send(RangeRequest(url: URL(string: "http://host/a")!)) {
          if case .data(let data) = event { bytes += data.count }
        }
        return bytes
      }
      for _ in 0..<5 { await clock.advance(by: .seconds(1)) }
      return await task.result
    }
    #expect(try await load(2000).get() == 2000)
    await #expect(throws: EpisodeFileError.noSpace) { try await load(1999).get() }
  }
}

@Suite struct ArrivedFileTests {
  private let folder = URL.temporaryDirectory.appending(path: "Arrived-\(UUID().uuidString)")
  private let id = EpisodeID(rawValue: "a")
  private let info = RemoteInfo(total: 1000, validator: "1", mimeType: "audio/mpeg", acceptsRanges: true)

  private func arrived(_ count: Int = 1000) throws -> URL {
    let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try Data(repeating: 7, count: count).write(to: file)
    return file
  }

  @Test func becomesTheAudioAlsoAfterAKill() async throws {
    let files = EpisodeFiles(directory: folder)
    try files.receive(try arrived(), for: id, info)
    // Killed here: the next start finds it.
    let next = EpisodeFiles(directory: folder)
    #expect(await next.adoptAll() == [id])
    #expect(await next.stored(id) == StoredEpisode(bytes: 1000, total: 1000, isComplete: true))
    let file = try await next.file(for: id)
    #expect(try file.read(at: 0, count: 10, version: file.version) == Data(repeating: 7, count: 10))
    // Read again from the disk.
    #expect(await EpisodeFiles(directory: folder).stored(id)?.isComplete == true)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a.audio", "a.map"])
  }

  @Test func neverMixesWithWhatIsThere() async throws {
    let files = EpisodeFiles(directory: folder)
    let file = try await files.file(for: id)
    try file.begin(info)
    try file.write(Data(count: 10), at: 0, version: file.version)
    try files.receive(try arrived(), for: id, info)
    #expect(await files.adopt(id) == false)
    #expect(await files.stored(id)?.bytes == 10)
    #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.contains("incoming") })
  }

  @Test func aShortFileIsNoEpisode() async throws {
    let files = EpisodeFiles(directory: folder)
    try files.receive(try arrived(999), for: id, info)
    #expect(await files.adopt(id) == false)
    #expect(await files.stored(id) == nil)
  }

  @Test func onlyAWholeAnswerWithAudioIsTaken() throws {
    func answer(_ status: Int, _ headers: [String: String]) -> URLResponse {
      HTTPURLResponse(url: URL(string: "https://host/a.mp3")!, statusCode: status, httpVersion: nil, headerFields: headers)!
    }
    let good = ["Content-Length": "1000", "Content-Type": "audio/mpeg", "ETag": "\"1\""]
    #expect(BackgroundLoader.whole(answer(200, good), size: 1000)?.validator == "\"1\"")
    #expect(BackgroundLoader.whole(answer(200, good), size: 999) == nil)
    #expect(BackgroundLoader.whole(answer(404, good), size: 1000) == nil)
    #expect(BackgroundLoader.whole(answer(206, good.merging(["Content-Range": "bytes 0-999/5000"]) { $1 }), size: 1000) == nil)
    #expect(BackgroundLoader.whole(answer(200, good.merging(["Content-Type": "text/html"]) { $1 }), size: 1000) == nil)
    #expect(BackgroundLoader.whole(nil, size: 1000) == nil)
  }
}
