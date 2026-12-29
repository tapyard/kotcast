import Foundation
import Library
import WhisperKit

/// A language of Whisper.
public struct SpeechLanguage: Identifiable, Hashable, Sendable {
  /// As Whisper calls it: «ru».
  public let code: String
  /// In the language of the app, with a capital letter: «Русский».
  public let title: String
  public var id: String { code }

  /// All that Whisper knows, by title.
  public static let all: [SpeechLanguage] = Set(Constants.languages.values).compactMap(SpeechLanguage.init)
    .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

  /// `nil` when Whisper does not know it.
  public init?(code: String) {
    guard Self.codes.contains(code) else { return nil }
    self.code = code
    // Whisper has an old code for this one.
    let name = InterfaceLanguage.locale.localizedString(forLanguageCode: code == "jw" ? "jv" : code) ?? code
    title = name.prefix(1).uppercased() + name.dropFirst()
  }

  private static let codes = Set(Constants.languages.values)
}
