import Foundation
import Testing
import AudioCore

@Suite struct ByteRangesTests {
  @Test func touchingRangesMerge() {
    var set = ByteRanges()
    set.insert(0..<10)
    set.insert(20..<30)
    set.insert(10..<20)
    #expect(set.ranges == [0..<30])
  }

  @Test func emptyRangeChangesNothing() {
    var set = ByteRanges([0..<10])
    set.insert(5..<5)
    set.insert(20..<20)
    #expect(set.ranges == [0..<10])
  }

  @Test func contiguousAndGaps() {
    let set = ByteRanges([20..<30, 0..<10])
    #expect(set.contiguous(from: 25) == 5)
    #expect(set.contiguous(from: 12) == 0)
    #expect(set.contiguous(from: 10) == 0)
    #expect(set.contains(20) && !set.contains(30))
    #expect(set.gaps(in: 0..<40) == [10..<20, 30..<40])
    #expect(set.gaps(in: 5..<25) == [10..<20])
    #expect(set.gaps(in: 22..<28) == [])
    #expect(set.byteCount == 20)
  }

  @Test func decodingRestoresTheInvariant() throws {
    let json = Data(#"{"ranges":[[20,30],[0,10],[5,20]]}"#.utf8)
    #expect(try JSONDecoder().decode(ByteRanges.self, from: json).ranges == [0..<30])
  }

  @Test func randomInsertsMatchNaiveSet() {
    var random = SeededGenerator(state: 1)
    var set = ByteRanges()
    var model = Set<Int64>()
    for _ in 0..<1000 {
      let lower = Int64.random(in: 0..<2000, using: &random)
      let upper = min(2000, lower + Int64.random(in: 0...8, using: &random))
      set.insert(lower..<upper)
      model.formUnion(lower..<upper)
      #expect(set.byteCount == Int64(model.count))
      #expect(zip(set.ranges, set.ranges.dropFirst()).allSatisfy { $0.upperBound < $1.lowerBound })
    }
    #expect((0..<2000).allSatisfy { set.contains($0) == model.contains($0) })
  }
}

private struct SeededGenerator: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
