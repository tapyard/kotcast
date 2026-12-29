import Foundation

/// Which URL to ask: that of the source, or the final one its redirect led to. Pure.
///
/// - The final URL goes first, because every trip through the redirect may end at another mirror, with a validator of its own.
/// - A request that brings no byte gives the turn to the other URL, and so on until a head is accepted. Neither is ever given
///   up, so a dead one cannot block a living one.
/// - What is on disk came from the final URL. When the source names another version, that alone changes nothing: the final
///   URL is asked first. The change is believed if it says the same, or refuses, or is silent twice, each time right after
///   the source has answered. Once is not enough: an outage may begin between the two.
struct DownloadRoute: Equatable, Sendable {
  enum Way: Equatable, Sendable { case source, final }

  private static let silencesToBelieve = 2

  /// Where the last accepted answer came from; `nil` before the first one, and when the source answers itself.
  private(set) var finalURL: URL?
  private var turn = Way.final
  /// The source has just named another version, and the final URL has not answered yet.
  private var isDoubted = false
  private var silences = 0
  private var isRefused = false

  /// `finalURL`: where an earlier run of the app got what is on disk.
  init(finalURL: URL? = nil) { self.finalURL = finalURL }

  var next: Way { finalURL == nil ? .source : turn }

  mutating func accepted(from url: URL, source: URL?) {
    self = DownloadRoute(finalURL: url == source ? nil : url)
  }

  /// `refused`: a 4xx, so the URL is alive but has expired or never worked alone.
  mutating func gaveNothing(_ way: Way, refused: Bool = false) {
    switch way {
    case .final:
      turn = .source
      guard isDoubted else { return }
      isDoubted = false
      if refused { isRefused = true } else { silences += 1 }
    case .source:
      turn = .final
      // The source is silent too: it was an outage, and says nothing about the final URL.
      isDoubted = false
      silences = 0
    }
  }

  /// An answer describes another file than the one on disk. `false`: ask the final URL about it first.
  /// Not to be asked when nothing is on disk: then any answer may be taken.
  mutating func believesChange(from way: Way) -> Bool {
    if way == .final || finalURL == nil || isRefused || silences >= Self.silencesToBelieve { return true }
    isDoubted = true
    turn = .final
    return false
  }

  /// What was silent or refused on one network may work on the next.
  mutating func networkChanged() {
    isDoubted = false
    silences = 0
    isRefused = false
  }
}
