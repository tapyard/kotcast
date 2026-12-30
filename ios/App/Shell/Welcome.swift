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
  enum Shown {
    case own(EpisodeItem, duration: TimeInterval, chapters: [Chapter])
    case invented
  }

  /// Found once: it does not change under the eyes of the listener.
  fileprivate(set) var shown: Shown?
  /// Of the three about the player.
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
  /// seconds, or when nothing was added, an invented one takes the place.
  func findShown() async {
    guard let welcome, welcome.shown == nil else { return }
    let end = ContinuousClock.now + .seconds(6)
    repeat {
      if let own = await ownEpisode(welcome) { return welcome.shown = own }
      guard transfer.work != nil else { break }
      try? await Task.sleep(for: .milliseconds(250))
    } while !Task.isCancelled && ContinuousClock.now < end
    // Left for another page: the next time it is looked for again.
    if !Task.isCancelled { welcome.shown = .invented }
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
    // Too short a one has nothing to zoom into, and without its length there is no timeline.
    let row = (ticked.compactMap { latest[$0] } + others).first { $0.book == nil && ($0.duration ?? 0) > 180 }
    guard let row, let duration = row.duration else { return nil }
    let chapters = try? await library.currentEpisode(row.id)?.chapters
    return .own(row, duration: duration, chapters: (chapters ?? []).filter { $0.start < duration })
  }
}
