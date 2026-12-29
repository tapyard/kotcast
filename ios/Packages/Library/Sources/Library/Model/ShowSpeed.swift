import Foundation

/// The speed and the pitch of the voice kept for one show: its episodes play so, whatever the common ones are.
public struct ShowSpeed: Equatable, Sendable {
  public var rate: Double
  /// In semitones, see `SoundShape.pitch`.
  public var pitch: Double

  public init(rate: Double, pitch: Double = 0) {
    self.rate = rate
    self.pitch = pitch
  }
}

/// A show in «Скорость подкастов».
public struct SpeedShow: Identifiable, Equatable, Sendable {
  public var id: ShowID
  public var title: String
  public var artworkURL: URL?
  /// `nil`: the listener only said «Больше не спрашивать».
  public var speed: ShowSpeed?
}
