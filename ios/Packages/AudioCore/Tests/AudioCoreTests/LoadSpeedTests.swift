import Testing

@testable import AudioCore

@Suite struct LoadSpeedTests {
  @Test func overTheLastSeconds() {
    var speed = LoadSpeed()
    speed.add(1_000, at: .seconds(0))
    #expect(speed.bytesPerSecond == nil)
    speed.add(3_000, at: .seconds(1))
    #expect(speed.bytesPerSecond == nil, "one piece says nothing")
    speed.add(5_000, at: .seconds(2))
    #expect(speed.bytesPerSecond == 2_000)
    #expect(speed.timeLeft(for: 60_000) == 30)
    // Slower from now on: the fast beginning is forgotten.
    for second in 3...30 { speed.add(5_000 + Int64(second - 2) * 100, at: .seconds(second)) }
    #expect(speed.bytesPerSecond == 100)
  }

  @Test func nothingComesOrItBeginsAnew() {
    var speed = LoadSpeed()
    for second in 0...20 { speed.add(4_000, at: .seconds(second)) }
    #expect(speed.bytesPerSecond == nil && speed.timeLeft(for: 10) == nil)
    speed.add(10, at: .seconds(21))
    speed.add(210, at: .seconds(23))
    #expect(speed.bytesPerSecond == 100)
  }
}
