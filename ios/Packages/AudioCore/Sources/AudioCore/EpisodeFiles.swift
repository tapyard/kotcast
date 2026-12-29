import Foundation

/// What is on disk of one episode.
public struct StoredEpisode: Equatable, Sendable {
  public var bytes: Int64
  /// Of the whole file.
  public var total: Int64?
  public var isComplete: Bool

  public init(bytes: Int64, total: Int64?, isComplete: Bool) {
    self.bytes = bytes
    self.total = total
    self.isComplete = isComplete
  }

  fileprivate init?(_ info: RemoteInfo?, _ ranges: ByteRanges) {
    let bytes = ranges.byteCount
    guard bytes > 0 else { return nil }
    let total = info.flatMap { $0.total > 0 ? $0.total : nil }
    self.init(bytes: bytes, total: total, isComplete: total.map { ranges.contiguous(from: 0) >= $0 } ?? false)
  }
}

/// The episode files of one folder. All its work waits for the disk, so it runs on a queue of its own.
public actor EpisodeFiles {
  private struct Live { weak var file: EpisodeFile? }

  private let directory: URL
  private let queue = DispatchSerialQueue(label: "kotcast.episode-files", qos: .userInitiated)
  /// Weak: a file nobody uses gives its descriptor back. A pending flush holds its file, so a second instance never saves a map
  /// beside the first one.
  private var live: [EpisodeID: Live] = [:]

  public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  public init(directory: URL) {
    self.directory = directory
  }

  /// The same instance for as long as anybody holds it, and a new, empty one after `remove`.
  public func file(for id: EpisodeID) throws -> EpisodeFile {
    if let file = live[id]?.file, !file.isRemoved { return file }
    live = live.filter { $0.value.file != nil }
    let file = try EpisodeFile(directory: directory, id: id)
    live[id] = Live(file: file)
    return file
  }

  /// Deletes the audio, also while it is played or loaded: whoever holds the file sees its `changes()` end. Its fetcher then
  /// stops by itself, and `PlayerController` says what the player does. Throws when something stayed on disk; it may be called
  /// again.
  public func remove(_ id: EpisodeID) throws {
    try file(for: id).remove()
    live[id] = nil
  }

  // MARK: - Whole files from a background download

  private static let arrival = ".incoming"

  /// Puts a file that iOS has loaded beside the episodes, with what the server said of it. At once and without the actor: iOS deletes
  /// the file when its delegate returns. `adopt` does the rest, also after a kill in between.
  nonisolated func receive(_ file: URL, for id: EpisodeID, _ info: RemoteInfo) throws {
    let place = directory.appending(path: id.rawValue + Self.arrival)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try JSONEncoder().encode(info).write(to: place.appendingPathExtension("json"), options: .atomic)
    try? FileManager.default.removeItem(at: place)
    try FileManager.default.moveItem(at: file, to: place)
  }

  /// The episode was deleted while its file was on the way.
  func dropArrived(_ id: EpisodeID) {
    let place = directory.appending(path: id.rawValue + Self.arrival)
    try? FileManager.default.removeItem(at: place)
    try? FileManager.default.removeItem(at: place.appendingPathExtension("json"))
  }

  /// Makes a file from `receive` the audio of its episode, unless something of that is here already. `true`: it is the audio now.
  @discardableResult func adopt(_ id: EpisodeID) -> Bool {
    let place = directory.appending(path: id.rawValue + Self.arrival)
    let sidecar = place.appendingPathExtension("json")
    defer { dropArrived(id) }
    do {
      let info = try JSONDecoder().decode(RemoteInfo.self, from: Data(contentsOf: sidecar))
      guard FileManager.default.fileExists(atPath: place.path) else { return false }
      try file(for: id).adopt(place.path, info)
      return true
    } catch { return false }
  }

  /// Those that arrived just before the app was killed.
  func adoptAll() -> [EpisodeID] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    // Killed in the middle of `adopt`: the audio has its name, and no map knows of it. Not one that is just being received.
    for name in names where name.hasSuffix(Self.arrival + ".json") && !names.contains(String(name.dropLast(5))) {
      let sidecar = directory.appending(path: name)
      let id = EpisodeID(rawValue: String(name.dropLast(Self.arrival.count + 5)))
      let made = (try? sidecar.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now
      guard made.timeIntervalSinceNow < -60, live[id]?.file == nil else { continue }
      if stored(id) == nil { try? FileManager.default.removeItem(at: directory.appending(path: id.rawValue + ".audio")) }
      try? FileManager.default.removeItem(at: sidecar)
    }
    return names.filter { $0.hasSuffix(Self.arrival) }.map { EpisodeID(rawValue: String($0.dropLast(Self.arrival.count))) }
      .filter { adopt($0) }
  }

  /// Every episode with bytes on disk. Reads the maps, not the audio, and opens no episode.
  public func stored() -> [EpisodeID: StoredEpisode] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    // A live one may not have saved its first map yet.
    let ids = Set(names.filter { $0.hasSuffix(".map") }.map { EpisodeID(rawValue: String($0.dropLast(4))) })
    return ids.union(live.keys).reduce(into: [:]) { $0[$1] = stored($1) }
  }

  /// `nil` when nothing is there.
  public func stored(_ id: EpisodeID) -> StoredEpisode? {
    if let file = live[id]?.file, !file.isRemoved {
      let now = file.snapshot()
      return StoredEpisode(now.info, now.ranges)
    }
    guard let map = savedMap(id) else { return nil }
    return StoredEpisode(map.info, map.ranges)
  }

  /// Where the audio lies, for those who read whole files; `nil` until all of it is there. What was opened can be read to its end also
  /// after `remove`.
  public func completeAudio(_ id: EpisodeID) -> (url: URL, mimeType: String?)? {
    guard stored(id)?.isComplete == true else { return nil }
    let mimeType = live[id]?.file?.info?.mimeType ?? savedMap(id)?.info?.mimeType
    return (directory.appending(path: "\(id.rawValue).audio"), mimeType)
  }

  /// The parts on disk as shares of the episode, as `PlayerController.downloaded` has them for the open one.
  public func parts(of id: EpisodeID) -> [ClosedRange<Double>] {
    // Opening an episode that is not there would make its files.
    guard stored(id) != nil, let file = try? file(for: id) else { return [] }
    let now = file.snapshot()
    guard let total = now.info?.total, total > 0 else { return [] }
    let tag = file.tagLength(version: now.version) ?? 0
    return now.ranges.shares(from: tag < total ? tag : 0, to: total)
  }

  private func savedMap(_ id: EpisodeID) -> SavedMap? {
    let path = directory.appending(path: id.rawValue).path
    var audio = stat()
    guard let data = FileManager.default.contents(atPath: path + ".map"),
      var map = try? JSONDecoder().decode(SavedMap.self, from: data), stat(path + ".audio", &audio) == 0
    else { return nil }
    // `EpisodeFile` will not believe more than that either.
    map.ranges = ByteRanges(map.ranges.ranges.map { $0.clamped(to: 0..<Int64(audio.st_size)) })
    return map
  }

  /// What the folder takes on disk. The files are sparse, so this is not the sum of their lengths.
  public func usedBytes() -> Int64 {
    let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
    let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
    return (files ?? []).reduce(0) { sum, file in
      sum + Int64((try? file.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
    }
  }
}

/// The map as `EpisodeFile` saves it.
private struct SavedMap: Decodable {
  var info: RemoteInfo?
  var ranges: ByteRanges
}

extension ByteRanges {
  /// Of the bytes between `start` and `total`, which are the sound.
  func shares(from start: Int64, to total: Int64) -> [ClosedRange<Double>] {
    let length = Double(total - start)
    return ranges.compactMap { range in
      guard range.upperBound > start else { return nil }
      return Double(max(0, range.lowerBound - start)) / length...Double(range.upperBound - start) / length
    }
  }
}

extension EpisodeFile {
  /// Of the ID3 tag at the start; `nil` until its first bytes are there. A cover picture is not sound: 1 MB of it would count as a
  /// minute.
  func tagLength(version: Int) -> Int64? {
    guard let head = try? read(at: 0, count: 10, version: version), head.count == 10 else { return nil }
    guard head.starts(with: "ID3".utf8) else { return 0 }
    let length = head.suffix(4).reduce(0) { $0 << 7 | Int64($1 & 0x7F) } + 10
    return length + (head[5] & 0x10 != 0 ? 10 : 0)  // a footer
  }

  fileprivate var isRemoved: Bool {
    do {
      _ = try read(at: 0, count: 0, version: version)
      return false
    } catch {
      return error as? EpisodeFileError == .removed
    }
  }
}
