#if DEBUG
  import SwiftUI

  struct DemoEpisode: Identifiable, Sendable {
    var id: Int
    var row: EpisodeRowData

    static let all: [DemoEpisode] = {
      func episode(
        _ id: Int, _ title: String, _ isRadio: Bool, _ day: Int, _ progress: EpisodeRowData.Progress, _ download: DownloadState
      ) -> DemoEpisode {
        let date = Date.now.addingTimeInterval(Double(-day) * 86400)
        return DemoEpisode(
          id: id,
          row: EpisodeRowData(
            title: title, cover: isRadio ? DemoCover.radio : DemoCover.zavtracast, date: date, progress: progress,
            download: download))
      }
      return [
        episode(1, "Радио-Т 1043", true, 5, .left(7929), .loading(0.61)),
        episode(2, "Завтракаст 398 – Несложное печенье", false, 7, .fresh(17280), .downloaded),
        episode(3, "Радио-Т 1042", true, 12, .left(4080), .downloaded),
        episode(4, "Завтракаст 397 – Дрип-пакет", false, 18, .fresh(15960), .none),
        episode(5, "Радио-Т 1041", true, 19, .fresh(11160), .partial(0.3)),
        episode(6, "Радио-Т 1040", true, 26, .finished, .downloaded),
        episode(7, "Завтракаст 396", false, 28, .fresh(16140), .waitingForNetwork(0)),
        episode(8, "Радио-Т 1039", true, 33, .left(3900), .waitingForWiFi(0.2)),
      ]
    }()
  }

  struct HomeGallery: View {
    @Environment(\.demoPush) private var push
    @Environment(\.demoSheet) private var sheet

    var body: some View {
      Page(.root("Новое"), refresh: { try? await Task.sleep(for: .seconds(1)) }) {
        EpisodeRows(DemoEpisode.all) { episode in
          EpisodeRow(episode.row, variant: .list(isPlaying: episode.id == 1), open: push) {}
        }
      } actions: {
        BarButton(.queue, "Очередь", action: push)
        BarButton(.gear, "Настройки", action: sheet)
      }
    }
  }

  struct QueueGallery: View {
    @State private var queue = Array(DemoEpisode.all[1...4])

    var body: some View {
      Page(.large("Очередь")) {
        PageSection(
          "Когда выпуск закончится", footer: "Если очередь пуста, продолжим непрослушанным выпуском этого подкаста."
        ) {
          Card { Row("Играть очередь") {} }
        }
        PageSection("Сейчас") {
          EpisodeRow(DemoEpisode.all[0].row, variant: .next(isPlaying: true), open: {}) {}
        }
        PageSection("Дальше") {
          ReorderableRows(queue) { from, to in
            queue.insert(queue.remove(at: from), at: to)
          } row: { episode in
            EpisodeRow(episode.row, variant: .queue, open: {}) { queue.removeAll { $0.id == episode.id } }
          }
          Row("Только на этот раз", icon: .queue, value: "Играть очередь") {}
        } trailing: {
          TextButton("Добавить", icon: .plus) {}
        }
      }
    }
  }

  struct PickGallery: View {
    @State private var text = ""
    @State private var chosen: Set<Int> = [2]

    var body: some View {
      Page(.inline("Добавить в очередь")) {
        Field("Выпуск или подкаст", text: $text, kind: .search)
        PageSection("Начатые") {
          EpisodeRows(DemoEpisode.all) { episode in
            EpisodeRow(episode.row, variant: .pick(isChosen: chosen.contains(episode.id)), open: {}) {
              chosen.formSymmetricDifference([episode.id])
            }
          }
        }
      }
    }
  }

  struct SettingsGallery: View {
    @Environment(\.theme) private var theme
    @State private var mobile = true

    var body: some View {
      Page(.large("Настройки"), isGrouped: true) {
        PageSection("Оформление") {
          SegmentedControl([Choice(Theme.glass, "Стекло"), Choice(.classic, "Классика")], selection: .constant(theme))
        }
        PageSection("Деэссер") {
          Card {
            SegmentedControl([Choice(false, "Выкл."), Choice(true, "Средний")], selection: .constant(true))
            SofteningMeter("Приглушает сейчас", value: Format.decibels(-6), share: 6 / 16)
          }
        }
        PageSection("Сеть") {
          Card { SwitchRow("При прослушивании", subtitle: "Текущий и следующий выпуск", isOn: $mobile) }
        }
        PageSection("Прокси") {
          Card { Row("Настройка прокси", value: "HTTPS") {} }
        }
        PageSection {
          Card { Row("Когда выпуск закончился", subtitle: "Играть очередь", icon: .queue) {} }
        }
      }
    }
  }

  /// The page behind «Настройка прокси».
  struct ProxyGallery: View {
    @State private var isOn = true
    @State private var isHTTPS = true
    @State private var server = "proxy.example.com"
    @State private var port = "8443"
    @State private var hasLogin = true
    @State private var user = "user"
    @State private var password = "secret"

    var body: some View {
      Page(.large("Настройка прокси"), isGrouped: true) {
        PageSection {
          Card { SwitchRow("Прокси", isOn: $isOn) }
        }
        if isOn {
          PageSection {
            Card {
              SegmentedControl([Choice(false, "HTTP"), Choice(true, "HTTPS")], selection: $isHTTPS)
              FieldRow("Сервер", text: $server, kind: .url)
              FieldRow("Порт", text: $port, kind: .number)
            }
          }
          PageSection {
            Card {
              SwitchRow("Аутентификация", isOn: $hasLogin)
              if hasLogin {
                FieldRow("Пользователь", text: $user)
                FieldRow("Пароль", text: $password, kind: .secure)
              }
            }
            InlineError("Неверный пароль")
          }
        }
      } actions: {
        BarButton("Сохранить") {}
      }
    }
  }

  struct EqualizerGallery: View {
    @State private var gains = [5, 3.5, 1.5, 0, -4, -12]

    var body: some View {
      Page(.large("Эквалайзер"), isGrouped: true) {
        PageSection {
          Card { EqualizerSliders([60, 150, 400, 1000, 2500, 8000], gains: gains) { gains = $0 } ended: {} }
        }
        PageSection {
          Card {
            Row("Выкл.", accessory: .check(false)) { gains = [] }
            Row("Вручную", accessory: .check(true)) {}
          }
        }
      }
    }
  }

  struct PodcastsGallery: View {
    /// A refresh failed: the rows stay under the error.
    var hasFailed = false

    var body: some View {
      Page(.root("Подкасты")) {
        if hasFailed { FailureState("Не удалось загрузить подкаст") {} }
        Rows {
          ShowRow(name: "Радио-Т", subtitle: "Вы подписаны", cover: DemoCover.radio) {}
          ShowRow(name: "Завтракаст", subtitle: "Вы подписаны", cover: DemoCover.zavtracast) {}
          ShowRow(name: "Пять минут науки", subtitle: "Короткие истории о том, как устроен мир.", cover: nil) {}
          Row("Добавить по ссылке", icon: .plus) {}
        }
      } actions: {
        BarButton(.plus, "Добавить по ссылке") {}
      }
    }
  }

  struct LoadingGallery: View {
    var body: some View { Page(.root("Подкасты")) { LoadingState() } }
  }

  struct ShowGallery: View {
    var body: some View {
      Page(.none) {
        ShowHeader(
          name: "Радио-Т", about: "Еженедельные импровизации на хай-тек темы.", cover: DemoCover.radio, isSubscribed: true
        ) {}
        Card { Row("Когда выпуск закончился", subtitle: "Общее правило · Играть очередь", icon: .queue) {} }
        PageSection("Выпуски") {
          EpisodeRows(DemoEpisode.all) { EpisodeRow($0.row, variant: .list(isPlaying: $0.id == 1), open: {}) {} }
          Row("Архив подкаста", icon: .archive) {}
        }
      } actions: {
        BarButton(.more, "Действия") {}
      }
    }
  }

  struct EpisodeGallery: View {
    var body: some View {
      Page(.none) {
        EpisodeHeader(
          title: "Радио-Т 1042", show: "Радио-Т", cover: DemoCover.radio, date: .now.addingTimeInterval(-86400 * 12),
          duration: 10080
        ) {}
        MainAction {
          ActionButton("Продолжить", icon: .play, kind: .primary, isWide: true) {}
        } beside: {
          RoundButton(.check, "Из очереди", isOn: true) {}
        }
        PageSection {
          DownloadStatus(.downloaded, size: "162 МБ")
          Row("Удалить загрузку", icon: .trash, value: "162 МБ", accessory: .none) {}
        }
        PageSection("Описание") {
          Prose(
            try! AttributedString(
              markdown: "Радостный выход GPT-6.3 Astra. Они что-то знают. [Ссылка](https://example.com) на обсуждение."))
        }
        PageSection("История прослушивания") {
          Note("Всего 33 мин из 2 ч 45 мин")
          Rows {
            HistoryRow(date: .now, from: 1085, to: 1998) {}
            HistoryRow(date: .now.addingTimeInterval(-86400), from: 0, to: 1085) {}
          }
        } trailing: {
          TextButton("Всё", isSmall: true) {}
        }
      } actions: {
        BarButton(.more, "Действия") {}
      }
    }
  }

  struct EmptyGallery: View {
    var body: some View {
      Page(.root("Новое")) {
        EmptyState("Что послушаем?", text: "Подпишитесь на первый подкаст. Новые выпуски появятся здесь.", mood: .listening) {
          ActionButton("Найти подкаст", icon: .search, kind: .primary) {}
          TextButton("Добавить по ссылке") {}
        }
      } actions: {
        BarButton(.queue, "Очередь") {}
        BarButton(.gear, "Настройки") {}
      }
    }
  }

  struct ButtonsGallery: View {
    @State private var text = ""
    @State private var link = "https://radio-t.com"

    var body: some View {
      Page(.root("Кнопки")) {
        VStack(alignment: .leading, spacing: 12) {
          ActionButton("Слушать", icon: .play, kind: .primary, isWide: true) {}
          ButtonPair {
            ActionButton("+15 минут", kind: .soft, isWide: true) {}
            ActionButton("Отмена", isWide: true) {}
          }
          ActionButton("Удалить", icon: .trash, kind: .danger, isWide: true) {}
          ActionButton("Выключена", isWide: true) {}.disabled(true)
          HStack(spacing: 12) {
            RoundButton(.play, "Слушать") {}
            RoundButton(.pause, "Пауза", isOn: true) {}
            RoundButton(.queue, "В очередь") {}
            TextButton("Изменить", isSmall: true) {}
          }
          Field("Название подкаста", text: $text, kind: .search)
          Field("Вставьте ссылку", text: $link, kind: .url)
          InlineError("Проверьте ссылку. Она должна начинаться с https:// или http://.")
        }
      }
    }
  }

  struct SheetContentGallery: View {
    var isLong = false

    var body: some View {
      if isLong {
        Sheet("Главы") {
          ChapterRows(Self.chapters.map { ChapterItem(start: $0.0, title: $0.1) }, current: 1) { _ in }
        }
      } else {
        Sheet("Таймер сна") {
          Rows {
            ForEach(["15 минут", "30 минут", "45 минут", "60 минут"], id: \.self) { title in
              Row(.verbatim(title), accessory: .none) {}
            }
            Row("Своё время") {}
            Row("До конца главы", value: "19:00", accessory: .none) {}
            Row("До конца выпуска", value: "2:12:09", accessory: .none) {}
          }
          Note("К концу таймера звук плавно затихнет.").padding(.top, 8)
        }
      }
    }

    static let chapters: [(TimeInterval, String)] = [
      (0, "Вступление"), (323, "О циклах и заводах"), (3138, "Skydive это вау"), (4204, "DeepSeek v4.1 Flash"),
      (4887, "Anthropic написали свой Rust (Rattle)"), (5149, "Go пояснили отношение к нейронкам"),
      (5834, "Google придумали как снизить расход токенов в два раза"), (6064, "JetBrains наконец что-то сообразили"),
      (6595, "ESP32 как проект на выходные"), (7910, "MIT + NO CLAUDE"), (8573, "Темы слушателей"),
    ]
  }
#endif
