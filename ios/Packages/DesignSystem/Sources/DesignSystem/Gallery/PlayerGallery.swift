#if DEBUG
  import SwiftUI

  struct PlayerGallery: View {
    enum Look { case playing, flagged, waiting, bare }

    var look: Look
    @Environment(\.demoPush) private var push
    @Environment(\.demoSheet) private var sheet
    @State private var isPlaying = true
    @State private var clock = DemoClock()
    @State private var isOffered = true

    var body: some View {
      PlayerPage {
        PlayerHeader(
          title: "Радио-Т 1043", show: "Радио-Т", cover: DemoCover.radio, date: .now.addingTimeInterval(-86400 * 5),
          duration: DemoClock.duration, openShow: push, openEpisode: push)
        if look != .bare {
          ChapterLine("О циклах и заводах", previous: {}, next: {}, open: sheet)
        }
        DemoTimeline(clock: clock, isFlagged: look == .flagged, hasSound: look != .bare, rate: look == .bare ? 1.5 : 1)
        DownloadStatus(look == .waiting ? .waitingForNetwork(0.2) : look == .bare ? .partial(0.61) : .loading(0.61))
          .frame(minHeight: 52)
      } note: {
        if look == .waiting { Note("Продолжим с 33:18, когда появится связь.") }
      } controls: {
        TransportRow(
          isPlaying: isPlaying, rate: look == .bare ? 1.5 : 1, output: look == .flagged ? .headphones : .phone,
          speedOffer: look == .bare && isOffered
            ? SpeedOffer(show: "Радио-Т", rate: 1.5, pitch: 1, remember: { isOffered = false }, decline: { isOffered = false }) {
              isOffered = false
            } : nil,
          openSpeed: sheet, back: { clock.position -= 15 }, toggle: { isPlaying.toggle() },
          forward: { clock.position += 30 })
        ToolsRow(
          transcript: TranscriptTool(look == .playing ? .ready : look == .flagged ? .running(share: 0.4, text: "Расшифровка 40%") : .none) {},
          timeLeft: look == .flagged ? 1700 : nil, openTimer: sheet, openChapters: look == .bare ? nil : { sheet() })
      } more: {
        if look == .flagged { SleepTimerLine(timeLeft: 1700) {} }
        PageSection("Дальше") {
          EpisodeRow(DemoEpisode.all[1].row, variant: .next(isPlaying: false), open: push) {}
          Row("Подробнее о выпуске", subtitle: "Описание и загрузка", icon: .lines, action: push)
        } trailing: {
          TextButton("Изменить", isSmall: true) {}
        }
      } actions: {
        BarButton(.queue, "Очередь", action: push)
        BarButton(.more, "Действия", action: sheet)
      }
      .task(id: isPlaying) {
        while isPlaying, look != .waiting, (try? await Task.sleep(for: .milliseconds(250))) != nil { clock.position += 0.25 }
      }
    }
  }

  @MainActor @Observable final class DemoClock {
    static let duration: TimeInterval = 9927
    var position: TimeInterval = 1998
  }

  /// The only view that reads the position.
  private struct DemoTimeline: View {
    var clock: DemoClock
    var isFlagged: Bool
    var hasSound: Bool
    var rate = 1.0

    var body: some View {
      Timeline(DemoTimeline.data(clock.position, flag: isFlagged ? 3000 : nil, hasSound: hasSound, rate: rate)) {
        clock.position = $0
      } returnToFlag: {
        clock.position = 3000
      }
    }

    static func data(_ position: TimeInterval, flag: TimeInterval?, hasSound: Bool = true, rate: Double = 1) -> TimelineData {
      TimelineData(
        position: position, duration: DemoClock.duration, heard: [0..<max(position, 1) / DemoClock.duration],
        loaded: [0..<0.43, 0.545..<0.665, 0.793..<0.855],
        chapters: hasSound ? SheetContentGallery.chapters.map { $0.0 / DemoClock.duration } : [], flag: flag,
        levels: hasSound ? levels : [], rate: rate)
    }

    private static let levels: [Float?] = (0..<Timeline.barCount).map { index in
      let i = Double(index)
      let height = pow(abs(cos(i * 0.197 + 0.6)), 0.7) * (13 + 35 * (sin(342.3 * i + 1) * 0.5 + 0.5)) + (cos(38 * i) + 1) * 3
      return Float(height / 54)
    }
  }

  struct SpeedSheetGallery: View {
    @State private var rate = 1.0
    @State private var pitch = 1.0
    var body: some View {
      Sheet("Скорость") {
        SpeedWheel(rate: $rate)
        SavedSpeedLine(show: "Радио-Т") {}.padding(.top, 8)
        PitchSlider(semitones: pitch) { pitch = $0 } ended: {}.padding(.top, 16)
      }
    }
  }

  struct LinkSheetGallery: View {
    @State private var link = "https://radio-t.com"

    var body: some View {
      Sheet("Добавить по ссылке") {
        Field("Вставьте ссылку", text: $link, kind: .url)
        Note("Подойдёт RSS, страница подкаста или Apple Podcasts.").padding(.vertical, 8)
        ActionButton("Продолжить", kind: .primary, isWide: true) {}
      }
    }
  }

  struct LoadedSheetGallery: View {
    var body: some View {
      Sheet("Загрузка") {
        DownloadStatus(.loading(0.61), size: "98 МБ")
        LoadedBar(DemoTimeline.data(1998, flag: nil)).padding(.vertical, 8)
        Note("Цветом отмечено прослушанное, серым загруженное.")
        Rows {
          LoadedRangeRow(from: 0, to: 4268)
          LoadedRangeRow(from: 5410, to: 6601)
          LoadedRangeRow(from: 7872, to: 8487)
        }
      }
    }
  }

  /// Every state of the timeline, one under another.
  struct TimelineGallery: View {
    var body: some View {
      Page(.root("Полоса")) {
        VStack(alignment: .leading, spacing: 20) {
          Timeline(DemoTimeline.data(1998, flag: nil)) { _ in
          } returnToFlag: {
          }
          Timeline(DemoTimeline.data(200, flag: 9900)) { _ in
          } returnToFlag: {
          }
          Timeline(DemoTimeline.data(9926, flag: nil, hasSound: false)) { _ in
          } returnToFlag: {
          }
          Timeline(TimelineData(position: 42, duration: nil)) { _ in
          } returnToFlag: {
          }
        }
      }
    }
  }
#endif
