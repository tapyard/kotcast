import Foundation
import Testing

@testable import AudioCore

@Suite struct EpisodeFilesTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: "EpisodeFilesTests-\(UUID().uuidString)")
  private let id = EpisodeID(rawValue: "a")
  private let info = RemoteInfo(total: 50_000_000, validator: "1", mimeType: nil, acceptsRanges: true)

  @Test func concurrentCallsGetOneInstance() async throws {
    let files = EpisodeFiles(directory: folder)
    let all = try await withThrowingTaskGroup(of: EpisodeFile.self) { group in
      for _ in 0..<50 { group.addTask { try await files.file(for: self.id) } }
      return try await group.reduce(into: []) { $0.append($1) }
    }
    #expect(all.allSatisfy { $0 === all[0] })
    #expect(try await files.file(for: EpisodeID(rawValue: "b")) !== all[0])
    try? FileManager.default.removeItem(at: folder)
  }

  @Test func aFileNobodyHoldsIsClosedAndReopensWithItsBytes() async throws {
    let files = EpisodeFiles(directory: folder)
    var file: EpisodeFile? = try await files.file(for: id)
    try file?.begin(info)
    try file?.write(Data(repeating: 1, count: 1000), at: 0, version: 0)
    weak let old = file
    file = nil
    // The pending flush holds it.
    #expect(try await files.file(for: id).ranges.byteCount == 1000)
    while old != nil { try await Task.sleep(for: .milliseconds(20)) }
    #expect(try await files.file(for: id).ranges.byteCount == 1000)
    try? FileManager.default.removeItem(at: folder)
  }

  @Test func countsWhatIsAllocatedAndNotTheLength() async throws {
    let files = EpisodeFiles(directory: folder)
    #expect(await files.usedBytes() == 0)
    let file = try await files.file(for: id)
    try file.begin(info)
    try file.write(Data(repeating: 1, count: 1_000_000), at: 40_000_000, version: 0)
    try file.flush()
    let used = await files.usedBytes()
    #expect(used >= 1_000_000 && used < 3_000_000)
    // Left by a crash or an older version: no map, but it takes space.
    try Data(repeating: 1, count: 2_000_000).write(to: folder.appending(path: "orphan.audio"))
    #expect(await files.usedBytes() >= used + 2_000_000)
    try? FileManager.default.removeItem(at: folder)
  }

  @Test func whatIsStoredIsReadFromTheMaps() async throws {
    let files = EpisodeFiles(directory: folder)
    #expect(await files.stored().isEmpty)
    let (part, whole, empty) = (id, EpisodeID(rawValue: "whole"), EpisodeID(rawValue: "empty"))
    do {
      let file = try await files.file(for: part)
      try file.begin(info)
      try file.write(Data(count: 1000), at: 2000, version: 0)
      let other = try await files.file(for: whole)
      try other.begin(RemoteInfo(total: 500, validator: nil, mimeType: nil, acceptsRanges: true))
      try other.write(Data(count: 500), at: 0, version: 0)
      try await files.file(for: empty).begin(info)
      let expected = [
        part: StoredEpisode(bytes: 1000, total: 50_000_000, isComplete: false),
        whole: StoredEpisode(bytes: 500, total: 500, isComplete: true),
      ]
      // Before the map is saved, and from the map alone.
      #expect(await files.stored() == expected)
      try file.flush()
      try other.flush()
      #expect(await EpisodeFiles(directory: folder).stored() == expected)
    }
    try await files.remove(part)
    #expect(await files.stored(part) == nil)
    #expect(await files.stored().keys.map(\.rawValue) == ["whole"])
    // A map that promises more than is there, a broken one, and one without audio.
    try Data(count: 200).write(to: folder.appending(path: "whole.audio"))
    try Data("{".utf8).write(to: folder.appending(path: "broken.map"))
    try FileManager.default.copyItem(at: folder.appending(path: "whole.map"), to: folder.appending(path: "alone.map"))
    #expect(
      await EpisodeFiles(directory: folder).stored() == [
        whole: StoredEpisode(bytes: 200, total: 500, isComplete: false)
      ])
    try? FileManager.default.removeItem(at: folder)
  }

  @Test func thePartsOfAClosedEpisodeLeaveOutTheCover() async throws {
    let files = EpisodeFiles(directory: folder)
    #expect(await files.parts(of: id).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "a.audio").path))
    do {
      let file = try await files.file(for: id)
      try file.begin(RemoteInfo(total: 11_000, validator: nil, mimeType: nil, acceptsRanges: true))
      try file.write(AudioFixtures.id3Tag(size: 1000), at: 0, version: 0)
      try file.write(Data(count: 1000), at: 1000, version: 0)
      try file.write(Data(count: 2000), at: 6000, version: 0)
      try file.flush()
    }
    #expect(await EpisodeFiles(directory: folder).parts(of: id) == [0...0.1, 0.5...0.7])
    try? FileManager.default.removeItem(at: folder)
  }

  @Test func removeEndsTheOldInstanceAndTheNextOneIsEmpty() async throws {
    let files = EpisodeFiles(directory: folder)
    let old = try await files.file(for: id)
    try old.begin(info)
    try old.write(Data(repeating: 1, count: 1000), at: 0, version: 0)
    let changes = old.changes()
    try await files.remove(id)
    for await _ in changes {}
    #expect(throws: EpisodeFileError.removed) { try old.write(Data([1]), at: 0, version: 0) }
    #expect(await files.usedBytes() == 0)
    let new = try await files.file(for: id)
    #expect(new !== old)
    #expect(new.info == nil && new.ranges.ranges.isEmpty)
    // A file that was never opened, too, and one that is not there.
    try await files.remove(EpisodeID(rawValue: "unknown"))
    // Removed behind our back.
    try new.remove()
    #expect(try await files.file(for: id) !== new)
    try? FileManager.default.removeItem(at: folder)
  }
}
