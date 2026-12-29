import AudioCore
import DesignSystem
import SwiftUI

/// Shown by `RootView` only while there is an episode.
struct MiniPlayerView: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let playback = app.playback
    if let row = playback.item?.row {
      let steps = app.chapterSteps
      MiniPlayer(
        title: row.book != nil ? row.showTitle : row.title.split(separator: " – ").first.map(String.init) ?? row.title, status: app.miniStatus,
        cover: app.covers.image(row.artworkURL), isPlaying: playback.isPlaying, toggle: playback.toggle, back: playback.skipBack,
        skip: playback.skipForward, kind: steps.kind, previous: steps.previous, next: steps.next)
    }
  }
}

extension AppModel {
  /// Sound is wanted, and the server has deleted its bytes. A part that is on the phone still plays as usual.
  var isSoundGone: Bool {
    guard let item = playback.item, playback.isPlaying, playback.status != .playing else { return false }
    return isGone(item.id)
  }

  /// Where a held «назад» and «вперёд» go: as the arrows of `ChapterLine` in the player, to chapters, or else to the parts of a book.
  fileprivate var chapterSteps: (kind: ChapterLine.Kind, previous: MiniPlayer.Step?, next: MiniPlayer.Step?) {
    let playback = playback
    if let index = playback.chapterIndex {
      let chapters = playback.chapters
      let previous = index > 0 ? MiniPlayer.Step(chapters[index - 1].title) { playback.previousChapter() } : nil
      let next = index + 1 < chapters.count ? MiniPlayer.Step(chapters[index + 1].title) { playback.nextChapter() } : nil
      return (.chapters, previous, next)
    }
    if playback.chapters.isEmpty, let book = playback.item?.row.book, book.place != nil {
      let previous = book.number > 1 ? MiniPlayer.Step(String(localized: "Часть \(book.number - 1)")) { self.stepPart(by: -1) } : nil
      let next = book.number < book.count ? MiniPlayer.Step(String(localized: "Часть \(book.number + 1)")) { self.stepPart(by: 1) } : nil
      return (.parts, previous, next)
    }
    return (.chapters, nil, nil)
  }

  /// The second line of the mini player: the first thing that is true. Reads the position.
  fileprivate var miniStatus: String {
    guard let item = playback.item else { return "" }
    if isSoundGone { return String(localized: "Выпуск недоступен") }
    if playback.status == .waitingForNetwork {
      if network.isOff { return String(localized: "Офлайн-режим") }
      return network.isHeldForWiFi ? String(localized: "Ожидание Wi-Fi") : String(localized: "Ожидание сети")
    }
    if playback.sleep.isRunning {
      guard let left = playback.sleep.secondsLeft else { return String(localized: "Таймер сна") }
      return String(localized: "Таймер · \(Format.clock(Double(left)))")
    }
    if !network.isOnline {
      switch downloads.state(of: item.id, hasNetwork: false) {
      case .complete: return String(localized: "Загружено")
      case .partly(let share), .loading(let share), .waiting(let share):
        if hasSoundHere(share) { return String(localized: "Загружено \(Format.percent(share))") }
      case .none: break
      }
      return network.isOff ? String(localized: "Офлайн-режим") : String(localized: "Нет сети")
    }
    let isFinished = playback.isOpen ? playback.listening.finished : item.row.isFinished
    if isFinished, !playback.isPlaying { return String(localized: "Прослушано") }
    // Of a book the title stands above, and here the part that sounds.
    if let book = item.row.book, book.count > 1 {
      let part = String(localized: "Часть \(book.number)")
      return item.row.title == part ? part : "\(part) · \(item.row.title)"
    }
    if let title = playback.chapter?.title, title.count < 24 { return title }
    let clock = Format.clock(playback.position)
    return playback.duration.map { "\(clock) / \(Format.clock($0))" } ?? clock
  }

  /// Until the episode is open it is only known how much of it is on disk, not which parts.
  private func hasSoundHere(_ share: Double) -> Bool {
    guard playback.isOpen, let duration = playback.duration, duration > 0 else { return share > 0 }
    return player.downloaded.contains { $0.contains(playback.position / duration) }
  }
}
