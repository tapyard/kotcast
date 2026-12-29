import Foundation

/// What is on the phone of an episode. The words are those of the table in section 9 of the spec.
public enum DownloadState: Equatable, Sendable {
  case none
  case downloaded
  /// Loading now; the share that is already here.
  case loading(Double)
  /// A part is here and nothing is being loaded.
  case partial(Double)
  /// The sound is needed and there is no network.
  case waitingForNetwork(Double)
  /// The sound is needed and the mobile network is switched off in the settings.
  case waitingForWiFi(Double)

  enum Mark: Equatable { case none, loaded, ring(Double) }

  var mark: Mark {
    switch self {
    case .none: .none
    case .downloaded: .loaded
    case .loading(let share), .partial(let share), .waitingForNetwork(let share), .waitingForWiFi(let share):
      .ring(share)
    }
  }

  /// Replaces the date and the length in a list.
  var waiting: String? {
    switch self {
    case .waitingForNetwork: String(localized: "Ожидание сети", bundle: .module)
    case .waitingForWiFi: String(localized: "Ожидание Wi-Fi", bundle: .module)
    default: nil
    }
  }

  /// VoiceOver for the mark in a list.
  var label: String? {
    switch self {
    case .none: nil
    case .downloaded: String(localized: "Загружено", bundle: .module)
    case .loading(let share): String(localized: "Загрузка \(Format.percent(share))", bundle: .module)
    case .partial(let share): String(localized: "Загружено \(Format.percent(share))", bundle: .module)
    case .waitingForNetwork, .waitingForWiFi: waiting
    }
  }

  /// The words in the player and on the page of an episode, `nil` when there is nothing to say.
  public var text: String? {
    switch self {
    case .loading(let share): String(localized: "Загрузка · \(Format.percent(share))", bundle: .module)
    default: label
    }
  }
}
