import AudioCore
import Testing

@testable import Library

private let a = EpisodeID(rawValue: "a"), b = EpisodeID(rawValue: "b")

@Suite struct SpaceWarningTests {
  private func due(_ moments: [(EpisodeID?, Fetcher.State, Bool, Int)]) -> [Bool] {
    var warning = SpaceWarning()
    return moments.map {
      warning.isDue(SpaceWarning.Moment(current: $0.0, fetchState: $0.1, isQueueFull: $0.2, storedCount: $0.3))
    }
  }

  @Test func theNewAttemptsOfThePlayerAreNoNews() {
    #expect(
      due([
        (a, .running, false, 3), (a, .noSpace, false, 3), (a, .running, false, 3), (a, .noSpace, false, 3),
        (a, .waitingForNetwork, false, 3), (a, .noSpace, false, 3),
      ]) == [false, true, false, false, false, false])
  }

  @Test func afterADeletionAnotherEpisodeOrACompleteOneItIsNewsAgain() {
    #expect(due([(a, .noSpace, false, 3), (a, .running, false, 2), (a, .noSpace, false, 2)]) == [true, false, true])
    #expect(due([(a, .noSpace, false, 3), (b, .running, false, 3), (b, .noSpace, false, 3)]) == [true, false, true])
    #expect(due([(a, .noSpace, false, 3), (a, .complete, false, 3), (a, .noSpace, false, 3)]) == [true, false, true])
    // More on disk is no room.
    #expect(due([(a, .noSpace, false, 3), (a, .running, false, 4), (a, .noSpace, false, 4)]) == [true, false, false])
  }

  @Test func theQueueSaysItEachTimeTheListenerAsks() {
    #expect(
      due([(nil, .idle, true, 3), (nil, .idle, true, 3), (nil, .idle, false, 3), (nil, .idle, true, 3)])
        == [true, false, false, true])
  }
}
