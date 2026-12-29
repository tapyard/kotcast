import Foundation

/// How loud an episode is at `bars` places spread evenly over it, from about 1 s of its audio around each.
///
/// A level is the RMS of that second as `(rms / 0.35) ^ 0.75`, at most 1. On a real talk show, already levelled as podcasts are, nine
/// seconds of ten then lie between 0.4 and 0.8 and a pause near 0, while in decibels all bars would look alike. The scale is fixed: a bar
/// never changes when others arrive.
///
/// What was decoded stays in the instance. The app keeps the one of the open episode, so that showing the player again costs nothing.
public actor PeakSampler {
  /// New places are looked for no more often: a download reports many writes a second.
  private static let pace: Duration = .seconds(1)

  private let file: EpisodeFile
  private let version: Int
  private let duration: TimeInterval
  private var values: [Float?]
  private let mp3 = MP3SliceDecoder()

  /// - Parameter duration: turns places into bytes of an MP3; an estimate will do.
  public init(file: EpisodeFile, duration: TimeInterval, bars: Int) {
    self.file = file
    version = file.version
    self.duration = duration
    values = Array(repeating: nil, count: bars)
  }

  /// First what is known, then again whenever places were added. `nil`: the audio there is not on disk; an M4A cannot be read before
  /// all of it is. 0 also stands for audio that cannot be decoded.
  ///
  /// It works only while somebody listens; a listener leaves by cancelling the task that iterates. The stream ends when the file was
  /// removed or replaced by another version: that one needs a new sampler.
  public func levels() -> AsyncStream<[Float?]> {
    let (stream, continuation) = AsyncStream.makeStream(of: [Float?].self, bufferingPolicy: .bufferingNewest(1))
    let task = Task(priority: .utility) { await follow(continuation) }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  private func follow(_ listener: AsyncStream<[Float?]>.Continuation) async {
    defer { listener.finish() }
    var changes = file.changes().makeAsyncIterator()
    var sent: [Float?]?
    repeat {
      let now = file.snapshot()
      guard now.version == version else { return }
      if sent == nil { listener.yield(values) }
      sent = sent ?? values
      await sample(now)
      guard file.version == version else { return }
      if values != sent { listener.yield(values) }
      sent = values
      try? await Task.sleep(for: Self.pace, tolerance: Self.pace)
      guard !Task.isCancelled else { return }
    } while await changes.next() != nil
  }

  /// One look at what is on disk.
  func sample(_ now: EpisodeFile.Snapshot) async {
    guard values.contains(nil), let total = now.info?.total, total > 0 else { return }
    // The first bytes tell where the audio begins and what it is. The player reads them first too.
    guard let head = try? file.read(at: 0, count: 10, version: version), head.count == 10 else { return }

    if SeekPrecision.isMP4(file, version: version) {
      guard now.ranges.contiguous(from: 0) >= total else { return }
      let audio = WholeFileDecoder(file, version: version, total: total)
      // A file removed meanwhile fails too, and says nothing about its sound.
      await fill { bar in audio?.rms(at: place(bar)) ?? (file.isComplete ? 0 : nil) }
      return
    }

    let tag = Self.tagLength(head)
    let start = tag < total ? tag : 0
    // 8 to 320 kbit/s: a wrong duration must not make a slice of megabytes.
    let second = duration > 1 ? min(max(Double(total - start) / duration, 1000), 40_000) : 40_000
    // Room for the frame that is cut at each end.
    let count = min(Int64(second) + 2 * Int64(MP3Frame.mostBytes), total - start)
    await fill { bar in
      let middle = start + Int64(Double(total - start) * place(bar))
      let from = min(max(middle - count / 2, start), total - count)
      // Shorter when a part is missing.
      guard let slice = try? file.read(at: from, count: Int(count), version: version), slice.count == count else { return nil }
      return mp3.rms(of: slice) ?? 0
    }
  }

  /// Asks for each bar that is still empty, and lets others at the thread in between.
  private func fill(_ rms: (Int) -> Float?) async {
    for bar in values.indices where values[bar] == nil {
      if let rms = rms(bar) { values[bar] = Self.level(rms) }
      await Task.yield()
      guard !Task.isCancelled else { return }
    }
  }

  /// The middle of a bar, 0...1.
  private func place(_ bar: Int) -> Double { (Double(bar) + 0.5) / Double(values.count) }

  static func level(_ rms: Float) -> Float { min(1, pow(rms / 0.35, 0.75)) }

  /// Of an ID3v2 tag with its cover picture, 0 without one.
  private static func tagLength(_ head: Data) -> Int64 {
    guard head.starts(with: "ID3".utf8) else { return 0 }
    let footer: Int64 = head[5] & 0x10 != 0 ? 10 : 0
    return head.suffix(4).reduce(0) { $0 << 7 | Int64($1 & 0x7F) } + 10 + footer
  }
}
