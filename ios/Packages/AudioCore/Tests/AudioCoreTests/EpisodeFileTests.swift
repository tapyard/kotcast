import Foundation
import Synchronization
import Testing

@testable import AudioCore

private let id = EpisodeID(hashing: "episode")
private let never: TimeInterval = 3600

private final class Folder: Sendable {
  let url = FileManager.default.temporaryDirectory.appending(path: "EpisodeFileTests-\(UUID().uuidString)")
  deinit { try? FileManager.default.removeItem(at: url) }
  var audio: URL { url.appending(path: "\(id.rawValue).audio") }
  var map: URL { url.appending(path: "\(id.rawValue).map") }

  func open(_ ops: FileOps = FileOps(), flushDelay: TimeInterval = never) throws -> EpisodeFile {
    try EpisodeFile(directory: url, id: id, ops: ops, flushDelay: flushDelay)
  }

  /// What a launch after a kill would see; does not create or repair anything.
  func savedMap() throws -> (validator: String?, ranges: [Range<Int64>]) {
    struct Map: Decodable {
      var info: RemoteInfo?
      var ranges: ByteRanges
    }
    let map = try JSONDecoder().decode(Map.self, from: Data(contentsOf: map))
    return (map.info?.validator, map.ranges.ranges)
  }
}

private func info(_ validator: String = "a", total: Int64 = 10_000_000) -> RemoteInfo {
  RemoteInfo(total: total, validator: validator, mimeType: "audio/mpeg", acceptsRanges: true)
}

/// Bytes that tell their offset and version apart. Built from one period, so that a debug build compares megabytes fast.
private func pattern(_ offset: Int64, _ count: Int, version: Int = 0) -> Data {
  let period = Data((0..<251).map { UInt8(truncatingIfNeeded: (Int(offset % 251) + $0) % 251 + version * 97) })
  var data = Data(capacity: count + period.count)
  while data.count < count { data.append(period) }
  return data.prefix(count)
}

private final class Log: Sendable {
  private let entries = Mutex<[String]>([])
  func add(_ entry: String) { entries.withLock { $0.append(entry) } }
  func take() -> [String] {
    entries.withLock { entries in
      defer { entries = [] }
      return entries
    }
  }
}

/// Holds the first call that passes while armed, until released.
private final class Gate: Sendable {
  private let armed = Mutex(false)
  private let entered = DispatchSemaphore(value: 0)
  private let released = DispatchSemaphore(value: 0)

  func arm() { armed.withLock { $0 = true } }
  func pass() {
    let hold = armed.withLock { armed in
      defer { armed = false }
      return armed
    }
    if hold {
      entered.signal()
      released.wait()
    }
  }
  func waitUntilHeld() { #expect(entered.wait(timeout: .now() + 10) == .success) }
  func release() { released.signal() }
}

/// Runs `work` on its own thread; the semaphore is signalled when it returns.
private func background(_ work: @escaping @Sendable () -> Void) -> DispatchSemaphore {
  let done = DispatchSemaphore(value: 0)
  Thread.detachNewThread {
    work()
    done.signal()
  }
  return done
}

private func logged(_ log: Log) -> FileOps {
  var ops = FileOps()
  let base = FileOps()
  ops.pwrite = { target, fd, bytes, offset in
    log.add("write \(target)")
    return base.pwrite(target, fd, bytes, offset)
  }
  ops.sync = { target, fd in
    log.add("sync \(target)")
    return base.sync(target, fd)
  }
  ops.rename = { from, to in
    log.add("rename \(URL(filePath: to).pathExtension)")
    return base.rename(from, to)
  }
  return ops
}

@Suite struct EpisodeFileTests {
  // MARK: bytes and ranges

  @Test func readsBackWhatWasWrittenAroundAHole() throws {
    let folder = Folder()
    let file = try folder.open()
    try file.write(pattern(0, 1000), at: 0, version: 0)
    try file.write(pattern(5_000_000, 1000), at: 5_000_000, version: 0)

    #expect(try file.read(at: 0, count: 1000, version: 0) == pattern(0, 1000))
    #expect(try file.read(at: 5_000_000, count: 1000, version: 0) == pattern(5_000_000, 1000))
    #expect(try file.read(at: 600, count: 5_000, version: 0) == pattern(600, 400))
    #expect(try file.read(at: 2000, count: 100, version: 0).isEmpty)
    #expect(try file.read(at: 0, count: 0, version: 0).isEmpty)
    #expect(file.ranges.ranges == [0..<1000, 5_000_000..<5_001_000])
  }

  @Test func bytesPastTheTotalAreDropped() throws {
    let folder = Folder()
    let file = try folder.open()
    try file.begin(info(total: 100))
    try file.write(pattern(50, 100), at: 50, version: 0)
    try file.write(pattern(200, 10), at: 200, version: 0)

    #expect(file.ranges.ranges == [50..<100])
    #expect(throws: EpisodeFileError.io(EINVAL)) { try file.write(pattern(0, 1), at: -1, version: 0) }
  }

  @Test func isCompleteNeedsInfo() throws {
    let folder = Folder()
    let file = try folder.open()
    try file.write(pattern(0, 100), at: 0, version: 0)
    #expect(!file.isComplete)

    try file.begin(info(total: 100))  // bytes of an unknown version are wiped
    #expect(file.ranges.ranges.isEmpty)
    #expect(file.version == 1)
    try file.write(pattern(0, 99), at: 0, version: 1)
    #expect(!file.isComplete)
    try file.write(pattern(99, 1), at: 99, version: 1)
    #expect(file.isComplete)
  }

  @Test func reopeningGivesTheSameRangesAndInfo() throws {
    let folder = Folder()
    let file = try folder.open()
    try file.begin(info())
    try file.write(pattern(0, 1000), at: 0, version: 0)
    try file.write(pattern(4000, 1000), at: 4000, version: 0)
    try file.flush()

    let again = try folder.open()
    #expect(again.info == info())
    #expect(again.ranges == file.ranges)
    #expect(try again.read(at: 4000, count: 1000, version: again.version) == pattern(4000, 1000))
  }

  @Test func theDirectoryIsExcludedFromBackup() throws {
    let folder = Folder()
    _ = try folder.open()
    let values = try URL(filePath: folder.url.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  // MARK: versions

  @Test func onlyAChangedFileWipes() throws {
    let folder = Folder()
    let file = try folder.open()
    try file.begin(info("a"))
    #expect(file.version == 0)
    try file.write(pattern(0, 1000), at: 0, version: 0)

    var same = info("a")
    same.acceptsRanges = false
    try file.begin(same)
    #expect(file.version == 0)
    #expect(file.info == same)
    #expect(file.ranges.ranges == [0..<1000])

    try file.begin(info("b"))
    #expect(file.version == 1)
    #expect(file.ranges.ranges.isEmpty)
    try file.write(pattern(0, 10, version: 1), at: 0, version: 1)

    try file.begin(info("b", total: 11_000_000))
    #expect(file.version == 2)
    #expect(file.ranges.ranges.isEmpty)
    #expect(file.snapshot() == EpisodeFile.Snapshot(version: 2, info: info("b", total: 11_000_000), ranges: ByteRanges()))
  }

  @Test func anOldVersionCanNeitherReadNorWrite() throws {
    let folder = Folder()
    let file = try folder.open()
    try file.begin(info("a"))
    try file.write(pattern(0, 1000), at: 0, version: 0)
    try file.begin(info("b"))
    try file.write(pattern(0, 1000, version: 1), at: 0, version: 1)

    #expect(throws: EpisodeFileError.staleVersion) { try file.read(at: 0, count: 10, version: 0) }
    #expect(throws: EpisodeFileError.staleVersion) { try file.write(pattern(2000, 10), at: 2000, version: 0) }
    #expect(file.ranges.ranges == [0..<1000])
  }

  @Test func aWriteRunningDuringAWipeLandsInTheOldFile() throws {
    let folder = Folder()
    let gate = Gate()
    var ops = FileOps()
    ops.pwrite = { target, fd, bytes, offset in
      if target == .data { gate.pass() }
      return FileOps().pwrite(target, fd, bytes, offset)
    }
    let file = try folder.open(ops)
    try file.begin(info("a"))
    gate.arm()
    let failure = Mutex<EpisodeFileError?>(nil)
    let done = background {
      do { try file.write(pattern(0, 1000), at: 0, version: 0) } catch {
        failure.withLock { $0 = error as? EpisodeFileError }
      }
    }
    gate.waitUntilHeld()
    try file.begin(info("b"))
    try file.write(pattern(0, 1000, version: 1), at: 0, version: 1)
    gate.release()
    done.wait()

    #expect(failure.withLock { $0 } == .staleVersion)
    #expect(try file.read(at: 0, count: 1000, version: 1) == pattern(0, 1000, version: 1))
  }

  @Test func aReadRunningDuringAWipeNeverSeesNewBytes() throws {
    let folder = Folder()
    let gate = Gate()
    var ops = FileOps()
    ops.pread = { fd, bytes, offset in
      gate.pass()
      return FileOps().pread(fd, bytes, offset)
    }
    let file = try folder.open(ops)
    try file.begin(info("a"))
    try file.write(pattern(0, 1000), at: 0, version: 0)
    gate.arm()
    let result = Mutex<Data?>(nil)
    let done = background {
      let data = try? file.read(at: 0, count: 1000, version: 0)
      result.withLock { $0 = data }
    }
    gate.waitUntilHeld()
    try file.begin(info("b"))
    try file.write(pattern(0, 1000, version: 1), at: 0, version: 1)
    gate.release()
    done.wait()

    #expect(result.withLock { $0 } == pattern(0, 1000))
  }

  // MARK: durability

  @Test func theFlushSyncsDataBeforeTheMapIsSaved() throws {
    let folder = Folder()
    let log = Log()
    let file = try folder.open(logged(log))
    try file.write(pattern(0, 1000), at: 0, version: 0)
    try file.flush()

    #expect(log.take() == ["write data", "sync data", "write map", "sync map", "rename map"])
    try file.flush()
    #expect(log.take().isEmpty, "nothing new, nothing to do")
  }

  @Test func theBarrierAlsoWorksOnADirectory() throws {
    let folder = Folder()
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let fd = Darwin.open(folder.url.path, O_RDONLY)
    defer { close(fd) }
    #expect(FileOps().sync(.directory, fd) == 0)
  }

  @Test func theEmptyMapIsDurableBeforeTheOldBytesGo() throws {
    let folder = Folder()
    let log = Log()
    let watch = Mutex(false)
    var ops = logged(log)
    let base = ops
    let audio = folder.audio
    ops.sync = { target, fd in
      if target == .directory && watch.withLock({ $0 }) {
        log.add("old bytes \((try? Data(contentsOf: audio)) == pattern(0, 1000))")
      }
      return base.sync(target, fd)
    }
    let file = try folder.open(ops)
    try file.begin(info("a"))
    try file.write(pattern(0, 1000), at: 0, version: 0)
    try file.flush()
    _ = log.take()

    watch.withLock { $0 = true }
    try file.begin(info("b"))

    #expect(
      log.take() == [
        "write map", "sync map", "rename map", "old bytes true", "sync directory",
        "rename audio", "old bytes false", "sync directory",
      ])
    #expect(try folder.savedMap().validator == "b")
    #expect(try folder.savedMap().ranges.isEmpty)
    #expect(try Data(contentsOf: folder.audio).isEmpty)
  }

  @Test(arguments: [EpisodeFileError.noSpace, .io(EIO)])
  func aWipeThatCannotSaveTheEmptyMapChangesNothing(_ expected: EpisodeFileError) throws {
    let folder = Folder()
    let failing = Mutex(false)
    var ops = FileOps()
    ops.rename = { from, to in
      if failing.withLock({ $0 }) {
        errno = expected == .noSpace ? ENOSPC : EIO
        return -1
      }
      return FileOps().rename(from, to)
    }
    let file = try folder.open(ops)
    try file.begin(info("a"))
    try file.write(pattern(0, 1000), at: 0, version: 0)
    try file.flush()

    failing.withLock { $0 = true }
    #expect(throws: expected) { try file.begin(info("b")) }
    #expect(file.version == 0)
    #expect(file.info == info("a"))
    #expect(try file.read(at: 0, count: 1000, version: 0) == pattern(0, 1000))
    #expect(try folder.savedMap().ranges == [0..<1000])
  }

  @Test func unflushedBytesAreNotInTheMap() throws {
    let folder = Folder()
    let file = try folder.open()
    try file.write(pattern(0, 1000), at: 0, version: 0)
    try file.flush()
    try file.write(pattern(2000, 1000), at: 2000, version: 0)

    #expect(try folder.open().ranges.ranges == [0..<1000])
  }

  @Test func aWriteDuringTheDataSyncIsNotInTheSavedMap() throws {
    let folder = Folder()
    let gate = Gate()
    var ops = FileOps()
    ops.sync = { target, fd in
      if target == .data { gate.pass() }
      return FileOps().sync(target, fd)
    }
    let file = try folder.open(ops)
    try file.write(pattern(0, 1000), at: 0, version: 0)
    gate.arm()
    let done = background { try? file.flush() }
    gate.waitUntilHeld()
    // Neither the write nor the reads may wait for the sync.
    let wrote = background {
      try? file.write(pattern(1000, 1000), at: 1000, version: 0)
      _ = file.snapshot()
      _ = try? file.read(at: 0, count: 10, version: 0)
    }
    #expect(wrote.wait(timeout: .now() + 10) == .success)
    gate.release()
    done.wait()

    #expect(try folder.savedMap().ranges == [0..<1000])
    try file.flush()
    #expect(try folder.savedMap().ranges == [0..<2000])
  }

  @Test(arguments: [false, true])
  func beginAndRemoveWaitForARunningFlush(remove: Bool) throws {
    let folder = Folder()
    let gate = Gate()
    var ops = FileOps()
    ops.sync = { target, fd in
      if target == .data { gate.pass() }
      return FileOps().sync(target, fd)
    }
    let file = try folder.open(ops)
    try file.begin(info("a"))
    try file.write(pattern(0, 1000), at: 0, version: 0)
    gate.arm()
    let flushed = background { try? file.flush() }
    gate.waitUntilHeld()
    let changed = background {
      if remove { try? file.remove() } else { try? file.begin(info("b")) }
    }
    #expect(changed.wait(timeout: .now() + 0.2) == .timedOut)
    gate.release()
    flushed.wait()
    #expect(changed.wait(timeout: .now() + 10) == .success)

    if remove {
      #expect(!FileManager.default.fileExists(atPath: folder.map.path))
    } else {
      #expect(try folder.savedMap().validator == "b")
      #expect(try folder.savedMap().ranges.isEmpty)
    }
  }

  @Test func aFailedDataSyncForgetsWhatWasNotSaved() throws {
    let folder = Folder()
    let failing = Mutex(false)
    var ops = FileOps()
    ops.sync = { target, fd in
      if target == .data && failing.withLock({ $0 }) {
        errno = EIO
        return -1
      }
      return FileOps().sync(target, fd)
    }
    let file = try folder.open(ops)
    try file.write(pattern(0, 1000), at: 0, version: 0)
    try file.flush()
    try file.write(pattern(2000, 1000), at: 2000, version: 0)

    failing.withLock { $0 = true }
    #expect(throws: EpisodeFileError.io(EIO)) { try file.flush() }
    failing.withLock { $0 = false }
    try file.flush()

    #expect(file.ranges.ranges == [0..<1000])
    #expect(try folder.savedMap().ranges == [0..<1000])
  }

  @Test func aWriteInFlightDuringAFailedSyncStaysOut() throws {
    let folder = Folder()
    let gate = Gate()
    let failing = Mutex(false)
    var ops = FileOps()
    ops.pwrite = { target, fd, bytes, offset in
      let result = FileOps().pwrite(target, fd, bytes, offset)
      if target == .data { gate.pass() }
      return result
    }
    ops.sync = { target, fd in
      if target == .data && failing.withLock({ $0 }) {
        errno = EIO
        return -1
      }
      return FileOps().sync(target, fd)
    }
    let file = try folder.open(ops)
    try file.write(pattern(0, 100), at: 0, version: 0)
    try file.flush()
    try file.write(pattern(200, 100), at: 200, version: 0)
    gate.arm()
    let failure = Mutex<EpisodeFileError?>(nil)
    let done = background {
      do { try file.write(pattern(5000, 100), at: 5000, version: 0) } catch {
        failure.withLock { $0 = error as? EpisodeFileError }
      }
    }
    gate.waitUntilHeld()
    failing.withLock { $0 = true }
    #expect(throws: EpisodeFileError.io(EIO)) { try file.flush() }
    failing.withLock { $0 = false }
    gate.release()
    done.wait()
    try file.flush()

    #expect(failure.withLock { $0 } == .io(EIO))
    #expect(file.ranges.ranges == [0..<100])
    #expect(try folder.savedMap().ranges == [0..<100])
  }

  @Test(arguments: [FileOps.Target.data, .map, .directory])
  func anInterruptedSyncIsRepeated(_ interrupted: FileOps.Target) throws {
    let folder = Folder()
    let pending = Mutex(false)
    var ops = FileOps()
    ops.sync = { target, fd in
      let interrupt = pending.withLock { pending in
        guard pending, target == interrupted else { return false }
        pending = false
        return true
      }
      if interrupt {
        errno = EINTR
        return -1
      }
      return FileOps().sync(target, fd)
    }
    let file = try folder.open(ops)
    try file.begin(info("a"))
    try file.write(pattern(0, 1000), at: 0, version: 0)

    pending.withLock { $0 = true }
    try file.flush()
    #expect(try folder.savedMap().ranges == [0..<1000])
    try file.begin(info("b"))  // the only step that syncs the directory
    #expect(!pending.withLock { $0 }, "a sync was interrupted")
  }

  @Test func aWipeThatFailsAtItsLastSyncStillTellsSubscribers() async throws {
    let folder = Folder()
    let directorySyncs = Mutex(0)
    var ops = FileOps()
    ops.sync = { target, fd in
      let last = target == .directory && directorySyncs.withLock { count in
        count += 1
        return count == 2
      }
      if last {
        errno = EIO
        return -1
      }
      return FileOps().sync(target, fd)
    }
    let file = try folder.open(ops)
    try file.begin(info("a"))
    try file.write(pattern(0, 1000), at: 0, version: 0)
    var events = file.changes().makeAsyncIterator()

    #expect(throws: EpisodeFileError.io(EIO)) { try file.begin(info("b")) }
    #expect(file.version == 1)
    try file.remove()  // ends the stream, so that a missing event fails instead of hanging
    #expect(await events.next() != nil)
  }

  @Test func aWipeThatFailsAfterTheEmptyMapPutsTheOldOneBack() throws {
    let folder = Folder()
    do {
      let file = try folder.open()
      try file.begin(info("a"))
      try file.write(pattern(0, 1000), at: 0, version: 0)
      try file.flush()
    }
    let saved = DispatchSemaphore(value: 0)
    var ops = FileOps()
    ops.rename = { from, to in
      if to.hasSuffix(".audio") {
        errno = EIO
        return -1
      }
      let result = FileOps().rename(from, to)
      saved.signal()
      return result
    }
    let file = try folder.open(ops, flushDelay: 0.01)
    #expect(throws: EpisodeFileError.io(EIO)) { try file.begin(info("b")) }

    while (try folder.savedMap().validator) != "a" {
      try #require(saved.wait(timeout: .now() + 10) == .success)
    }
    #expect(try folder.savedMap().ranges == [0..<1000])
  }

  @Test func aWriteDuringTheScheduledFlushIsSavedByAnother() throws {
    let folder = Folder()
    let gate = Gate()
    let saved = DispatchSemaphore(value: 0)
    var ops = FileOps()
    ops.sync = { target, fd in
      if target == .data { gate.pass() }
      return FileOps().sync(target, fd)
    }
    ops.rename = { from, to in
      let result = FileOps().rename(from, to)
      saved.signal()
      return result
    }
    let file = try folder.open(ops, flushDelay: 0.01)
    gate.arm()
    try file.write(pattern(0, 100), at: 0, version: 0)
    gate.waitUntilHeld()
    try file.write(pattern(100, 100), at: 100, version: 0)
    gate.release()

    #expect(saved.wait(timeout: .now() + 10) == .success)
    try #require(saved.wait(timeout: .now() + 10) == .success, "no second flush")
    #expect(try folder.savedMap().ranges == [0..<200])
  }

  @Test func theScheduledFlushHappensAfterTheWritesStop() throws {
    let folder = Folder()
    let saved = DispatchSemaphore(value: 0)
    let renames = Mutex(0)
    var ops = FileOps()
    ops.rename = { from, to in
      let result = FileOps().rename(from, to)
      renames.withLock { $0 += 1 }
      saved.signal()
      return result
    }
    let file = try folder.open(ops, flushDelay: 0.3)
    for index in 0..<20 {
      try file.write(pattern(Int64(index) * 100, 100), at: Int64(index) * 100, version: 0)
    }

    while (try? folder.savedMap().ranges) != [0..<2000] {
      try #require(saved.wait(timeout: .now() + 10) == .success)
    }
    #expect(renames.withLock { $0 } < 10, "writes share a flush")
  }

  @Test func aFailedScheduledFlushIsRepeated() throws {
    let folder = Folder()
    let saved = DispatchSemaphore(value: 0)
    let failures = Mutex(2)
    var ops = FileOps()
    ops.rename = { from, to in
      let fail = failures.withLock { left in
        defer { left -= 1 }
        return left > 0
      }
      if fail {
        errno = ENOSPC
        return -1
      }
      let result = FileOps().rename(from, to)
      saved.signal()
      return result
    }
    let file = try folder.open(ops, flushDelay: 0.01)
    try file.write(pattern(0, 100), at: 0, version: 0)

    #expect(saved.wait(timeout: .now() + 10) == .success)
    #expect(try folder.savedMap().ranges == [0..<100])
  }

  @Test func theWriteThatCompletesTheFileFlushesAtOnce() throws {
    let folder = Folder()
    let file = try folder.open()
    try file.begin(info(total: 200))
    try file.write(pattern(0, 100), at: 0, version: 0)
    #expect(!FileManager.default.fileExists(atPath: folder.map.path))
    try file.write(pattern(100, 100), at: 100, version: 0)
    #expect(try folder.savedMap().ranges == [0..<200])
  }

  // MARK: final URL

  @Test func theFinalURLIsSavedWithTheMapAndEndsWithItsVersion() throws {
    let folder = Folder()
    let url = try #require(URL(string: "https://cdn.example.com/%D0%B0.mp3?token=a%2Fb&x=1"))
    do {
      let file = try folder.open()
      try file.begin(info())
      try file.write(pattern(0, 1000), at: 0, version: 0)
      try file.flush()
      file.finalURL = url
      try file.flush()
    }
    let file = try folder.open()
    #expect(file.finalURL == url && file.ranges.ranges == [0..<1000])
    try file.begin(info("b"))
    #expect(file.finalURL == nil, "the new version came from elsewhere")
    #expect(try folder.open().finalURL == nil)
  }

  @Test func aNewFinalURLAloneIsSavedOnceForEachDelay() async throws {
    let folder = Folder()
    let log = Log()
    let file = try folder.open(logged(log), flushDelay: 0.2)
    try file.begin(info())
    try file.write(pattern(0, 1000), at: 0, version: 0)
    try file.flush()
    _ = log.take()
    for number in 0..<50 { file.finalURL = URL(string: "https://m\(number).example.com/a.mp3") }
    let deadline = ContinuousClock.now + .seconds(20)
    while try folder.open().finalURL?.host() != "m49.example.com" {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(20))
    }
    let entries = log.take()
    #expect(entries.starts(with: ["sync data", "write map", "sync map", "rename map"]))
    // The flush of the bytes before may still have been due among the changes.
    #expect(entries.count { $0 == "rename map" } <= 2)
  }

  @Test func aMapWithoutAFinalURLKeepsItsBytes() throws {
    let folder = Folder()
    do {
      let file = try folder.open()
      try file.begin(info())
      try file.write(pattern(0, 1000), at: 0, version: 0)
      try file.flush()
    }
    #expect(try !String(contentsOf: folder.map, encoding: .utf8).contains("finalURL"), "as the old maps are")
    let file = try folder.open()
    #expect(file.finalURL == nil && file.ranges.ranges == [0..<1000])
  }

  // MARK: damaged files

  @Test func rangesPastTheEndOfTheDataAreDroppedForGood() throws {
    let folder = Folder()
    do {
      let file = try folder.open()
      try file.write(pattern(0, 1000), at: 0, version: 0)
      try file.flush()
    }
    let handle = try FileHandle(forWritingTo: folder.audio)
    try handle.truncate(atOffset: 500)
    try handle.close()

    let file = try folder.open()
    #expect(file.ranges.ranges == [0..<500])
    // A kill right after a write further on must not bring the old range back over the hole.
    try file.write(pattern(2000, 100), at: 2000, version: 0)
    #expect(try folder.open().ranges.ranges == [0..<500])
  }

  @Test func aCorruptMapMeansAnEmptyFile() throws {
    let folder = Folder()
    do {
      let file = try folder.open()
      try file.begin(info())
      try file.write(pattern(0, 1000), at: 0, version: 0)
      try file.flush()
    }
    for garbage in ["{\"ranges\":{\"ranges\":[[5,1]]}}", "not json", ""] {
      try Data(garbage.utf8).write(to: folder.map)
      let file = try folder.open()
      #expect(file.info == nil)
      #expect(file.ranges.ranges.isEmpty)
    }
  }

  @Test func anUnreadableMapIsReplacedBeforeAnyNewByte() throws {
    let folder = Folder()
    do {
      let file = try folder.open()
      try file.begin(info("a"))
      try file.write(pattern(0, 1000), at: 0, version: 0)
      try file.flush()
    }
    // The read fails now and may succeed at the next launch.
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.map.path)
    var ops = FileOps()
    ops.rename = { _, _ in
      errno = ENOSPC
      return -1
    }
    let full = try folder.open(ops)
    #expect(full.ranges.ranges.isEmpty)
    #expect(throws: EpisodeFileError.noSpace) { try full.write(pattern(0, 10, version: 1), at: 0, version: 0) }
    #expect(try Data(contentsOf: folder.audio) == pattern(0, 1000), "no byte is touched while the old map stands")

    let file = try folder.open()
    try file.begin(info("b"))
    try file.write(pattern(0, 10, version: 1), at: 0, version: 0)
    #expect(try folder.open().ranges.ranges.isEmpty)
  }

  // MARK: no space

  @Test func aFullDiskKeepsEarlierBytesReadable() throws {
    let folder = Folder()
    let room = Mutex(1500)
    var ops = FileOps()
    ops.pwrite = { target, fd, bytes, offset in
      guard target == .data else { return FileOps().pwrite(target, fd, bytes, offset) }
      let fits = room.withLock {
        let fits = min($0, bytes.count)
        $0 -= fits
        return fits
      }
      if fits == 0 {
        errno = ENOSPC
        return -1
      }
      return FileOps().pwrite(target, fd, UnsafeRawBufferPointer(rebasing: bytes.prefix(fits)), offset)
    }
    let file = try folder.open(ops)
    try file.write(pattern(0, 1000), at: 0, version: 0)
    #expect(throws: EpisodeFileError.noSpace) { try file.write(pattern(1000, 1000), at: 1000, version: 0) }

    #expect(file.ranges.ranges == [0..<1500], "only what pwrite reported")
    #expect(try file.read(at: 0, count: 2000, version: 0) == pattern(0, 1500))
    try file.flush()
    #expect(try folder.savedMap().ranges == [0..<1500])
  }

  @Test func theLast100MegabytesAreLeftFree() throws {
    let folder = Folder()
    let free = Mutex<(bytes: Int64, asked: Int)>((100_000_000 + 10_000, 0))
    var ops = FileOps()
    ops.freeSpace = { _ in
      free.withLock {
        $0.asked += 1
        return $0.bytes
      }
    }
    let file = try folder.open(ops)
    try file.write(pattern(0, 8192), at: 0, version: 0)
    free.withLock { $0.bytes -= 8192 }
    #expect(throws: EpisodeFileError.noSpace) { try file.write(pattern(8192, 8192), at: 8192, version: 0) }
    #expect(file.ranges.ranges == [0..<8192])

    free.withLock { $0 = (1_000_000_000, 0) }
    for index in 1...100 {
      try file.write(pattern(Int64(index) * 8192, 8192), at: Int64(index) * 8192, version: 0)
    }
    #expect(free.withLock { $0.asked } < 10, "not one check per small write")
  }

  // MARK: remove

  @Test func removeDeletesEverythingAndEndsTheFile() throws {
    let folder = Folder()
    let log = Log()
    let file = try folder.open(logged(log), flushDelay: 0.01)
    try file.begin(info())
    try file.write(pattern(0, 1000), at: 0, version: 0)
    try file.remove()

    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
    #expect(throws: EpisodeFileError.removed) { try file.begin(info()) }
    #expect(throws: EpisodeFileError.removed) { try file.write(pattern(0, 1), at: 0, version: 0) }
    #expect(throws: EpisodeFileError.removed) { try file.read(at: 0, count: 1, version: 0) }
    #expect(throws: EpisodeFileError.removed) { try file.flush() }
    #expect(throws: EpisodeFileError.removed) { try file.remove() }
    #expect(file.info == nil)
    #expect(file.ranges.ranges.isEmpty)
    #expect(!file.isComplete)

    // Outlast the flush that the write scheduled.
    let later = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.1) { later.signal() }
    later.wait()
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
  }

  // MARK: changes

  @Test func changesAreCoalescedAndEndOnRemove() async throws {
    let folder = Folder()
    let file = try folder.open()
    var one = file.changes().makeAsyncIterator()
    let two = file.changes()

    try file.write(pattern(0, 10), at: 0, version: 0)
    #expect(await one.next() != nil)
    try file.begin(info("a"))  // wipes the bytes of unknown version
    #expect(await one.next() != nil)
    try file.begin(info("a"))
    #expect(await one.next() != nil)
    try file.write(pattern(0, 10), at: 0, version: 1)
    try file.begin(info("b"))
    #expect(await one.next() != nil)
    try file.remove()
    #expect(await one.next() == nil)

    var count = 0
    for await _ in two { count += 1 }
    #expect(count == 1)

    var late = file.changes().makeAsyncIterator()
    #expect(await late.next() == nil)
  }

  @Test func aCancelledSubscriberIsForgotten() async throws {
    let folder = Folder()
    let file = try folder.open()
    let stream = file.changes()
    let task = Task { for await _ in stream {} }
    #expect(file.subscriberCount == 1)
    task.cancel()
    await task.value
    #expect(file.subscriberCount == 0)
  }

  @Test func subscribersEndWithTheFile() async throws {
    let folder = Folder()
    var file: EpisodeFile? = try folder.open()
    let stream = try #require(file?.changes())
    file = nil
    for await _ in stream {}
  }

  // MARK: concurrency

  @Test func concurrentUseNeverMixesVersionsOrClaimsMissingBytes() throws {
    let folder = Folder()
    let total: Int64 = 1 << 19
    let checkedMaps = Mutex(0)
    let audio = folder.audio
    var ops = FileOps()
    // Every map about to be saved is checked against the data file; no wipe can run meanwhile.
    ops.rename = { from, to in
      if to.hasSuffix(".map") {
        struct Map: Decodable {
          var info: RemoteInfo?
          var ranges: ByteRanges
        }
        do {
          let map = try JSONDecoder().decode(Map.self, from: Data(contentsOf: URL(filePath: from)))
          let version = Int(map.info?.validator ?? "") ?? 0
          let data = try Data(contentsOf: audio)
          for range in map.ranges.ranges {
            #expect(range.upperBound <= data.count)
            let claimed = data.dropFirst(Int(range.lowerBound)).prefix(range.count)
            // A bare Bool keeps a failure from printing half a megabyte.
            let matches = claimed == pattern(range.lowerBound, range.count, version: version)
            #expect(matches, "version \(version), \(range)")
          }
          checkedMaps.withLock { $0 += map.ranges.ranges.isEmpty ? 0 : 1 }
        } catch {
          Issue.record(error)
        }
      }
      return FileOps().rename(from, to)
    }
    let file = try folder.open(ops, flushDelay: 0.001)
    try file.begin(info("0", total: total))
    let reads = Mutex(0)
    let stop = Mutex(false)

    let writers = (0..<3).map { _ in
      background {
        while !stop.withLock({ $0 }) {
          let version = file.version
          let count = Int.random(in: 1...16_384)
          let offset = Int64.random(in: 0..<total - Int64(count))
          do { try file.write(pattern(offset, count, version: version), at: offset, version: version) } catch {
            #expect(error as? EpisodeFileError == .staleVersion)
          }
        }
      }
    }
    let readers = (0..<3).map { _ in
      background {
        while !stop.withLock({ $0 }) {
          let snapshot = file.snapshot()
          guard let range = snapshot.ranges.ranges.randomElement() else { continue }
          let offset = Int64.random(in: range)
          do {
            let data = try file.read(at: offset, count: 16_384, version: snapshot.version)
            #expect(!data.isEmpty)
            let matches = data == pattern(offset, data.count, version: snapshot.version)
            #expect(matches, "version \(snapshot.version), \(data.count) bytes at \(offset)")
            reads.withLock { $0 += 1 }
          } catch {
            #expect(error as? EpisodeFileError == .staleVersion)
          }
        }
      }
    }
    for version in 1...40 {
      // Let each version collect some reads before it goes.
      let goal = reads.withLock { $0 } + 20
      while reads.withLock({ $0 }) < goal { try file.flush() }
      try file.flush()
      try file.begin(info("\(version)", total: total))
    }
    stop.withLock { $0 = true }
    for thread in writers + readers { thread.wait() }
    try file.flush()

    #expect(file.version == 40)
    #expect(checkedMaps.withLock { $0 } >= 40, "every version had a map with ranges")
    let again = try folder.open()
    #expect(again.ranges == file.ranges)
  }
}
