import Foundation
import Testing

@testable import AudioCore

struct PitchShifterTests {
  private func tone(_ frequency: Double, seconds: Double = 2, rate: Double = 44_100) -> [Float] {
    (0..<Int(seconds * rate)).map { 0.3 * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
  }

  private func shifted(_ sound: [Float], _ semitones: Float, channels: Int = 1, piece: Int = 1024) -> [[Float]] {
    let shifter = PitchShifter(rate: 44_100, channels: channels, frames: 1024)!
    var all = Array(repeating: sound, count: channels).flatMap { $0 }
    let count = sound.count
    all.withUnsafeMutableBufferPointer { all in
      var place = 0
      while place < count {
        let part = min(piece, count - place)
        let starts = (0..<channels).map { all.baseAddress! + $0 * count + place }
        shifter.apply(semitones, to: starts, stride: 1, count: part)
        place += part
      }
    }
    return (0..<channels).map { Array(all[$0 * count..<($0 + 1) * count]) }
  }

  /// Of the second half, from the crossings of zero upward.
  private func frequency(_ sound: [Float], rate: Double = 44_100) -> Double {
    let half = Array(sound.suffix(sound.count / 2))
    let crossings = zip(half, half.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
    return Double(crossings) / (Double(half.count) / rate)
  }

  @Test func theVoiceGoesUpAndDownAtTheSameSpeed() {
    let sound = tone(300)
    for semitones: Float in [2, -3, 0.5] {
      let out = shifted(sound, semitones)[0]
      #expect(out.count == sound.count)
      let wanted = 300 * pow(2, Double(semitones) / 12)
      #expect(abs(frequency(out) - wanted) < wanted * 0.02, "\(semitones): \(frequency(out)) instead of \(wanted)")
    }
  }

  @Test func atZeroNothingIsTouched() {
    let sound = tone(300, seconds: 0.5)
    #expect(shifted(sound, 0)[0] == sound)
  }

  @Test func everyChannelIsShifted() {
    let out = shifted(tone(440), 1, channels: 2, piece: 512)
    let wanted = 440 * pow(2, 1.0 / 12)
    for channel in out { #expect(abs(frequency(channel) - wanted) < wanted * 0.02) }
  }

  @Test func thePitchFitsIntoTheNumberOfTheSound() {
    let shape = SoundShape(gains: [1, 2, 3, 4, 5, 6], deesser: .strong, pitch: -2.3)
    #expect(shape.pitch == -2.5)
    #expect(SoundShape.pitch(in: shape.packed) == -2.5)
    #expect(SoundShape.deesser(in: shape.packed) == .strong)
    #expect(SoundShape.gain(5, in: shape.packed) == 6)
    #expect(SoundShape(pitch: 9).pitch == 3)
    #expect(!SoundShape(pitch: 0.5).isFlat)
  }
}
