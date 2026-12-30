import AudioCore
import Foundation

/// Everything the app must know again after a restart, besides shows, listening and the queue.
public struct AppSettings: Equatable, Sendable {
  /// `Theme.rawValue`; `nil`: the standard one of this system.
  public var theme: String?
  /// `Appearance.rawValue`; `nil`: as the phone has it.
  public var appearance: String?
  /// `Accent.rawValue`; `nil`: that of the theme.
  public var accent: String?
  public var rate: Double = 1
  /// «Высота голоса», in semitones, see `SoundShape.pitch`.
  public var pitch: Double = 0
  public var equalizer = Equalizer.off
  /// The listener's own, for `Equalizer.manual`; empty before the first ones.
  public var equalizerGains: [Double] = []
  public var deesser = SoundShape.Deesser.off
  /// Of the buttons «назад» and «вперёд».
  public var skipSteps = SkipSteps.standard
  public var endRule = EndRule.queue
  /// For the open episode only.
  public var onceRule: EndRule?
  public var usesMobileData = true
  /// «Офлайн-режим»: nothing goes over any network.
  public var isOffline = false
  /// «Автозагрузка»: new episodes load by themselves at all.
  public var loadsNew = true
  /// For new episodes that load by themselves.
  public var loadsNewOverMobileData = false
  public var audioLimit = AudioLimit.gb5
  /// «Все загруженные выпуски» are transcribed by themselves, not only the new ones of some shows.
  public var transcribesAll = false
  /// «Только на зарядке»
  public var transcribesOnCharger = true
  /// Without the password.
  public var proxy: ProxySettings?
  /// Audiobookshelf; without the key.
  public var server: ServerSettings?
  /// Of its libraries, by their ids; one that is missing has the first order.
  public var serverOrders: [String: ServerOrder] = [:]
  public var lastEpisode: EpisodeID?
  public var lastRefresh: Date?
  public var sleepBookmark: SleepBookmark?
  /// «Новое» shows «Календарь» and not «Список».
  public var showsCalendar = false
  /// Of the directory of Apple, as `RU`; `nil`: that of the phone.
  public var country: String?
  /// Those chosen before, the last one first.
  public var recentCountries: [String] = []

  /// The first launch was gone through, or left.
  public var isWelcomed = false

  public init() {}

  /// What the player does to the sound.
  public var sound: SoundShape { SoundShape(gains: equalizer.gains ?? equalizerGains, deesser: deesser, pitch: pitch) }
}

/// «Лимит кэша»
public enum AudioLimit: Equatable, Sendable {
  case gigabytes(Int)
  case none

  public static let gb5 = gigabytes(5), gb10 = gigabytes(10), gb15 = gigabytes(15)
  /// Those that are offered; any other size is «Свой размер».
  public static let presets = [gb5, gb10, gb15]
  /// «Свой размер», in gigabytes. One of them is for the player, see `StorageKeeper.keptForPlayer`.
  public static let allowed = 1...2000

  public var bytes: Int64? {
    switch self {
    case .gigabytes(let count): Int64(count) * 1_000_000_000
    case .none: nil
    }
  }

  /// `gb20`, `none`: in the database and in the file `.kotcast`.
  public var name: String {
    switch self {
    case .gigabytes(let count): "gb\(count)"
    case .none: "none"
    }
  }

  public init?(named name: String?) {
    guard let name else { return nil }
    if name == "none" {
      self = .none
    } else if name.hasPrefix("gb"), let count = Int(name.dropFirst(2)), Self.allowed.contains(count) {
      self = .gigabytes(count)
    } else {
      return nil
    }
  }
}

extension AudioLimit: Codable {
  public init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer()
    // Up to build 6 it was the number of one of four choices.
    let choices = [Self.gb5, .gb10, .gb15, .none]
    if let old = try? value.decode(Int.self), choices.indices.contains(old) {
      self = choices[old]
    } else if let limit = Self(named: try? value.decode(String.self)) {
      self = limit
    } else {
      throw DecodingError.dataCorruptedError(in: value, debugDescription: "not a limit")
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    try value.encode(name)
  }
}

/// Where the sleep timer was switched on.
public struct SleepBookmark: Codable, Equatable, Sendable {
  public var episode: EpisodeID
  public var position: TimeInterval

  public init(episode: EpisodeID, position: TimeInterval) {
    self.episode = episode
    self.position = position
  }
}
