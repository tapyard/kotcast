import AVFoundation
import Synchronization
import UniformTypeIdentifiers

/// Answers the reads of one `AVURLAsset` from an `EpisodeFile`: what is on disk at once, the rest when it arrives.
///
/// A request ends in three ways only:
/// - all its bytes were given (or it begins past the end of the file): `finishLoading()`;
/// - AVFoundation cancelled it: forgotten;
/// - `stop()`, when the player is gone and nobody listens: finished with `URLError.cancelled`.
///
/// A hole, an unknown length, a failed read, a removed file and a new version of the file all leave it open: any error here
/// would break the player for good.
// @unchecked: everything mutable is touched only on the serial `queue`, except `reads`, which has its own lock.
final class ResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
  private static let blockSize: Int64 = 262_144
  private static let retryDelay = 0.5
  private static let reportSpacing = 0.25
  /// A seek cancels one request and opens another; both go into one report.
  private static let reportDelay = 0.02

  private final class Open {
    let number: Int
    let request: AVAssetResourceLoadingRequest
    var informed = false
    var inHole = false
    var reported = false
    /// The last read failed; left alone until the retry.
    var failed = false

    init(number: Int, request: AVAssetResourceLoadingRequest) {
      self.number = number
      self.request = request
    }
  }

  private struct Reads {
    struct Read {
      var number: Int
      var start: Int64
      /// `nil`: up to the end of the file.
      var end: Int64?
      var offset: Int64
      var inHole = false
      var changedAt = ContinuousClock.now
      /// Where the read stood when the time stopped; for a read opened later, the first hole it came to.
      var anchor: Int64?
    }
    var list: [Read] = []  // oldest first
    var timeMoves = false
    /// No byte from here on is given.
    var heldBackFrom: Int64?

    /// The one the player waits for: the newest. On iOS a jump comes as two reads, first 64 KB and then the rest from there on;
    /// then the first of them, for the sound begins there. Any other read is left over from an earlier place: AVPlayer on iOS
    /// may keep one open long after the jump back (both seen in a simulator, never on a Mac).
    static func needed(of list: [Read]) -> Read? {
      guard var read = list.last else { return nil }
      while let first = list.last(where: { $0.number < read.number && $0.end == read.start }) { read = first }
      return read
    }
  }

  let queue = DispatchQueue(label: "kotcast.resource-loader", qos: .userInitiated, autoreleaseFrequency: .workItem)

  private let file: EpisodeFile
  let version: Int
  private let onDemands: @Sendable ([Int64]) -> Void
  private let reads = Mutex(Reads())
  private var following: Task<Void, Never>?

  private var open: [Open] = []  // oldest first
  private var opened = 0
  private var lastServed = 0
  private var turnScheduled = false
  private var retryScheduled = false
  private var stopped = false

  private var demandsChanged = false
  private var reportDue: DispatchTime?
  private var lastReport: (at: DispatchTime, offsets: [Int64])?

  /// `onDemands` gets the place where the player waits for bytes, or nothing when no read misses any. It is called on `queue`.
  init(_ file: EpisodeFile, onDemands: @escaping @Sendable ([Int64]) -> Void) {
    self.file = file
    self.onDemands = onDemands
    version = file.version
    super.init()
    // Subscribed before the first look at the file, so no change can fall between the two.
    let changes = file.changes()
    following = Task { [weak self] in
      for await _ in changes {
        guard let self else { return }
        queue.async { self.scheduleTurn() }
      }
    }
  }

  deinit { following?.cancel() }

  /// The player is gone. No request is answered and no demand is reported after this has run on `queue`.
  func stop() {
    following?.cancel()
    reads.withLock { $0.list = [] }
    queue.async { [self] in
      stopped = true
      for entry in open where !entry.request.isCancelled { entry.request.finishLoading(with: URLError(.cancelled)) }
      open = []
    }
  }

  /// Where the read of `Reads.needed` stood when the time stopped, or the first hole it came to if it was opened later. While
  /// the time moves, where it stands now. Any thread; waits for nothing.
  ///
  /// Not where a later read began: a player built at the edge of the data reads up to the hole from far before its place, and
  /// that would say "a minute on disk" with nothing to play.
  ///
  /// While bytes are held back, the first of them: the player waits for that one, wherever AVPlayer reads meanwhile.
  var needFrom: Int64? {
    reads.withLock { reads in reads.heldBackFrom ?? Reads.needed(of: reads.list).map { $0.anchor ?? $0.offset } }
  }

  /// Where the newest read, the needed one of `Reads.needed`, stands, whether the next byte is missing, and when it got its last one. Any thread; waits for nothing.
  var newestRead: (offset: Int64, inHole: Bool, changedAt: ContinuousClock.Instant)? {
    reads.withLock { Reads.needed(of: $0.list).map { ($0.offset, $0.inHole, $0.changedAt) } }
  }

  /// From now on the bytes that come into the hole where the newest read stands are kept back until `release()`. `false`, and
  /// nothing is kept back, when it stands in no hole any more. Any thread.
  func hold() -> Bool {
    reads.withLock { reads in
      guard let read = Reads.needed(of: reads.list), read.inHole else { return false }
      reads.heldBackFrom = min(reads.heldBackFrom ?? .max, read.offset)  // a second call gives nothing away
      return true
    }
  }

  /// `then` runs on `queue` when the first of them, up to a block for each read, were given.
  func release(then: (@Sendable () -> Void)? = nil) {
    reads.withLock { $0.heldBackFrom = nil }
    queue.async {
      self.scheduleTurn()
      if let then { self.queue.async(execute: then) }
    }
  }

  /// Any thread. When the time stops, every open read remembers where it stands.
  func setTimeMoves(_ moves: Bool) {
    reads.withLock { reads in
      guard reads.timeMoves != moves else { return }
      reads.timeMoves = moves
      for index in reads.list.indices { reads.list[index].anchor = moves ? nil : reads.list[index].offset }
    }
  }

  // MARK: AVAssetResourceLoaderDelegate, on `queue`

  func resourceLoader(
    _ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
  ) -> Bool {
    guard !stopped else { return false }
    opened += 1
    open.append(Open(number: opened, request: request))
    if let data = request.dataRequest {
      let end = data.requestsAllDataToEndOfResource ? nil : data.requestedOffset + Int64(data.requestedLength)
      reads.withLock { $0.list.append(.init(number: opened, start: data.requestedOffset, end: end, offset: data.requestedOffset)) }
    }
    demandsChanged = true
    scheduleTurn()
    return true
  }

  func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
    guard let entry = open.first(where: { $0.request === request }) else { return }
    forget(entry)
    scheduleTurn()
  }

  private func forget(_ entry: Open) {
    open.removeAll { $0 === entry }
    reads.withLock { reads in reads.list.removeAll { $0.number == entry.number } }
    demandsChanged = true
  }

  // MARK: Answering

  private func scheduleTurn() {
    guard !turnScheduled else { return }
    turnScheduled = true
    queue.async { [weak self] in self?.turn() }
  }

  /// Gives one block to one request, so that a cancel gets in between blocks and requests advance side by side.
  private func turn() {
    turnScheduled = false
    let file = file.snapshot()
    guard !stopped, file.version == version else { return }
    let waiting = open.filter { $0.number > lastServed } + open.filter { $0.number <= lastServed }
    for entry in waiting where serve(entry, file) {
      lastServed = entry.number
      scheduleTurn()
      break
    }
    if demandsChanged || reads.withLock({ $0.heldBackFrom }) != nil { scheduleReport() }
  }

  /// `true` when bytes were given. A request that has all its bytes is finished.
  private func serve(_ entry: Open, _ file: EpisodeFile.Snapshot) -> Bool {
    guard !entry.failed, !entry.request.isCancelled else { return false }
    guard let info = file.info, info.total > 0 else {
      reachedHole(entry)
      return false
    }
    if !entry.informed, let answer = entry.request.contentInformationRequest {
      let headCount = min(info.total, 8)
      guard file.ranges.contiguous(from: 0) >= headCount else {
        reachedHole(entry)
        return false
      }
      guard let head = read(entry, at: 0, count: headCount) else { return false }
      answer.contentType = Self.contentType(head: head, mimeType: info.mimeType)
      answer.contentLength = info.total
      answer.isByteRangeAccessSupported = true  // of the file on disk, whatever the server can do
      entry.informed = true
    }
    guard let data = entry.request.dataRequest else {
      finish(entry)
      return false
    }
    let start = data.currentOffset
    let end = end(of: data, total: info.total)
    guard start < end else {
      finish(entry)
      return false
    }
    var count = min(file.ranges.contiguous(from: start), end - start, Self.blockSize)
    // Also for a read that begins behind it: with sound from behind the hole AVPlayer may not get back to before it (measured).
    if let limit = reads.withLock({ $0.heldBackFrom }) { count = min(count, limit - start) }
    guard count > 0 else {
      reachedHole(entry)
      return false
    }
    guard let bytes = read(entry, at: start, count: count) else { return false }
    entry.inHole = false
    data.respond(with: bytes)
    let offset = data.currentOffset
    reads.withLock { reads in
      guard let index = reads.list.firstIndex(where: { $0.number == entry.number }) else { return }
      reads.list[index].offset = offset
      reads.list[index].inHole = false
      reads.list[index].changedAt = .now
    }
    if offset >= end { finish(entry) }
    return true
  }

  private func end(of data: AVAssetResourceLoadingDataRequest, total: Int64) -> Int64 {
    // `requestedLength` means nothing when everything is asked for, and may be Int.max.
    data.requestsAllDataToEndOfResource ? total : min(data.requestedOffset + Int64(data.requestedLength), total)
  }

  private func finish(_ entry: Open) {
    entry.request.finishLoading()
    forget(entry)
  }

  private func reachedHole(_ entry: Open) {
    guard !entry.inHole else { return }
    entry.inHole = true
    demandsChanged = true
    reads.withLock { reads in
      guard let index = reads.list.firstIndex(where: { $0.number == entry.number }) else { return }
      reads.list[index].inHole = true
      if !reads.timeMoves { reads.list[index].anchor = reads.list[index].anchor ?? reads.list[index].offset }
    }
  }

  /// Bytes the map names. `nil` when the read failed: the request is tried again later, for the file may never change again.
  private func read(_ entry: Open, at offset: Int64, count: Int64) -> Data? {
    if let bytes = try? file.read(at: offset, count: Int(count), version: version), !bytes.isEmpty { return bytes }
    entry.failed = true
    scheduleRetry()
    return nil
  }

  private func scheduleRetry() {
    guard !retryScheduled else { return }
    retryScheduled = true
    queue.asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in
      guard let self else { return }
      retryScheduled = false
      for entry in open { entry.failed = false }
      scheduleTurn()
    }
  }

  /// The first bytes decide for MP4: announced as anything else it breaks the player for good, while everything else plays under
  /// any type (measured), and servers do send `application/octet-stream`. The player needs these bytes first anyway.
  private static func contentType(head: Data, mimeType: String?) -> String {
    if head.dropFirst(4).elementsEqual("ftyp".utf8) { return UTType.mpeg4Audio.identifier }
    let type = mimeType.flatMap { UTType(mimeType: $0) } ?? .mp3
    return type.conforms(to: .audiovisualContent) ? type.identifier : UTType.mp3.identifier
  }

  // MARK: Demands

  private func scheduleReport() {
    demandsChanged = false
    let soon = DispatchTime.now() + Self.reportDelay
    // A new read in a hole is a start or a seek, the listener waits for it. Everything else keeps the spacing: a read at the
    // edge of a running download reaches a hole after every piece.
    let urgent = open.contains { $0.inHole && !$0.reported }
    let due = urgent ? soon : max(soon, lastReport.map { $0.at + Self.reportSpacing } ?? soon)
    if let reportDue, reportDue <= due { return }
    reportDue = due
    queue.asyncAfter(deadline: due) { [weak self] in self?.report(due) }
  }

  private func report(_ due: DispatchTime) {
    guard reportDue == due else { return }
    reportDue = nil
    let file = file.snapshot()
    guard !stopped, file.version == version else { return }
    // One only: whenever the bytes of the first had come, the fetcher would take up the next, some leftover far away, and drop
    // the request for the sound, twice a second (seen in the lab). The leftover has its turn when nothing else misses bytes.
    var missing: [Int: Int64] = [:]
    for entry in open { missing[entry.number] = entry.request.dataRequest.flatMap { demand($0, file) } }
    let needed = reads.withLock { reads in Reads.needed(of: reads.list.filter { missing[$0.number] != nil }) }
    var offset = needed.flatMap { missing[$0.number] }
    // A player that waits at a hole may open another read behind it (an M4A, on macOS and iOS): asked for that, the fetcher
    // would leave the hole open. And with the first byte there it would go on from the place of the sound, which is only reckoned,
    // and in an M4A up to seconds behind the hole: so the first byte that is still missing.
    if let held = reads.withLock({ $0.heldBackFrom }) {
      let hole = held + file.ranges.contiguous(from: held)
      offset = hole < file.info?.total ?? .max ? hole : nil
    }
    let offsets = offset.map { [$0] } ?? []
    for entry in open { entry.reported = true }
    guard offsets != lastReport?.offsets else { return }
    lastReport = (.now(), offsets)
    onDemands(offsets)
  }

  /// `nil` when nothing is missing on disk.
  private func demand(_ data: AVAssetResourceLoadingDataRequest, _ file: EpisodeFile.Snapshot) -> Int64? {
    let start = data.currentOffset
    guard let total = file.info?.total, total > 0 else { return start }
    return start + file.ranges.contiguous(from: start) < end(of: data, total: total) ? start : nil
  }
}
