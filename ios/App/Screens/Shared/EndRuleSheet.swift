import DesignSystem
import Library
import SwiftUI

/// What happens when an episode is over: for all podcasts, for one, or only this time.
struct EndRuleSheet: View {
  var scope: RuleScope
  @Environment(AppModel.self) private var app
  @State private var show: Show?

  var body: some View {
    let rule = app.rule(for: scope, show: show)
    Sheet("Когда выпуск закончился") {
      Note(subject)
      Rows {
        switch scope {
        case .everywhere: EmptyView()
        // Without a tick until the show is read: it may have a rule of its own.
        case .show: choice("Общее правило", nil, isOn: show != nil && rule == nil)
        case .once: choice("Как обычно", nil, isOn: rule == nil)
        }
        ForEach(EndRule.allCases, id: \.self) { choice($0.title, $0, isOn: rule == $0) }
      }
      Note("Таймер сна остановит плеер при любом правиле. Без сети выберем загруженный выпуск.").padding(.top, 8)
    }
    .task {
      guard case .show(let id) = scope else { return }
      for await new in app.library.show(id) { show = new }
    }
  }

  private var subject: LocalizedStringResource {
    switch scope {
    case .everywhere: "Для всех подкастов"
    case .show: .verbatim(show?.title ?? "")
    case .once: "Только для текущего выпуска"
    }
  }

  private func choice(_ title: LocalizedStringResource, _ rule: EndRule?, isOn: Bool) -> some View {
    Row(
      title, subtitle: rule == .queue ? "Если очередь пуста, продолжим этот подкаст." : nil, accessory: .check(isOn)
    ) {
      app.setRule(rule, for: scope)
      app.router.sheet = nil
    }
  }
}

extension EndRule {
  var title: LocalizedStringResource {
    switch self {
    case .stop: "Остановиться"
    case .queue: "Играть очередь"
    case .nextInShow: "Следующий в подкасте"
    case .newest: "Самый свежий из подписок"
    }
  }
}
