/// Real time, but so many times faster: the waits of the code under test get short while a real server answers.
struct QuickClock: Clock {
  typealias Instant = ManualClock.Instant

  let factor: Double
  private let start = ContinuousClock.now

  init(_ factor: Double) { self.factor = factor }

  var now: Instant { Instant(offset: start.duration(to: .now) * factor) }
  var minimumResolution: Duration { .zero }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    try await Task.sleep(for: now.duration(to: deadline) / factor)
  }
}
