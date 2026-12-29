import Foundation

/// A speech model as it lies on the server: every file with its size and its checksum, at a fixed revision.
public struct SpeechModel: Codable, Equatable, Sendable {
  struct File: Codable, Equatable, Sendable {
    var path: String
    var url: URL
    var bytes: Int64
    var sha256: String
  }

  /// Also the name of its folder.
  public var id: String
  public var title: String
  var files: [File]

  public var byteCount: Int64 { files.reduce(0) { $0 + $1.bytes } }

  static let all: [SpeechModel] = {
    guard let url = Bundle.module.url(forResource: "models", withExtension: "json"), let data = try? Data(contentsOf: url)
    else { return [] }
    return (try? JSONDecoder().decode([SpeechModel].self, from: data)) ?? []
  }()

  public static let large = "openai_whisper-large-v3-v20240930_turbo_632MB"
  public static let small = "openai_whisper-small_216MB"
  public static let base = "openai_whisper-base"

  /// What to call a language of `SpeechLanguage` for this model. The words of all three were compared: 99 languages are the same, Cantonese only
  /// the big one has. An unknown word would not be an error: WhisperKit then takes English without saying so.
  func word(for language: String) -> String { language == "yue" && id != Self.large ? "zh" : language }

  /// What Core ML takes on the disk while it fits the model to the chip; most of it only for a moment.
  var fittingBytes: Int64 {
    switch id {
    case Self.large: 2_600_000_000
    case Self.small: 600_000_000
    default: 400_000_000
    }
  }
  /// Seconds of the first start as measured: the big one on an iPhone 13 Pro Max, the others on an iPhone 13.
  var measuredFitting: Double {
    switch id {
    case Self.large: 690
    case Self.small: 45
    default: 31
    }
  }
  /// So much stays free on the phone while it is loaded and fitted. The big one is a luxury, so it leaves more.
  var keptFree: Int64 { id == Self.large ? 1_000_000_000 : 500_000_000 }

  public static var largeTitle: String? { all.first { $0.id == large }?.title }

  /// Best first, by the chip: the big one runs from A15 on (iPhone 13), before that there is too little memory for its Neural Engine.
  public static var forThisPhone: [SpeechModel] { fitting(machine: machine) }

  #if DEBUG
    /// For pictures on a simulator, which has only the smallest.
    public static var everyOne: [SpeechModel] { all }
    /// For a phone run with too little room for the right one.
    public static var smallest: SpeechModel { all.first { $0.id == base }! }
    /// The everyday one of an iPhone 13.
    public static var middle: SpeechModel { all.first { $0.id == small }! }
  #endif

  static func fitting(machine: String) -> [SpeechModel] {
    let ids: [String]
    if machine.hasPrefix("iPhone"), let generation = Int(machine.dropFirst(6).prefix { $0.isNumber }), generation >= 14 {
      ids = [large, small, base]
    } else {
      ids = [base]  // also the simulator, where it runs on the processor
    }
    return ids.compactMap { id in all.first { $0.id == id } }
  }

  /// The first one there is room for, also while it is being fitted; the last one when there is room for none.
  static func choose(from models: [SpeechModel], free: Int64) -> SpeechModel {
    models.first { $0.byteCount + $0.fittingBytes + $0.keptFree <= free } ?? models.last!
  }

  private static var machine: String {
    var name = utsname()
    uname(&name)
    return withUnsafeBytes(of: &name.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
  }
}
