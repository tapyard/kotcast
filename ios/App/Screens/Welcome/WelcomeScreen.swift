import DesignSystem
import Library
import SwiftUI

/// The first launch, page after page. It stands in place of the tabs.
struct WelcomeScreen: View {
  var welcome: Welcome
  @Environment(AppModel.self) private var app
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    @Bindable var router = app.router
    ZStack {
      page.id(welcome.step).transition(reduceMotion ? .opacity : .push(from: welcome.isBack ? .leading : .trailing))
    }
    .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.4), value: welcome.step)
    .toasts($router.toast)
  }

  @ViewBuilder private var page: some View {
    switch welcome.step {
    case .hello: HelloPage(welcome: welcome)
    case .value: ValuePage(welcome: welcome)
    case .move: MovePage(welcome: welcome)
    case .bringing: BringingPage(welcome: welcome)
    case .pick: FirstShowsPage(welcome: welcome)
    case .loads: LoadsPage(welcome: welcome)
    }
  }
}

private struct HelloPage: View {
  var welcome: Welcome
  private static let code = URL(string: "https://github.com/tapyard/kotcast")!

  var body: some View {
    WelcomePage(place: .bottom) {
      WelcomeGreeting(
        name: "Kotcast", title: "Подкасты для тех, кто слушает всерьёз",
        text: "Здесь есть всё, чего не хватало в других приложениях, чтобы заново услышать любимые подкасты."
      ) {
        // «Подписка» alone would be one to a podcast.
        Promises(["Без регистрации", "Без рекламы", "Без платной подписки", "Без внутренних покупок", "Не собираем данные о вас"])
        PromiseLink("Код открыт:", address: "github.com/tapyard/kotcast", url: Self.code)
      }
    } actions: {
      ActionButton("Начать", kind: .primary, isWide: true) { welcome.go(to: .move) }
    }
  }
}

/// What the player can do, shown with a podcast of the listener.
private struct ValuePage: View {
  @Bindable var welcome: Welcome
  @Environment(AppModel.self) private var app

  var body: some View {
    WelcomePage(
      steps: [1, Double(welcome.slide + 1) / Double(Self.slides.count), 0], place: .fills,
      // What was chosen is being added: there is no way back to it.
      back: welcome.slide > 0 ? { welcome.slide -= 1 } : nil, skip: goOn
    ) {
      WelcomeSlides(Self.slides, episode: episode, selection: $welcome.slide)
    } actions: {
      // «Дальше» in the player is what comes after an episode.
      ActionButton(LocalizedStringResource("Дальше.welcome", defaultValue: "Дальше"), kind: .primary, isWide: true) {
        if welcome.slide == Self.slides.count - 1 { goOn() } else { welcome.slide += 1 }
      }
    }
    .task { await app.findShown() }
  }

  /// `nil` until it is found.
  private var episode: PlayerShow.Episode? {
    switch welcome.shown {
    case nil: nil
    case .invented: .invented
    case .own(let row, let duration, let chapters):
      PlayerShow.Episode(
        title: row.title, show: row.showTitle, cover: app.covers.image(row.artworkURL), duration: duration,
        chapters: chapters.map { ChapterItem(start: $0.start, title: $0.title) })
    }
  }

  private func goOn() {
    // A file of kotcast has brought the answer to the last page.
    if app.newEpisodes == .wifi { welcome.go(to: .loads) } else { app.endWelcome() }
  }

  private static let slides = [
    WelcomeSlide(
      .offline, title: "Звук не пропадёт даже в лифте",
      text: "Kotcast играет то, что уже на телефоне, и догружает остальное, как только вернётся сеть. Перезапускать ничего не нужно."),
    WelcomeSlide(
      .transcript, title: "Найдите любую фразу выпуска",
      text: "Расшифровка делается прямо на iPhone и разделяет текст по голосам ведущих. Нужное место сохраните в заметку."),
    WelcomeSlide(
      .sound, title: "Свой звук для каждого подкаста",
      text: "Скорость и высота голоса запоминаются отдельно. А задержите палец на дорожке – она приблизится, и вы попадёте точно в нужное место."),
  ]
}

/// The podcasts of another app.
private struct MovePage: View {
  var welcome: Welcome
  @Environment(AppModel.self) private var app
  @State private var isChoosing = false

  var body: some View {
    WelcomePage(steps: [0.3, 0, 0], back: { welcome.go(to: .hello) }) {
      WelcomeTitle(
        "Переезжайте вместе с подписками",
        text: "Сохраните список подкастов из прежнего приложения в файл и выберите его здесь. Подойдёт любой файл OPML.")
      PageSection("Где взять файл") {
        Card {
          HintRow("Overcast", value: "OPML", hint: "На сайте overcast.fm войдите в аккаунт: Account → Export Your Data → OPML.")
          HintRow("Pocket Casts", value: "OPML", hint: "Profile → Settings → Import & Export OPML → Save file.")
          HintRow("Castro", value: "OPML", hint: "Settings → User Data → Export Subscriptions → «Сохранить в Файлы».")
          HintRow(
            "Apple Podcasts",
            hint: "Приложение Apple не умеет сохранять подписки в файл. Нажмите «Выбрать подкасты заново»: любимые быстро найдутся поиском.")
          HintRow(
            String(localized: "Kotcast на другом iPhone"), value: "kotcast",
            hint: "Настройки → Импорт и экспорт → Все данные. Перенесутся и история, и очередь, и заметки с расшифровками.")
        }
      }
    } actions: {
      ActionButton("Выбрать файл", kind: .primary, isWide: true) { isChoosing = true }
      ActionButton("Выбрать подкасты заново", isWide: true) { welcome.go(to: .pick) }
    }
    // Lists of subscriptions come under many names, and what is inside is looked at anyway.
    .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.data]) { if case .success(let url) = $0 { app.bring(url) } }
  }
}

/// How far the file is, then what was in it.
private struct BringingPage: View {
  var welcome: Welcome
  @Environment(AppModel.self) private var app
  @State private var shows: [Show] = []

  var body: some View {
    let transfer = app.transfer
    let isDone = transfer.work == nil
    WelcomePage(steps: [isDone ? 1 : 0.65, 0, 0]) {
      if !isDone {
        WelcomeTitle("Переносим подписки", text: "Можно не ждать: остальное добавится, пока вы продолжаете.")
      } else if transfer.brought != nil, !transfer.failed.isEmpty {
        WelcomeTitle("Почти всё на месте", text: "Остальное можно добавить сейчас или позже, в настройках.")
      } else if transfer.brought != nil {
        WelcomeTitle("Готово, всё на месте", text: "Новые выпуски уже ждут вас.")
      } else {
        WelcomeTitle("Не получилось перенести", text: "Проверьте сеть и попробуйте снова или выберите подкасты заново.")
      }
      CoverGrid(shows.prefix(20).map { app.covers.image($0.artworkURL) }).padding(.top, 22)
      if let work = transfer.work { WorkStatus(work: work).padding(.top, 18) }
      if isDone, let brought = transfer.brought { Facts(brought: brought).padding(.top, 14) }
      if isDone, !transfer.failed.isEmpty {
        Notice(
          "Не удалось добавить: \(Format.plural(transfer.failed.count, "подкаст", "подкаста", "подкастов", english: "podcast"))",
          button: "Повторить"
        ) { app.add(transfer.failed) }
      }
    } actions: {
      if isDone, transfer.brought == nil {
        ActionButton("Выбрать другой файл", kind: .primary, isWide: true) { welcome.go(to: .move) }
        ActionButton("Выбрать подкасты заново", isWide: true) { welcome.go(to: .pick) }
      } else {
        ActionButton("Продолжить", kind: isDone ? .primary : .soft, isWide: true, action: goOn)
      }
    }
    .task { for await new in app.library.shows() { shows = new } }
  }

  private func goOn() {
    if app.transfer.work == nil, shows.isEmpty {
      // Only a history was in the file.
      welcome.go(to: .pick)
    } else {
      welcome.go(to: .value)
    }
  }

  private struct Facts: View {
    var brought: TransferState.Brought

    var body: some View {
      Rows {
        if brought.shows > 0 { DoneRow("Подкасты", brought.shows.formatted()) }
        if brought.history > 0 { DoneRow("Выпуски в истории", brought.history.formatted()) }
        if brought.queue > 0 { DoneRow("Очередь", brought.queue.formatted()) }
        if brought.notes > 0 { DoneRow("Заметки", brought.notes.formatted()) }
        if brought.transcripts > 0 { DoneRow("Расшифровки", brought.transcripts.formatted()) }
      }
    }
  }
}

/// «Автозагрузка» on any network, or as it is.
private struct LoadsPage: View {
  var welcome: Welcome
  @Environment(AppModel.self) private var app

  var body: some View {
    let (network, transfer) = (app.network, app.transfer)
    WelcomePage(steps: [1, 1, 0.5]) {
      WelcomeTitle(
        "Пусть новые выпуски загружаются сами",
        text: "Kotcast заранее сохранит новое из подкастов, которые вы слушаете: не больше двух выпусков каждого. Час звука занимает около 60 МБ. Изменить выбор можно в настройках.")
      if !network.isOnline {
        Hint(.globe, "Сейчас нет сети", text: "Загрузка начнётся, когда вернётся связь.").padding(.top, 20)
      } else if network.isMobileOnly {
        Hint(
          .globe, "Сейчас вы не в сети Wi-Fi",
          text: "Если загружать только по Wi-Fi, новые выпуски будут ждать, пока она появится. На любой сети ждать не придётся, но расходуется мобильный трафик."
        )
        .padding(.top, 20)
      }
      if let work = transfer.work {
        WorkStatus(work: work).padding(.top, 22)
      } else if !transfer.failed.isEmpty {
        Notice(
          "Не удалось добавить: \(Format.plural(transfer.failed.count, "подкаст", "подкаста", "подкастов", english: "podcast"))",
          button: "Повторить"
        ) { app.add(transfer.failed) }
      }
    } actions: {
      ActionButton("Загружать на любой сети", kind: .primary, isWide: true) { end(.anywhere) }
      ActionButton("Только по Wi-Fi", isWide: true) { end(.wifi) }
    }
  }

  private func end(_ answer: AppModel.NewEpisodes) {
    app.setNewEpisodes(answer)
    app.endWelcome()
  }
}
