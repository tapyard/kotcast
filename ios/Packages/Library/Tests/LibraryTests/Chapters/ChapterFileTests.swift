import Foundation
import Testing

@testable import Library

// Builders of the bytes, as the specifications of ID3v2 and MP4 lay them out.
private func big(_ value: Int, _ count: Int = 4) -> [UInt8] {
  (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}
private func syncsafe(_ value: Int) -> [UInt8] {
  (0..<4).reversed().map { UInt8((value >> ($0 * 7)) & 0x7F) }
}
private func frame(_ id: String, _ body: [UInt8], version: Int = 4, flags: UInt8 = 0) -> [UInt8] {
  Array(id.utf8) + (version == 4 ? syncsafe(body.count) : big(body.count)) + [0, flags] + body
}
private func title(_ text: String, encoding: UInt8 = 3, version: Int = 4) -> [UInt8] {
  let bytes: [UInt8] =
    switch encoding {
    case 0: Array(text.data(using: .windowsCP1251)!)
    case 1: Array(text.data(using: .utf16)!)
    default: Array(text.utf8)
    }
  return frame("TIT2", [encoding] + bytes + [0], version: version)
}
private func chapter(_ id: String, _ milliseconds: Int, _ sub: [UInt8], version: Int = 4) -> [UInt8] {
  frame("CHAP", Array(id.utf8) + [0] + big(milliseconds) + big(milliseconds + 1) + big(-1) + big(-1) + sub, version: version)
}
private func contents(_ children: [String], version: Int = 4) -> [UInt8] {
  frame("CTOC", Array("toc".utf8) + [0, 3, UInt8(children.count)] + children.flatMap { Array($0.utf8) + [0] }, version: version)
}
private func tag(_ frames: [UInt8], version: Int = 4, flags: UInt8 = 0) -> [UInt8] {
  Array("ID3".utf8) + [UInt8(version), 0, flags] + syncsafe(frames.count) + frames + [0xFF, 0xFB, 0x90, 0x00]
}
private func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
  big(body.count + 8) + Array(type.utf8) + body
}

private let two = [Chapter(start: 0, title: "Вступление"), Chapter(start: 323.5, title: "Два")]

/// The bytes of a file of which only `present` are on disk.
private func read(_ file: [UInt8], present: [Range<Int>]? = nil) -> ChapterFile.Answer {
  ChapterFile.read { offset, count in
    guard offset >= 0, offset < file.count else { return Data() }
    let range = Int(offset)..<min(file.count, Int(offset) + count)
    if let present, !present.contains(where: { $0.lowerBound <= range.lowerBound && range.upperBound <= $0.upperBound }) {
      return nil
    }
    return Data(file[range])
  }
}

struct ChapterFileTests {
  /// Written by ffmpeg.
  @Test(arguments: ["chapters-v3.mp3", "chapters-v4.mp3", "chapters.m4a"])
  func ofARealWriter(name: String) {
    let long =
      "A chapter with a much longer title, long enough to pass one hundred and twenty eight bytes of size in the frame, и ещё по-русски тоже"
    #expect(
      read(Array(fixture(name))) == .chapters([Chapter(start: 0, title: "Вступление"), Chapter(start: 2, title: long)]))
  }

  @Test(arguments: [3, 4])
  func id3(version: Int) {
    let file = tag(
      chapter("c1", 323_500, title("Два", encoding: 1, version: version), version: version)
        + contents(["c0", "c1"], version: version)
        + chapter("c0", 0, title("Вступление", version: version), version: version), version: version)
    #expect(read(file) == .chapters(two))
  }

  @Test func theTableDecidesWhatIsListed() {
    let file = tag(
      chapter("a", 0, title("Вступление")) + chapter("hidden", 100, title("x")) + chapter("b", 323_500, title("Два"))
        + contents(["a", "b"]))
    #expect(read(file) == .chapters(two))
  }

  @Test func oldTitlesAndChaptersWithoutATitle() {
    let file = tag(chapter("a", 0, title("Вступление", encoding: 0)) + chapter("b", 323_500, []))
    #expect(read(file) == .chapters([two[0], Chapter(start: 323.5, title: "Глава 2")]))
  }

  @Test func plainSizesInVersion4AndUnsynchronisation() {
    // A cover of more than 127 bytes with a size written without the sync-safe bits.
    let cover = Array("APIC".utf8) + big(200) + [0, 0] + [UInt8](repeating: 1, count: 200)
    let frames = chapter("a", 0, title("Вступление")) + chapter("b", 323_500, title("Два"))
    #expect(read(tag(cover + frames)) == .chapters(two))
    let old = chapter("a", 0, title("Вступление", encoding: 1, version: 3), version: 3)
      + chapter("b", 323_500, title("Два", encoding: 1, version: 3), version: 3)
    var unsynchronised: [UInt8] = []
    for byte in old {
      unsynchronised.append(byte)
      if byte == 0xFF { unsynchronised.append(0) }
    }
    #expect(unsynchronised.count > old.count)
    #expect(read(tag(unsynchronised, version: 3, flags: 0x80)) == .chapters(two))
  }

  @Test func aCoverNotYetThereDoesNotHideWhatIsBeyondIt() {
    let cover = frame("APIC", [UInt8](repeating: 1, count: 100_000))
    let frames = chapter("a", 0, title("Вступление")) + chapter("b", 323_500, title("Два"))
    let file = tag(cover + frames)
    let after = 10 + cover.count
    #expect(read(file, present: []) == .notYet)
    #expect(read(file, present: [0..<1000]) == .notYet)
    #expect(read(file, present: [0..<20, after..<file.count]) == .chapters(two))
    #expect(read(file, present: [0..<20, after..<(after + 20)]) == .notYet)
  }

  @Test func mp4() {
    let list = [1, 0, 0, 0] + [0, 0, 0, 0] + [2]
      + big(0, 8) + [UInt8("Вступление".utf8.count)] + Array("Вступление".utf8)
      + big(3_235_000_000, 8) + [UInt8("Два".utf8.count)] + Array("Два".utf8)
    let movie = box("moov", box("mvhd", [UInt8](repeating: 0, count: 100)) + box("udta", box("chpl", list)))
    let start = box("ftyp", Array("M4A ".utf8))
    let file = start + box("mdat", [UInt8](repeating: 7, count: 5000)) + movie
    #expect(read(file) == .chapters(two))
    // The index at the end has not arrived.
    #expect(read(file, present: [0..<1000]) == .notYet)
    #expect(read(start + movie) == .chapters(two))
    #expect(read(start + box("moov", box("udta", []))) == .absent)
    #expect(read(start + box("mdat", [1, 2, 3])) == .absent)
  }

  @Test func filesWithoutChapters() {
    #expect(read([]) == .absent)
    #expect(read([0xFF, 0xFB] + [UInt8](repeating: 0, count: 100)) == .absent)
    #expect(read(tag(frame("TIT2", [3, 65]) + [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])) == .absent)
    #expect(read(Array("ID3".utf8) + [2, 0, 0] + syncsafe(100) + [UInt8](repeating: 1, count: 100)) == .absent)
  }

  /// Sizes that lie: nothing traps and nothing asks for gigabytes.
  @Test func damagedFiles() {
    let good = tag(chapter("a", 0, title("Вступление")) + contents(["a", "toc"]) + chapter("b", 5, title("Два")))
    let movie = box("ftyp", []) + box("moov", box("udta", box("chpl", [1, 0, 0, 0, 0, 0, 0, 0, 255] + big(-1, 8) + [255])))
    var generator = SystemRandomNumberGenerator()
    for original in [good, movie] {
      for length in 0..<original.count { _ = read(Array(original[..<length])) }
      for position in 0..<original.count {
        var file = original
        for value: UInt8 in [0, 1, 0x7F, 0xFF, .random(in: 0...255, using: &generator)] {
          file[position] = value
          _ = read(file)
        }
      }
    }
    var largest = 0
    _ = ChapterFile.read { offset, count in
      largest = max(largest, count)
      let head = Array("ID3".utf8) + [3, 0, 0x80, 0x7F, 0x7F, 0x7F, 0x7F]
      return offset < head.count ? Data(head.dropFirst(Int(offset)).prefix(count)) : Data()
    }
    #expect(largest <= 32 << 20)
    #expect(read(box("ftyp", []) + [0, 0, 0, 1] + Array("moov".utf8) + [UInt8](repeating: 0xFF, count: 8)) == .absent)
  }
}
