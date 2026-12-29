import AudioCore
import Foundation

public enum FeedError: Error, Equatable, Sendable {
  /// Not RSS at all: a web page, an answer of an API, nothing.
  case notAFeed
  /// RSS that ends early or cannot be read.
  case damaged
  case load(BodyError)
}

/// RSS 2.0 with the itunes, podcast and psc namespaces. Items that cannot be played are left out.
public enum FeedParser {
  public static func parse(_ data: Data, from url: URL? = nil) throws(FeedError) -> ParsedFeed {
    let bytes = XMLRepair.utf8(data)
    let first = read(Data(bytes), base: url)
    if first.succeeded { return first.feed }
    guard first.isRSS else { throw .notAFeed }
    // A whole document with a broken item: drop the item, keep the rest. A cut off document is an error.
    guard XMLRepair.find(bytes, "</rss>", from: max(0, bytes.count - 4096)) != nil,
      let salvaged = withoutBrokenItems(bytes)
    else { throw .damaged }
    let second = read(salvaged, base: url)
    guard second.succeeded else { throw .damaged }
    return second.feed
  }

  private static func read(_ data: Data, base: URL?) -> (succeeded: Bool, isRSS: Bool, feed: ParsedFeed) {
    let reader = FeedReader(base: base)
    let parser = XMLParser(data: data)
    parser.delegate = reader
    parser.shouldResolveExternalEntities = false
    let succeeded = parser.parse() && reader.isRSS
    return (succeeded, reader.isRSS, reader.result())
  }

  private static func withoutBrokenItems(_ bytes: [UInt8]) -> Data? {
    var items: [Range<Int>] = []
    var i = 0
    var start: Int?
    while i < bytes.count {
      guard bytes[i] == UInt8(ascii: "<") else {
        i += 1
        continue
      }
      if XMLRepair.matches(bytes, i, "<![CDATA[") {
        i = XMLRepair.find(bytes, "]]>", from: i) ?? bytes.count
      } else if XMLRepair.matches(bytes, i, "<!--") {
        i = XMLRepair.find(bytes, "-->", from: i) ?? bytes.count
      } else if start == nil, XMLRepair.matches(bytes, i, "<item"), i + 5 < bytes.count,
        bytes[i + 5] == UInt8(ascii: ">") || bytes[i + 5] <= 0x20
      {
        start = i
      } else if let from = start, XMLRepair.matches(bytes, i, "</item>") {
        items.append(from..<(i + 7))
        start = nil
      }
      i += 1
    }
    guard let head = items.first?.lowerBound, let tail = items.last?.upperBound,
      let root = XMLRepair.find(bytes, "<rss", from: 0), let rootEnd = bytes[root...].firstIndex(of: UInt8(ascii: ">"))
    else { return nil }
    let opening = Data(bytes[root...rootEnd])
    var result = Data(bytes[..<head])
    for item in items {
      var alone = opening
      alone.append(contentsOf: "<channel>".utf8)
      alone.append(contentsOf: bytes[item])
      alone.append(contentsOf: "</channel></rss>".utf8)
      if XMLParser(data: alone).parse() { result.append(contentsOf: bytes[item]) }
    }
    result.append(contentsOf: bytes[tail...])
    return result
  }
}

private final class FeedReader: NSObject, XMLParserDelegate {
  private struct Enclosure {
    var url: URL
    var length: Int64?
    var type: String
  }

  private struct Item {
    var fields: [String: String] = [:]
    var enclosures: [Enclosure] = []
    var artworkURL: URL?
    var chapters: [Chapter] = []
    var chaptersURL: URL?
  }

  private let base: URL?
  private var path: [String] = []
  private var text = ""
  private var fields: [String: String] = [:]
  private var item: Item?
  private var items: [ParsedEpisode] = []
  private var feed = ParsedFeed()
  private var itunesArtwork: URL?
  private var imageURL: URL?
  private(set) var isRSS = false

  init(base: URL?) {
    self.base = base
  }

  /// `channel`, `item` or neither: whose direct child the current element is.
  private var parent: String? { path.count >= 2 ? path[path.count - 2] : nil }

  func parser(
    _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
    attributes: [String: String]
  ) {
    if path.isEmpty {
      isRSS = name == "rss"
      if !isRSS { parser.abortParsing() }
    }
    path.append(name)
    if name == "item", parent == "channel" {
      item = Item()
    } else if parent == "channel" || parent == "item" {
      text = ""
      started(name, attributes: attributes)
    } else if name == "psc:chapter", let start = attributes["start"].flatMap(Timecode.seconds),
      let title = attributes["title"]?.trimmed, !title.isEmpty
    {
      item?.chapters.append(Chapter(start: start, title: title))
    } else if parent == "image" {
      text = ""
    }
  }

  private func started(_ name: String, attributes: [String: String]) {
    switch name {
    case "enclosure":
      guard let url = url(attributes["url"]) else { return }
      let length = attributes["length"]?.trimmed
      item?.enclosures.append(
        Enclosure(
          url: url, length: length.flatMap { Int64($0) }.flatMap { $0 > 0 ? $0 : nil },
          type: attributes["type"]?.trimmed.lowercased() ?? ""))
    case "itunes:image":
      let artwork = url(attributes["href"])
      if item != nil { item?.artworkURL = artwork } else { itunesArtwork = artwork }
    case "podcast:chapters":
      item?.chaptersURL = url(attributes["url"])
    case "atom:link", "atom10:link":
      if item == nil, attributes["rel"] == "self" { feed.selfURL = url(attributes["href"]) }
    default:
      break
    }
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    text += string
  }

  func parser(_ parser: XMLParser, foundCDATA block: Data) {
    text += String(decoding: block, as: UTF8.self)
  }

  func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
    defer { path.removeLast() }
    if name == "item", parent == "channel" {
      if let item, let episode = episode(item) { items.append(episode) }
      item = nil
    } else if parent == "item", item != nil {
      // An `<item>` out of its place has no item to fill.
      keep(name, in: &item!.fields)
    } else if parent == "channel" {
      keep(name, in: &fields)
    } else if name == "url", parent == "image" {
      imageURL = url(text)
    }
  }

  /// The first value that is not empty wins.
  private func keep(_ name: String, in fields: inout [String: String]) {
    let value = text.trimmed
    if !value.isEmpty, fields[name] == nil { fields[name] = value }
    text = ""
  }

  func result() -> ParsedFeed {
    var feed = feed
    feed.title = NotesText.line(fields["title"] ?? "")
    feed.author = NotesText.line(fields["itunes:author"] ?? fields["dc:creator"] ?? "")
    feed.summary = NotesText.plain(fields["description"] ?? fields["itunes:summary"] ?? "")
    feed.artworkURL = itunesArtwork ?? imageURL
    feed.siteURL = url(fields["link"])
    feed.newFeedURL = url(fields["itunes:new-feed-url"])
    feed.podcastGUID = fields["podcast:guid"]
    feed.language = fields["language"] ?? fields["dc:language"]
    feed.episodes = distinct(items)
    return feed
  }

  private func episode(_ item: Item) -> ParsedEpisode? {
    let playable = item.enclosures.filter { isPlayable($0) }
    guard let enclosure = playable.first(where: { $0.type.hasPrefix("audio") }) ?? playable.first else { return nil }
    let fields = item.fields
    var title = NotesText.line(fields["title"] ?? fields["itunes:title"] ?? "")
    if title.isEmpty { title = enclosure.url.deletingPathExtension().lastPathComponent }
    var episode = ParsedEpisode(title: title, audioURL: enclosure.url)
    episode.guid = fields["guid"]
    episode.byteCount = enclosure.length
    episode.mimeType = enclosure.type.isEmpty ? nil : enclosure.type
    episode.publishedAt = (fields["pubDate"] ?? fields["dc:date"]).flatMap(FeedDate.parse)
    episode.duration = fields["itunes:duration"].flatMap(Timecode.seconds).flatMap { $0 > 0 ? $0 : nil }
    episode.artworkURL = item.artworkURL
    // `content:encoded` first: where both are there, `description` is often a cut off teaser.
    episode.notes = fields["content:encoded"] ?? fields["description"] ?? fields["itunes:summary"] ?? ""
    episode.chapters = item.chapters.sorted { $0.start < $1.start }
    episode.chaptersURL = item.chaptersURL
    return episode
  }

  private func isPlayable(_ enclosure: Enclosure) -> Bool {
    let type = enclosure.type
    if type.hasPrefix("audio") || type.hasPrefix("video") { return true }
    if type.hasPrefix("image") || type.hasPrefix("text") || type == "application/pdf" { return false }
    let others = ["jpg", "jpeg", "png", "gif", "pdf", "html", "torrent", "epub", "zip"]
    return !others.contains(enclosure.url.pathExtension.lowercased())
  }

  /// A guid that names two different files names neither; the same item twice is one.
  private func distinct(_ episodes: [ParsedEpisode]) -> [ParsedEpisode] {
    var files: [String: Set<URL>] = [:]
    for episode in episodes {
      if let guid = episode.guid { files[guid, default: []].insert(episode.audioURL) }
    }
    var seen: Set<String> = []
    return episodes.compactMap { episode in
      var episode = episode
      if let guid = episode.guid, files[guid]!.count > 1 { episode.guid = nil }
      let key = episode.guid ?? episode.audioURL.absoluteString
      return seen.insert(key).inserted ? episode : nil
    }
  }

  private func url(_ text: String?) -> URL? {
    guard let text = text?.trimmed, !text.isEmpty, let url = URL(string: text, relativeTo: base)?.absoluteURL,
      url.scheme?.lowercased() == "http" || url.scheme?.lowercased() == "https", url.host() != nil
    else { return nil }
    return url
  }
}
