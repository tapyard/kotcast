/// «Эквалайзер»: the presets, under the names Apple gives them, in the order of the list. «Вручную» stands high, so that it is seen when a
/// slider has chosen it.
public enum Equalizer: String, CaseIterable, Codable, Sendable {
  case off
  /// «Вручную»: `AppSettings.equalizerGains`.
  case manual
  case spokenWord, bassBooster, bassReducer, trebleBooster, trebleReducer, loudness, smallSpeakers

  /// In decibels, one for each of `SoundShape.bands`; `nil`: the listener's own.
  public var gains: [Double]? {
    switch self {
    case .off: [0, 0, 0, 0, 0, 0]
    case .spokenWord: [-4, -1, 1, 3, 4, 1]
    case .bassBooster: [5, 3.5, 1.5, 0, 0, 0]
    case .bassReducer: [-5, -3.5, -1.5, 0, 0, 0]
    case .trebleBooster: [0, 0, 0, 1, 3, 5]
    case .trebleReducer: [0, 0, 0, -1, -3, -5]
    case .loudness: [5, 2, -1, 0, -1, 4]
    case .smallSpeakers: [5, 3.5, 1.5, 0, -1.5, -3.5]
    case .manual: nil
    }
  }
}
