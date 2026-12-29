import Foundation

/// The equalizer, the de-esser and a limiter, over the samples of the player. It works on the thread of the sound: no lock, no memory, no waiting.
///
/// It adds no delay. What it needs to know of the future it takes from the rest of the piece it was given.
final class SoundFilter {
  /// Frames for which one amount is worked out; between two of them it goes in a straight line.
  private static let step = 64
  /// Of the equalizer, in decibels for each step: 12 dB take 60 ms, and nothing clicks.
  private static let ramp: Float = 0.25
  /// The loudest sample that leaves: a little below full, for what becomes of it between the samples.
  static let ceiling: Float = 0.97

  /// A filter of the second order that stays calm while its amount changes (Andrew Simper, "Solving the continuous SVF equations").
  private struct Band {
    var gain: Float = 0
    var a1: Float = 0, a2: Float = 0, a3: Float = 0
    var m0: Float = 1, m1: Float = 0, m2: Float = 0
  }

  private struct Memory {
    var first: Float = 0, second: Float = 0
  }

  /// How much louder than the voice as a whole hissing may be, how much of what is over that goes, and how far down it goes at most, in decibels.
  private struct Hiss {
    var over: Float
    var share: Float
    var most: Float
  }

  private let rate: Float
  private let channels: Int
  private let frames: Int
  private let count = SoundShape.bands.count
  private let bands: UnsafeMutablePointer<Band>
  /// For each channel one for each band, and one for the de-esser.
  private let memories: UnsafeMutablePointer<Memory>
  /// Half of what the loudest band gains is taken from everything, in decibels: the whole stays about as loud as it was, and the limiter
  /// has little to do.
  private var trim: Float = 0
  /// Of the piece at hand: what hisses in it, for each channel.
  private let hissing: UnsafeMutablePointer<Float>
  private let amounts: UnsafeMutablePointer<Float>
  /// The de-esser listens here; a wide band.
  private var ear = Band()
  /// 1: nothing is turned down.
  private var softness: Float = 0
  /// Mean squares of the last few milliseconds: of all, and of the high part.
  private var now: (whole: Float, high: Float) = (0, 0)
  /// The mean square of the voice, over seconds.
  private var voice: Float = SoundFilter.usualVoice
  /// For so many steps the voice has been measured. In the first second it is learned quickly.
  private var learned: Float = 0
  private var loudness: Float = 1
  /// The deepest the de-esser went in the last call of `apply`, in decibels: 0 or less. For the meter of the settings.
  private(set) var deepest: Float = 0

  private static let usualVoice: Float = 0.005  // −23 dB
  /// In decibels: with less than this of the whole up there it is no hissing.
  private static let highShare: Float = -10
  private static let ear = (frequency: Float(6800), width: Float(0.6))

  init(rate: Double, channels: Int, frames: Int) {
    self.rate = Float(rate)
    self.channels = max(channels, 1)
    self.frames = max(frames, 1)
    bands = .allocate(capacity: count)
    memories = .allocate(capacity: self.channels * (count + 1))
    hissing = .allocate(capacity: self.channels * self.frames)
    amounts = .allocate(capacity: self.frames / Self.step + 2)
    bands.initialize(repeating: Band(), count: count)
    memories.initialize(repeating: Memory(), count: self.channels * (count + 1))
    hissing.initialize(repeating: 0, count: self.channels * self.frames)
    amounts.initialize(repeating: 0, count: self.frames / Self.step + 2)
    if Self.ear.frequency < 0.4 * self.rate { ear = Self.peak(at: Self.ear.frequency, Self.ear.width, self.rate) }
  }

  deinit {
    bands.deallocate()
    memories.deallocate()
    hissing.deallocate()
    amounts.deallocate()
  }

  /// The sound goes on elsewhere: what is remembered of the place before is of no use.
  func forget() {
    for index in 0..<channels * (count + 1) { memories[index] = Memory() }
    softness = 0
    now = (0, 0)
    loudness = 1
  }

  /// - Parameters:
  ///   - samples: the first one of each channel; `stride` from one to the next.
  ///   - wanted: `SoundShape.packed`
  func apply(_ wanted: UInt64, to samples: UnsafePointer<UnsafeMutablePointer<Float>>, stride: Int, count total: Int) {
    var start = 0
    deepest = 0
    // More than was announced comes in parts.
    while start < total {
      let part = min(total - start, frames)
      pass(wanted, samples, stride, start, part)
      start += part
    }
  }

  private func pass(_ wanted: UInt64, _ samples: UnsafePointer<UnsafeMutablePointer<Float>>, _ stride: Int, _ start: Int, _ total: Int) {
    var top: Float = 0
    var isShaped = trim != 0
    for band in 0..<count {
      let gain = SoundShape.gain(band, in: wanted)
      top = max(top, gain)
      if bands[band].gain != 0 || gain != 0 { isShaped = true }
    }
    let deesser = SoundShape.deesser(in: wanted)
    let hears = ear.a1 != 0 && (deesser != .off || softness < -0.01)
    guard isShaped || hears || loudness < 0.9999 else { return }

    if isShaped {
      var place = 0
      while place < total {
        let length = min(Self.step, total - place)
        for band in 0..<count {
          let frequency = Float(SoundShape.bands[band])
          let (now, gain) = (bands[band], SoundShape.gain(band, in: wanted))
          // Higher than this sound can be.
          guard now.gain != 0 || gain != 0, frequency < 0.45 * rate else { continue }
          let isMoving = now.gain != gain
          if isMoving { bands[band] = self.band(band, Self.nearer(now.gain, to: gain)) }
          for channel in 0..<channels {
            let own = samples[channel] + (start + place) * stride
            let memory = memories + channel * (count + 1) + band
            if isMoving {
              if now.gain == 0 { memory.pointee = Memory() }
              Self.filter(now.gain == 0 ? self.band(band, 0) : now, to: bands[band], &memory.pointee, own, stride, length)
            } else {
              Self.filter(now, &memory.pointee, own, stride, length)
            }
          }
        }
        let before = trim
        trim = Self.nearer(trim, to: -top / 2)
        if before != 0 || trim != 0 {
          let (first, last) = (pow(10, before / 20), pow(10, trim / 20))
          Self.scale(samples, channels, stride, start + place, length, from: first, to: last)
        }
        place += length
      }
    }
    if hears { soften(deesser, samples, stride, start, total) }
    limit(samples, stride, start, total)
    heal(samples, stride, start, total)
  }

  // MARK: - Equalizer

  /// With a gain of 0 it changes nothing, but its memory fills.
  private func band(_ number: Int, _ gain: Float) -> Band {
    let level = pow(10, gain / 40)
    var band = Band(gain: gain)
    let slope = tan(Float.pi * Float(SoundShape.bands[number]) / rate)
    let g: Float, k: Float
    switch number {
    case 0:
      (g, k) = (slope / level.squareRoot(), 1.4)
      (band.m0, band.m1, band.m2) = (1, k * (level - 1), level * level - 1)
    case count - 1:
      (g, k) = (slope * level.squareRoot(), 1.4)
      (band.m0, band.m1, band.m2) = (level * level, k * (1 - level) * level, 1 - level * level)
    default:
      (g, k) = (slope, 1 / (0.9 * level))
      (band.m0, band.m1, band.m2) = (1, k * (level * level - 1), 0)
    }
    band.a1 = 1 / (1 + g * (g + k))
    band.a2 = g * band.a1
    band.a3 = g * band.a2
    return band
  }

  private static func nearer(_ now: Float, to wanted: Float) -> Float {
    now < wanted ? min(now + ramp, wanted) : max(now - ramp, wanted)
  }

  private static func scale(
    _ samples: UnsafePointer<UnsafeMutablePointer<Float>>, _ channels: Int, _ stride: Int, _ start: Int, _ count: Int, from first: Float,
    to last: Float
  ) {
    let slope = (last - first) / Float(count)
    for channel in 0..<channels {
      let own = samples[channel] + start * stride
      var amount = first
      for index in 0..<count {
        amount += slope
        own[index * stride] *= amount
      }
    }
  }

  private static func filter(_ band: Band, _ memory: inout Memory, _ samples: UnsafeMutablePointer<Float>, _ stride: Int, _ count: Int) {
    var (first, second) = (memory.first, memory.second)
    for index in 0..<count {
      let sample = samples[index * stride]
      let rest = sample - second
      let middle = band.a1 * first + band.a2 * rest
      let low = second + band.a2 * first + band.a3 * rest
      first = 2 * middle - first
      second = 2 * low - second
      samples[index * stride] = band.m0 * sample + band.m1 * middle + band.m2 * low
    }
    (memory.first, memory.second) = (first, second)
  }

  /// From one amount to another, a little with every sample: in one go it would crackle.
  private static func filter(
    _ old: Band, to new: Band, _ memory: inout Memory, _ samples: UnsafeMutablePointer<Float>, _ stride: Int, _ count: Int
  ) {
    var band = old
    let part = 1 / Float(count)
    let (a1, a2, a3) = ((new.a1 - old.a1) * part, (new.a2 - old.a2) * part, (new.a3 - old.a3) * part)
    let (m0, m1, m2) = ((new.m0 - old.m0) * part, (new.m1 - old.m1) * part, (new.m2 - old.m2) * part)
    for index in 0..<count {
      band.a1 += a1
      band.a2 += a2
      band.a3 += a3
      band.m0 += m0
      band.m1 += m1
      band.m2 += m2
      filter(band, &memory, samples + index * stride, stride, 1)
    }
  }

  // MARK: - De-esser

  /// Lets through what is around this frequency, there as loud as it was and at the same time: taken away from the sound it leaves a dip.
  private static func peak(at frequency: Float, _ width: Float, _ rate: Float) -> Band {
    let (g, k) = (tan(Float.pi * frequency / rate), 1 / width)
    var band = Band()
    band.a1 = 1 / (1 + g * (g + k))
    band.a2 = g * band.a1
    band.a3 = g * band.a2
    (band.m0, band.m1, band.m2) = (0, k, 0)
    return band
  }

  private static func hiss(_ deesser: SoundShape.Deesser) -> Hiss {
    switch deesser {
    case .off: Hiss(over: 0, share: 0, most: 0)
    case .light: Hiss(over: -17, share: 0.6, most: 6)
    case .medium: Hiss(over: -20, share: 0.8, most: 10)
    case .strong: Hiss(over: -24, share: 1, most: 16)
    }
  }

  /// «С» is almost nothing but high, a vowel almost nothing of it: only where the high part is a good share of the sound is it turned down.
  /// How loud it may be is measured against the voice of the last seconds, so that quiet and loud episodes come out alike.
  private func soften(
    _ deesser: SoundShape.Deesser, _ samples: UnsafePointer<UnsafeMutablePointer<Float>>, _ stride: Int, _ start: Int, _ total: Int
  ) {
    let hiss = Self.hiss(deesser)
    let steps = (total + Self.step - 1) / Self.step
    for channel in 0..<channels {
      let (own, part) = (samples[channel] + start * stride, hissing + channel * frames)
      for index in 0..<total { part[index] = own[index * stride] }
      Self.filter(ear, &memories[channel * (count + 1) + count], part, 1, total)
    }
    let second = rate / Float(Self.step)
    let (rise, fall, back) = (1 - exp(-1 / (0.3 * second)), 1 - exp(-1 / (4 * second)), exp(-1 / (0.045 * second)))
    let quick = 1 - exp(-1 / (0.004 * second))
    var last = softness
    for step in 0..<steps {
      let (from, to) = (step * Self.step, min((step + 1) * Self.step, total))
      var (whole, high): (Float, Float) = (0, 0)
      for channel in 0..<channels {
        let (own, part) = (samples[channel] + start * stride, hissing + channel * frames)
        for index in from..<to {
          whole += own[index * stride] * own[index * stride]
          high += part[index] * part[index]
        }
      }
      let size = Float((to - from) * channels)
      (whole, high) = (whole / size, high / size)
      if whole > 1e-6 {
        voice += (whole - voice) * (whole > voice || learned < second ? rise : fall)
        learned += 1
      }
      now.whole += (whole - now.whole) * quick
      now.high += (high - now.high) * quick
      let loud = 10 * log10(max(now.high, 1e-12) / max(voice, 1e-9)) - hiss.over
      let own = 10 * log10(max(now.high, 1e-12) / max(now.whole, 1e-12)) - Self.highShare
      last = min(last * back, -min(max(min(loud * hiss.share, own * 2), 0), hiss.most))
      amounts[step] = last
      deepest = min(deepest, last)
    }
    // Down before it hisses: each step already goes to what the next one needs.
    var before = softness
    for step in 0..<steps {
      let after = step + 1 < steps ? min(amounts[step], amounts[step + 1]) : amounts[step]
      let (from, to) = (step * Self.step, min((step + 1) * Self.step, total))
      let (first, second) = (1 - pow(10, before / 20), 1 - pow(10, after / 20))
      let slope = (second - first) / Float(to - from)
      if first != 0 || second != 0 {
        for channel in 0..<channels {
          let (own, part) = (samples[channel] + start * stride, hissing + channel * frames)
          var amount = first
          for index in from..<to {
            amount += slope
            own[index * stride] -= amount * part[index]
          }
        }
      }
      before = after
    }
    softness = before > -0.01 && deesser == .off ? 0 : before
  }

  // MARK: - Limiter

  /// Louder bands may go over what a sample can hold; that would crackle.
  private func limit(_ samples: UnsafePointer<UnsafeMutablePointer<Float>>, _ stride: Int, _ start: Int, _ total: Int) {
    let steps = (total + Self.step - 1) / Self.step
    var isLoud = loudness < 0.9999
    for step in 0..<steps {
      var top: Float = 0
      for channel in 0..<channels {
        let own = samples[channel] + start * stride
        for index in step * Self.step..<min((step + 1) * Self.step, total) { top = max(top, abs(own[index * stride])) }
      }
      amounts[step] = top > Self.ceiling ? Self.ceiling / top : 1
      if top > Self.ceiling { isLoud = true }
    }
    guard isLoud else { return loudness = 1 }
    let back = 1 - exp(-Float(Self.step) / (0.12 * rate))
    var before = min(loudness, amounts[0])
    for step in 0..<steps {
      let next = step + 1 < steps ? amounts[step + 1] : 1
      let after = min(amounts[step], next, before + (1 - before) * back)
      let (from, to) = (step * Self.step, min((step + 1) * Self.step, total))
      Self.scale(samples, channels, stride, start + from, to - from, from: before, to: after)
      before = after
    }
    loudness = before
  }

  /// One broken sample would stay in the memory for good, and everything after it would be silence.
  private func heal(_ samples: UnsafePointer<UnsafeMutablePointer<Float>>, _ stride: Int, _ start: Int, _ total: Int) {
    var isWhole = voice.isFinite && loudness.isFinite && softness.isFinite
    for index in 0..<channels * (count + 1) where !(memories[index].first.isFinite && memories[index].second.isFinite) { isWhole = false }
    guard !isWhole else { return }
    forget()
    (voice, learned) = (Self.usualVoice, 0)
    for channel in 0..<channels {
      for index in start..<start + total where !samples[channel][index * stride].isFinite { samples[channel][index * stride] = 0 }
    }
  }
}
