#if DEBUG
  import AudioCore
  import SwiftUI

  struct LabView: View {
    @State private var model = LabModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
      let player = model.controller
      List {
        Section {
          ForEach(LabEpisode.all) { episode in
            Button {
              Task { await model.open(episode) }
            } label: {
              HStack {
                Text(episode.title)
                Spacer()
                if model.episode == episode { Image(systemName: "checkmark") }
              }
            }
          }
          if let refusal = model.refusal { Text(refusal).foregroundStyle(.red) }
        }
        Section {
          LabBar(downloaded: player.downloaded, position: player.duration.map { player.position / $0 })
          HStack {
            Text(clock(player.position))
            Spacer()
            Text(player.duration.map(clock) ?? "--:--")
          }
          .monospacedDigit()
          HStack(spacing: 40) {
            button("gobackward.15", "Назад 15 секунд") { model.session.send(.skipBackward) }
            button(
              player.status == .paused || player.status == .empty ? "play.fill" : "pause.fill",
              player.status == .paused || player.status == .empty ? "Воспроизвести" : "Пауза"
            ) { model.session.send(.toggle) }
            button("goforward.30", "Вперёд 30 секунд") { model.session.send(.skipForward) }
          }
          .frame(maxWidth: .infinity)
        }
        Section {
          LabeledContent("Состояние", value: name(player.status))
          LabeledContent("Загрузка", value: name(player.fetchState))
          LabeledContent("Режим сервера", value: model.hostMode == .normal ? "обычный" : "мелкими порциями")
          LabeledContent("Свободно", value: LabModel.gigabytes(model.free))
        }
        Section {
          Button("Перемотать в пустое место") { model.seekIntoHole() }
          Toggle("Нет сети", isOn: $model.isOffline)
          Button("Удалить всё", role: .destructive) { model.deleteAll() }
        }
        Section("Журнал") {
          ForEach(Array(model.recentLines.enumerated()), id: \.offset) {
            Text($0.element).font(.caption2.monospaced())
          }
        }
      }
      .task { await model.start() }
      .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(to: phase) }
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
      Button(action: action) {
        Image(systemName: symbol).font(.largeTitle)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel(label)
    }

    private func clock(_ time: Double) -> String {
      Duration.seconds(time).formatted(.time(pattern: .hourMinuteSecond))
    }

    private func name(_ status: PlayerController.Status) -> String {
      switch status {
      case .empty: "Ничего не выбрано"
      case .paused: "Пауза"
      case .playing: "Воспроизведение"
      case .waitingForNetwork: "Ожидание сети"
      case .starting: "Запуск"
      }
    }

    private func name(_ state: Fetcher.State) -> String {
      switch state {
      case .idle: "Не идёт"
      case .running: "Загружается"
      case .waitingForNetwork: "Ожидание сети"
      case .complete: "Загружено"
      case .noSpace: "Нет места"
      case .gone: "Файл недоступен"
      }
    }
  }

  /// The parts on disk and the place, as shares of the episode.
  private struct LabBar: View {
    let downloaded: [ClosedRange<Double>]
    let position: Double?

    var body: some View {
      Canvas { context, size in
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.gray.opacity(0.3)))
        for range in downloaded {
          let part = CGRect(
            x: range.lowerBound * size.width, y: 0,
            width: (range.upperBound - range.lowerBound) * size.width, height: size.height)
          context.fill(Path(part), with: .color(.accentColor.opacity(0.5)))
        }
        if let position {
          context.fill(
            Path(CGRect(x: position * size.width - 1, y: 0, width: 2, height: size.height)), with: .color(.primary))
        }
      }
      .frame(height: 12)
      .accessibilityLabel("Загружено")
    }
  }
#endif
