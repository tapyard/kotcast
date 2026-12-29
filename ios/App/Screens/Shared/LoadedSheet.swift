import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Загрузка»: how much of an episode is on the phone, and for the one in the player which parts. «Удалить из кэша».
struct LoadedSheet: View {
  var id: EpisodeID
  @Environment(AppModel.self) private var app

  var body: some View {
    let isInPlayer = app.playback.item?.id == id
    Sheet("Загрузка") {
      DownloadStatus(app.downloadState(of: id))
      if isInPlayer { PlaceBar().padding(.top, 6).padding(.bottom, 8) }
      DownloadPace(id: id)
      if isInPlayer {
        Note("Цветом отмечено то, что уже на iPhone.").padding(.vertical, 8)
        LoadedRanges()
        PiecesNote(id: id)
      }
      StorageRow()
      if let bytes = app.downloads.stored[id]?.bytes, bytes > 0 {
        ActionButton("Удалить из кэша", kind: .danger, isWide: true) { app.deleteAudio(of: id, bytes: bytes) }
          .padding(.top, 8)
      }
    }
  }
}

/// «97 МБ из 159 МБ», and while it loads «2,4 МБ/с · осталось 2 мин».
struct DownloadPace: View {
  var id: EpisodeID
  var showsSize = true
  @Environment(AppModel.self) private var app
  @State private var speed = LoadSpeed()

  var body: some View {
    let stored = app.downloads.stored[id]
    let isLoading = if case .loading = app.downloadState(of: id) { true } else { false }
    // Not a `Group`: while that is empty its task never starts.
    VStack(alignment: .leading, spacing: 4) {
      if showsSize, let stored {
        let here = Format.size(bytes: stored.bytes)
        Text(verbatim: stored.total.map { stored.isComplete ? here : String(localized: "\(here) из \(Format.size(bytes: $0))") } ?? here).textRole(.body)
      }
      if isLoading, let stored, let total = stored.total, let pace = speed.bytesPerSecond, let left = speed.timeLeft(for: total - stored.bytes) {
        Note(.verbatim("\(Format.speed(bytesPerSecond: pace)) · \(Format.left(left))"))
      }
    }
    .monospacedDigit()
    .task(id: isLoading) {
      speed = LoadSpeed()
      let start = ContinuousClock.now
      while isLoading, !Task.isCancelled {
        if let bytes = app.downloads.stored[id]?.bytes { speed.add(bytes, at: ContinuousClock.now - start) }
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }
}

/// A view of its own: it reads the position.
private struct PlaceBar: View {
  @Environment(AppModel.self) private var app
  var body: some View { LoadedBar(app.timeline()) }
}

private struct LoadedRanges: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    if app.playback.isOpen, let duration = app.playback.duration {
      // Less than a second is not a part to listen to: the head of the file, a few bytes at its end.
      let parts = app.player.downloaded.map { ($0.lowerBound * duration, min($0.upperBound, 1) * duration) }
        .filter { $1 - $0 >= 1 }
      Rows { ForEach(parts, id: \.0) { LoadedRangeRow(from: $0.0, to: $0.1) } }
    }
  }
}

struct NoSpaceSheet: View {
  var body: some View {
    Sheet("Недостаточно места на iPhone") {
      Text("Удалите загруженные выпуски или модель речи.").textRole(.prose)
      StorageRow().padding(.top, 8)
    }
  }
}

private struct StorageRow: View {
  @Environment(AppModel.self) private var app
  var body: some View { Row("Хранилище", icon: .disk) { app.router.push(.storage) } }
}
