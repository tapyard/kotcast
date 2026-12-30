import AudioCore
import DesignSystem
import Library
import SwiftUI

/// The player itself on a slide of the first launch, with an episode of the listener. The header leads nowhere: there are no pages yet.
struct LivePlayer: View {
  var row: EpisodeItem
  @Environment(AppModel.self) private var app

  var body: some View {
    let playback = app.playback
    VStack(spacing: 0) {
      PlayerHeader(
        title: row.title, show: row.showTitle, cover: app.covers.image(row.artworkURL), date: row.publishedAt, duration: playback.duration,
        openShow: {}, openEpisode: {}
      )
      .allowsHitTesting(false)
      .accessibilityRemoveTraits(.isButton)
      // Anew once it is open: the bars are those of the episode the player had when they were asked for.
      PlayerTimeline(id: row.id).id(playback.item?.id == row.id)
      if app.isSoundGone {
        Text("Выпуск недоступен").textRole(.note).foregroundStyle(.sub).frame(minHeight: 44)
      } else if playback.status == .waitingForNetwork {
        WaitingNote().frame(minHeight: 44)
      }
      TransportRow(
        isPlaying: playback.isPlaying, rate: playback.speed.rate, output: app.output, speedOffer: app.shownSpeedOffer,
        openSpeed: { app.router.sheet = .speed }, back: playback.skipBack, toggle: playback.toggle, forward: playback.skipForward
      )
      .padding(.top, 10)
    }
    .padding(.horizontal, 24)
  }
}

/// Below the player of the slide about the sound: first it is heard, then changed.
struct TryButton: View {
  var welcome: Welcome
  @Environment(AppModel.self) private var app

  var body: some View {
    if welcome.isLive {
      ActionButton("Изменить скорость", kind: .soft, isWide: true) { app.router.sheet = .speed }
    } else if app.canPlayShown {
      ActionButton("Попробовать со звуком", icon: .play, kind: .soft, isWide: true) { app.playShown() }
    }
  }
}
