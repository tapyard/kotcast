import Foundation

enum Timecode {
  /// Seconds (`3600`, `12.5`), `mm:ss` or `h:mm:ss`, also with a fraction. `nil`: something else.
  static func seconds(_ text: String) -> TimeInterval? {
    let parts = text.trimmed.split(separator: ":", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count) else { return nil }
    var total = 0.0
    for (index, part) in parts.enumerated() {
      guard part.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let value = Double(part),
        // Seconds and, after hours, minutes stay below 60; the leading part may be anything.
        index == 0 || value < 60
      else { return nil }
      total = total * 60 + value
    }
    return total.isFinite && total < 1_000_000 ? total : nil
  }
}
