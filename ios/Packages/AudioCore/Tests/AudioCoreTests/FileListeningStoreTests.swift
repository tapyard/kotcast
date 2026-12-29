import Foundation
import Synchronization
import Testing

@testable import AudioCore

@Suite struct FileListeningStoreTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: "ListeningStore-\(UUID().uuidString)")
  private let id = EpisodeID(rawValue: "a")
  private let state = ListeningState(
    position: 1998.5, flag: 2100, segments: [.init(startedAt: Date(timeIntervalSince1970: 1_700_000_000), from: 1, to: 9)],
    finished: true, heard: [.init(from: 1, to: 9)], furthest: 2100)

  @Test func reopensWithTheLastState() async throws {
    let store = FileListeningStore(directory: folder)
    #expect(try await store.load(id) == nil)
    try await store.save(ListeningState(position: 1), for: id)
    try await store.save(state, for: id)
    try await store.save(ListeningState(position: 7), for: EpisodeID(rawValue: "b"))
    #expect(try await FileListeningStore(directory: folder).load(id) == state)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a.json", "b.json"])
    try? FileManager.default.removeItem(at: folder)
  }

  @Test(arguments: [Data(), Data("{\"position\":12".utf8), Data(repeating: 0, count: 100)])
  func aDamagedFileIsAnError(content: Data) async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try content.write(to: folder.appending(path: "a.json"))
    await #expect(throws: (any Error).self) { try await FileListeningStore(directory: folder).load(id) }
    try? FileManager.default.removeItem(at: folder)
  }

  @Test func syncsTheContentBeforeItReplacesTheOldOne() async throws {
    let steps = Mutex<[String]>([])
    let base = FileListeningStore.durable
    var ops = base
    ops.pwrite = { target, fd, bytes, offset in
      steps.withLock { $0.append("write \(target)") }
      // One short write.
      return base.pwrite(target, fd, offset == 0 ? UnsafeRawBufferPointer(rebasing: bytes.prefix(10)) : bytes, offset)
    }
    ops.sync = { target, fd in
      steps.withLock { $0.append("sync \(target)") }
      return base.sync(target, fd)
    }
    ops.rename = { from, to in
      steps.withLock { $0.append("rename") }
      return base.rename(from, to)
    }
    let store = FileListeningStore(directory: folder, ops: ops)
    try await store.save(state, for: id)
    #expect(steps.withLock { $0 } == ["write data", "write data", "sync data", "rename", "sync directory"])
    #expect(try await store.load(id) == state)
    try? FileManager.default.removeItem(at: folder)
  }

  @Test func aFailedSaveLeavesTheOldState() async throws {
    let fails = Mutex(false)
    var ops = FileListeningStore.durable
    ops.sync = { _, fd in
      guard fails.withLock({ $0 }) else { return fcntl(fd, F_FULLFSYNC) }
      errno = EIO
      return -1
    }
    let store = FileListeningStore(directory: folder, ops: ops)
    try await store.save(state, for: id)
    fails.withLock { $0 = true }
    await #expect(throws: POSIXError(.EIO)) { try await store.save(ListeningState(position: 5), for: id) }
    #expect(try await store.load(id) == state)
    fails.withLock { $0 = false }
    try await store.save(ListeningState(position: 5), for: id)
    #expect(try await store.load(id)?.position == 5)
    try? FileManager.default.removeItem(at: folder)
  }
}
