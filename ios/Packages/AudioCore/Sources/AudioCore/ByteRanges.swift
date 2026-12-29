/// A set of bytes kept as half-open ranges: sorted, disjoint, not touching.
public struct ByteRanges: Equatable, Sendable, Codable {
  public private(set) var ranges: [Range<Int64>] = []

  public init(_ ranges: [Range<Int64>] = []) {
    for range in ranges { insert(range) }
  }

  // A map read from disk must not be trusted to keep the invariant.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(try values.decode([Range<Int64>].self, forKey: .ranges))
  }

  public mutating func insert(_ range: Range<Int64>) {
    guard !range.isEmpty else { return }
    // ranges[first..<end] overlap or touch the new one.
    let first = ranges.firstIndex { $0.upperBound >= range.lowerBound } ?? ranges.endIndex
    let end = ranges[first...].firstIndex { $0.lowerBound > range.upperBound } ?? ranges.endIndex
    var merged = range
    if first < end {
      merged = min(range.lowerBound, ranges[first].lowerBound)..<max(range.upperBound, ranges[end - 1].upperBound)
    }
    ranges.replaceSubrange(first..<end, with: [merged])
  }

  public func contains(_ offset: Int64) -> Bool {
    contiguous(from: offset) > 0
  }

  /// Bytes available from `offset` without a hole; 0 in a hole.
  public func contiguous(from offset: Int64) -> Int64 {
    guard let range = ranges.first(where: { $0.contains(offset) }) else { return 0 }
    return range.upperBound - offset
  }

  public func gaps(in whole: Range<Int64>) -> [Range<Int64>] {
    var gaps: [Range<Int64>] = []
    var cursor = whole.lowerBound
    for range in ranges where range.upperBound > cursor && range.lowerBound < whole.upperBound {
      if range.lowerBound > cursor { gaps.append(cursor..<range.lowerBound) }
      cursor = range.upperBound
    }
    if cursor < whole.upperBound { gaps.append(cursor..<whole.upperBound) }
    return gaps
  }

  public var byteCount: Int64 {
    ranges.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
  }
}
