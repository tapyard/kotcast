import Foundation
import Testing

@testable import AudioCore

struct SoundFilterTests {
  /// Channels one after the other in the memory, or their samples in turn.
  private func filtered(
    _ sound: [Float], _ shape: SoundShape, rate: Double = 44_100, channels: Int = 1, interleaved: Bool = false, piece: Int = 1024,
    filter: SoundFilter? = nil
  ) -> [Float] {
    let filter = filter ?? SoundFilter(rate: rate, channels: channels, frames: 1024)
    let count = sound.count
    var all = interleaved ? sound.flatMap { Array(repeating: $0, count: channels) } : Array(repeating: sound, count: channels).flatMap { $0 }
    all.withUnsafeMutableBufferPointer { all in
      let base = all.baseAddress!
      var place = 0
      while place < count {
        let part = min(piece, count - place)
        let starts = (0..<channels).map { interleaved ? base + place * channels + $0 : base + $0 * count + place }
        filter.apply(shape.packed, to: starts, stride: interleaved ? channels : 1, count: part)
        place += part
      }
    }
    return interleaved ? stride(from: channels - 1, to: all.count, by: channels).map { all[$0] } : Array(all.suffix(count))
  }

  private func tone(_ frequency: Double, _ level: Float = 0.1, seconds: Double = 1, rate: Double = 44_100) -> [Float] {
    (0..<Int(seconds * rate)).map { level * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
  }

  /// In decibels, of the second half: by then everything has settled.
  private func change(_ before: [Float], _ after: [Float]) -> Double {
    func power(_ sound: [Float]) -> Double { sound.suffix(sound.count / 2).reduce(0) { $0 + Double($1 * $1) } }
    return 10 * log10(power(after) / power(before))
  }

  /// The same at every start, unlike `random`.
  private func noise(_ level: Float, seconds: Double, rate: Double = 44_100) -> [Float] {
    var seed: UInt64 = 1
    return (0..<Int(seconds * rate)).map { _ in
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return level * (Float(seed >> 40) / Float(1 << 23) - 1)
    }
  }

  // MARK: - Shape

  @Test func theShapeFitsIntoOneNumber() {
    #expect(SoundShape.flat.packed == 0)
    let shape = SoundShape(gains: [-12, -0.5, 0, 0.5, 7.3, 40], deesser: .strong)
    #expect(shape.gains == [-12, -0.5, 0, 0.5, 7.5, 12])
    #expect(SoundShape.bands.indices.map { SoundShape.gain($0, in: shape.packed) } == [-12, -0.5, 0, 0.5, 7.5, 12])
    for deesser in SoundShape.Deesser.allCases { #expect(SoundShape.deesser(in: SoundShape(deesser: deesser).packed) == deesser) }
    #expect(SoundShape(gains: [1, .nan]).gains == [1, 0, 0, 0, 0, 0])
    #expect(SoundShape(gains: Array(repeating: 1, count: 9)).gains.count == SoundShape.bands.count)
  }

  // MARK: - Equalizer

  @Test func withoutAnEqualizerNoSampleIsTouched() {
    let sound = noise(1, seconds: 0.5)
    #expect(filtered(sound, .flat, channels: 2) == sound)
    // Also after it was on: once it has faded away.
    let filter = SoundFilter(rate: 44_100, channels: 1, frames: 1024)
    _ = filtered(sound, SoundShape(gains: [12, -12, 6, 6, 6, 6], deesser: .strong), filter: filter)
    _ = filtered(tone(500, seconds: 3), .flat, filter: filter)
    #expect(filtered(sound, .flat, filter: filter) == sound)
  }

  @Test(arguments: [22_050, 44_100, 48_000] as [Double], [-12, -6, 6, 12] as [Double])
  func eachBandDoesWhatItSays(rate: Double, gain: Double) {
    for (band, frequency) in SoundShape.bands.enumerated() {
      var gains = Array(repeating: 0.0, count: SoundShape.bands.count)
      gains[band] = gain
      // The outer ones reach their full height beyond their middle.
      let place = band == 0 ? 20 : band == gains.count - 1 ? min(16_000, rate * 0.45) : frequency
      let sound = tone(place, 0.02, rate: rate)
      let changed = change(sound, filtered(sound, SoundShape(gains: gains), rate: rate))
      // The whole is taken back by half of what the loudest band gains.
      #expect(abs(changed - (gain - max(gain, 0) / 2)) < 1, "\(frequency) Hz: \(changed) dB")
      let far = tone(band < 3 ? 6000 : 60, 0.02, rate: rate)
      let other = change(far, filtered(far, SoundShape(gains: gains), rate: rate))
      #expect(abs(other + max(gain, 0) / 2) < 1.5, "\(frequency) Hz at the other end: \(other) dB")
    }
  }

  /// Podcasts of 16 kHz end at 8: what is higher than the sound can be is left out.
  @Test(arguments: [8000, 11_025, 16_000] as [Double]) func aLowRateIsNoTrouble(rate: Double) {
    let sound = noise(0.3, seconds: 1, rate: rate)
    let shaped = filtered(sound, SoundShape(gains: Array(repeating: 12, count: 6), deesser: .strong), rate: rate)
    #expect(shaped.allSatisfy { $0.isFinite && abs($0) <= 1 })
    #expect(change(sound, shaped) > 0)
  }

  @Test func nothingGoesOverTheTop() {
    for sound in [noise(1, seconds: 2), tone(60, 1), tone(1000, 1), tone(200, 0.02) + tone(200, 1) + tone(200, 0.02)] {
      let shaped = filtered(sound, SoundShape(gains: Array(repeating: 12, count: 6)))
      let top = shaped.map(abs).max() ?? 0
      #expect(top <= SoundFilter.ceiling + 0.001 && top > 0.9, "\(top)")
    }
  }

  /// A change while it plays goes in small steps: no jump from one sample to the next that the tone itself does not have.
  @Test func aChangeDoesNotClick() {
    let filter = SoundFilter(rate: 44_100, channels: 1, frames: 1024)
    var out = filtered(tone(150, 0.1, seconds: 0.5), .flat, filter: filter)
    let sound = tone(150, 0.1, seconds: 3)
    let shapes = [SoundShape(gains: [0, 12, 0, 0, 0, 0]), .flat, SoundShape(gains: [-12, -12, -12, -12, -12, -12], deesser: .medium), .flat]
    for (index, shape) in shapes.enumerated() {
      let piece = 147 * 150  // whole waves
      out += filtered(Array(sound[index * piece..<(index + 1) * piece]), shape, filter: filter)
    }
    let steps = zip(out, out.dropFirst()).map { abs($1 - $0) }
    // The steepest place of the tone at its loudest, half of 12 dB up.
    let steepest = steps.max() ?? 1
    #expect(steepest < 0.1 * 2 * 2 * .pi * 150 / 44_100 * 1.1, "\(steepest)")
  }

  @Test func theFormOfThePiecesDoesNotMatter() {
    let sound = noise(0.2, seconds: 1)
    let shape = SoundShape(gains: [-4, -1, 1, 3, 4, 1])
    let whole = filtered(sound, shape)
    #expect(filtered(sound, shape, channels: 2, interleaved: true) == whole)
    #expect(filtered(sound, shape, channels: 6) == whole)
    // More at once than was announced.
    #expect(filtered(sound, shape, piece: 4096) == whole)
    for (one, other) in zip(whole.suffix(20_000), filtered(sound, shape, piece: 471).suffix(20_000)) { #expect(abs(one - other) < 0.001) }
  }

  @Test func aBrokenSampleDoesNotSilenceTheRest() {
    var sound = tone(1000, 0.2, seconds: 2)
    sound[10_000] = .nan
    sound[30_000] = .infinity
    let shaped = filtered(sound, SoundShape(gains: [6, 6, 6, 6, 6, 6], deesser: .medium))
    let top = shaped.suffix(20_000).map { abs($0) }.max() ?? 0
    #expect(shaped.allSatisfy { $0.isFinite })
    #expect(top > 0.2)
  }

  // MARK: - De-esser

  /// A voice of low tones, and in the middle of it for a tenth of a second noise as in «с».
  private func hissing(_ level: Float) -> (sound: [Float], hiss: Range<Int>) {
    let rate = 44_100
    var sound = [Float](repeating: 0, count: 3 * rate)
    for number in 1...12 { for (index, sample) in tone(Double(number) * 130, level / Float(number), seconds: 3).enumerated() { sound[index] += sample } }
    let hiss = 2 * rate..<2 * rate + rate / 10
    // Between 5 and 9 kHz, as most «с» are.
    let parts = (0..<40).map { tone(5000 + Double($0) * 101.3, level / 10, seconds: 0.1) }
    for index in hiss { sound[index] = parts.reduce(0) { $0 + $1[index - hiss.lowerBound] } }
    return (sound, hiss)
  }

  private func level(_ sound: [Float], _ range: Range<Int>) -> Double {
    10 * log10(sound[range].reduce(0) { $0 + Double($1 * $1) } / Double(range.count))
  }

  @Test(arguments: [0.02, 0.3] as [Float]) func hissingGetsSofterAndTheVoiceStays(loudness: Float) {
    let (sound, hiss) = hissing(loudness)
    let middle = hiss.lowerBound + 500..<hiss.upperBound - 500
    let voice = 60_000..<80_000
    var last = 0.0
    for deesser in [SoundShape.Deesser.light, .medium, .strong] {
      let soft = filtered(sound, SoundShape(deesser: deesser))
      let change = level(soft, middle) - level(sound, middle)
      #expect(change < last - 0.8, "\(deesser): \(change) dB")
      #expect(abs(level(soft, voice) - level(sound, voice)) < 0.1)
      last = change
    }
    #expect(last < -5, "\(last) dB")
    #expect(last > -16)
  }

  /// What the meter of the settings shows: deep in «с», nothing in the voice, nothing at all when off.
  @Test func itTellsHowDeepItWent() {
    let (sound, hiss) = hissing(0.3)
    func deepest(_ deesser: SoundShape.Deesser) -> (voice: Float, hiss: Float) {
      let filter = SoundFilter(rate: 44_100, channels: 1, frames: 1024)
      var found: (voice: Float, hiss: Float) = (0, 0)
      for start in stride(from: 0, to: sound.count, by: 1024) {
        let piece = start..<min(start + 1024, sound.count)
        _ = filtered(Array(sound[piece]), SoundShape(deesser: deesser), filter: filter)
        if piece.overlaps(hiss) { found.hiss = min(found.hiss, filter.deepest) }
        if piece.lowerBound >= 44_100, piece.upperBound <= hiss.lowerBound - 4410 { found.voice = min(found.voice, filter.deepest) }
      }
      return found
    }
    #expect(deepest(.off) == (0, 0))
    let strong = deepest(.strong)
    #expect(strong.hiss < -5 && strong.hiss >= -16, "\(strong.hiss) dB")
    #expect(strong.voice > -1, "\(strong.voice) dB")
  }

  @Test func theDeepestIsKeptUntilTaken() {
    let control = SoundControl()
    #expect(control.takeSoftening() == 0)
    for decibels: Float in [3, 9.5, 2, -4, .nan, 0] { control.softened(by: decibels) }
    #expect(control.takeSoftening() == 9.5)
    #expect(control.takeSoftening() == 0)
  }

  @Test func aSeekForgetsThePlaceBefore() {
    let filter = SoundFilter(rate: 44_100, channels: 1, frames: 1024)
    let shape = SoundShape(gains: [12, 12, 0, 0, 0, 0])
    _ = filtered(tone(40, 0.5, seconds: 0.5) + [0.5], shape, filter: filter)
    filter.forget()
    #expect(filtered([Float](repeating: 0, count: 2000), shape, filter: filter).allSatisfy { $0 == 0 })
  }
}
