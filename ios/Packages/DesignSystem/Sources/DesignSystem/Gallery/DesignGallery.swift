#if DEBUG
  import SwiftUI

  /// Every component of the package, for looking and for screenshots.
  ///
  /// One section in one look: `DesignGallery(.player, theme: .classic, scheme: .dark, textSize: .accessibility5)`,
  /// or from launch arguments: `-gallery player -theme classic -scheme dark -text ax5`.
  public struct DesignGallery: View {
    public enum Section: String, CaseIterable, Sendable {
      case colors, type, icons, cat
      case home, podcasts, failure, loading, empty, buttons
      case queue, pick, settings, proxy, equalizer, show, episode
      case sheet, chapters, link, confirmation, toast
      case player, flag, waiting, bare, speed, loaded, timeline
      case tools, transcript, reader
      /// Of the first launch: the player that moves by itself.
      case shows
    }

    private let theme: Theme
    private let scheme: ColorScheme?
    private let textSize: DynamicTypeSize?
    @State private var section: Section?

    public init(
      _ section: Section? = nil, theme: Theme = .standard, scheme: ColorScheme? = nil, textSize: DynamicTypeSize? = nil
    ) {
      _section = State(initialValue: section)
      self.theme = theme
      self.scheme = scheme
      self.textSize = textSize
    }

    public init(arguments: [String]) {
      func value(_ name: String) -> String? {
        arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
      }
      let sizes: [String: DynamicTypeSize] = [
        "normal": .large, "xxxl": .xxxLarge, "ax1": .accessibility1, "ax5": .accessibility5,
      ]
      self.init(
        value("-gallery").flatMap(Section.init),
        theme: value("-theme").flatMap(Theme.init) ?? .standard,
        scheme: value("-scheme").map { $0 == "dark" ? .dark : .light },
        textSize: value("-text").flatMap { sizes[$0] })
    }

    public var body: some View {
      Group {
        if let section {
          GallerySection(section: section)
        } else {
          ScrollView {
            VStack(alignment: .leading) {
              ForEach(Section.allCases, id: \.self) { section in
                Button(section.rawValue) { self.section = section }.padding(12)
              }
            }
          }
        }
      }
      .modifier(TextSize(size: textSize))
      .environment(\.theme, theme)
      .preferredColorScheme(scheme)
    }
  }

  private struct TextSize: ViewModifier {
    var size: DynamicTypeSize?

    func body(content: Content) -> some View {
      if let size { content.dynamicTypeSize(size) } else { content }
    }
  }

  private struct GallerySection: View {
    var section: DesignGallery.Section

    var body: some View {
      switch section {
      case .colors: GalleryPage { ColorsGallery() }
      case .type: GalleryPage { TypeGallery() }
      case .icons: GalleryPage { IconsGallery() }
      case .cat: GalleryPage { CatGallery() }
      case .tools: GalleryPage { TranscriptStatesGallery() }
      case .shows:
        GalleryPage {
          PlayerShow(.offline, episode: .invented, isRunning: true).frame(height: 400)
          PlayerShow(.transcript, episode: .invented, isRunning: true).frame(height: 360)
          PlayerShow(.sound, episode: .invented, isRunning: true).frame(height: 400)
        }
      #if canImport(UIKit)
        case .transcript: TranscriptGallery(isLong: false)
        case .reader: TranscriptGallery(isLong: true)
      #endif
      default: Demo(section: section)
      }
    }
  }

  /// The section as a page inside the whole frame.
  private struct Demo: View {
    var section: DesignGallery.Section

    var body: some View {
      FrameGallery(
        tab: [.podcasts, .failure, .loading].contains(section) ? .podcasts : .new, path: isPushed ? [1] : [],
        isPlayerOpen: playerState != nil,
        overlay: overlay
      ) {
        switch section {
        case .podcasts: PodcastsGallery()
        case .failure: PodcastsGallery(hasFailed: true)
        case .loading: LoadingGallery()
        case .empty: EmptyGallery()
        case .buttons: ButtonsGallery()
        case .timeline: TimelineGallery()
        default: HomeGallery()
        }
      } pushed: {
        switch section {
        case .pick: PickGallery()
        case .settings: SettingsGallery()
        case .proxy: ProxyGallery()
        case .equalizer: EqualizerGallery()
        case .show: ShowGallery()
        case .episode: EpisodeGallery()
        default: QueueGallery()
        }
      } player: {
        PlayerGallery(look: playerState ?? .playing)
      }
    }

    private var playerState: PlayerGallery.Look? {
      switch section {
      case .player, .speed, .loaded: .playing
      case .flag: .flagged
      case .waiting: .waiting
      case .bare: .bare
      default: nil
      }
    }

    private var isPushed: Bool { [.queue, .pick, .settings, .proxy, .equalizer, .show, .episode].contains(section) }

    private var overlay: FrameOverlay {
      switch section {
      case .sheet: .sheet
      case .chapters: .chapters
      case .confirmation: .confirmation
      case .toast: .toast
      case .speed: .speed
      case .loaded: .loaded
      case .link: .link
      default: .nothing
      }
    }
  }

  struct GalleryPage<Content: View>: View {
    @Environment(\.metrics) private var metrics
    @ViewBuilder var content: Content

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) { content }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(metrics.margin)
      }
      .foregroundStyle(.ink)
      .background(.page)
    }
  }

  private struct ColorsGallery: View {
    var body: some View {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], spacing: 12) {
        ForEach(Paint.Name.allCases, id: \.self) { name in
          HStack {
            RoundedRectangle(cornerRadius: 10).fill(Paint(name: name))
              .strokeBorder(.line)
              .frame(width: 48, height: 48)
            Text(verbatim: "\(name)").textRole(.note)
            Spacer(minLength: 0)
          }
        }
      }
    }
  }

  private struct TypeGallery: View {
    @Environment(\.theme) private var theme

    var body: some View {
      let roles: [(String, TextRole)] = [
        ("Подкасты", .page(theme)), ("Радио-Т 1042", .episode), ("Радио-Т 1043", .player), ("Что послушаем?", .empty),
        ("История прослушивания", .section), ("Несложное печенье", .title), ("О циклах и заводах", .chapter),
        ("Продолжить", .strong), ("Когда выпуск закончился", .body),
        ("Радостный выход GPT-6.3 Astra. Они что-то знают. Аниме девчули как признак здорового сообщества.", .prose),
        ("Если очередь пуста, продолжим непрослушанным выпуском этого подкаста.", .note), ("05:23", .smallStrong),
        ("Неверный пароль", .footnote),
      ]
      ForEach(roles, id: \.0) { Words($0.0).textRole($0.1) }
    }
  }

  private struct IconsGallery: View {
    var body: some View {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 52))], spacing: 18) {
        ForEach(Icon.Name.allCases, id: \.self) { Icon($0, size: $0 == .skipBack || $0 == .skipForward ? 45 : 28) }
      }
      HStack(spacing: 18) {
        ForEach([0, 0.1, 0.61, 1], id: \.self) { ProgressRing(share: $0, size: 28) }
      }
    }
  }

  private struct CatGallery: View {
    var body: some View {
      ForEach(CatView.Mood.allCases, id: \.self) { mood in
        HStack(spacing: 24) {
          CatView(mood)
          CatView(mood, width: 23)
          Text(verbatim: mood.rawValue).textRole(.note)
        }
        .padding(.top, 12)
      }
    }
  }
#endif
