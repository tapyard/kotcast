import Foundation

/// The languages of Whisper, by their codes.
enum WhisperCode {
  private static let all = Set(
    """
    en zh de es ru ko fr ja pt tr pl ca nl ar sv it id hi fi vi he uk el ms cs ro da hu ta no th ur hr bg lt la mi ml cy sk te \
    fa lv bn sr az sl kn et mk br eu is hy ne mn bs kk sq sw gl mr pa si km sn yo so af oc ka be tg sd gu am yi lo uz fo ht ps \
    tk nn mt sa lb my bo tl mg as tt haw ln ha ba jw su yue
    """.split(separator: " ").map(String.init))

  /// Old codes and those Whisper calls otherwise.
  private static let others = ["iw": "he", "in": "id", "ji": "yi", "nb": "no", "jv": "jw", "fil": "tl", "mo": "ro", "cmn": "zh"]

  /// `<language>` of a feed: «ru-RU», «en_us», «rus».
  static func of(_ language: String) -> String? {
    let first = language.lowercased().prefix { $0.isLetter }
    guard (2...3).contains(first.count) else { return nil }
    let code = String(first)
    return [code, Locale.LanguageCode(code).identifier(.alpha2) ?? code].lazy.map { others[$0] ?? $0 }.first(where: all.contains)
  }
}
