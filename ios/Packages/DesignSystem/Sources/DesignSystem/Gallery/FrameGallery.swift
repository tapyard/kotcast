#if DEBUG
  import SwiftUI

  enum DemoTab: Hashable { case new, podcasts, library }

  enum DemoCover {
    static let radio = CoverArt(Image(size: CGSize(width: 180, height: 180)) { context in
      context.fill(Path(CGRect(x: 0, y: 0, width: 180, height: 180)), with: .color(.white))
      context.fill(Path(ellipseIn: CGRect(x: 96, y: 58, width: 52, height: 52)), with: .color(.cyan))
      context.draw(
        Text(verbatim: "Радио").font(.system(size: 30, weight: .bold)).foregroundStyle(.black), at: CGPoint(x: 54, y: 84))
      context.draw(
        Text(verbatim: "Т").font(.system(size: 34, weight: .heavy)).foregroundStyle(.white), at: CGPoint(x: 122, y: 84))
    })
    static let zavtracast = CoverArt(Image(size: CGSize(width: 180, height: 180)) { context in
      context.fill(
        Path(CGRect(x: 0, y: 0, width: 180, height: 180)),
        with: .linearGradient(
          Gradient(colors: [.black, .orange, .yellow, .blue, .black]), startPoint: .zero, endPoint: CGPoint(x: 180, y: 180)))
      context.draw(
        Text(verbatim: "Zavtracast").font(.system(size: 26, weight: .black)).foregroundStyle(.white), at: CGPoint(x: 90, y: 90))
    })
  }

  enum FrameOverlay { case nothing, sheet, chapters, speed, loaded, link, confirmation, toast }

  /// The whole frame with pages in it, alive: tabs, pushing, the player layer, sheets, the toast.
  struct FrameGallery<Root: View, Pushed: View, Player: View>: View {
    @State var tab = DemoTab.new
    @State var path: [Int] = []
    @State var isPlayerOpen = false
    @State private var playerPath: [Int] = []
    @State private var toast: String?
    @State private var sheet: DemoSheet?
    @State private var confirmation: Confirmation?
    @State private var isPlaying = true
    var overlay = FrameOverlay.nothing
    @ViewBuilder var root: Root
    @ViewBuilder var pushed: Pushed
    @ViewBuilder var player: Player

    struct DemoSheet: Identifiable { let id = 1 }

    var body: some View {
      Shell(
        tabs: [
          TabItem(.new, "Новое", .waves), TabItem(.podcasts, "Подкасты", .podcasts), TabItem(.library, "Библиотека", .shelf),
        ],
        selection: tab,
        select: {
          isPlayerOpen = false
          if $0 == tab { path = [] }
          tab = $0
        },
        search: ShellSearch(field: nil, open: { toast = "Поиск" }, close: {}),
        player: PlayerLayer(
          isOpen: isPlayerOpen, showsPage: !playerPath.isEmpty,
          open: {
            playerPath = []
            isPlayerOpen = true
          },
          close: { isPlayerOpen = false }),
        toast: $toast
      ) { shown in
        PageStack(path: shown == .new ? $path : .constant([])) {
          root
        } destination: { _ in
          pushed
        }
      } mini: {
        MiniPlayer(
          title: "Радио-Т 1043", status: "О циклах и заводах", cover: DemoCover.radio, isPlaying: isPlaying,
          toggle: { isPlaying.toggle() }, back: { toast = "Назад" }, skip: { toast = "Вперёд" },
          previous: MiniPlayer.Step("Вступление") { toast = "Предыдущая глава" },
          next: MiniPlayer.Step("Почему всё ждёт одну тестовую базу") { toast = "Следующая глава" })
      } fullPlayer: {
        PageStack(path: $playerPath) {
          player
        } destination: { _ in
          pushed
        }
      }
      .environment(\.demoPush, { if isPlayerOpen { playerPath.append(1) } else { path.append(1) } })
      .environment(\.demoSheet, { sheet = DemoSheet() })
      .designSheet($sheet) { _ in
        switch overlay {
        case .speed: SpeedSheetGallery()
        case .loaded: LoadedSheetGallery()
        case .link: LinkSheetGallery()
        default: SheetContentGallery(isLong: overlay == .chapters)
        }
      }
      .confirmation($confirmation)
      .task {
        try? await Task.sleep(for: .milliseconds(300))
        switch overlay {
        case .nothing: break
        case .sheet, .chapters, .speed, .loaded, .link: sheet = DemoSheet()
        case .toast: toast = "Выпуск в очереди"
        case .confirmation:
          confirmation = Confirmation(
            "Отписаться?", message: "Радио-Т исчезнет из подписок. Загрузки останутся.", button: "Отписаться"
          ) {}
        }
      }
    }
  }

  extension EnvironmentValues {
    @Entry var demoPush: @MainActor () -> Void = {}
    @Entry var demoSheet: @MainActor () -> Void = {}
  }
#endif
