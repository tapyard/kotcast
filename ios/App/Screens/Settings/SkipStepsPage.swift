import AudioCore
import DesignSystem
import Library
import SwiftUI

/// «Перемотка»: how far the buttons «назад» and «вперёд» go, in the player, on the lock screen and in the headphones.
struct SkipStepsPage: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let steps = app.settings.skipSteps
    Page(.large("Перемотка"), isGrouped: true) {
      PageSection("Назад") {
        Card {
          ForEach(SkipSteps.choices, id: \.self) { seconds in
            Row(.verbatim(Format.seconds(seconds)), accessory: .check(seconds == steps.back)) { choose(back: seconds) }
          }
        }
      }
      PageSection("Вперёд", footer: "Удерживайте кнопку в мини-плеере, чтобы перейти к предыдущей или следующей главе.") {
        Card {
          ForEach(SkipSteps.choices, id: \.self) { seconds in
            Row(.verbatim(Format.seconds(seconds)), accessory: .check(seconds == steps.forward)) { choose(forward: seconds) }
          }
        }
      }
    }
  }

  private func choose(back: Int? = nil, forward: Int? = nil) {
    app.playback.change { $0.skipSteps = SkipSteps(back: back ?? $0.skipSteps.back, forward: forward ?? $0.skipSteps.forward) }
  }
}
