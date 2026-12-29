import AudioCore
import Foundation

/// What the listener has put into the app: the file `.kotcast`, described in `docs/kotcast-format.md`. The history in CSV is read into the
/// same.
///
/// One JSON object on each line: the header, then settings, shows and episodes. A reader leaves out what it does not know.
public struct Backup: Equatable, Sendable {
  public var settings: Settings?
  public var shows: [Show] = []
  /// Only those with something of the listener's: the feeds bring the others.
  public var episodes: [Episode] = []
  /// Lines that could not be read.
  public var skipped = 0

  public init() {}

  /// Of the settings only what means the same on another phone. The proxy stays out: its address is nobody's business.
  public struct Settings: Codable, Equatable, Sendable {
    public var theme: String?
    public var appearance: String?
    public var accent: String?
    public var rate: Double?
    /// «Высота голоса», in semitones.
    public var pitch: Double?
    public var equalizer: String?
    public var equalizerGains: [Double]?
    public var deesser: String?
    public var endRule: String?
    public var usesMobileData: Bool?
    public var loadsNew: Bool?
    public var loadsNewOverMobileData: Bool?
    public var audioLimit: String?
    public var transcribesAll: Bool?
    public var transcribesOnCharger: Bool?
    public var showsCalendar: Bool?
    public var country: String?
    /// Of the buttons «назад» and «вперёд», in seconds.
    public var skipBack: Int?
    public var skipForward: Int?
  }

  public struct Show: Codable, Equatable, Sendable {
    /// The address the show was first found by: with it and `guid` an episode is the same on every phone.
    public var feed: URL
    /// Where it is loaded from now, if elsewhere.
    public var currentFeed: URL?
    public var archiveFeed: URL?
    /// Every other name the show is known by, as `feedAddress` keeps them.
    public var addresses: [String]?
    public var title: String
    public var author: String?
    public var summary: String?
    public var artwork: URL?
    public var site: URL?
    public var isSubscribed: Bool?
    public var endRule: String?
    public var autoDownload: String?
    /// Its own speed, and the pitch with it.
    public var rate: Double?
    public var pitch: Double?
    /// «Больше не спрашивать» about its own speed.
    public var declinesSpeed: Bool?
    public var speechLanguage: String?
    public var transcribesNew: Bool?
    public var isLeftOutOfTranscripts: Bool?
  }

  public struct Episode: Codable, Equatable, Sendable {
    /// `Show.feed`
    public var feed: URL
    public var guid: String
    public var title: String
    public var audio: URL
    public var byteCount: Int64?
    public var mimeType: String?
    public var publishedAt: Date?
    public var duration: TimeInterval?
    public var artwork: URL?
    /// HTML, as in the feed.
    public var description: String?
    public var chapters: [Chapter]?
    public var chaptersFile: URL?
    public var isGone: Bool?
    public var listening: Listening?
    /// Its place in the queue.
    public var queue: Int?
    public var savedAt: Date?
    public var transcript: Transcript?
    public var notes: [Note]?
  }

  public struct Listening: Codable, Equatable, Sendable {
    public var position: TimeInterval
    public var isFinished: Bool
    public var flag: TimeInterval?
    public var furthest: TimeInterval?
    public var heard: [HeardRange]?
    public var sessions: [ListeningSegment]
  }

  public struct Transcript: Codable, Equatable, Sendable {
    public var language: String
    public var model: String
    public var duration: TimeInterval?
    public var madeAt: Date
    /// By the number of the voice.
    public var voices: [String: String]?
    public var phrases: [Phrase]

    public struct Phrase: Codable, Equatable, Sendable {
      public var start: TimeInterval
      public var end: TimeInterval
      public var voice: Int?
      public var text: String
    }
  }

  public struct Note: Codable, Equatable, Sendable {
    public var text: String
    public var comment: String?
    public var start: TimeInterval
    public var end: TimeInterval
    public var voices: String?
    public var createdAt: Date
  }
}

public enum TransferError: Error, Equatable, LocalizedError {
  /// Neither of the formats the app reads.
  case unknownFormat
  /// Made by a later version of the app.
  case tooNew
  /// Nothing in it.
  case empty

  public var errorDescription: String? {
    switch self {
    case .unknownFormat: InterfaceLanguage.text("Не удалось прочитать файл. Подойдут файлы kotcast, OPML и CSV с историей.", "Couldn’t read the file. Use a kotcast file, OPML or a CSV with history.")
    case .tooNew: InterfaceLanguage.text("Файл создан в более новой версии kotcast. Обновите приложение.", "The file was made in a newer version of Kotcast. Update the app.")
    case .empty: InterfaceLanguage.text("В файле нет данных", "The file is empty")
    }
  }
}

/// The lines of the file.
enum BackupLine {
  static let version = 1

  struct Header: Codable {
    var format = "kotcast"
    var version = BackupLine.version
    var createdAt = Date.now
  }

  private struct Kind: Codable { var type: String }

  /// The fields of the value and its `type` in one object.
  private struct Typed<Value: Encodable>: Encodable {
    var type: String
    var value: Value

    func encode(to encoder: any Encoder) throws {
      try Kind(type: type).encode(to: encoder)
      try value.encode(to: encoder)
    }
  }

  static func header() throws -> Data { try line(Header()) }
  static func settings(_ value: Backup.Settings) throws -> Data { try line(Typed(type: "settings", value: value)) }
  static func show(_ value: Backup.Show) throws -> Data { try line(Typed(type: "show", value: value)) }
  static func episode(_ value: Backup.Episode) throws -> Data { try line(Typed(type: "episode", value: value)) }

  private static func line(_ value: some Encodable) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .custom { date, encoder in
      var container = encoder.singleValueContainer()
      try container.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    }
    return try encoder.encode(value) + Data([UInt8(ascii: "\n")])
  }

  static func read(_ data: Data) throws -> Backup {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let text = try decoder.singleValueContainer().decode(String.self)
      if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
      return try Date.ISO8601FormatStyle().parse(text)
    }
    // Only at this byte: a text may hold other signs that end a line.
    var lines = data.split(separator: UInt8(ascii: "\n")).makeIterator()
    guard let first = lines.next(), let header = try? decoder.decode(Header.self, from: first), header.format == "kotcast" else {
      throw TransferError.unknownFormat
    }
    guard header.version <= version else { throw TransferError.tooNew }
    var backup = Backup()
    while let line = lines.next() {
      do {
        switch try decoder.decode(Kind.self, from: line).type {
        case "settings": backup.settings = try decoder.decode(Backup.Settings.self, from: line)
        case "show": backup.shows.append(try decoder.decode(Backup.Show.self, from: line))
        case "episode": backup.episodes.append(try decoder.decode(Backup.Episode.self, from: line))
        default: break
        }
      } catch {
        backup.skipped += 1
      }
    }
    return backup
  }
}

/// Settings by their names in the code and not by numbers, so that a person can read the file.
extension CaseIterable {
  public init?(named name: String?) {
    guard let name, let value = Self.allCases.first(where: { "\($0)" == name }) else { return nil }
    self = value
  }
}
