import Foundation

/// Whether a short seek back from a hole repeats what was heard and skips nothing.
///
/// AVPlayer decodes in portions of 2.04 s, counted from the place of its last seek on. A portion whose last byte is missing
/// never sounds, yet the clock runs through it (measured with `SoundProbe`; MP3 at 32 to 192 kbit/s and MP4). So the last audio
/// that surely sounded is one portion before the hole.
///
/// But the seek must land on the right byte. In an MP3 it goes by an average. With a constant bit rate that is exact; with a
/// variable one a seek of 2 s back landed 3 to 5 s further on with a Xing header, and 17 s before to 30 s behind the place
/// without one (measured by a rising tone).
///
/// An MP4 has an index, so a seek lands exactly. But AVPlayer reads it by chunks, and inside a big one that is not complete a
/// seek often loads nothing, with any number of bytes there: 9 of 30 outages stayed silent. ffmpeg makes chunks of 1 MB, two
/// minutes of speech. In such a file AVPlayer is let alone. It stops by itself, up to a minute before the hole, and goes on
/// from there: 0 of 50 silent, a packet lost in an outage, 0.35 s of the wall at a stop on a line slower than playback. With
/// small chunks the same would lose half of the sound on such a line (all measured).
///
/// Open: it takes its next piece only when new bytes come. Given a few now and then from a small reserve it plays nearly all it
/// has, but when it has used up everything before the outage ends, it often stays silent (tried, 2 of 10).
enum SeekPrecision {
  /// Bytes. Tried with 1 MB on one side and 240 KB on the other.
  private static let bigChunk: Int64 = 500_000

  /// `false` when a seek could skip more than it saves. `second` is where the bytes before `offset` end, as the player says; it
  /// may be too early by `late`. Reads a few bytes from the start of the file or from its index.
  static func isExact(_ file: EpisodeFile, version: Int, second: TimeInterval, offset: Int64, late: TimeInterval) -> Bool {
    if let chunk = chunkSize(file, version: version) { return chunk < bigChunk }
    func read(_ offset: Int64, _ count: Int) -> [UInt8] {
      (try? file.read(at: offset, count: count, version: version)).map(Array.init) ?? []
    }
    var head = read(0, 4096)
    var start = 0
    if head.starts(with: "ID3".utf8), head.count >= 10 {
      start = head[6..<10].reduce(0) { $0 << 7 | Int($1 & 0x7F) } + (head[5] & 0x10 != 0 ? 20 : 10)
      head = read(Int64(start), 4096)
    }
    guard let first = head.indices.first(where: { bitRate(head[$0...]) != nil }), let rate = bitRate(head[first...])
    else { return false }
    // LAME calls the header `Info` when the rate is constant.
    let tag = head[first...].prefix(200)
    for name in ["Xing", "VBRI"] where tag.indices.contains(where: { tag[$0...].starts(with: name.utf8) }) { return false }
    // Agrees over the whole way up to here, or somewhere there was another rate.
    return (-0.3..<late).contains(Double(offset - Int64(start + first)) * 8 / rate - second)
  }

  static func isMP4(_ file: EpisodeFile, version: Int) -> Bool {
    (try? file.read(at: 4, count: 4, version: version))?.elementsEqual("ftyp".utf8) == true
  }

  /// Bytes in a chunk of an MP4, on average; `nil` when it is none. 0 when the index says nothing.
  private static func chunkSize(_ file: EpisodeFile, version: Int) -> Int64? {
    func number(at offset: Int64, bytes count: Int) -> Int64? {
      guard let data = try? file.read(at: offset, count: count, version: version), data.count == count else { return nil }
      return data.reduce(0) { $0 << 8 | Int64($1) }
    }
    func type(_ name: String) -> Int64 { name.utf8.reduce(0) { $0 << 8 | Int64($1) } }
    /// The contents of the boxes of this type that lie in `range`.
    func boxes(_ name: String, in range: Range<Int64>) -> [Range<Int64>] {
      var found: [Range<Int64>] = []
      var place = range.lowerBound
      while place + 8 <= range.upperBound, let short = number(at: place, bytes: 4), let kind = number(at: place + 4, bytes: 4) {
        // 1: the size follows in 8 bytes, 0: up to the end.
        guard let size = short == 1 ? number(at: place + 8, bytes: 8) : short == 0 ? range.upperBound - place : short,
          size >= (short == 1 ? 16 : 8), size <= range.upperBound - place
        else { break }
        if kind == type(name) { found.append(place + (short == 1 ? 16 : 8)..<place + size) }
        place += size
      }
      return found
    }
    guard isMP4(file, version: version), let total = file.info?.total else { return nil }
    for media in boxes("moov", in: 0..<total).flatMap({ boxes("trak", in: $0) }).flatMap({ boxes("mdia", in: $0) }) {
      guard let handler = boxes("hdlr", in: media).first, number(at: handler.lowerBound + 8, bytes: 4) == type("soun"),
        let table = boxes("minf", in: media).flatMap({ boxes("stbl", in: $0) }).first,
        let offsets = (boxes("stco", in: table) + boxes("co64", in: table)).first,
        let count = number(at: offsets.lowerBound + 4, bytes: 4), count > 0
      else { continue }
      return total / count
    }
    return 0
  }

  /// Of the MPEG Layer III frame that begins here; `nil` when none does.
  private static func bitRate(_ bytes: ArraySlice<UInt8>) -> Double? {
    let header = Array(bytes.prefix(4))
    guard header.count == 4, header[0] == 0xFF, header[1] & 0xE6 == 0xE2, header[2] & 0x0C != 0x0C else { return nil }
    let version = header[1] >> 3 & 3  // 3 is MPEG 1, 1 is reserved
    let rates: [Double] =
      version == 3
      ? [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
      : [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
    let index = Int(header[2] >> 4)
    guard version != 1, (1...14).contains(index) else { return nil }
    return rates[index - 1] * 1000
  }
}
