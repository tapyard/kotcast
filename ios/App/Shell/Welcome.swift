import AudioCore
import Foundation
import Library
import Observation

/// The first launch: the podcasts of another app or the first ones here, what the player does with them, and how new episodes load.
@MainActor @Observable final class Welcome {
  enum Step: Int { case hello, move, bringing, pick, value, loads }

  private(set) var step = Step.hello
  /// The last step was one back: the pages go the other way.
  private(set) var isBack = false
  /// The episode in the player of the slides.
  enum Shown: Equatable {
    case own(EpisodeItem, duration: TimeInterval, chapters: [Chapter])
    case invented
  }

  /// Found once; only an invented one gives way to that of the listener.
  fileprivate(set) var shown: Shown?
  /// The player of the slides is the real one, with `shown` in it.
  fileprivate(set) var isLive = false
  /// Of those about the player.
  var slide = 0
  /// The words and the genre the first podcasts are looked for with.
  let search = SearchState(scope: .directories)
  /// Ticked podcasts, in that order.
  var chosen: [DirectoryShow] = []
  /// The most popular one was ticked for the listener, or they were faster. Never again: one that was taken away stays so.
  var hasOffered = false

  func go(to new: Step) {
    isBack = new.rawValue < step.rawValue
    step = new
  }

  func toggle(_ show: DirectoryShow) {
    hasOffered = true
    if let index = chosen.firstIndex(where: { $0.feedURL == show.feedURL }) { chosen.remove(at: index) } else { chosen.append(show) }
  }

  func isChosen(_ show: DirectoryShow) -> Bool { chosen.contains { $0.feedURL == show.feedURL } }
}

extension AppModel {
  /// The newest episode of a podcast that was just added, first of those ticked first. The feeds may still be on their way: after some
  /// seconds, or when nothing was added, an invented one takes the place, until that of the listener comes after all.
  func findShown() async {
    guard let welcome else { return }
    if case .own = welcome.shown { return }
    let end = ContinuousClock.now + .seconds(6)
    while !Task.isCancelled {
      // Before it is looked for: what comes meanwhile is found in the next turn.
      let isComing = transfer.work != nil
      if let own = await ownEpisode(welcome) {
        welcome.shown = own
        // Over Wi-Fi, while the slides are read: by the first press on play a part of it is here.
        if case .own(let row, _, _) = own, newEpisodes != .never { downloads.loadMany([row.id]) }
        return
      }
      if !isComing || ContinuousClock.now > end, welcome.shown == nil { welcome.shown = .invented }
      guard isComing else { return }
      try? await Task.sleep(for: .milliseconds(250))
    }
  }

  /// «Попробовать со звуком»: from here on the slides have the player itself.
  func playShown() {
    guard let welcome, case .own(let row, _, _) = welcome.shown else { return }
    welcome.isLive = true
    playback.play(row.id)
  }

  /// Its audio is here or can come.
  var canPlayShown: Bool {
    guard case .own(let row, _, _) = welcome?.shown, !isGone(row.id) else { return false }
    return hasEpisodeNetwork || downloads.stored[row.id] != nil
  }

  private func ownEpisode(_ welcome: Welcome) async -> Welcome.Shown? {
    var latest: [ShowID: EpisodeItem] = [:]
    for await now in library.latestEpisodes() {
      latest = now
      break
    }
    var ticked: [ShowID] = []
    for show in welcome.chosen { if let id = try? await library.showID(at: show.feedURL) { ticked.append(id) } }
    let others = latest.values.sorted { ($0.publishedAt ?? .distantPast) > ($1.publishedAt ?? .distantPast) }
    // Too short a one has nothing to zoom into.
    let row = (ticked.compactMap { latest[$0] } + others).first { $0.book == nil && $0.duration.map { $0 > 180 } ?? true }
    guard let row else { return nil }
    let chapters = (try? await library.currentEpisode(row.id)?.chapters) ?? []
    // Not every feed says how long it is («Радио-Т» does not): for the scripts about so long. The player finds out by itself.
    let guess = max(row.byteCount.map { Double($0) / 16_000 } ?? 3600, (chapters.last?.start ?? 0) * 1.1, 600)
    let duration = row.duration ?? guess
    return .own(row, duration: duration, chapters: chapters.filter { $0.start < duration })
  }
}
