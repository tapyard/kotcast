import AVFoundation
import Foundation

@testable import AudioCore

/// `Fixtures/tone.mp3` is described in `LocalAudioServer`. `Fixtures/tone-moov-end.m4a` was made with:
///
///     ffmpeg -f lavfi -i "aevalsrc=0.5*sin(2*PI*(200*t+1.5*t*t)):s=22050:d=300" -ac 1 -codec:a aac -b:a 32k \
///       -map_metadata -1 -fflags +bitexact -flags:a +bitexact tone-moov-end.m4a
enum AudioFixtures {
  /// 600 s of MP3 at a constant bit rate, no tag.
  static let tone = fixture("tone.mp3")
  static let toneBytesPerSecond = 4000
  /// 300 s of AAC; the index (`moov`) is the last 26,586 bytes.
  static let toneMoovEnd = fixture("tone-moov-end.m4a")
  static let moovStart = 1_241_442

  /// 80 s of MP3 at a variable rate with a Xing header: 40 s at about 9 kbit/s, then 40 s at about 35. Made with:
  ///
  ///     ffmpeg -f lavfi -i "aevalsrc=0.3*sin(2*PI*(300*t+5*t*t))+0.15*(2*random(0)-1)*gt(t\,40):s=22050:d=80" -ac 1 \
  ///       -codec:a libmp3lame -q:a 5 -map_metadata -1 -id3v2_version 0 vbr-xing.mp3
  static let variableRate = fixture("vbr-xing.mp3")

  /// A rising tone of 10 minutes, the index in front and chunks of 1 MB, as most podcasts in this format are. Made with:
  ///
  ///     ffmpeg -f lavfi -i "aevalsrc=0.3*sin(2*PI*(300*t+0.5*t*t)):s=22050:d=600" -ac 1 -c:a aac -b:a 40k \
  ///       -movflags +faststart index-first.m4a
  static let indexFirst = fixture("index-first.m4a")

  /// 20 s of a tone behind a picture, which is track 1. Made with:
  ///
  ///     ffmpeg -f lavfi -i "color=c=red:s=64x64:r=1:d=20" -f lavfi -i "aevalsrc=0.3*sin(2*PI*(300*t+5*t*t)):s=22050:d=20" -map 0:v -map 1:a \
  ///       -ac 1 -c:v h264 -c:a aac -b:a 32k -map_metadata -1 -movflags +faststart picture-first.m4a
  static let pictureFirst = fixture("picture-first.m4a")

  /// 30 s and then 10 minutes of `tone`, each behind a header that tells its own length, as an advert glued in front of a show.
  static var gluedAdvert: Data {
    let advert = tone.prefix(30 * toneBytesPerSecond)
    return infoFrame(seconds: 30, bytes: advert.count) + advert + infoFrame(seconds: 600, bytes: tone.count) + tone
  }

  /// What LAME puts first for a constant bit rate: a silent frame with the numbers of frames and bytes that follow.
  private static func infoFrame(seconds: Int, bytes: Int) -> Data {
    // MPEG 2, 32 kbit/s, 22,050 Hz, mono: 104 bytes and 576 samples, 9 bytes of side information.
    var frame = Data(tone.prefix(4)) + Data(count: 100)
    frame[2] &= ~2  // no padding
    frame.replaceSubrange(13..<17, with: Data("Info".utf8))
    for (offset, value) in [(17, 3), (21, seconds * 22_050 / 576), (25, bytes)] {
      frame.replaceSubrange(offset..<offset + 4, with: withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) })
    }
    return frame
  }

  /// `tone` played `times` times over.
  static func longTone(_ times: Int) -> Data {
    (0..<times).reduce(into: Data(capacity: tone.count * times)) { data, _ in data.append(tone) }
  }

  /// An ID3v2.3 tag of exactly `size` bytes with one cover picture, to stand before MP3 frames.
  static func id3Tag(size: Int) -> Data {
    let picture = Data("\0image/jpeg\0\u{3}\0".utf8)  // text encoding, type, front cover, empty description
    let body = size - 20
    precondition(body > picture.count && size < 1 << 28)
    var tag = Data("ID3".utf8) + [3, 0, 0]
    tag += [21, 14, 7, 0].map { UInt8((size - 10) >> $0 & 0x7F) }
    tag += Data("APIC".utf8)
    tag += [24, 16, 8, 0].map { UInt8(body >> $0 & 0xFF) }
    tag += [0, 0]
    return tag + picture + Data(repeating: 0x55, count: body - picture.count)
  }

  /// AAC at 64 kbit/s, encoded on the spot, the index at the end.
  static func longM4A(minutes: Int) throws -> Data {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
    defer { try? FileManager.default.removeItem(at: url) }
    let rate = 22_050.0
    do {
      let file = try AVAudioFile(
        forWriting: url,
        settings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
          AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant,
        ])
      let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate * 10))!
      buffer.frameLength = buffer.frameCapacity
      let samples = buffer.floatChannelData![0]
      for index in 0..<Int(buffer.frameLength) { samples[index] = Float.random(in: -0.3...0.3) }
      for _ in 0..<minutes * 6 { try file.write(from: buffer) }
    }
    return try Data(contentsOf: url)
  }

  private static func fixture(_ name: String) -> Data {
    try! Data(contentsOf: Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!)
  }
}

/// An `EpisodeFile` in its own folder that a test fills with parts of `data`. The folder goes with the last reference.
final class PartlyFilled: Sendable {
  let id: EpisodeID
  let data: Data
  let file: EpisodeFile
  private let info: RemoteInfo
  private let folder: URL

  /// With `begun: false` even the length is unknown until `begin()`.
  init(
    _ data: Data, mimeType: String? = "audio/mpeg", ranges: [Range<Int>] = [], begun: Bool = true, ops: FileOps = FileOps()
  ) throws {
    self.data = data
    id = EpisodeID(hashing: UUID().uuidString)
    folder = FileManager.default.temporaryDirectory.appending(path: "PartlyFilled-\(UUID().uuidString)")
    file = try EpisodeFile(directory: folder, id: id, ops: ops, flushDelay: 1)
    info = RemoteInfo(total: Int64(data.count), validator: "1", mimeType: mimeType, acceptsRanges: true)
    if begun { try begin() }
    for range in ranges { try fill(range) }
  }

  deinit { try? FileManager.default.removeItem(at: folder) }

  func begin() throws { try file.begin(info) }

  func fill(_ range: Range<Int>) throws {
    try file.write(data[range.clamped(to: 0..<data.count)], at: Int64(range.lowerBound), version: file.version)
  }

  func fillAll() throws { try fill(0..<data.count) }
}

/// Fills an episode at a steady speed from the first missing byte after `start` on, as a download over a slow line. An outage is
/// `stop()`; `run()` ends it.
@MainActor final class SlowFeed {
  private let episode: PartlyFilled
  private let start: Int
  private let bytesPerSecond: Double
  private var task: Task<Void, Never>?

  init(_ episode: PartlyFilled, from start: Int = 0, bytesPerSecond: Double) {
    self.episode = episode
    self.start = start
    self.bytesPerSecond = bytesPerSecond
  }

  /// The first missing byte.
  var edge: Int { start + Int(episode.file.ranges.contiguous(from: Int64(start))) }

  func run() {
    task?.cancel()
    task = Task { [self] in
      let (began, first) = (ContinuousClock.now, edge)
      while !Task.isCancelled, edge < episode.data.count {
        let due = first + Int((ContinuousClock.now - began) / .seconds(1) * bytesPerSecond)
        if due > edge { try? episode.fill(edge..<due) }
        try? await Task.sleep(for: .milliseconds(20))
      }
    }
  }

  func stop() {
    task?.cancel()
    task = nil
  }
}

/// Polls until the condition holds; `false` after `seconds`.
@MainActor func eventually(within seconds: Double = 10, _ condition: () throws -> Bool) async rethrows -> Bool {
  let end = ContinuousClock.now + .seconds(seconds)
  while ContinuousClock.now < end {
    if try condition() { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return try condition()
}
