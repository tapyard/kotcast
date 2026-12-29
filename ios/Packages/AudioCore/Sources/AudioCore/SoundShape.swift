import Foundation

/// What the player does to the sound before it leaves the app: the equalizer and the de-esser.
public struct SoundShape: Equatable, Sendable {
  /// The middle of each band, in hertz. The first takes everything below it too, the last everything above.
  public static let bands: [Double] = [60, 150, 400, 1000, 2500, 8000]
  /// In decibels, up and down.
  public static let limit = 12.0

  /// One for each band, in decibels.
  public var gains: [Double] {
    didSet { gains = Self.valid(gains) }
  }
  public var deesser: Deesser
  /// The voice higher or lower, in semitones, at the same speed: in halves, up to `pitchLimit` each way.
  public var pitch: Double {
    didSet { pitch = Self.valid(pitch: pitch) }
  }
  public static let pitchLimit = 3.0

  /// Softens «с», «ш», «ц».
  public enum Deesser: String, CaseIterable, Codable, Sendable {
    case off, light, medium, strong
  }

  /// Nothing is changed.
  public static let flat = SoundShape()

  public init(gains: [Double] = [], deesser: Deesser = .off, pitch: Double = 0) {
    self.gains = Self.valid(gains)
    self.deesser = deesser
    self.pitch = Self.valid(pitch: pitch)
  }

  public var isFlat: Bool { self == .flat }

  /// One number for each band, in halves of a decibel.
  private static func valid(_ gains: [Double]) -> [Double] {
    bands.indices.map { band in
      guard gains.indices.contains(band), gains[band].isFinite else { return 0 }
      return (min(max(gains[band], -limit), limit) * 2).rounded() / 2
    }
  }

  private static func valid(pitch: Double) -> Double {
    guard pitch.isFinite else { return 0 }
    return (min(max(pitch, -pitchLimit), pitchLimit) * 2).rounded() / 2
  }

  // MARK: - In one number

  /// The thread of the sound may not wait for a lock: it reads all of it as one atomic number, a byte for each band, one for the pitch and one
  /// for the de-esser.
  var packed: UInt64 {
    var number = UInt64(Deesser.allCases.firstIndex(of: deesser) ?? 0) << 56
    number |= UInt64(UInt8(bitPattern: Int8(pitch * 4))) << 48
    for (band, gain) in gains.enumerated() { number |= UInt64(UInt8(bitPattern: Int8(gain * 2))) << UInt64(band * 8) }
    return number
  }

  static func gain(_ band: Int, in packed: UInt64) -> Float { Float(Int8(truncatingIfNeeded: packed >> UInt64(band * 8))) / 2 }
  /// In semitones.
  static func pitch(in packed: UInt64) -> Float { Float(Int8(truncatingIfNeeded: packed >> 48)) / 4 }
  static func deesser(in packed: UInt64) -> Deesser {
    let index = Int(packed >> 56)
    return Deesser.allCases.indices.contains(index) ? Deesser.allCases[index] : .off
  }
}
