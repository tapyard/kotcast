import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Эквалайзер»
struct EqualizerPage: View {
  @Environment(AppModel.self) private var app
  var body: some View { EqualizerForm(chosen: app.settings.equalizer, own: app.settings.equalizerGains) }
}

private struct EqualizerForm: View {
  @Environment(AppModel.self) private var app
  // Its own: the settings answer a moment later and would pull a slider back.
  @State var chosen: Equalizer
  /// «Вручную»; empty before the first ones.
  @State var own: [Double]

  var body: some View {
    Page(.large("Эквалайзер"), isGrouped: true) {
      PageSection {
        Card {
          EqualizerSliders(SoundShape.bands, gains: sound.gains) {
            (chosen, own) = (.manual, $0)
            app.playback.tryOut(sound)
          } ended: {
            save()
          }
        }
      }
      PageSection {
        Card {
          ForEach(Equalizer.allCases, id: \.self) { preset in
            Row(preset.title, accessory: .check(preset == chosen)) {
              if preset == .manual, own.isEmpty { own = sound.gains }
              chosen = preset
              save()
            }
          }
        }
      }
    }
  }

  private var sound: SoundShape { SoundShape(gains: chosen.gains ?? own, deesser: app.settings.deesser) }

  private func save() { app.playback.change { [chosen, own] in ($0.equalizer, $0.equalizerGains) = (chosen, own) } }
}

extension Equalizer {
  /// As in the settings of «Музыка».
  var title: LocalizedStringResource {
    switch self {
    case .off: "Выкл."
    case .spokenWord: "Речь"
    case .bassBooster: "Больше низких"
    case .bassReducer: "Меньше низких"
    case .trebleBooster: "Больше высоких"
    case .trebleReducer: "Меньше высоких"
    case .loudness: "Тонкомпенсация"
    case .smallSpeakers: "Малые динамики"
    case .manual: "Вручную"
    }
  }
}
