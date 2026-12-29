import AudioCore
import Foundation

/// A file the listener has chosen, told by what is in it and not by its name.
public enum TransferFile: Equatable, Sendable {
  /// OPML of any podcast app.
  case subscriptions([OPML.Feed])
  /// Our own file, or the history in CSV.
  case backup(Backup)

  /// Throws `TransferError`.
  @concurrent public static func read(_ data: Data) async throws -> TransferFile {
    let start = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
    switch start.first(where: { $0 > 0x20 }) {
    case UInt8(ascii: "{"):
      let backup = try BackupLine.read(start)
      guard backup != Backup() else { throw TransferError.empty }
      return .backup(backup)
    case UInt8(ascii: "<"):
      return .subscriptions(try OPML.read(data))
    default:
      return .backup(try HistoryCSV.read(String(decoding: start, as: UTF8.self)))
    }
  }
}

/// The list of subscriptions every podcast app understands.
public enum OPML {
  public struct Feed: Hashable, Sendable {
    public var title: String
    public var url: String

    public init(title: String, url: String) {
      self.title = title
      self.url = url
    }
  }

  static func read(_ data: Data) throws -> [Feed] {
    let reader = Reader()
    let parser = XMLParser(data: Data(XMLRepair.utf8(data)))
    parser.delegate = reader
    parser.shouldResolveExternalEntities = false
    // What was read before a mistake counts.
    _ = parser.parse()
    guard reader.isOPML else { throw TransferError.unknownFormat }
    guard !reader.feeds.isEmpty else { throw TransferError.empty }
    return reader.feeds
  }

  static func text(_ shows: [Show]) -> String {
    let outlines = shows.map { show in
      let site = show.siteURL.map { " htmlUrl=\"\(escaped($0.absoluteString))\"" } ?? ""
      let title = escaped(show.title)
      return "    <outline type=\"rss\" text=\"\(title)\" title=\"\(title)\" xmlUrl=\"\(escaped(show.feedURL.absoluteString))\"\(site)/>\n"
    }
    return """
      <?xml version="1.0" encoding="UTF-8"?>
      <opml version="2.0">
        <head>
          <title>kotcast</title>
        </head>
        <body>
      \(outlines.joined())  </body>
      </opml>

      """
  }

  private static func escaped(_ text: String) -> String {
    let text = String(text.map { $0.isNewline ? " " : $0 }.filter { $0.unicodeScalars.allSatisfy { $0.value >= 0x20 } })
    return text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;")
  }

  private final class Reader: NSObject, XMLParserDelegate {
    var isOPML = false
    var feeds: [Feed] = []
    private var seen: Set<String> = []

    func parser(
      _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
      attributes: [String: String] = [:]
    ) {
      if name.lowercased() == "opml" { isOPML = true }
      guard name.lowercased() == "outline" else { return }
      // Apps do not agree on `xmlUrl`.
      let values = Dictionary(attributes.map { ($0.key.lowercased(), $0.value) }) { first, _ in first }
      guard let url = values["xmlurl"]?.trimmed, !url.isEmpty, seen.insert(url).inserted else { return }
      let title = [values["text"], values["title"]].compactMap { $0?.trimmed }.first { !$0.isEmpty }
      feeds.append(Feed(title: title ?? url, url: url))
    }
  }
}

/// The history as a table: a row for each stretch of listening, and one without times for an episode only marked as finished.
enum HistoryCSV {
  static let columns = [
    "listened_at", "podcast", "episode", "from_seconds", "to_seconds", "position_seconds", "finished", "duration_seconds", "published_at",
    "guid", "audio_url", "feed_url",
  ]

  struct Row {
    var feed: URL
    var show: String
    var guid: String
    var title: String
    var audio: URL
    var publishedAt: Date?
    var duration: TimeInterval?
    var position: TimeInterval
    var isFinished: Bool
    var session: ListeningSegment?
  }

  static func line(_ row: Row) -> String {
    line([
      row.session.map { date($0.startedAt) } ?? "", row.show, row.title, row.session.map { number($0.from) } ?? "",
      row.session.map { number($0.to) } ?? "", number(row.position), row.isFinished ? "1" : "0", row.duration.map(number) ?? "",
      row.publishedAt.map(date) ?? "", row.guid, row.audio.absoluteString, row.feed.absoluteString,
    ])
  }

  static func line(_ fields: [String]) -> String {
    fields.map { field in
      field.contains { $0 == "," || $0 == ";" || $0 == "\"" || $0.isNewline } ? "\"\(field.replacing("\"", with: "\"\""))\"" : field
    }.joined(separator: ",") + "\r\n"
  }

  private static func date(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

  /// To the millisecond, with a point whatever the language.
  private static func number(_ value: Double) -> String {
    let value = (value * 1000).rounded() / 1000
    return value == value.rounded() && abs(value) < 1e12 ? String(Int64(value)) : String(value)
  }

  static func read(_ text: String) throws -> Backup {
    let head = text.prefix { !$0.isNewline }
    // A table saved by a program for tables, where the comma is for decimals.
    let separator: Character = head.contains(";") && !head.contains(",") ? ";" : ","
    var rows = fields(of: text, separator: separator)
    guard !rows.isEmpty else { throw TransferError.unknownFormat }
    let names = Dictionary(rows.removeFirst().enumerated().map { ($1.trimmed.lowercased(), $0) }) { first, _ in first }
    guard ["feed_url", "guid", "audio_url"].allSatisfy({ names[$0] != nil }) else { throw TransferError.unknownFormat }

    var backup = Backup()
    var shows: Set<URL> = []
    var places: [String: Int] = [:]
    for row in rows {
      func value(_ name: String) -> String { names[name].flatMap { row.indices.contains($0) ? row[$0] : nil } ?? "" }
      func number(_ name: String) -> Double? { Double(value(name).trimmed.replacing(",", with: ".")).flatMap { $0.isFinite ? $0 : nil } }
      guard let feed = URL(string: value("feed_url").trimmed), feed.isKept, let audio = URL(string: value("audio_url").trimmed), audio.isKept,
        !value("guid").isEmpty
      else {
        backup.skipped += 1
        continue
      }
      if shows.insert(feed).inserted {
        let title = value("podcast")
        backup.shows.append(Backup.Show(feed: feed, title: title.isEmpty ? feed.host() ?? feed.absoluteString : title))
      }
      let key = "\(feed.absoluteString)\n\(value("guid"))"
      let place = places[key] ?? backup.episodes.count
      if places[key] == nil {
        places[key] = place
        backup.episodes.append(
          Backup.Episode(
            feed: feed, guid: value("guid"), title: value("episode"), audio: audio, publishedAt: FeedDate.parse(value("published_at")),
            duration: number("duration_seconds"),
            listening: Backup.Listening(
              position: number("position_seconds") ?? 0, isFinished: ["1", "true"].contains(value("finished").trimmed.lowercased()), sessions: [])))
      }
      if let at = moment(value("listened_at")), let from = number("from_seconds"), let to = number("to_seconds"), to > from {
        backup.episodes[place].listening?.sessions.append(ListeningSegment(startedAt: at, from: from, to: to))
      }
    }
    guard !backup.episodes.isEmpty else { throw TransferError.empty }
    return backup
  }

  /// With its part of a second: by it a stretch that is there already is known again.
  private static func moment(_ text: String) -> Date? {
    (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text.trimmed)) ?? FeedDate.parse(text)
  }

  /// RFC 4180: quoted fields may hold separators, line ends and doubled quotes.
  static func fields(of text: String, separator: Character) -> [[String]] {
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var isQuoted = false
    var index = text.startIndex
    func endRow() {
      row.append(field)
      if row != [""] { rows.append(row) }
      (row, field) = ([], "")
    }
    while index < text.endIndex {
      let character = text[index]
      index = text.index(after: index)
      if isQuoted {
        if character != "\"" {
          field.append(character)
        } else if index < text.endIndex, text[index] == "\"" {
          field.append("\"")
          index = text.index(after: index)
        } else {
          isQuoted = false
        }
      } else if character == "\"", field.isEmpty {
        isQuoted = true
      } else if character == separator {
        row.append(field)
        field = ""
      } else if character.isNewline {
        endRow()
      } else {
        field.append(character)
      }
    }
    endRow()
    return rows
  }
}
