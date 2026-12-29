import Foundation

/// Chapters inside an audio file that may be only partly there: ID3v2.3 and 2.4 `CHAP`/`CTOC`, or the `chpl` box of
/// MP4. Every size in the file is untrusted.
public enum ChapterFile {
  public enum Answer: Equatable, Sendable {
    case chapters([Chapter])
    /// The file has none.
    case absent
    /// Ask again when more of the file is on disk.
    case notYet
  }

  /// `read` gives `count` bytes from `offset`, fewer only where the file ends, and `nil` where any of them is not on
  /// disk yet. `EpisodeFile.read` gives a short answer in a hole, which the caller turns into `nil`.
  public static func read(_ read: (_ offset: Int64, _ count: Int) -> Data?) -> Answer {
    do {
      // The reader does not outlive this call.
      return try withoutActuallyEscaping(read) { read in
        let chapters = try parse(Source(read: read))
        return chapters.isEmpty ? .absent : .chapters(chapters)
      }
    } catch {
      return .notYet
    }
  }

  private struct NotHere: Error {}

  private struct Source {
    let read: (Int64, Int) -> Data?

    func bytes(_ offset: Int64, _ count: Int) throws -> [UInt8] {
      guard count > 0 else { return [] }
      guard let data = read(offset, count) else { throw NotHere() }
      return Array(data.prefix(count))
    }

    init(read: @escaping (Int64, Int) -> Data?) {
      self.read = read
    }

    init(_ bytes: [UInt8]) {
      read = { offset, count in
        guard offset >= 0, offset < bytes.count else { return Data() }
        return Data(bytes[Int(offset)..<min(bytes.count, Int(offset) + count)])
      }
    }
  }

  private static let largestTag = 32 << 20
  private static let largestFrame = 1 << 20

  private static func parse(_ source: Source) throws -> [Chapter] {
    let head = try source.bytes(0, 10)
    guard head.count == 10 else { return [] }
    if head.starts(with: "ID3".utf8) { return try id3(source, head: head) }
    if Array(head[4..<8]) == Array("ftyp".utf8) { return try mp4(source) }
    return []
  }

  // MARK: - ID3v2

  private struct Frame {
    var id: String
    var flags: UInt8
    var body: Int64
    var size: Int
  }

  private static func id3(_ source: Source, head: [UInt8]) throws -> [Chapter] {
    let version = head[3]
    let flags = head[5]
    let size = syncsafe(head[6..<10])
    guard version == 3 || version == 4, size <= largestTag else { return [] }
    var source = source
    var start: Int64 = 10
    var end: Int64 = 10 + Int64(size)
    // In 2.3 the whole tag is unsynchronised, frame sizes are those from before it.
    if version == 3, flags & 0x80 != 0 {
      let body = resynchronised(try source.bytes(10, size))
      source = Source(body)
      start = 0
      end = Int64(body.count)
    }
    if flags & 0x40 != 0 {
      let length = try source.bytes(start, 4)
      guard length.count == 4 else { return [] }
      start += Int64(version == 3 ? bigEndian(length[...]) + 4 : syncsafe(length[...]))
    }

    var chapters: [String: Chapter] = [:]
    var order: [String] = []
    var tables: [String: (isTop: Bool, children: [String])] = [:]
    for frame in try frames(source, from: start, to: end, version: version) where frame.id == "CHAP" || frame.id == "CTOC" {
      guard let payload = try payload(source, frame, version: version),
        let zero = payload.firstIndex(of: 0)
      else { continue }
      let name = latin1(payload[..<zero])
      let rest = Array(payload[(zero + 1)...])
      if frame.id == "CTOC" {
        guard rest.count >= 2 else { continue }
        var children: [String] = []
        var at = 2
        for _ in 0..<Int(rest[1]) {
          guard at < rest.count, let zero = rest[at...].firstIndex(of: 0) else { break }
          children.append(latin1(rest[at..<zero]))
          at = zero + 1
        }
        tables[name] = (rest[0] & 2 != 0, children)
      } else {
        guard rest.count >= 16 else { continue }
        let milliseconds = bigEndian(rest[0..<4])
        guard milliseconds != 0xFFFF_FFFF else { continue }
        if chapters[name] == nil { order.append(name) }
        chapters[name] = Chapter(
          start: Double(milliseconds) / 1000, title: try title(Array(rest[16...]), version: version))
      }
    }

    // The top table says which chapters are meant to be listed.
    var listed: [String] = []
    var seen: Set<String> = []
    var open = tables.filter { $0.value.isTop }.map(\.key)
    while let name = open.popLast() {
      guard seen.insert(name).inserted else { continue }
      if chapters[name] != nil { listed.append(name) }
      open += tables[name]?.children ?? []
    }
    return numbered((listed.isEmpty ? order : listed).compactMap { chapters[$0] })
  }

  private static func frames(_ source: Source, from: Int64, to end: Int64, version: UInt8) throws -> [Frame] {
    var frames: [Frame] = []
    var position = from
    while position + 10 <= end, frames.count < 10_000 {
      let head = try source.bytes(position, 10)
      guard head.count == 10, head[0..<4].allSatisfy(isFrameName) else { break }
      var size = bigEndian(head[4..<8])
      if version == 4, head[4..<8].allSatisfy({ $0 < 0x80 }) {
        let safe = syncsafe(head[4..<8])
        // Some writers put plain sizes into 2.4; take the reading after which another frame or the end follows.
        if safe != size {
          if try isBoundary(source, position + 10 + Int64(safe), end) || !isBoundary(source, position + 10 + Int64(size), end) {
            size = safe
          }
        }
      }
      guard position + 10 + Int64(size) <= end else { break }
      frames.append(
        Frame(id: latin1(head[0..<4]), flags: head[9], body: position + 10, size: size))
      position += 10 + Int64(size)
    }
    return frames
  }

  private static func isFrameName(_ byte: UInt8) -> Bool {
    (0x41...0x5A).contains(byte) || (0x30...0x39).contains(byte)
  }

  private static func isBoundary(_ source: Source, _ position: Int64, _ end: Int64) throws -> Bool {
    if position == end { return true }
    guard position < end else { return false }
    let next = try source.bytes(position, 4)
    return next.first == 0 || (next.count == 4 && next.allSatisfy(isFrameName))
  }

  /// The content of a frame; `nil` for one that is compressed, encrypted, huge or cut off.
  private static func payload(_ source: Source, _ frame: Frame, version: UInt8) throws -> [UInt8]? {
    guard frame.size <= largestFrame, frame.flags & (version == 3 ? 0xC0 : 0x0C) == 0 else { return nil }
    var bytes = try source.bytes(frame.body, frame.size)
    guard bytes.count == frame.size else { return nil }
    if version == 4 {
      if frame.flags & 0x40 != 0 { bytes = Array(bytes.dropFirst(1)) }
      if frame.flags & 0x01 != 0 { bytes = Array(bytes.dropFirst(4)) }
      if frame.flags & 0x02 != 0 { bytes = resynchronised(bytes) }
    } else if frame.flags & 0x20 != 0 {
      bytes = Array(bytes.dropFirst(1))
    }
    return bytes
  }

  private static func title(_ subframes: [UInt8], version: UInt8) throws -> String {
    let source = Source(subframes)
    for frame in try frames(source, from: 0, to: Int64(subframes.count), version: version) where frame.id == "TIT2" {
      guard let bytes = try payload(source, frame, version: version), let encoding = bytes.first else { continue }
      return text(Data(bytes.dropFirst()), encoding: encoding)
    }
    return ""
  }

  private static func text(_ data: Data, encoding: UInt8) -> String {
    let decoded: String? =
      switch encoding {
      case 1: String(data: data, encoding: .utf16)
      case 2: String(data: data, encoding: .utf16BigEndian)
      case 3: String(decoding: data, as: UTF8.self)
      default: untagged(data)
      }
    return String((decoded ?? "").prefix { $0 != "\0" }).trimmed
  }

  /// «Latin-1» in Russian files is often UTF-8 or Windows-1251.
  private static func untagged(_ data: Data) -> String? {
    if let text = String(data: data, encoding: .utf8) { return text }
    let letters = data.filter { $0 >= 0xC0 || (0x41...0x5A).contains($0 & ~0x20) }
    let cyrillic = letters.count { $0 >= 0xC0 }
    return String(data: data, encoding: cyrillic * 2 > letters.count ? .windowsCP1251 : .isoLatin1)
  }

  private static func latin1(_ bytes: ArraySlice<UInt8>) -> String {
    String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
  }

  private static func resynchronised(_ bytes: [UInt8]) -> [UInt8] {
    var result: [UInt8] = []
    result.reserveCapacity(bytes.count)
    var previous: UInt8 = 0
    for byte in bytes {
      if !(previous == 0xFF && byte == 0) { result.append(byte) }
      previous = byte
    }
    return result
  }

  private static func bigEndian(_ bytes: ArraySlice<UInt8>) -> Int {
    bytes.reduce(0) { $0 << 8 | Int($1) }
  }

  private static func syncsafe(_ bytes: ArraySlice<UInt8>) -> Int {
    bytes.reduce(0) { $0 << 7 | Int($1 & 0x7F) }
  }

  private static func numbered(_ chapters: [Chapter]) -> [Chapter] {
    chapters.sorted { $0.start < $1.start }.enumerated().map { index, chapter in
      chapter.title.isEmpty ? Chapter(start: chapter.start, title: InterfaceLanguage.text("Глава \(index + 1)", "Chapter \(index + 1)")) : chapter
    }
  }

  // MARK: - MP4

  private struct Box {
    var body: Int64
    var end: Int64
  }

  private static func mp4(_ source: Source) throws -> [Chapter] {
    guard let movie = try box("moov", in: source, from: 0, to: .max),
      let user = try box("udta", in: source, from: movie.body, to: movie.end),
      let list = try box("chpl", in: source, from: user.body, to: user.end)
    else { return [] }
    let bytes = try source.bytes(list.body, Int(min(list.end - list.body, Int64(largestFrame))))
    // Version and flags, four bytes more from version 1 on, then the count.
    var at = bytes.first == 0 ? 4 : 8
    guard at < bytes.count else { return [] }
    let count = Int(bytes[at])
    at += 1
    var chapters: [Chapter] = []
    for _ in 0..<count {
      guard at + 9 <= bytes.count else { break }
      // In units of 100 ns.
      let start = bytes[at..<(at + 8)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
      let length = Int(bytes[at + 8])
      at += 9
      guard at + length <= bytes.count, start < 10_000_000_000_000 else { break }
      let title = String(decoding: bytes[at..<(at + length)], as: UTF8.self).trimmed
      chapters.append(Chapter(start: Double(start) / 10_000_000, title: title))
      at += length
    }
    return numbered(chapters)
  }

  private static func box(_ type: String, in source: Source, from: Int64, to end: Int64) throws -> Box? {
    var position = from
    for _ in 0..<10_000 {
      guard position <= end - 8 else { break }
      let head = try source.bytes(position, 8)
      guard head.count == 8 else { break }
      var size = Int64(bigEndian(head[0..<4]))
      var header: Int64 = 8
      if size == 1 {
        let large = try source.bytes(position + 8, 8)
        guard large.count == 8, large[0] == 0 else { break }
        size = Int64(bigEndian(large[...]))
        header = 16
      }
      // Zero: to the end of what holds it.
      let next = size == 0 ? end : position.addingReportingOverflow(size).partialValue
      guard size == 0 || (size >= header && next > position && next <= end) else { break }
      if Array(head[4..<8]) == Array(type.utf8) { return Box(body: position + header, end: next) }
      position = next
    }
    return nil
  }
}
