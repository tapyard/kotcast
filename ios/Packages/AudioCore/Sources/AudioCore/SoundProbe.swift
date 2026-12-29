#if DEBUG
import AVFoundation
import Synchronization

/// Tells which seconds of an episode a player really decoded and sent on: the judge of "it sounds", because the clock of a player
/// also runs through audio that never comes out. For tests and the lab.
///
/// A new item closes the last one: what was decoded from its place on, but dropped with the old player, did not sound. The tap
/// comes in a moment after the item, with many players up to 2 s; that stretch cannot be judged and is told apart as
/// `unjudged`.
///
/// A muted player stops decoding after a few seconds: use volume 0 instead. The probe only looks at the samples.
public final class SoundProbe: Sendable {
  struct Piece: Sendable {
    /// When it was decoded, shortly before it sounds.
    var at: ContinuousClock.Instant
    var from: TimeInterval
    var to: TimeInterval
    /// 0...1; exactly 0 where the player had nothing to play.
    var peak: Float
    /// After `SoundFilter`.
    var left: Float
  }

  /// The newest pieces that are kept, so that a long run does not fill the memory: of half an hour of sound at least. At most
  /// twice as many are held.
  private static let kept = 20_000

  private struct Player {
    var place: TimeInterval
    /// Where the tap came in, or, up to 0.5 s later, where the decoder had something: its first packets after a start are silent.
    var tapped: TimeInterval?
    var firstPiece: TimeInterval?
  }

  private struct State {
    var pieces: [Piece] = []
    var players: [Player] = []
  }

  private let state = Mutex(State())

  public init() {}

  var pieces: [Piece] { state.withLock { $0.pieces } }

  /// When something was last decoded, sound or silence; `nil` when the probe has not heard from the player at all.
  public var lastDecoded: ContinuousClock.Instant? { state.withLock { $0.pieces.last?.at } }

  /// Everything rendered with a level above zero, sorted and merged over gaps of rounding.
  public var heard: [ClosedRange<TimeInterval>] {
    Self.merged(pieces.filter { $0.peak > 0 && $0.to > $0.from }.map { $0.from...$0.to })
  }

  private static func merged(_ parts: [ClosedRange<TimeInterval>]) -> [ClosedRange<TimeInterval>] {
    var merged: [ClosedRange<TimeInterval>] = []
    for part in parts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = merged.last, part.lowerBound <= last.upperBound + 0.001 {
        merged[merged.count - 1] = last.lowerBound...max(last.upperBound, part.upperBound)
      } else {
        merged.append(part)
      }
    }
    return merged
  }

  /// The parts of `range` that were never rendered, of at least `length`, without those that could not be judged.
  public func unheard(in range: ClosedRange<TimeInterval>, atLeast length: TimeInterval = 0.05) -> [ClosedRange<TimeInterval>] {
    Self.gaps(in: range, between: Self.merged(heard + blind), atLeast: length)
  }

  /// The parts of `range` that played before the tap was there, and were not heard at another time.
  public func unjudged(in range: ClosedRange<TimeInterval>, atLeast length: TimeInterval = 0.05) -> [ClosedRange<TimeInterval>] {
    let heard = heard
    return blind.filter { $0.overlaps(range) }.flatMap { Self.gaps(in: $0.clamped(to: range), between: heard, atLeast: length) }
  }

  private var blind: [ClosedRange<TimeInterval>] {
    state.withLock { $0.players.map { $0.place...max($0.place, $0.tapped ?? .infinity) } }
  }

  /// Seconds since `moment` that had sounded before, all returns together. The tap is ahead of the ear, and what was decoded
  /// when a seek came is thrown away: so of each run only as much counts as there was time for at `rate`. That is up to 0.3 s
  /// of the wall too much for each seek.
  public func repeated(since moment: ContinuousClock.Instant, rate: Float = 1) -> TimeInterval {
    var top = -TimeInterval.infinity, sum = 0.0
    var run: (from: TimeInterval, to: TimeInterval, at: ContinuousClock.Instant)?
    func close(at end: ContinuousClock.Instant) {
      guard let last = run else { return }
      let to = min(last.to, last.from + (end - last.at) / .seconds(1) * Double(rate))
      if last.at >= moment { sum += max(0, min(to, top) - last.from) }
      top = max(top, to)
      run = nil
    }
    for piece in pieces {
      // A seek shows as pieces without a length.
      if let last = run, abs(piece.from - last.to) > 0.02 || piece.to <= piece.from { close(at: piece.at) }
      guard piece.peak > 0, piece.to > piece.from else { continue }
      run = (run?.from ?? piece.from, piece.to, run?.at ?? piece.at)
    }
    close(at: .now)
    return sum
  }

  private static func gaps(
    in range: ClosedRange<TimeInterval>, between parts: [ClosedRange<TimeInterval>], atLeast length: TimeInterval
  ) -> [ClosedRange<TimeInterval>] {
    var gaps: [ClosedRange<TimeInterval>] = []
    var place = range.lowerBound
    for part in parts where part.upperBound > range.lowerBound && part.lowerBound < range.upperBound {
      if part.lowerBound > place { gaps.append(place...part.lowerBound) }
      place = max(place, part.upperBound)
    }
    if range.upperBound > place { gaps.append(place...range.upperBound) }
    return gaps.filter { $0.upperBound - $0.lowerBound >= length }
  }

  /// Listens to everything this engine plays from its next `load` on. Give the engine volume 0, not `muted`, to keep it silent.
  @MainActor public func listen(to engine: AVPlayerEngine) {
    engine.onItem = { [self] place in
      let player = state.withLock { state in
        state.pieces.removeAll { $0.from >= place }
        // Dropped before its tap came: it can have played no further than the place the new one starts from.
        if let last = state.players.indices.last, state.players[last].tapped == nil {
          state.players[last].tapped = max(state.players[last].place, place)
        }
        state.players.append(Player(place: place))
        return state.players.count - 1
      }
      return { [self] range, came, left in
        guard range.isValid, range.start.isNumeric, range.duration.isNumeric else { return }
        add(Piece(at: .now, from: range.start.seconds, to: range.end.seconds, peak: came, left: left), player: player)
      }
    }
  }

  private nonisolated func add(_ piece: Piece, player: Int) {
    state.withLock { state in
      guard player == state.players.count - 1 else { return }  // of a player that is gone
      if state.players[player].tapped == nil, piece.to > piece.from {
        let first = state.players[player].firstPiece ?? piece.from
        state.players[player].firstPiece = first
        // Only sound decides: silence may come first and be played over from the place where the sound begins.
        if piece.peak > 0 { state.players[player].tapped = piece.from <= first + 0.5 ? piece.from : first }
      }
      state.pieces.append(piece)
      // Trimmed in one go now and then, not at every piece.
      if state.pieces.count >= 2 * Self.kept { state.pieces.removeFirst(state.pieces.count - Self.kept) }
    }
  }
}
#endif
