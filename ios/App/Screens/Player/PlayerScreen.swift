import AudioCore
import DesignSystem
import Library
import SwiftUI

/// Root of the player's stack. The shell opens the episode when it appears.
struct PlayerScreen: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    if let item = app.playback.item {
      // Another episode begins at the top of the page.
      OpenPlayer(item: item).id(item.id)
    } else {
      NoEpisode()
    }
  }
}

private struct NoEpisode: View {
  @Environment(AppModel.self) private var app
  @State private var isShown = false

  var body: some View {
    PlayerPage {
      EmptyState("Выберите выпуск", text: "Здесь появится плеер.") {
        ActionButton("Новое") { app.router.select(.new) }
      }
      .opacity(isShown ? 1 : 0)
      .accessibilityHidden(!isShown)
    } note: {
    } controls: {
    } more: {
    } actions: {
    }
    // The first episode ever played is read from the library while the player already opens.
    .task {
      try? await Task.sleep(for: .milliseconds(300))
      isShown = !Task.isCancelled
    }
  }
}

private struct OpenPlayer: View {
  var item: PlayerItem
  @Environment(AppModel.self) private var app

  var body: some View {
    let playback = app.playback
    let router = app.router
    PlayerPage {
      let cover = app.covers.image(item.row.artworkURL)
      if let book = item.row.book {
        PlayerHeader(title: item.row.title, show: item.row.overTitle, cover: cover) {
          BookLeft(book: book)
        } openShow: {
          router.push(.book(item.row.showID))
        } openEpisode: {
          router.push(.episode(item.id))
        }
      } else {
        PlayerHeader(
          title: item.row.title, show: item.row.showTitle, cover: cover, date: item.row.publishedAt, duration: playback.duration,
          openShow: { router.push(app.page(of: item.row.showID)) }, openEpisode: { router.push(.episode(item.id)) })
      }
      CurrentChapter()
      PlayerTimeline(id: item.id)
      DownloadLine(id: item.id, isPart: (item.row.book?.count ?? 1) > 1)
    } note: {
      WaitingNote()
    } controls: {
      TransportRow(
        isPlaying: playback.isPlaying, rate: playback.speed.rate, output: app.output, speedOffer: app.shownSpeedOffer,
        openSpeed: { router.sheet = .speed },
        back: playback.skipBack, toggle: playback.toggle, forward: playback.skipForward)
      PlayerTools()
    } more: {
      SleepLines()
      PageSection("Дальше") {
        if let next = playback.next {
          EpisodeCell(next, .next)
        } else {
          Row(playback.endRule == .stop ? "Остановиться" : "Выбрать выпуск", icon: .queue) { router.push(.queue) }
        }
      } trailing: {
        TextButton("Изменить", isSmall: true) { router.sheet = .endRule(.once) }
      }
      if item.row.book != nil {
        Row("Подробнее о книге", icon: .lines) { router.push(.book(item.row.showID)) }
      } else {
        Row("Подробнее о выпуске", subtitle: "Описание и загрузка", icon: .lines) { router.push(.episode(item.id)) }
      }
      HistoryBlock(id: item.id)
    } actions: {
      BarButton(.queue, "Очередь") { router.push(.queue) }
      BarButton(.more, "Действия") { router.sheet = .episodeActions(item.id) }
    }
    // The keyboard of a sheet above must not squeeze the player behind it.
    .ignoresSafeArea(.keyboard)
  }
}

private struct CurrentChapter: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let playback = app.playback
    if let index = playback.chapterIndex, let chapter = playback.chapter {
      let isLast = index == playback.chapters.count - 1
      ChapterLine(
        chapter.title, previous: index > 0 ? { playback.previousChapter() } : nil,
        next: isLast ? nil : { playback.nextChapter() }
      ) { app.router.sheet = .chapters }
    } else if playback.chapters.isEmpty, let book = playback.item?.row.book, let place = book.place {
      ChapterLine(
        place, kind: .parts, previous: book.number > 1 ? { app.stepPart(by: -1) } : nil,
        next: book.number < book.count ? { app.stepPart(by: 1) } : nil
      ) { app.router.sheet = .chapters }
    }
  }
}

// Views of their own: each reads something that changes while the sound plays, and redraws alone.

/// «До конца книги 7 ч 49 мин», after the part when the line of the chapters is taken by those of the file.
private struct BookLeft: View {
  var book: BookRow
  @Environment(AppModel.self) private var app

  var body: some View {
    let left = Format.spent(max(0, book.duration - book.start - app.playback.position))
    if !app.playback.chapters.isEmpty, let place = book.place {
      Note("\(place) · До конца книги \(left)")
    } else {
      Note("До конца книги \(left)")
    }
  }
}

private struct PlayerTimeline: View {
  var id: EpisodeID
  @Environment(AppModel.self) private var app
  @State private var levels: [Float?] = []

  var body: some View {
    Timeline(app.timeline(levels: levels), seek: app.seek, returnToFlag: app.returnToFlag)
      .task(id: id) { for await new in app.playback.levels(bars: Timeline.barCount) { levels = new } }
  }
}

private struct DownloadLine: View {
  var id: EpisodeID
  /// The file is one of many of a book.
  var isPart: Bool
  @Environment(AppModel.self) private var app

  var body: some View {
    let state = app.downloadState(of: id)
    if app.isSoundGone {
      Text("Выпуск недоступен").textRole(.note).foregroundStyle(.sub).frame(maxWidth: .infinity, minHeight: 52)
    } else if state.text != nil {
      Button {
        app.router.sheet = .loaded(id)
      } label: {
        DownloadStatus(state, whole: isPart ? "Часть загружена" : nil).frame(maxWidth: .infinity, minHeight: 52).contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityHint("Сведения о загрузке")
    }
  }
}

/// «Продолжим с 33:18, когда появится связь.»
private struct WaitingNote: View {
  @Environment(AppModel.self) private var app
  @State private var isShown = false

  var body: some View {
    let isWaiting = app.playback.status == .waitingForNetwork && !app.isSoundGone
    // Not a `Group`: while that is empty its task never starts.
    VStack(spacing: 0) {
      if isWaiting, isShown || !app.hasEpisodeNetwork {
        let place = Format.clock(app.playback.position)
        Note(
          app.network.isOff
            ? "Продолжим с \(place), когда вы выключите офлайн-режим."
            : app.network.isHeldForWiFi
            ? "Продолжим с \(place), когда появится Wi-Fi." : "Продолжим с \(place), когда появится связь.")
      }
    }
    // A jump on a good line waits for a moment too: the buttons must not move under the finger for that.
    .task(id: isWaiting) {
      isShown = false
      guard isWaiting else { return }
      try? await Task.sleep(for: .seconds(2))
      isShown = !Task.isCancelled
    }
  }
}

private struct PlayerTools: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let hasParts = (app.playback.item?.row.book?.count ?? 1) > 1
    ToolsRow(
      transcript: app.playback.item.map { app.transcriptTool($0.id) },
      timeLeft: app.playback.sleep.secondsLeft.map(Double.init), openTimer: { app.router.sheet = .sleepTimer },
      openChapters: app.playback.chapters.isEmpty && !hasParts ? nil : { app.router.sheet = .chapters })
  }
}

/// What is left of the sleep timer, or the way back to where it was switched on.
private struct SleepLines: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let sleep = app.playback.sleep
    if sleep.isRunning {
      if let left = sleep.secondsLeft { SleepTimerLine(timeLeft: Double(left), extend: app.extendSleepTimer) }
    } else if let bookmark = sleep.bookmark {
      let place = [sleep.bookmarkTitle, Format.clock(bookmark.position)].compactMap(\.self).joined(separator: " · ")
      Row(
        "Вернуться к началу таймера", subtitle: .verbatim(place), icon: .restore, action: app.playback.returnToSleepBookmark)
    }
  }
}
