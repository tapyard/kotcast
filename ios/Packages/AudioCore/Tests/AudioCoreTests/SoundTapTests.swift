import AVFoundation
import Foundation
import Testing

@testable import AudioCore

/// The equalizer in the real AVPlayer. That it takes nothing away when the bytes run out is tested with the slow lines in
/// `AVPlayerEngineTests`, where every second one has it on.
@MainActor @Suite(.serialized) struct SoundTapTests {
  private static let quiet = SoundShape(gains: Array(repeating: -12, count: SoundShape.bands.count), deesser: .medium)

  private let engine = AVPlayerEngine()
  private let probe = SoundProbe()

  private func whole(_ data: Data) throws -> PartlyFilled { try PartlyFilled(data, ranges: [0..<data.count]) }

  /// How much of the level is left in the pieces from this place to that, at the median.
  private func left(_ range: ClosedRange<TimeInterval>) -> Float? {
    let shares = probe.pieces.filter { range.contains($0.from) && range.contains($0.to) && $0.peak > 0.01 }.map { $0.left / $0.peak }.sorted()
    return shares.isEmpty ? nil : shares[shares.count / 2]
  }

  @Test(arguments: [1, 2] as [Float]) func itIsHeardAndComesAndGoesWithoutAGap(rate: Float) async throws {
    let episode = try whole(AudioFixtures.tone)
    engine.volume = 0
    engine.sound = Self.quiet
    probe.listen(to: engine)
    engine.load(episode.file, id: episode.id, at: 30, playing: true, rate: rate)
    #expect(await eventually { engine.snapshot.time > 34 })
    #expect(try #require(left(31...33)) < 0.45)
    engine.sound = .flat
    let off = engine.snapshot.time
    #expect(await eventually { engine.snapshot.time > off + 5 })
    // The player works ahead of the ear, by a second or so.
    #expect(try #require(left(off + 3...off + 5)) == 1)
    engine.sound = Self.quiet
    let on = engine.snapshot.time
    #expect(await eventually { engine.snapshot.time > on + 5 })
    #expect(try #require(left(on + 3...on + 5)) < 0.45)
    engine.seek(to: 100)
    #expect(await eventually { engine.snapshot.time > 104 })
    #expect(try #require(left(101...103)) < 0.45)
    #expect(probe.unheard(in: 31...on + 4).isEmpty, "\(probe.unheard(in: 31...on + 4))")
    #expect(engine.repairs == AVPlayerEngine.Repairs())
    engine.unload()
  }

  /// In an M4A with a picture in front the sound is track 2.
  @Test func theTrackMayHaveAnotherNumber() async throws {
    let episode = try whole(AudioFixtures.pictureFirst)
    engine.volume = 0
    engine.sound = Self.quiet
    probe.listen(to: engine)
    engine.load(episode.file, id: episode.id, at: 0, playing: true, rate: 1)
    #expect(await eventually { engine.snapshot.time > 5 })
    #expect(try #require(left(3...5)) < 0.45)
    #expect(try await engine.player?.currentItem?.asset.loadTracks(withMediaType: .audio).first?.trackID == 2)
    engine.unload()
  }

  /// Without the probe there is no tap before it is switched on. When it comes the player stops for a moment, and goes on by itself.
  @Test func switchedOnWhilePlayingItDoesNotStopThePlayer() async throws {
    for data in [AudioFixtures.tone, AudioFixtures.indexFirst] {
      let episode = try whole(data)
      engine.volume = 0
      engine.sound = .flat
      engine.load(episode.file, id: episode.id, at: 0, playing: true, rate: 1)
      #expect(await eventually { engine.snapshot.time > 2 })
      #expect(engine.player?.currentItem?.audioMix == nil)
      var last = (place: 0.0, at: ContinuousClock.now)
      var longest = 0.0
      func watch(_ seconds: Double) async {
        let end = ContinuousClock.now + .seconds(seconds)
        while .now < end {
          let place = engine.player?.currentTime().seconds ?? 0
          if place > last.place { last = (place, .now) }
          longest = max(longest, (ContinuousClock.now - last.at) / .seconds(1))
          try? await Task.sleep(for: .milliseconds(5))
        }
      }
      let (from, began) = (engine.snapshot.time, ContinuousClock.now)
      await watch(1)
      let usual = longest
      engine.sound = Self.quiet
      await watch(3)
      #expect(engine.player?.currentItem?.audioMix != nil)
      #expect(longest < usual + 0.4, "stood still for \(longest) s, before \(usual) s")
      let passed = (ContinuousClock.now - began) / .seconds(1)
      #expect(abs(engine.snapshot.time - from - passed) < 0.45, "\(engine.snapshot.time - from) s in \(passed) s")
      #expect(engine.repairs == AVPlayerEngine.Repairs())
      engine.unload()
    }
  }

  @Test func nothingHoldsOnToADroppedPlayer() async throws {
    let episode = try whole(AudioFixtures.tone)
    engine.volume = 0
    engine.sound = Self.quiet
    for _ in 0..<5 { engine.load(episode.file, id: episode.id, at: 10, playing: true, rate: 1) }
    #expect(await eventually { engine.snapshot.time > 11 })
    weak let player = engine.player
    engine.unload()
    #expect(await eventually { player == nil && episode.file.subscriberCount == 0 })
  }
}
