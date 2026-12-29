import Foundation

/// The app speaks Russian or English, as iOS chooses for it. Most texts are in the catalogs of the app and of `DesignSystem`; this is for
/// the few that the other packages make.
public enum InterfaceLanguage {
  /// Tests have no app around them and read Russian.
  public static let isEnglish = Bundle.main.localizations.contains("ru") && Bundle.main.preferredLocalizations.first == "en"
  /// For the names of countries and languages.
  public static let locale = Locale(identifier: isEnglish ? "en_US" : "ru_RU")

  public static func text(_ russian: String, _ english: String) -> String { isEnglish ? english : russian }
}
