import AudioCore
import DesignSystem
import Library
import SwiftUI

/// The chapters of the file; without any the parts of its book.
struct ChaptersSheet: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    if app.playback.chapters.isEmpty, let row = app.playback.item?.row, row.book != nil {
      PartsSheet(id: row.showID)
    } else {
      Sheet("Главы") {
        if let item = app.playback.item { ChapterRows(id: item.id, chapters: app.playback.chapters, showsCurrent: true) }
      }
    }
  }
}

/// «Части», at the one that is in the player.
private struct PartsSheet: View {
  var id: ShowID
  @Environment(AppModel.self) private var app
  @State private var book: Book?

  var body: some View {
    ScrollViewReader { scroller in
      Sheet("Части") {
        if let book { PartRows(book: book) }
      }
      .onChange(of: book?.id) {
        guard let part = app.playback.item?.id else { return }
        // Once the rows are laid out.
        Task { scroller.scrollTo(part, anchor: .center) }
      }
    }
    .task { for await new in app.library.book(id) { book = new } }
  }
}

struct SleepTimerSheet: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let isRunning = app.playback.sleep.isRunning
    Sheet("Таймер сна") {
      if isRunning { RunningTimer().padding(.bottom, 8) }
      Rows {
        ForEach(SleepTimer.presets, id: \.self) { minutes in
          Row("\(minutes) минут", accessory: .none) { app.startSleepTimer(.minutes(minutes)) }
        }
        Row("Своё время") { app.router.sheet = .sleepMinutes }
        if !app.playback.chapters.isEmpty { EndRow(kind: .endOfChapter) }
        EndRow(kind: .endOfEpisode)
      }
      if isRunning {
        ActionButton("Отключить", kind: .danger, isWide: true) {
          app.playback.turnOffSleepTimer()
          app.router.sheet = nil
        }
        .padding(.top, 8)
      } else {
        Note("К концу таймера звук плавно затихнет.").padding(.top, 8)
      }
    }
  }
}

private struct RunningTimer: View {
  @Environment(AppModel.self) private var app
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let left = app.playback.sleep.secondsLeft.map(Double.init)
    ButtonPair {
      Text(verbatim: left.map(Format.clock) ?? "").textRole(.section).monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(Text(verbatim: left.map(Format.spoken) ?? ""))
      ActionButton("+15 минут", kind: .soft, isWide: typeSize.isAccessibilitySize, action: app.extendSleepTimer)
    }
  }
}

/// «До конца главы», «До конца выпуска», with how far it is. A view of its own: it reads the position.
private struct EndRow: View {
  var kind: SleepTimer.Kind
  @Environment(AppModel.self) private var app

  var body: some View {
    let playback = app.playback
    let end =
      kind == .endOfChapter
      ? playback.chapters.dropFirst((playback.chapterIndex ?? -1) + 1).first?.start ?? playback.duration : playback.duration
    Row(
      kind == .endOfChapter ? "До конца главы" : "До конца выпуска",
      value: end.map { Format.clock(max(0, $0 - playback.position)) }, accessory: .none
    ) { app.startSleepTimer(kind) }
  }
}

/// «Своё время»
struct SleepMinutesSheet: View {
  @Environment(AppModel.self) private var app
  @State private var text = "25"
  @State private var isWrong = false

  var body: some View {
    Sheet("Через сколько минут?") {
      Field("Минуты", text: $text, kind: .number, submit: start)
      // Under the field: a toast would be behind the sheet.
      if isWrong { InlineError("Введите от 1 до 1440 минут") }
      ActionButton("Запустить", kind: .primary, isWide: true, action: start).padding(.top, 14)
    }
    .onChange(of: text) { isWrong = false }
  }

  private func start() {
    guard let minutes = Int(text.trimmingCharacters(in: .whitespaces)), SleepTimer.allowedMinutes.contains(minutes) else {
      isWrong = true
      return AccessibilityNotification.Announcement(String(localized: "Введите от 1 до 1440 минут")).post()
    }
    app.startSleepTimer(.minutes(minutes))
  }
}
