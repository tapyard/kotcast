import Testing
@testable import AudioCore

@Suite struct FetchPlannerTests {
  private let have = ByteRanges([0..<10, 40..<50, 80..<90])

  private func next(_ demands: [Int64], playhead: Int64, total: Int64? = 100) -> Range<Int64>? {
    FetchPlanner.next(total: total, have: have, demands: demands, playhead: playhead)
  }

  @Test func theFirstDemandInAHoleWins() {
    #expect(next([45, 60, 20], playhead: 0) == 60..<80)
    #expect(next([95], playhead: 0) == 95..<100)
  }

  @Test func thenTheHoleFromThePlayheadOn() {
    #expect(next([], playhead: 20) == 20..<40)
    #expect(next([5], playhead: 42) == 50..<80)
  }

  @Test func thenTheFirstHoleOfTheFile() {
    let have = ByteRanges([0..<10, 40..<100])
    #expect(FetchPlanner.next(total: 100, have: have, demands: [70], playhead: 60) == 10..<40)
    #expect(next([], playhead: 500) == 10..<40)
  }

  @Test func nothingWhenComplete() {
    #expect(FetchPlanner.next(total: 100, have: ByteRanges([0..<100]), demands: [10], playhead: 5) == nil)
  }

  @Test func theStartWhenTheSizeIsUnknown() {
    #expect(next([5_000_000], playhead: 7, total: nil) == 0..<65_536)
  }

  @Test func aPlaceOutsideTheFileIsNoDemand() {
    #expect(next([100, -1], playhead: 0) == 10..<40)
    #expect(next([], playhead: -5) == 10..<40)
  }
}
