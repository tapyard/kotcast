import Foundation

/// `pubDate` as feeds write it: RFC 822 with its liberties, and ISO 8601.
enum FeedDate {
  static func parse(_ text: String) -> Date? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let iso = /^(\d{4})-(\d\d?)-(\d\d?)(?:[T ]+(\d\d?):(\d\d)(?::(\d\d)(?:\.\d+)?)?)?\s*(Z|[A-Z]{2,4}|[+\-]\d\d(?::?\d\d)?)?/
    if let match = text.firstMatch(of: iso) {
      return date(match.1, Int(match.2), match.3, match.4, match.5, match.6, match.7)
    }
    // The weekday is skipped: it is often wrong, and it decides nothing.
    let rfc = /(\d{1,2})[\s\-]+([A-Za-z]{3,9})\.?[\s\-]+(\d{2,4})(?:[\s,]+(\d{1,2}):(\d\d)(?::(\d\d))?)?\s*([A-Za-z]{1,4}|[+\-]\d{1,2}(?::?\d\d)?)?/
    guard let match = text.firstMatch(of: rfc) else { return nil }
    let month = months.firstIndex(of: String(match.2.prefix(3)).lowercased()).map { $0 + 1 }
    return date(match.3, month, match.1, match.4, match.5, match.6, match.7)
  }

  private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

  private static let zones: [String: Int] = [
    "EST": -5, "EDT": -4, "CST": -6, "CDT": -5, "MST": -7, "MDT": -6, "PST": -8, "PDT": -7, "BST": 1, "CET": 1,
    "CEST": 2, "EET": 2, "EEST": 3, "MSK": 3,
  ]

  private static func date(
    _ year: Substring, _ month: Int?, _ day: Substring, _ hour: Substring?, _ minute: Substring?, _ second: Substring?,
    _ zone: Substring?
  ) -> Date? {
    guard var y = Int(year), let month, let d = Int(day) else { return nil }
    if y < 100 { y += y < 70 ? 2000 : 1900 }
    let h = hour.flatMap { Int($0) } ?? 0
    let m = minute.flatMap { Int($0) } ?? 0
    let s = second.flatMap { Int($0) } ?? 0
    guard (1...12).contains(month), (1...31).contains(d), (0...24).contains(h), m < 60, s <= 60 else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let components = DateComponents(year: y, month: month, day: d, hour: h, minute: m, second: s)
    return calendar.date(from: components).map { $0.addingTimeInterval(-offset(zone)) }
  }

  private static func offset(_ zone: Substring?) -> TimeInterval {
    guard let zone else { return 0 }
    guard let sign = zone.first, sign == "+" || sign == "-" else {
      return Double(zones[zone.uppercased()] ?? 0) * 3600
    }
    let digits = zone.dropFirst().filter(\.isNumber)
    let hours = Int(digits.count > 2 ? digits.dropLast(2) : digits[...]) ?? 0
    let minutes = digits.count > 2 ? Int(digits.suffix(2)) ?? 0 : 0
    return Double(hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
  }
}
