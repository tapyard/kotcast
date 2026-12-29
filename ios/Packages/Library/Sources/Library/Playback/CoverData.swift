import Foundation

/// Whether a picture came whole. The system cannot say: it calls a cut JPEG or PNG complete and draws the rest grey (measured), and a body
/// without a length that breaks off looks finished to the network too.
public enum CoverData {
  /// `true` also for formats that are not known here.
  public static func isComplete(_ data: Data) -> Bool {
    let bytes = [UInt8](data)
    if bytes.starts(with: [0xFF, 0xD8]) { return jpegEnds(bytes) }
    if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data.range(of: Data("IEND".utf8), options: .backwards) != nil }
    return true
  }

  /// From marker to marker up to the end mark: a small picture inside the first segments has an end mark of its own, and there may be more
  /// after the last one.
  private static func jpegEnds(_ bytes: [UInt8]) -> Bool {
    var at = 2
    while at + 1 < bytes.count {
      guard bytes[at] == 0xFF else {
        at += 1  // inside a scan
        continue
      }
      switch bytes[at + 1] {
      case 0xD9: return true
      case 0x00, 0x01, 0xD0...0xD7: at += 2  // part of a scan
      case 0xFF: at += 1
      default:
        guard at + 3 < bytes.count else { return false }
        at += 2 + max(2, Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]))
      }
    }
    return false
  }
}
