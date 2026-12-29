import AudioCore
import DesignSystem
import Library
import SwiftUI

/// The chapters of an episode as rows; a press plays from there. For the page of an episode and the sheet «Главы».
struct ChapterRows: View {
  var id: EpisodeID
  var chapters: [Chapter]
  /// Scrolls to the chapter that sounds and blinks under it: the sheet opened from the line of the chapter.
  var showsCurrent = false
  @Environment(AppModel.self) private var app

  var body: some View {
    if chapters.isEmpty {
      Note("У этого выпуска нет глав.")
    } else {
      let sounding = app.isOpen(file: id) ? app.playback.chapter : nil
      let current = chapters.firstIndex { $0 == sounding }
      DesignSystem.ChapterRows(
        chapters.map { ChapterItem(start: $0.start, title: $0.title) }, current: current, shown: showsCurrent ? current : nil
      ) { app.play(id, at: chapters[$0].start) }
    }
  }
}
