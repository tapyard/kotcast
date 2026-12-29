/// What to fetch next. Pure: the fetcher decides how much of the answer goes into one request.
public struct FetchPlanner: Sendable {
  /// Asked for while nobody knows the size of the file.
  static let firstRequest: Range<Int64> = 0..<65_536

  /// From the first demand that sits in a hole, else from the playhead on, else the first hole of the file; always up to
  /// the end of that hole. `nil` when nothing is missing.
  public static func next(total: Int64?, have: ByteRanges, demands: [Int64], playhead: Int64) -> Range<Int64>? {
    guard let total else { return firstRequest }
    if let demand = unmet(total: total, have: have, demands: demands) {
      return have.gaps(in: demand..<total).first
    }
    let start = min(max(playhead, 0), max(total, 0))
    return have.gaps(in: start..<max(total, 0)).first ?? have.gaps(in: 0..<max(total, 0)).first
  }

  /// The first demand that waits for bytes the file does not have. A place outside the file is not a demand.
  static func unmet(total: Int64, have: ByteRanges, demands: [Int64]) -> Int64? {
    demands.first { $0 >= 0 && $0 < total && !have.contains($0) }
  }
}
