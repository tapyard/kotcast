import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Запомнить 1,5× для «Радио-Т»?» in the player, after the sheet «Скорость».
struct OfferedSpeed: Equatable {
  var episode: EpisodeID
  var show: ShowID
  var title: String
  var speed: ShowSpeed
  /// Before the sheet: the common ones go back there if the show keeps this one.
  var common: ShowSpeed
}

/// «Скорость»: the wheel, the pitch of the voice, and whether the show in the player keeps its own.
struct SpeedSheet: View {
  @Environment(AppModel.self) private var app
  @State private var start: ShowSpeed?
  /// As the wheel and the slider have it: the settings answer a moment later.
  @State private var current: ShowSpeed?
  /// «Забыть» was pressed: no offer as it closes.
  @State private var hasForgotten = false

  var body: some View {
    let playback = app.playback
    Sheet("Скорость") {
      SpeedControls(rate: playback.speed.rate, pitch: playback.speed.pitch) { rate in
        current?.rate = rate
        playback.setRate(rate)
      } tryPitch: { pitch in
        playback.tryOutPitch(pitch)
      } keepPitch: { pitch in
        current?.pitch = pitch
        playback.setPitch(pitch)
      } saved: {
        if let item = playback.item, playback.showSpeed != nil {
          SavedSpeedLine(show: item.row.showTitle) {
            hasForgotten = true
            playback.setSpeed(nil, of: item.episode.showID)
          }
          .padding(.top, 8)
        }
      }
    }
    .onAppear {
      (start, current) = (playback.speed, playback.speed)
      app.speedOffer = nil
    }
    .onDisappear { offer() }
  }

  /// After a change, for a podcast that keeps no speed of its own and whose listener has not refused that.
  private func offer() {
    let playback = app.playback
    guard let start, let current, current != start, !hasForgotten, let item = playback.item, item.row.book == nil,
      playback.showSpeed == nil, !item.declinesSpeed
    else { return }
    app.speedOffer = OfferedSpeed(episode: item.id, show: item.episode.showID, title: item.row.showTitle, speed: current, common: start)
  }
}

/// The wheel and «Высота голоса», each with a copy of its own: the settings answer a moment later and would pull a turning wheel back.
private struct SpeedControls<Saved: View>: View {
  @State var rate: Double
  @State var pitch: Double
  var setRate: (Double) -> Void
  var tryPitch: (Double) -> Void
  var keepPitch: (Double) -> Void
  @ViewBuilder var saved: Saved

  var body: some View {
    SpeedWheel(rate: $rate).onChange(of: rate) { setRate(rate) }
    saved
    PitchSlider(semitones: pitch) {
      pitch = $0
      tryPitch($0)
    } ended: {
      keepPitch(pitch)
    }
    .padding(.top, 16)
  }
}

extension AppModel {
  /// For `TransportRow`, while it is for the episode in the player.
  var shownSpeedOffer: SpeedOffer? {
    guard let offer = speedOffer, offer.episode == playback.item?.id else { return nil }
    return SpeedOffer(show: offer.title, rate: offer.speed.rate, pitch: offer.speed.pitch) { [self] in
      playback.rememberSpeed(offer.speed, common: offer.common)
      speedOffer = nil
    } decline: { [self] in
      playback.setDeclinesSpeed(true, of: offer.show)
      speedOffer = nil
    } dismiss: { [self] in
      speedOffer = nil
    }
  }
}

/// «Скорость подкастов»: those with their own speed, and those that are not to be asked about it.
struct ShowSpeedsPage: View {
  @Environment(AppModel.self) private var app
  @State private var shows: [SpeedShow]?

  var body: some View {
    Page(.large("Скорость подкастов"), isGrouped: true) {
      if let shows {
        let (saved, declined) = (shows.filter { $0.speed != nil }, shows.filter { $0.speed == nil })
        if shows.isEmpty {
          EmptyState("Нет сохранённых скоростей", text: "Измените скорость в плеере, закройте окно и нажмите «Запомнить».")
        }
        if !saved.isEmpty {
          PageSection("Запомненные скорости") {
            Card {
              ForEach(saved) { show in
                StoredShowRow(name: show.title, size: show.speed.map(Self.text) ?? "", cover: app.covers.image(show.artworkURL)) {
                  app.router.sheet = .showSpeed(show.id)
                }
              }
            }
          }
        }
        if !declined.isEmpty {
          PageSection("Больше не спрашивать") {
            Card {
              ForEach(declined) { show in
                ShowRow(name: show.title, subtitle: nil, cover: app.covers.image(show.artworkURL)) { app.router.sheet = .showSpeed(show.id) }
              }
            }
          }
        }
      }
    }
    .task { for await new in app.library.speedShows() { shows = new } }
  }

  /// `1,5×`, `1,5× · +1 полутон`
  static func text(_ speed: ShowSpeed) -> String {
    speed.pitch == 0 ? Format.rate(speed.rate) : "\(Format.rate(speed.rate)) · \(Format.pitch(speed.pitch))"
  }
}

/// One podcast of «Скорость подкастов»: its speed and pitch, or «Снова спрашивать».
struct ShowSpeedSheet: View {
  var id: ShowID
  @Environment(AppModel.self) private var app
  @State private var show: SpeedShow?

  var body: some View {
    Group {
      if let show {
        Sheet(.verbatim(show.title)) {
          if let speed = show.speed {
            Editor(id: id, rate: speed.rate, pitch: speed.pitch)
          } else {
            ActionButton("Снова спрашивать", kind: .primary, isWide: true) {
              app.playback.setDeclinesSpeed(false, of: id)
              app.router.sheet = nil
            }
          }
        }
      } else {
        Sheet("Скорость") {}
      }
    }
    .task {
      for await shows in app.library.speedShows() {
        guard let found = shows.first(where: { $0.id == id }) else { continue }
        // Not again while it is edited.
        if show == nil { show = found }
      }
    }
  }

  private struct Editor: View {
    var id: ShowID
    @State var rate: Double
    @State var pitch: Double
    @Environment(AppModel.self) private var app

    var body: some View {
      SpeedWheel(rate: $rate)
      PitchSlider(semitones: pitch) { pitch = $0 } ended: {}
        .padding(.top, 16)
      ButtonPair {
        ActionButton("Сохранить", kind: .primary, isWide: true) {
          app.playback.setSpeed(ShowSpeed(rate: rate, pitch: pitch), of: id)
          app.router.sheet = nil
        }
        ActionButton("Забыть скорость", kind: .danger, isWide: true) {
          app.playback.setSpeed(nil, of: id)
          app.router.sheet = nil
        }
      }
      .padding(.top, 16)
    }
  }
}

/// In «Воспроизведение» of the settings: how many keep their own speed.
struct ShowSpeedsRow: View {
  @Environment(AppModel.self) private var app
  @State private var count = 0

  var body: some View {
    Row("Скорость подкастов", value: count == 0 ? nil : Format.plural(count, "подкаст", "подкаста", "подкастов", english: "podcast")) {
      app.router.push(.showSpeeds)
    }
    .task { for await shows in app.library.speedShows() { count = shows.count { $0.speed != nil } } }
  }
}
