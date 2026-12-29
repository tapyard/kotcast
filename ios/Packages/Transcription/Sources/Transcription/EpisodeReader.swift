import AudioCore
import Foundation

/// Reads the audio of an episode piece by piece, on a thread of its own: decoding is work, and the disk may be slow.
actor EpisodeReader {
  struct Piece: Sendable {
    var start: TimeInterval
    var end: TimeInterval
    var samples: [Float]
    var isSilent: Bool
  }

  let duration: TimeInterval
  private let audio: SpeechAudio
  private var rest: [Float] = []
  private var place: TimeInterval

  init(url: URL, mimeType: String?, from place: TimeInterval) throws {
    audio = try SpeechAudio(url: url, mimeType: mimeType)
    duration = audio.duration
    self.place = place
    if place > 0 { try audio.seek(to: place) }
  }

  /// `nil` at the end.
  func next() throws -> Piece? {
    rest += try audio.read(SpeechCutter.longest + 1 - rest.count)
    guard !rest.isEmpty else { return nil }
    let count = SpeechCutter.cut(rest)
    let samples = Array(rest[..<count])
    rest.removeFirst(count)
    let start = place
    place += Double(count) / Double(SpeechAudio.rate)
    return Piece(start: start, end: place, samples: samples, isSilent: SpeechCutter.isSilent(samples))
  }
}
