import Accelerate

/// Cuts the sound where nobody speaks.
enum SpeechCutter {
  /// The window of Whisper is 30 s; a little stays free, for a last word that ends late.
  static let longest = 29 * SpeechAudio.rate
  static let shortest = 18 * SpeechAudio.rate
  private static let frame = SpeechAudio.rate / 50

  /// How many of these samples make the next piece: up to the middle of the quietest 0.3 s between `shortest` and `longest`.
  /// All of them when they are no more than `longest`, which happens only at the end.
  static func cut(_ samples: [Float]) -> Int {
    guard samples.count > longest else { return samples.count }
    let levels = levels(samples, from: shortest, to: longest)
    let width = 15
    guard levels.count > width else { return longest }
    var sum = levels[..<width].reduce(0, +)
    var best = (sum: sum, at: 0)
    for index in width..<levels.count {
      sum += levels[index] - levels[index - width]
      // The later of two equal ones: longer pieces cost less.
      if sum <= best.sum { best = (sum, index - width + 1) }
    }
    return shortest + (best.at + width / 2) * frame
  }

  /// Nothing louder than a whisper for the whole piece: Whisper makes words up there.
  static func isSilent(_ samples: [Float]) -> Bool {
    levels(samples, from: 0, to: samples.count).allSatisfy { $0 < 0.002 }
  }

  private static func levels(_ samples: [Float], from: Int, to: Int) -> [Float] {
    samples.withUnsafeBufferPointer { all in
      stride(from: from, to: to - frame + 1, by: frame).map { start in
        var level: Float = 0
        vDSP_rmsqv(all.baseAddress! + start, 1, &level, vDSP_Length(frame))
        return level
      }
    }
  }
}
