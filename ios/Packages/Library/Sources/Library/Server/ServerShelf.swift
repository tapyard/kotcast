import Foundation

/// «Сортировка» of a library on the server.
public enum ServerOrder: String, Codable, CaseIterable, Sendable {
  /// The newest first.
  case added
  case title, author
}

/// The list of a library: thousands of books, so what the search looks at is made once. Pure.
public struct ServerShelf: Sendable {
  private struct Entry: Sendable {
    var item: ServerItem
    /// Title, author, narrator and series, only letters and digits.
    var names: [String]
  }

  private let entries: [Entry]

  public init(_ items: [ServerItem], by order: ServerOrder) {
    entries = Self.sorted(items, by: order).map { item in
      Entry(item: item, names: [item.title, item.author, item.narrator, item.series].compactMap(\.self).map(Library.bare).filter { !$0.isEmpty })
    }
  }

  /// In their order. The words may be typed in the other alphabet or on the other keyboard, and may stand in different names: «остров
  /// стивенсон». Without words: all.
  public func items(matching query: String = "") -> [ServerItem] {
    guard query.contains(where: { !$0.isWhitespace }) else { return entries.map(\.item) }
    let whole = Self.variants(of: query)
    let words = query.split(whereSeparator: \.isWhitespace).map { Self.variants(of: String($0)) }.filter { !$0.isEmpty }
    guard !whole.isEmpty else { return [] }
    func has(_ names: [String], _ variants: [String]) -> Bool { names.contains { name in variants.contains(where: name.contains) } }
    return entries.filter { entry in has(entry.names, whole) || words.allSatisfy { has(entry.names, $0) } }.map(\.item)
  }

  private static func variants(of words: String) -> [String] {
    Set(SearchVariants.of(words).map(Library.bare)).filter { !$0.isEmpty }.sorted()
  }

  /// The same one after the other by title, then by id; what is not known comes last.
  static func sorted(_ items: [ServerItem], by order: ServerOrder) -> [ServerItem] {
    func compare(_ one: String, _ other: String) -> ComparisonResult {
      let (one, other) = (one.trimmingCharacters(in: .whitespaces), other.trimmingCharacters(in: .whitespaces))
      if one.isEmpty || other.isEmpty { return one.isEmpty == other.isEmpty ? .orderedSame : one.isEmpty ? .orderedDescending : .orderedAscending }
      return one.localizedStandardCompare(other)
    }
    func first(_ one: ServerItem, _ other: ServerItem) -> ComparisonResult {
      switch order {
      case .title: return .orderedSame
      case .author: return compare(one.author, other.author)
      case .added: return (other.addedAt ?? .distantPast).compare(one.addedAt ?? .distantPast)
      }
    }
    return items.sorted { one, other in
      for result in [first(one, other), compare(one.title, other.title)] where result != .orderedSame { return result == .orderedAscending }
      return one.id < other.id
    }
  }
}

/// The form of the server: what is typed, before anybody is asked. Pure.
public struct ServerDraft: Equatable, Sendable {
  public var address: String
  public var user: String
  public var password = ""

  public init(address: String = "", user: String = "") {
    self.address = address
    self.user = user
  }

  public var isComplete: Bool { ![address, user, password].contains { $0.allSatisfy(\.isWhitespace) } }

  /// It may be one: `books.example.org`, `http://192.168.1.5:13378/shelf`.
  public var hasAddress: Bool { !ServerAddress.choices(address).isEmpty }
}
