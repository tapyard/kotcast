import CoreGraphics
import Testing

@testable import DesignSystem

struct EqualizerTests {
  /// 10 points for a decibel.
  private let scale = GainScale(length: 240)

  @Test func aGainAndItsPlace() {
    #expect([-12, 0, 3.5, 12].map { scale.place(of: $0) } == [0, 120, 155, 240])
    #expect([-50, 0, 124, 126, 240, 900].map { scale.gain(at: $0) } == [-12, -12, 0, 1, 12, 12])
    #expect(GainScale(length: 0).gain(at: 5) == 0)
  }

  /// VoiceOver goes the same steps.
  @Test func aHalfGoesToTheNextWholeOne() {
    #expect(GainScale.gain(3.5, movedBy: 1) == 4)
    #expect(GainScale.gain(3.5, movedBy: -1) == 3)
    #expect(GainScale.gain(-3.5, movedBy: 0) == -3.5)
    #expect(GainScale.gain(3, movedBy: 1) == 4)
    #expect(GainScale.gain(12, movedBy: 1) == 12)
    #expect(GainScale.gain(-11.5, movedBy: -3) == -12)
  }

  @Test func aFingerOnTheKnobTakesItAlong() {
    // 3.5 stands at 155; the finger comes down 10 points beside its middle.
    var hold = scale.hold(at: 165, gain: 3.5, reach: 17)
    #expect(hold.move(to: 165, on: scale) == nil && hold.move(to: 169, on: scale) == nil && !hold.hasMoved)
    #expect(hold.move(to: 171, on: scale) == 4)
    #expect(hold.move(to: 173, on: scale) == nil)
    #expect(hold.move(to: 140, on: scale) == 1)
    #expect(hold.move(to: 165, on: scale) == 3.5 && hold.hasMoved)
    #expect(hold.move(to: 900, on: scale) == 12)
  }

  @Test func theKnobComesToAFingerOnTheLine() {
    var hold = scale.hold(at: 60, gain: 3.5, reach: 17)
    #expect(hold.move(to: 60, on: scale) == -6)
    #expect(hold.move(to: 71, on: scale) == -5)
  }
}
