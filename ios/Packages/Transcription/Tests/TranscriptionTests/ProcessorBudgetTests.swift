import Foundation
import Synchronization
import Testing

@testable import Transcription

struct ProcessorBudgetTests {
  struct Row: Sendable, CustomTestStringConvertible {
    var what: String
    var next: Double
    /// (at, used)
    var samples: [(Double, Double)]
    var rest: Double?
    var testDescription: String { what }
  }

  @Test(arguments: [
    Row(what: "nothing measured yet", next: 5, samples: [], rest: 60),
    Row(what: "a fresh app", next: 5, samples: [(0, 1)], rest: 0),
    Row(what: "exactly calm", next: 5, samples: [(0, 0), (30, 24)], rest: 0),
    Row(what: "a little over calm: until the first work has left the window", next: 5, samples: [(0, 0), (10, 5), (30, 25)], rest: 40),
    Row(what: "much at once", next: 5, samples: [(0, 0), (20, 45)], rest: 60),
    Row(what: "steady work, 1 s for each", next: 5, samples: (0...60).map { (Double($0), Double($0)) }, rest: 36),
    Row(what: "old work has left the window", next: 5, samples: [(0, 0), (30, 100), (95, 101)], rest: 0),
    Row(what: "a gap counts as used at its end", next: 5, samples: [(0, 0), (300, 100)], rest: 60),
    Row(what: "a long piece needs a calmer minute", next: 30, samples: [(0, 0), (10, 5), (30, 12)], rest: 40),
    Row(what: "the longest piece after nothing", next: 30, samples: [(0, 0), (30, 9)], rest: 0),
    Row(what: "too long for the background", next: 31, samples: [(0, 0)], rest: nil),
  ])
  func rest(_ row: Row) {
    let rest = ProcessorBudget.rest(before: row.next, row.samples.map { .init(at: $0.0, used: $0.1) })
    #expect(rest == row.rest)
  }

  /// Pieces of any length up to the longest known, a player that uses 0.1 s in a second, and the rests between: never near the 48 s of iOS.
  @Test(arguments: 1...40) func neverComesNearTheLimit(seed: Int) {
    var random = SystemRandom(seed)
    let pieceCost = Double.random(in: 1...30, using: &random)
    // More threads than one: the processor may be used faster than the clock goes.
    let speed = Double.random(in: 0.3...2, using: &random)
    var (at, used, samples) = (0.0, 0.0, [ProcessorBudget.Sample(at: 0, used: 0)])
    var all = samples
    var pieces = 0
    func pass(_ seconds: Double, _ perSecond: Double) {
      var left = seconds
      while left > 0 {
        let step = min(0.25, left)
        (at, used, left) = (at + step, used + step * perSecond, left - step)
        all.append(.init(at: at, used: used))
      }
      samples.append(.init(at: at, used: used))
    }
    pass(120, Double.random(in: 0...1.5, using: &random))  // the listener had it in front of him
    let start = at
    while at < start + 1800 {
      guard let rest = ProcessorBudget.rest(before: pieceCost, samples) else {
        Issue.record("not in the background")
        return
      }
      if rest > 0 { pass(min(rest, 5), 0.1) } else {
        let cost = pieceCost * Double.random(in: 0.5...1, using: &random)
        pass(cost / speed, speed + 0.1)
        pieces += 1
      }
    }
    var (first, worst) = (0, 0.0)
    for sample in all where sample.at > start + 60 {
      while all[first + 1].at <= sample.at - 60 { first += 1 }
      worst = max(worst, sample.used - all[first].used)
    }
    #expect(worst < 45, "\(worst) s in a minute, piece \(pieceCost), speed \(speed)")
    #expect(pieces > 10)
  }

  @Test func theMeterLearnsWhatAPieceCosts() async {
    let clock = Clock()
    let meter = ProcessorMeter { clock.now }
    await meter.look()
    // Not known yet: careful, but it may begin.
    #expect(await meter.rest(before: .text) == 0)
    await meter.begin()
    clock.pass(20, 35)
    await meter.end(.text)
    #expect(await meter.rest(before: .text) == nil)
    #expect(await meter.rest(before: .voices) == 60)
    clock.pass(60, 0)
    #expect(await meter.rest(before: .voices) == 0)
  }

  @Test func theProcessIsMeasured() {
    let before = ProcessorMeter.process()
    var sum = 0.0
    while ProcessorMeter.process().used - before.used < 0.05 { sum += sin(sum) + 1 }
    let after = ProcessorMeter.process()
    #expect(after.at > before.at && after.used < before.used + 5 && sum > 0)
  }
}

private final class Clock: Sendable {
  private let sample = Mutex(ProcessorBudget.Sample(at: 1000, used: 3))
  var now: ProcessorBudget.Sample { sample.withLock { $0 } }
  func pass(_ seconds: Double, _ used: Double) { sample.withLock { ($0.at, $0.used) = ($0.at + seconds, $0.used + used) } }
}

private struct SystemRandom: RandomNumberGenerator {
  var state: UInt64
  init(_ seed: Int) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 }
  mutating func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state ^ (state >> 29)
  }
}
