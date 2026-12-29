import Foundation
import Synchronization

public enum EpisodeFileError: Error, Equatable {
  case noSpace
  case io(Int32)
  /// The file was wiped since the caller took its version.
  case staleVersion
  case removed

  fileprivate init(code: Int32) {
    self = code == ENOSPC || code == EDQUOT ? .noSpace : .io(code)
  }
}

/// The system calls that durability hangs on, replaceable in tests. Each returns -1 and sets `errno` on failure.
struct FileOps: Sendable {
  enum Target: Sendable { case data, map, directory }

  var pwrite: @Sendable (Target, Int32, UnsafeRawBufferPointer, Int64) -> Int = { _, fd, bytes, offset in
    Darwin.pwrite(fd, bytes.baseAddress, bytes.count, offset)
  }
  var pread: @Sendable (Int32, UnsafeMutableRawBufferPointer, Int64) -> Int = { fd, bytes, offset in
    Darwin.pread(fd, bytes.baseAddress, bytes.count, offset)
  }
  // Orders what was written before against what comes after, also across a power loss. Plain fsync does neither.
  var sync: @Sendable (Target, Int32) -> Int32 = { _, fd in fcntl(fd, F_BARRIERFSYNC) }
  var rename: @Sendable (String, String) -> Int32 = { Darwin.rename($0, $1) }
  var freeSpace: @Sendable (Int32) -> Int64 = { fd in
    var volume = statfs()
    // If the volume cannot say, pwrite still reports a full disk.
    guard fstatfs(fd, &volume) == 0 else { return .max }
    return Int64(volume.f_bavail) * Int64(volume.f_bsize)
  }
}

/// A sparse file with the audio of one episode and a saved map of the byte ranges that are on disk.
///
/// Thread safe. `info`, `ranges`, `version`, `isComplete`, `snapshot()` and `read` wait for no sync and no write, so the
/// main thread may call them. `begin`, `flush` and `remove` wait for the disk and for each other.
///
/// Keep one live instance per episode: two instances would save maps over each other.
///
/// The map never claims a byte that is not on disk: the data is synced before the map that names it is saved, and a changed
/// file gets its empty map before its new data file, an order that also holds across a power loss. A read or write that
/// still runs with the old version keeps the old data file, so old and new bytes cannot mix.
public final class EpisodeFile: Sendable {
  public struct Snapshot: Equatable, Sendable {
    public var version: Int
    public var info: RemoteInfo?
    public var ranges: ByteRanges
  }

  private static let keptFree: Int64 = 100_000_000
  private static let spaceCheckEvery: Int64 = 4 << 20

  private final class DataFile: Sendable {
    let descriptor: Int32

    init(path: String, flags: Int32) throws {
      descriptor = open(path, flags | O_RDWR | O_CREAT, 0o600)
      guard descriptor >= 0 else { throw EpisodeFileError(code: errno) }
      EpisodeFile.protect(path)
    }

    deinit { close(descriptor) }
  }

  private struct MapContent: Equatable, Codable {
    var info: RemoteInfo?
    var ranges = ByteRanges()
    /// A string, so that a strange one costs no bytes. Older maps have none.
    var finalURL: String?
  }

  private struct State {
    var info: RemoteInfo?
    var finalURL: URL?
    var ranges = ByteRanges()
    var version = 0
    /// `nil` after `remove()`. A reader or writer holds its own reference, so a replaced file stays open under it.
    var data: DataFile?
    /// What the map on disk holds; `nil` when it cannot be trusted and must be rewritten before any new byte.
    var saved: MapContent?
    var failedSyncs = 0
    var flushScheduled = false
    /// Bytes that may be written before the free space is asked for again.
    var allowance: Int64 = 0
    var spaceCheckedAt = ContinuousClock.now
    var subscribers: [Int: AsyncStream<Void>.Continuation] = [:]
    var lastSubscriber = 0

    var content: MapContent { MapContent(info: info, ranges: ranges, finalURL: finalURL?.absoluteString) }

    var isComplete: Bool {
      guard let total = info?.total, total > 0 else { return false }
      return ranges.contiguous(from: 0) >= total
    }

    func openData() throws -> DataFile {
      guard let data else { throw EpisodeFileError.removed }
      return data
    }

    func openData(version expected: Int) throws -> DataFile {
      let data = try openData()
      guard version == expected else { throw EpisodeFileError.staleVersion }
      return data
    }
  }

  private let directory: String
  private let audioPath: String
  private let mapPath: String
  private let ops: FileOps
  private let flushDelay: TimeInterval
  private let state: Mutex<State>
  /// Serializes `flush`, `begin` and `remove`. Taken before `state`, never while holding it.
  private let disk = NSLock()

  /// Reopens an existing file and its map. A map that cannot be read means an empty file.
  public convenience init(directory: URL, id: EpisodeID) throws {
    try self.init(directory: directory, id: id, ops: FileOps(), flushDelay: 1)
  }

  init(directory: URL, id: EpisodeID, ops: FileOps, flushDelay: TimeInterval) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var folder = directory
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try folder.setResourceValues(values)
    Self.protect(directory.path)

    self.directory = directory.path
    audioPath = directory.appending(path: "\(id.rawValue).audio").path
    mapPath = directory.appending(path: "\(id.rawValue).map").path
    self.ops = ops
    self.flushDelay = flushDelay

    let data = try DataFile(path: audioPath, flags: 0)
    var initial = State(data: data, saved: MapContent())
    do {
      let map = try JSONDecoder().decode(MapContent.self, from: Data(contentsOf: URL(filePath: mapPath)))
      var status = stat()
      guard fstat(data.descriptor, &status) == 0 else { throw EpisodeFileError(code: errno) }
      let total = map.info?.total ?? 0
      let end = total > 0 ? min(Int64(status.st_size), total) : Int64(status.st_size)
      initial.info = map.info
      initial.finalURL = map.finalURL.flatMap { URL(string: $0) }
      initial.ranges = ByteRanges(map.ranges.ranges.map { $0.clamped(to: 0..<end) })
      // A map that claims more than the file holds would claim holes once later bytes make the file long again.
      initial.saved = initial.ranges == map.ranges ? map : nil
    } catch CocoaError.fileReadNoSuchFile {
    } catch {
      initial.saved = nil
    }
    let damaged = initial.saved == nil
    state = Mutex(initial)
    // If this fails (a full disk), what is on disk can still be played, and `write` tries again before it writes.
    if damaged { try? flush() }
  }

  deinit {
    for subscriber in state.withLock({ Array($0.subscribers.values) }) { subscriber.finish() }
  }

  public var info: RemoteInfo? { state.withLock { $0.info } }
  public var ranges: ByteRanges { state.withLock { $0.ranges } }
  public var version: Int { state.withLock { $0.version } }
  public var isComplete: Bool { state.withLock { $0.isComplete } }

  /// Where the last accepted answer came from; `nil` when the source answers itself. Saved with the map, at most as often as that.
  /// It may hold a token: never log it.
  var finalURL: URL? {
    get { state.withLock { $0.finalURL } }
    set {
      let isNew = state.withLock { state in
        defer { state.finalURL = newValue }
        return state.finalURL != newValue
      }
      if isNew { scheduleFlush() }
    }
  }

  /// `version`, `info` and `ranges` of the same moment.
  public func snapshot() -> Snapshot {
    state.withLock { Snapshot(version: $0.version, info: $0.info, ranges: $0.ranges) }
  }

  /// Takes what the server says about the file. A different `total` or `validator` wipes the ranges and raises `version`;
  /// so do bytes written before any `begin`, because nobody knows their version. A caller whose answer has no validator
  /// passes the stored one. Waits for the disk.
  public func begin(_ info: RemoteInfo) throws {
    // Also when it throws: a wipe can fail after the new version is in place.
    defer { notify() }
    disk.lock()
    defer { disk.unlock() }
    let changed = try state.withLock { state in
      _ = try state.openData()
      let changed =
        state.info.map { $0.total != info.total || $0.validator != info.validator } ?? !state.ranges.ranges.isEmpty
      if !changed { state.info = info }
      return changed
    }
    if changed { try wipe(info) } else { scheduleFlush() }
  }

  /// Writes bytes of the given version; what reaches past `info.total` is dropped.
  ///
  /// Blocks the caller for the write into the system cache. It waits for the disk (a data sync and a map save, normally
  /// milliseconds) only when this write completes the file, or when a damaged map has to be replaced first.
  public func write(_ data: Data, at offset: Int64, version: Int) throws {
    guard offset >= 0, offset <= Int64.max - Int64(data.count) else { throw EpisodeFileError.io(EINVAL) }
    let (file, total, failedSyncs, damaged) = try state.withLock { state in
      (try state.openData(version: version), state.info?.total ?? 0, state.failedSyncs, state.saved == nil)
    }
    let count = total > 0 ? max(0, min(data.count, Int(clamping: total - offset))) : data.count
    guard count > 0 else { return }
    if damaged { try flush() }
    try claimSpace(Int64(count), on: file)

    var written = 0
    var failure: Int32?
    data.prefix(count).withUnsafeBytes { bytes in
      while written < bytes.count {
        let rest = UnsafeRawBufferPointer(rebasing: bytes[written...])
        let result = ops.pwrite(.data, file.descriptor, rest, offset + Int64(written))
        if result > 0 {
          written += result
        } else if result == 0 || errno != EINTR {
          failure = result == 0 ? EIO : errno
          return
        }
      }
    }

    let completed = try state.withLock { state in
      _ = try state.openData(version: version)
      // A sync that failed while these bytes were on their way may have lost them.
      guard state.failedSyncs == failedSyncs else { throw EpisodeFileError.io(EIO) }
      let wasComplete = state.isComplete
      state.ranges.insert(offset..<offset + Int64(written))
      return !wasComplete && state.isComplete
    }
    notify()
    if completed {
      do { try flush() } catch { scheduleFlush() }
    } else {
      scheduleFlush()
    }
    if let failure { throw EpisodeFileError(code: failure) }
  }

  /// At most the contiguous part from `offset`; empty in a hole.
  public func read(at offset: Int64, count: Int, version: Int) throws -> Data {
    let (file, length) = try state.withLock { state in
      let file = try state.openData(version: version)
      return (file, Int(min(Int64(max(count, 0)), state.ranges.contiguous(from: offset))))
    }
    var data = Data(count: length)
    var done = 0
    try data.withUnsafeMutableBytes { bytes in
      while done < length {
        let rest = UnsafeMutableRawBufferPointer(rebasing: bytes[done...])
        let result = ops.pread(file.descriptor, rest, offset + Int64(done))
        if result > 0 {
          done += result
        } else if result == 0 {
          return
        } else if errno != EINTR {
          throw EpisodeFileError(code: errno)
        }
      }
    }
    return done == length ? data : data.prefix(done)
  }

  /// Syncs the data, then replaces the map: what was written before the call survives a kill. `F_BARRIERFSYNC` gives order,
  /// not persistence, so after a power loss the map may be an older one; it still claims no byte that is not there. Waits
  /// for the disk. A failed data sync takes the unsaved ranges out again.
  public func flush() throws {
    disk.lock()
    defer { disk.unlock() }
    let (file, content, saved) = try state.withLock { state in
      (try state.openData(), state.content, state.saved)
    }
    guard content != saved else { return }
    if sync(.data, file.descriptor) != 0 {
      let code = errno
      // The system may have thrown the unwritten pages away; only what the saved map names is still known to be there.
      state.withLock { state in
        state.ranges = state.saved?.ranges ?? ByteRanges()
        state.failedSyncs += 1
      }
      notify()
      throw EpisodeFileError(code: code)
    }
    try save(content)
    state.withLock { $0.saved = content }
  }

  /// Takes a file that was loaded as a whole for the audio of this episode, by a rename, and only while nothing of it is here: bytes of
  /// two downloads never mix. Throws when it was not taken. Waits for the disk.
  func adopt(_ path: String, _ info: RemoteInfo) throws {
    defer { notify() }
    disk.lock()
    defer { disk.unlock() }
    try state.withLock { state in
      _ = try state.openData()
      guard state.ranges.ranges.isEmpty else { throw EpisodeFileError.staleVersion }
    }
    let new = try DataFile(path: path, flags: 0)
    var status = stat()
    guard fstat(new.descriptor, &status) == 0 else { throw EpisodeFileError(code: errno) }
    guard info.total > 0, Int64(status.st_size) == info.total else { throw EpisodeFileError.io(EINVAL) }
    // The bytes first, then the file under its name, then the map that names them. Until that the map says that nothing is here.
    guard sync(.data, new.descriptor) == 0 else { throw EpisodeFileError(code: errno) }
    try save(MapContent())
    try syncDirectory()
    guard ops.rename(path, audioPath) == 0 else { throw EpisodeFileError(code: errno) }
    // From here on the old data file has no name: nobody may write to it any more.
    var content = MapContent(info: info)
    content.ranges.insert(0..<info.total)
    let replaced = state.withLock { state in
      let replaced = state.data
      state.info = info
      state.ranges = content.ranges
      state.version += 1
      state.data = new
      state.saved = nil
      return replaced
    }
    _ = replaced
    do {
      try syncDirectory()
      try save(content)
      state.withLock { $0.saved = content }
      try syncDirectory()
    } catch { scheduleFlush() }
  }

  /// Deletes the file. Every later call throws `removed`, and the `changes()` streams end.
  public func remove() throws {
    disk.lock()
    defer { disk.unlock() }
    try state.withLock { _ = try $0.openData() }
    // The map goes first and for good: data without a map claims nothing.
    try delete(mapPath)
    state.withLock { $0.saved = nil }
    try syncDirectory()
    let subscribers = state.withLock { state in
      state.data = nil
      state.info = nil
      state.finalURL = nil
      state.ranges = ByteRanges()
      return Array(state.subscribers.values)
    }
    for subscriber in subscribers { subscriber.finish() }
    try delete(audioPath)
    try delete(audioPath + ".new")
    try delete(mapPath + ".tmp")
  }

  /// One element after writes, `begin` and a wipe; elements not yet taken merge into one. The stream ends on `remove()`.
  /// A subscriber leaves by cancelling the task that iterates.
  public func changes() -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let key: Int? = state.withLock { state in
      guard state.data != nil else { return nil }
      state.lastSubscriber += 1
      state.subscribers[state.lastSubscriber] = continuation
      return state.lastSubscriber
    }
    guard let key else {
      continuation.finish()
      return stream
    }
    continuation.onTermination = { [weak self] _ in self?.state.withLock { $0.subscribers[key] = nil } }
    return stream
  }

  var subscriberCount: Int { state.withLock { $0.subscribers.count } }

  // Never called under the state lock: a yield or finish may run `onTermination`, which takes it.
  private func notify() {
    for subscriber in state.withLock({ Array($0.subscribers.values) }) { subscriber.yield() }
  }

  /// The empty map is ordered ahead of the loss of the old bytes. The data file is replaced, not truncated, so that a read
  /// or write still running with the old version stays on the old one. The caller holds `disk`.
  private func wipe(_ info: RemoteInfo) throws {
    let fresh = try DataFile(path: audioPath + ".new", flags: O_TRUNC)
    let empty = MapContent(info: info)
    do {
      try save(empty)
      try syncDirectory()
      guard ops.rename(audioPath + ".new", audioPath) == 0 else { throw EpisodeFileError(code: errno) }
    } catch {
      // The map on disk may already be the empty one: put the old one back.
      state.withLock { $0.saved = nil }
      scheduleFlush()
      throw error
    }
    // Handed out of the lock: closing the last descriptor of a big replaced file frees its blocks.
    let replaced = state.withLock { state in
      let replaced = state.data
      state.info = info
      state.finalURL = nil
      state.ranges = ByteRanges()
      state.version += 1
      state.data = fresh
      state.saved = empty
      return replaced
    }
    _ = replaced
    try syncDirectory()
  }

  /// Temporary file, sync, rename: the map is either the old one or the new one. The caller holds `disk`.
  private func save(_ content: MapContent) throws {
    let bytes = try JSONEncoder().encode(content)
    let temporary = mapPath + ".tmp"
    let fd = open(temporary, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
    guard fd >= 0 else { throw EpisodeFileError(code: errno) }
    defer { close(fd) }
    var written = 0
    try bytes.withUnsafeBytes { bytes in
      while written < bytes.count {
        let rest = UnsafeRawBufferPointer(rebasing: bytes[written...])
        let result = ops.pwrite(.map, fd, rest, Int64(written))
        if result > 0 {
          written += result
        } else if result == 0 || errno != EINTR {
          throw EpisodeFileError(code: result == 0 ? EIO : errno)
        }
      }
    }
    guard sync(.map, fd) == 0, ops.rename(temporary, mapPath) == 0 else { throw EpisodeFileError(code: errno) }
  }

  /// Makes renames and deletions done so far come before whatever is written next.
  private func syncDirectory() throws {
    let fd = open(directory, O_RDONLY)
    guard fd >= 0 else { throw EpisodeFileError(code: errno) }
    defer { close(fd) }
    guard sync(.directory, fd) == 0 else { throw EpisodeFileError(code: errno) }
  }

  // A signal can interrupt a sync; that is not a lost write.
  private func sync(_ target: FileOps.Target, _ fd: Int32) -> Int32 {
    var result: Int32
    repeat { result = ops.sync(target, fd) } while result != 0 && errno == EINTR
    return result
  }

  private func delete(_ path: String) throws {
    guard unlink(path) == 0 || errno == ENOENT else { throw EpisodeFileError(code: errno) }
  }

  // The volume is asked once a second or every 4 MB, not on every 8 KB piece: the margin of 100 MB covers what others
  // write in between.
  private func claimSpace(_ count: Int64, on file: DataFile) throws {
    let now = ContinuousClock.now
    let known = state.withLock { state in
      guard state.allowance >= count, now - state.spaceCheckedAt < .seconds(1) else { return false }
      state.allowance -= count
      return true
    }
    if known { return }
    let spare = ops.freeSpace(file.descriptor) - Self.keptFree
    state.withLock { state in
      state.allowance = max(0, min(spare - count, Self.spaceCheckEvery))
      state.spaceCheckedAt = now
    }
    guard spare >= count else { throw EpisodeFileError.noSpace }
  }

  // At most one pending; a failed flush is tried again. Holds the instance until it has run.
  private func scheduleFlush() {
    let schedule = state.withLock { state in
      if state.flushScheduled || state.data == nil { return false }
      state.flushScheduled = true
      return true
    }
    guard schedule else { return }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + flushDelay) {
      self.state.withLock { $0.flushScheduled = false }
      do {
        try self.flush()
      } catch EpisodeFileError.removed {
      } catch {
        self.scheduleFlush()
      }
    }
  }

  // Readable and writable with the phone locked, after the first unlock. This is the system default unless the app asks
  // for more, so a failure to set it is not an error.
  private static func protect(_ path: String) {
    try? FileManager.default.setAttributes(
      [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: path)
  }
}
