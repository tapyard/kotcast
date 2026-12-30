import UIKit
import XCTest

/// The way of a new listener, by finger, over the demo library.
@MainActor final class FlowTests: XCTestCase {
  private var app = XCUIApplication()

  /// Held, «вперёд» and «назад» of the mini player go to the next chapter and back; let go early, it would only skip.
  func testHeldSkipButtonsOfTheMiniPlayerGoToChapters() throws {
    continueAfterFailure = false
    app = try DemoApp().app
    let mini = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Радио-Т 1043, ")).firstMatch
    XCTAssertTrue(mini.waitForExistence(timeout: 20))
    let before = mini.label
    app.buttons["Вперёд 30 секунд"].firstMatch.press(forDuration: 1.6)
    waitUntil("the next chapter") { mini.label != before }
    let next = mini.label
    XCTAssertFalse(next.contains(":"), "a time instead of the name of a chapter: \(next)")
    app.buttons["Назад 15 секунд"].firstMatch.press(forDuration: 1.6)
    waitUntil("the chapter before") { mini.label == before }
  }

  /// A speed changed in the sheet is offered to the podcast; kept, the settings list it, and the common speed is the one before.
  func testASpeedIsKeptForAPodcast() throws {
    continueAfterFailure = false
    app = try DemoApp(["play", "player", "speed"]).app
    let wheel = app.otherElements.matching(NSPredicate(format: "label == 'Скорость' AND value == '1×'")).firstMatch
    XCTAssertTrue(wheel.waitForExistence(timeout: 20))
    // One notch below the middle of five.
    wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
    waitUntil("the wheel has turned") {
      self.app.otherElements.matching(NSPredicate(format: "label == 'Скорость'")).firstMatch.value as? String == "1,1×"
    }
    press("Закрыть")
    see("Запомнить 1,1× для «Радио-Т»?")
    press("Запомнить")
    XCTAssertTrue(button("Больше не спрашивать").waitForNonExistence(timeout: 5))
    see("Скорость 1,1×")

    app = try DemoApp(["library", "settings", "show-speeds"], arguments: ["-demo", "-demo-again"]).app
    see("Запомненные скорости")
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Радио-Т' AND label CONTAINS '1,1×'")).firstMatch.waitForExistence(timeout: 10))
  }

  /// «Удалить из кэша» in «Загрузка»: the episode closes in the player, its audio goes, and a press on play opens it again.
  func testTheAudioOfTheOpenEpisodeIsDeleted() throws {
    continueAfterFailure = false
    app = try DemoApp(["play", "player", "loaded"]).app
    press("Удалить из кэша")
    press("Удалить")
    XCTAssertTrue(button("Удалить из кэша").waitForNonExistence(timeout: 5))
    let play = app.buttons["Воспроизвести"].firstMatch
    XCTAssertTrue(play.waitForExistence(timeout: 10))
    play.tap()
    XCTAssertTrue(app.buttons["Пауза"].firstMatch.waitForExistence(timeout: 20))
  }

  /// A new listener without a file: the podcast that ticks itself, another one, the slides, «Любая сеть». It never comes again.
  func testANewListenerIsWelcomed() throws {
    continueAfterFailure = false
    app = try DemoApp(arguments: ["-demo-welcome", "-demo-net", "cellular"]).app
    press("Начать")
    press("Overcast, OPML")
    see("На сайте overcast.fm")
    press("Выбрать подкасты заново")

    let first = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Пять минут науки'")).firstMatch
    waitUntil("the most popular one ticks itself") { first.exists && first.isSelected }
    XCTAssertTrue(button("Подписаться на 1 подкаст").waitForExistence(timeout: 5))
    first.tap()
    XCTAssertTrue(button("Продолжить без подписок").waitForExistence(timeout: 5))
    first.tap()

    // Words and a genre: what was found is sifted, and the tick from before is not lost.
    let field = app.textFields.firstMatch
    field.tap()
    field.typeText("радио")
    let radio = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Радио-Т'")).firstMatch
    XCTAssertTrue(radio.waitForExistence(timeout: 10))
    press("Жанр")
    press("Юмор")
    see("В этом жанре ничего нет.")
    press("Все жанры")
    XCTAssertTrue(radio.waitForExistence(timeout: 10))
    press("Очистить")
    waitUntil("the popular ones again") { first.exists && first.isSelected }
    app.swipeDown()
    app.buttons.matching(NSPredicate(format: "label CONTAINS 'Радио-Т'")).firstMatch.tap()
    press("Подписаться на 2 подкаста")

    see("Свой звук для каждого подкаста")
    // The slides also follow a finger.
    app.swipeLeft()
    see("Найдите любую фразу выпуска")
    press("Дальше")

    see("Сейчас вы не в сети Wi-Fi")
    press("Загружать на любой сети")
    see("Почему небо синее")

    app = try DemoApp(["settings"], arguments: ["-demo-welcome", "-demo-again"]).app
    XCTAssertTrue(button("Любая сеть").waitForExistence(timeout: 20))
    XCTAssertTrue(button("Любая сеть").isSelected)
    XCTAssertFalse(button("Начать").exists)
  }

  /// The slides with the player itself: a sound, a speed that is kept, a place found by finger.
  func testTheSlidesPlayTheEpisodeOfTheListener() throws {
    continueAfterFailure = false
    app = try DemoApp(["welcome-own"], arguments: ["-demo-welcome"]).app
    press("Попробовать со звуком")
    XCTAssertTrue(app.buttons["Пауза"].firstMatch.waitForExistence(timeout: 20))
    waitUntil("it plays") { self.place > 1 }
    press("Изменить скорость")
    let wheel = app.otherElements.matching(NSPredicate(format: "label == 'Скорость' AND value == '1×'")).firstMatch
    XCTAssertTrue(wheel.waitForExistence(timeout: 20))
    wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
    press("Закрыть")
    see("Запомнить 1,1× для «Радио-Т»?")
    press("Запомнить")

    // A finger on the track does not turn the page.
    waitUntil("the player") { self.timeline.isHittable }
    let start = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
    let end = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: end)
    waitUntil("the place under the finger") { self.place > 3600 }
    see("Свой звук для каждого подкаста")
    press("Дальше")
    see("Найдите любую фразу выпуска")
    press("Дальше")
    press("Только по Wi-Fi")
    // It is in the player of the app.
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Радио-Т 1043'")).firstMatch.waitForExistence(timeout: 20))
  }

  /// The list of another app: the picker of the system comes, and what is in the file.
  func testPodcastsAreBroughtInTheFirstLaunch() throws {
    continueAfterFailure = false
    app = try DemoApp(["welcome-move"], arguments: ["-demo-welcome"]).app
    press("Выбрать файл")
    // It is drawn by another process; its bar is in the tree.
    let picker = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].firstMatch
    XCTAssertTrue(picker.waitForExistence(timeout: 20), app.debugDescription)

    app = try DemoApp(["welcome-list"], arguments: ["-demo-welcome"]).app
    see("Почти всё на месте")
    see("Не удалось добавить: 1 подкаст")
    press("Продолжить")
    see("Свой звук для каждого подкаста")
    press("Пропустить")
    see("Пусть новые выпуски загружаются сами")
    XCTAssertFalse(app.staticTexts["Сейчас вы не в сети Wi-Fi"].exists)
    press("Только по Wi-Fi")
    XCTAssertTrue(app.buttons["Библиотека"].firstMatch.waitForExistence(timeout: 20))
  }

  func testFromTheFirstLaunchToTheNextEpisode() throws {
    continueAfterFailure = false
    app = try DemoApp(arguments: ["-demo-empty"]).app
    let (played, queued) = ("Почему небо синее", "Откуда берётся эхо")

    // First launch → search → subscribe
    press("Найти подкаст")
    let field = app.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 20))
    // The keyboard is there without a tap.
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
    field.typeText("пять минут")
    press(beginning: "Пять минут науки")
    press("Подписаться")
    see("Вы подписались")

    // Play
    press("Слушать \(played)")
    see("Назад 15 секунд")
    waitUntil("the sound moves") { self.place > 2 }

    // Seek forward, then back: the place that was left gets a flag
    seek(to: 0.6)
    waitUntil("the sound goes on after 0.6") { self.place > 300 }
    seek(to: 0.2)
    waitUntil("the sound goes on after 0.2") { (100..<200).contains(self.place) }
    press(beginning: "Вы были на")
    waitUntil("the place of the flag") { self.place >= 299 }

    // Queue: not the episode that the show would go on with
    press("Очередь")
    press("Добавить")
    press("Добавить в очередь: \(queued)")
    see("Убрать из очереди: \(queued)")
    press("Назад")
    see("Убрать из очереди: \(queued)")
    press("Назад")

    // The end of the episode, and the next one
    seek(to: 0.985)
    waitUntil("the queued episode is open", for: 60) { self.app.buttons[queued].firstMatch.exists && self.place < 100 }
    see("Пауза")
    waitUntil("the next one sounds") { self.place > 2 }
    press("Свернуть")
    button("Новое").tap()
    let heard = NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS 'прослушано'", played)
    XCTAssertTrue(app.buttons.matching(heard).firstMatch.waitForExistence(timeout: 20), "\(played) is not marked as heard")
  }

  /// What was typed to a fragment is there after its sheet was swiped away, in both kinds of sheets.
  func testATypedCommentOutlivesTheSwipe() throws {
    continueAfterFailure = false
    for theme in ["glass", "classic"] {
      app = try DemoApp([theme, "notes", "clip-comment"]).app
      let box = app.textFields["Текст заметки"].firstMatch
      XCTAssertTrue(box.waitForExistence(timeout: 20))
      box.tap()
      box.typeText("Проверить \(theme). ")
      let top = app.staticTexts["Изменить текст"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      top.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 700)), withVelocity: .fast, thenHoldForDuration: 0)
      XCTAssertTrue(box.waitForNonExistence(timeout: 10), "the sheet stays")
      let memo = NSPredicate(format: "label CONTAINS %@", "Проверить \(theme).")
      XCTAssertTrue(app.descendants(matching: .any).matching(memo).firstMatch.waitForExistence(timeout: 10), "\(theme): the text is lost")
    }
  }

  /// Files come in from «Файлы» and go out to the sheet of the system.
  func testImportAndExport() throws {
    continueAfterFailure = false
    app = try DemoApp(["library", "settings", "transfer", "open-list"]).app
    press("Добавить")
    see("Не удалось добавить")
    see("Старый подкаст")
    press("Назад")
    press("Назад")
    button("Подкасты").tap()
    see("Хлеб и соль")

    app = try DemoApp(["library", "settings", "transfer", "open-backup"]).app
    press("Импортировать")
    see("Всё это уже есть в приложении")
    for name in ["Все данные", "Подписки", "История прослушивания", "Заметки", "Расшифровки"] {
      press(beginning: name)
      let sheet = app.otherElements["ActivityListView"].firstMatch
      XCTAssertTrue(sheet.waitForExistence(timeout: 20), "no sheet for \(name)")
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
      XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "the sheet of \(name) stays")
    }
  }

  /// The text can be read while the recognizer still adds to it: every swipe goes on.
  func testAGrowingTranscriptScrolls() throws {
    continueAfterFailure = false
    app = try DemoApp(["play", "player", "transcript-grows"]).app
    // By places on the screen: to look for an element reads every phrase.
    func swipe(from: Double, to: Double) {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
      start.press(forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)), withVelocity: .fast, thenHoldForDuration: 0)
    }
    for _ in 1...10 { swipe(from: 0.65, to: 0.3) }
    let far = shownPhrase
    XCTAssertGreaterThan(far, 8, "the text did not go on")
    for _ in 1...3 { swipe(from: 0.3, to: 0.65) }
    XCTAssertLessThan(shownPhrase, far, "the text did not go back")
    // One swipe after the other, each while the text still runs: it never stops listening, down to the last phrase.
    var last = shownPhrase
    for round in 1...12 where last < 115 {
      for _ in 1...4 { swipe(from: 0.75, to: 0.2) }
      let now = shownPhrase
      XCTAssertTrue(now > last || now >= 115, "round \(round): the text stands at \(now)")
      last = now
    }
    waitUntil("the last phrase", for: 20) {
      swipe(from: 0.75, to: 0.2)
      return self.app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Фраза 119.'")).firstMatch.exists
    }
    let bar = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Готово до'")).firstMatch.frame
    XCTAssertEqual(try XCTUnwrap(chapter("О циклах и заводах")).minY, bar.maxY + 10, accuracy: 2)
  }

  /// The name of a chapter in a transcript, not the one in the player below it.
  private func chapter(_ name: String) -> CGRect? {
    app.cells.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex.first { $0.frame.height > 0 }?.frame
  }

  /// The name of the chapter that is read stays at the top, and the next one takes its place.
  func testTheChapterStaysAtTheTopOfATranscript() throws {
    continueAfterFailure = false
    app = try DemoApp(["player", "transcript-start"]).app
    see("Расшифровка")
    func swipe(from: Double, by points: Double) {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
      start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: points)), withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    func phrase(_ words: String) -> CGRect {
      app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.frame
    }
    let top = app.textFields["Найти в выпуске"].firstMatch.frame.maxY + 10
    waitUntil("the first chapter") { self.chapter("Вступление") != nil }
    swipe(from: 0.6, by: -60)
    XCTAssertEqual(try XCTUnwrap(chapter("Вступление")).minY, top, accuracy: 2)
    // A finger on it scrolls the text and plays nothing.
    let name = try XCTUnwrap(chapter("Вступление"))
    let before = phrase("Хорошо, я слушаю").minY
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: name.midX, dy: name.midY)).tap()
    swipe(from: name.midY / app.frame.height, by: 80)
    XCTAssertGreaterThan(phrase("Хорошо, я слушаю").minY, before + 40)
    XCTAssertFalse(app.buttons["Пауза"].exists, "the name of a chapter has played a phrase")
    // The second one comes up, pushes the first away and stays.
    var last = CGFloat.infinity
    for _ in 1...30 {
      swipe(from: 0.6, by: -60)
      guard let second = chapter("О циклах и заводах"), second.minY < app.frame.height * 0.7 else { continue }
      XCTAssertLessThanOrEqual(second.minY, last + 1)
      last = second.minY
      if let first = chapter("Вступление"), first.maxY > top { XCTAssertLessThanOrEqual(first.maxY, second.minY + 1, "one lies over the other") }
      if second.minY <= top + 2 { break }
    }
    for _ in 1...3 { swipe(from: 0.6, by: -120) }
    XCTAssertEqual(try XCTUnwrap(chapter("О циклах и заводах")).minY, top, accuracy: 2)
    XCTAssertNil(chapter("Вступление"))
    // Back, the first one is there again.
    for _ in 1...12 where chapter("Вступление").map({ $0.minY < top - 2 }) ?? true { swipe(from: 0.35, by: 200) }
    XCTAssertEqual(try XCTUnwrap(chapter("Вступление")).minY, top, accuracy: 2)
  }

  /// Chapters that are read from the audio while the text is on the screen: what is read stays where it is.
  func testLateChaptersDoNotMoveATranscript() throws {
    continueAfterFailure = false
    app = try DemoApp(["player", "transcript-start", "transcript-chapters"]).app
    let words = NSPredicate(format: "label CONTAINS 'Сегодня у нас длинный список тем'")
    let phrase = app.descendants(matching: .any).matching(words).firstMatch
    XCTAssertTrue(phrase.waitForExistence(timeout: 20))
    XCTAssertNil(chapter("Объявления"), "too late to see")
    let before = phrase.frame.minY
    waitUntil("the new chapters") { self.chapter("Объявления") != nil }
    XCTAssertEqual(phrase.frame.minY, before, accuracy: 1)
  }

  /// More than one phrase for a note: picked one after the other.
  func testPhrasesArePicked() throws {
    continueAfterFailure = false
    app = try DemoApp(["player", "transcript"]).app
    see("Расшифровка")
    func phrase(_ words: String) -> XCUIElement {
      app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }
    let first = phrase("Гора росла до обеда")
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    first.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6)).press(forDuration: 1)
    let menu = app.descendants(matching: .any)
    if !menu["Выделить фразы"].firstMatch.waitForExistence(timeout: 2) {
      let more = menu.matching(NSPredicate(format: "label IN {'Показать больше', 'Показать другие объекты', 'Forward', 'Вперед', 'Show more items'}")).firstMatch
      if more.exists { more.tap() }
    }
    menu["Выделить фразы"].firstMatch.tap()
    see("1 фраза")
    phrase("Рассказывай").coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7)).tap()
    see("3 фразы")
    if let folder = try? DemoApp.folder("KOTCAST_SHOTS") {
      try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appending(path: "copy-x-x-picked.png"))
    }
    XCTAssertFalse(app.buttons["Пауза"].exists, "a tap has played the phrase")
    press("В заметку")
    see("Добавлено в заметку")
  }

  /// The number of the last phrase in the middle of the screen, in a transcript whose phrases name it.
  private var shownPhrase: Int {
    let height = app.windows.firstMatch.frame.height
    let phrases = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Фраза '")).allElementsBoundByIndex
    return phrases.filter { (height * 0.25...height * 0.75).contains($0.frame.midY) }
      .compactMap { $0.label.firstMatch(of: /Фраза (\d+)/).flatMap { Int($0.1) } }.max() ?? -1
  }

  /// A cover that is held opens over the screen, also in a sheet; the row it stands in does not feel the finger, and a tap still opens it.
  func testACoverThatIsHeldOpens() throws {
    continueAfterFailure = false
    app = try DemoApp(["podcasts", "search"]).app
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Пять минут науки'")).firstMatch
    let cover = app.images["Обложка"]
    func hold(_ element: XCUIElement) {
      element.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 28, dy: element.frame.height / 2)).press(forDuration: 0.8)
      XCTAssertTrue(cover.waitForExistence(timeout: 5), "the cover does not open")
      waitUntil("the cover is as wide as the screen") { cover.frame.width >= self.app.frame.width - 1 }
    }
    XCTAssertTrue(row.waitForExistence(timeout: 20))
    hold(row)
    cover.tap()
    XCTAssertTrue(cover.waitForNonExistence(timeout: 5))
    XCTAssertTrue(row.isHittable, "the row was pressed too")
    hold(row)
    cover.swipeDown(velocity: .fast)
    XCTAssertTrue(cover.waitForNonExistence(timeout: 5))
    // A finger that begins on a cover and moves scrolls the list.
    let before = row.frame.minY
    let start = row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 28, dy: 28))
    start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -120)), withVelocity: .fast, thenHoldForDuration: 0)
    waitUntil("the list has moved") { !row.exists || row.frame.minY < before - 5 }
    app.swipeDown()
    waitUntil("the row is back") { row.exists && row.isHittable && row.frame.minY >= before - 1 }
    row.tap()
    see("Подписаться")

    app = try DemoApp(["podcasts", "link-found"]).app
    let found = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Радио-Т'")).allElementsBoundByIndex.last { $0.isHittable }
    hold(try XCTUnwrap(found))
    press("Закрыть")
    XCTAssertTrue(cover.waitForNonExistence(timeout: 5))
    see("Нашёлся подкаст")
  }

  /// A drag to the right on the bar below a transcript seeks, and is no swipe back.
  func testSeekingBelowATranscriptStaysOnThePage() throws {
    continueAfterFailure = false
    app = try DemoApp(["player", "transcript"]).app
    see("Расшифровка")
    for share in [0.6, 0.8] {
      let before = place
      timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).press(
        forDuration: 0.02, thenDragTo: timeline.coordinate(withNormalizedOffset: CGVector(dx: share, dy: 0.5)), withVelocity: .fast,
        thenHoldForDuration: 0.1)
      waitUntil("the place has moved") { self.place > before + 600 }
      XCTAssertTrue(app.textFields["Найти в выпуске"].firstMatch.isHittable, "the page has gone")
    }
    // And from the text the swipe still goes back.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).press(
      forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
    waitUntil("the page has gone") { !self.app.textFields["Найти в выпуске"].firstMatch.exists }
  }

  /// A held finger selects a word of the chapter and copies it; a tap opens the chapters, and there it is the same.
  func testTheNameOfAChapterIsCopied() throws {
    continueAfterFailure = false
    app = try DemoApp(["player"]).app
    let name = app.buttons["О циклах и заводах"].firstMatch
    XCTAssertTrue(name.waitForExistence(timeout: 20))
    func copyWord(in element: XCUIElement, at place: CGVector) {
      // What is on it may not be read without a question of the system.
      let before = UIPasteboard.general.changeCount
      element.coordinate(withNormalizedOffset: place).press(forDuration: 1)
      let copy = NSPredicate(format: "label IN {'Скопировать', 'Copy'}")
      let button = app.descendants(matching: .any).matching(copy).firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 5), "no menu over the name")
      if let shot = try? DemoApp.folder("KOTCAST_SHOTS") {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: shot.appending(path: "copy-x-x-\(before).png"))
      }
      button.tap()
      waitUntil("something is copied") { UIPasteboard.general.changeCount > before && UIPasteboard.general.hasStrings }
    }
    copyWord(in: name, at: CGVector(dx: 0.45, dy: 0.5))
    XCTAssertFalse(app.staticTexts["Главы"].exists, "the held finger opened the list")
    RunLoop.current.run(until: .now + 1)
    name.tap()
    see("Главы")
    let row = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'Вступление'")).allElementsBoundByIndex.last { $0.isHittable }
    copyWord(in: try XCTUnwrap(row), at: CGVector(dx: 0.35, dy: 0.5))
    RunLoop.current.run(until: .now + 1)
    let before = place
    try XCTUnwrap(row).tap()
    waitUntil("it plays from the start of the chapter") { self.place != before && self.place < 60 }
  }

  /// A held finger selects words of a transcript, and they go into the note.
  func testWordsOfATranscriptAreSaved() throws {
    continueAfterFailure = false
    app = try DemoApp(["player", "transcript"]).app
    see("Расшифровка")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45)).press(forDuration: 1)
    let save = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'В заметку'")).firstMatch
    XCTAssertTrue(save.waitForExistence(timeout: 5), "no menu over the text")
    XCTAssertFalse(app.buttons["Пауза"].exists, "the held finger played the phrase")
    save.tap()
    see("Добавлено в заметку")
  }

  /// What goes on behind an open menu must not make its rows blink: another episode plays, its place is saved and downloads grow.
  func testAnOpenMenuStandsStill() throws {
    continueAfterFailure = false
    // The list of «Недавние», and «Дальше» in the player.
    for places in [["library", "recent", "play"], ["press-last"]] {
      app = try DemoApp(places, arguments: ["-demo", "-demo-slow"]).app
      waitUntil("the sound") { self.button("Пауза").exists }
      let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Завтракаст")).allElementsBoundByIndex.last { $0.isHittable }
      try XCTUnwrap(row, "\(places)").coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)).press(forDuration: 1)
      let line = button("Воспроизвести следующим")
      XCTAssertTrue(line.waitForExistence(timeout: 5), "\(places)")
      RunLoop.current.run(until: .now + 1.5)
      let (frame, first) = (line.frame, XCUIScreen.main.screenshot())
      try? first.pngRepresentation.write(to: DemoApp.folder("KOTCAST_SHOTS").appending(path: "still-x-x-\(places[0]).png"))
      let end = Date.now + 10
      while Date.now < end {
        XCTAssertLessThan(DemoApp.difference(first, XCUIScreen.main.screenshot(), in: frame), 0.01, "\(places): the menu blinks")
      }
    }
  }

  /// «Офлайн-режим»: an episode that is not here waits, the directories say why, and all goes on when it is switched off again.
  func testOfflineAndNewEpisodes() throws {
    continueAfterFailure = false
    func shot(_ name: String) {
      RunLoop.current.run(until: .now + 0.8)
      try? XCUIScreen.main.screenshot().pngRepresentation.write(to: DemoApp.folder("KOTCAST_SHOTS").appending(path: "net-x-x-\(name).png"))
    }
    app = try DemoApp(["podcasts"]).app
    see("Радио-Т")
    shot("podcasts")
    app = try DemoApp(["library", "settings"]).app
    let offline = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "Офлайн-режим")).firstMatch
    XCTAssertTrue(offline.waitForExistence(timeout: 10))
    // That of «Автозагрузка»; the second one belongs to the de-esser.
    let never = app.buttons.matching(NSPredicate(format: "label == %@", "Выкл.")).element(boundBy: 0)
    bringUp(never)
    never.tap()
    waitUntil("the choice") { never.isSelected }
    bringUp(offline)
    offline.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    waitUntil("the switch") { offline.value as? String == "1" }
    shot("settings")
    button("Подкасты").tap()
    button("Поиск").tap()
    see("Включён офлайн-режим")
    shot("search")
    app = try DemoApp(["podcasts", "offline", "add"]).app
    see("Подойдёт RSS")
    shot("add")
    app.textFields.firstMatch.tap()
    app.textFields.firstMatch.typeText("example.com/feed")
    press("Продолжить")
    see("Включён офлайн-режим")
  }

  /// The queue in words on the page of an episode, and in the list what is true of each.
  func testTheQueueOnThePageOfAnEpisode() throws {
    continueAfterFailure = false
    app = try DemoApp().app
    let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Завтракаст 397")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 20) && !row.label.contains("В очереди"), row.label)
    see("Радио-Т 1042, Загружено, Есть расшифровка, В очереди")
    row.tap()
    press("В очередь")
    see("Выпуск в очереди")
    XCTAssertTrue(button("В очереди").waitForExistence(timeout: 10))
    press("Назад")
    waitUntil("the mark of the queue") { row.exists && row.label.contains("В очереди") }
    row.tap()
    press("В очереди")
    see("Убрали из очереди")
    XCTAssertTrue(button("В очередь").waitForExistence(timeout: 10))
  }

  /// «Журнал»: off at first, then it records, and the file can be sent and deleted.
  func testTheJournal() throws {
    continueAfterFailure = false
    app = try DemoApp(["library", "settings", "journal"]).app
    let isOn = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "Записывать журнал")).firstMatch
    XCTAssertTrue(isOn.waitForExistence(timeout: 10))
    if isOn.value as? String == "1" { isOn.tap() }
    isOn.tap()
    waitUntil("the switch") { isOn.value as? String == "1" }
    XCUIDevice.shared.press(.home)
    app.activate()
    // A press while the app still comes to the front is lost.
    RunLoop.current.run(until: .now + 1.5)
    press(beginning: "Экспортировать журнал")
    let sheet = app.otherElements["ActivityListView"].firstMatch
    XCTAssertTrue(sheet.waitForExistence(timeout: 20))
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 10))
    isOn.tap()
    press("Удалить журнал")
    waitUntil("nothing is left") { !self.button("Удалить журнал").exists }
  }

  /// «Лимит кэша»: the slider, and any number of gigabytes between its steps, but not every one.
  func testTheLimitOfTheCache() throws {
    continueAfterFailure = false
    app = try DemoApp(["library", "settings", "storage"]).app
    let slider = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND value != nil AND value != ''", "Лимит кэша")).firstMatch
    XCTAssertTrue(slider.waitForExistence(timeout: 20))
    func says(_ size: String) -> Bool { (slider.value as? String)?.replacing("\u{A0}", with: " ") == size }
    waitUntil("5 GB") { says("5 ГБ") }
    slider.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.5)).tap()
    waitUntil("10 GB") { says("10 ГБ") }
    press("Свой размер")
    let field = app.textFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText("000")
    press("Сохранить")
    see("Введите от 1 до 2000 ГБ")
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "20")
    press("Сохранить")
    let own = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Свой размер")).firstMatch
    waitUntil("20 GB") { own.label.contains("20") && says("20 ГБ") }
    see("из 20")
    see("Как работает кэш")
    app = try DemoApp(["library", "settings", "storage"], arguments: ["-demo", "-demo-again"]).app
    waitUntil("20 GB after another start") { own.label.contains("20") && says("20 ГБ") }
    // A touch of the knob between two steps changes nothing.
    slider.coordinate(withNormalizedOffset: CGVector(dx: 0.74, dy: 0.5)).tap()
    RunLoop.current.run(until: .now + 1)
    XCTAssertTrue(says("20 ГБ"))
    slider.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
    waitUntil("no limit") { says("Без лимита") && !own.label.contains("20") }
  }

  /// «Эквалайзер» and «Деэссер»: a preset moves the sliders; a finger on one of them makes it «Вручную» and does not scroll the page; all of
  /// it is there after another start, and the sound goes on meanwhile.
  func testTheEqualizer() throws {
    continueAfterFailure = false
    func shot(_ name: String) {
      RunLoop.current.run(until: .now + 0.8)
      try? XCUIScreen.main.screenshot().pngRepresentation.write(to: DemoApp.folder("KOTCAST_SHOTS").appending(path: "sound-x-x-\(name).png"))
    }
    func slider(_ band: String) -> XCUIElement {
      app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", band.replacing(" ", with: "\u{A0}"))).firstMatch
    }
    func gain(_ band: String) -> Double? {
      (slider(band).value as? String)?.split(separator: "\u{A0}").first.flatMap { Double($0.replacing("−", with: "-").replacing(",", with: ".")) }
    }
    func drag(_ start: XCUICoordinate, by distance: Double) {
      start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 6, dy: distance)), withVelocity: .fast, thenHoldForDuration: 0.1)
    }
    /// Where the knob stands: half of it is left at each end.
    func knob(_ band: String) -> XCUICoordinate {
      let (line, share) = (slider(band), ((gain(band) ?? 0) + 12) / 24)
      let place = line.frame.height - 13 - share * (line.frame.height - 26)
      return line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: place))
    }

    app = try DemoApp(["play", "library", "settings"]).app
    bringUp(button("Средний"))
    press("Средний")
    waitUntil("the choice") { self.button("Средний").isSelected }
    shot("settings")
    press(beginning: "Эквалайзер, Выкл.")
    press("Больше низких")
    waitUntil("the preset") { gain("60 Гц") == 5 && gain("150 Гц") == 3.5 && gain("8 кГц") == 0 }
    XCTAssertTrue(button("Больше низких").isSelected)
    shot("preset")

    let place = slider("60 Гц").frame
    drag(knob("60 Гц"), by: 90)
    waitUntil("«Вручную»") { self.button("Вручную").isSelected && !self.button("Больше низких").isSelected }
    let low = try XCTUnwrap(gain("60 Гц"))
    XCTAssertTrue((-9 ... -4).contains(low), "\(low) dB after 90 points")
    drag(knob("1 кГц"), by: -60)
    waitUntil("the other slider") { (gain("1 кГц") ?? 0) >= 6 }
    XCTAssertEqual(slider("60 Гц").frame, place, "the page has scrolled")
    slider("8 кГц").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
    waitUntil("the knob comes to a tap") { (gain("8 кГц") ?? 0) >= 9 }
    // What was not touched is as the preset had it.
    XCTAssertEqual(gain("150 Гц"), 3.5)
    shot("own")
    let own = ["60 Гц", "150 Гц", "400 Гц", "1 кГц", "2,5 кГц", "8 кГц"].map(gain)
    // Beside the sliders the page scrolls.
    drag(slider("400 Гц").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1)).withOffset(CGVector(dx: 0, dy: 20)), by: -150)
    waitUntil("the page scrolls") { slider("60 Гц").frame.minY < place.minY - 40 }
    XCTAssertTrue(button("Пауза").exists, "the sound has stopped")

    app = try DemoApp(["library", "settings", "equalizer"], arguments: ["-demo", "-demo-again"]).app
    waitUntil("the same sliders") { own == ["60 Гц", "150 Гц", "400 Гц", "1 кГц", "2,5 кГц", "8 кГц"].map(gain) }
    XCTAssertTrue(button("Вручную").isSelected)
    press("Выкл.")
    waitUntil("nothing is changed") { gain("60 Гц") == 0 && gain("8 кГц") == 0 }
    bringUp(button("Вручную"))
    press("Вручную")
    waitUntil("the listener's own are back") { own == ["60 Гц", "150 Гц", "400 Гц", "1 кГц", "2,5 кГц", "8 кГц"].map(gain) }
    press("Назад")
    see("Эквалайзер, Вручную")
    XCTAssertTrue(button("Средний").isSelected)
  }

  /// «Загрузка»: how much is here, how fast it comes and when it is over.
  func testTheDetailsOfADownload() throws {
    continueAfterFailure = false
    app = try DemoApp(["play", "loaded"], arguments: ["-demo", "-demo-slow"]).app
    for words in [" из ", "КБ/с · осталось "] {
      XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.waitForExistence(timeout: 20), words)
    }
  }

  /// «Автоматическая расшифровка»: what it costs is said before, and one podcast is left out.
  func testAutomaticTranscripts() throws {
    continueAfterFailure = false
    func shot(_ name: String) {
      RunLoop.current.run(until: .now + 0.8)
      try? XCUIScreen.main.screenshot().pngRepresentation.write(to: DemoApp.folder("KOTCAST_SHOTS").appending(path: "auto-x-x-\(name).png"))
    }
    func theSwitch(_ label: String) -> XCUIElement { app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch }
    app = try DemoApp(["library", "settings", "speech-model"]).app
    see("Автоматическая расшифровка")
    theSwitch("Все загруженные выпуски").tap()
    waitUntil("the question") { self.app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'загруженных выпусков?'")).firstMatch.exists }
    shot("question")
    press("Отмена")
    waitUntil("the question goes") { !self.button("Отмена").exists }
    XCTAssertEqual(theSwitch("Все загруженные выпуски").value as? String, "0")
    theSwitch("Все загруженные выпуски").tap()
    press("Включить")
    waitUntil("the switch") { theSwitch("Все загруженные выпуски").value as? String == "1" }
    see("Ход расшифровки")
    theSwitch("Только на зарядке").tap()
    waitUntil("the other switch") { theSwitch("Только на зарядке").value as? String == "0" }
    shot("settings")
    press(beginning: "Подкасты, Все")
    theSwitch("Завтракаст").tap()
    waitUntil("one less") { theSwitch("Завтракаст").value as? String == "0" }
    XCTAssertEqual(theSwitch("Радио-Т").value as? String, "1")
    shot("podcasts")
    press("Назад")
    see("Подкасты, 3 из 4")
    press(beginning: "Ход расшифровки")
    see("Ожидают")
    shot("progress")
  }

  /// «Загрузить выпуски»: the choice, the load of many and the end of it.
  func testManyEpisodes() throws {
    continueAfterFailure = false
    func shot(_ name: String) {
      RunLoop.current.run(until: .now + 0.8)
      try? XCUIScreen.main.screenshot().pngRepresentation.write(to: DemoApp.folder("KOTCAST_SHOTS").appending(path: "many-x-x-\(name).png"))
    }
    app = try DemoApp(["podcasts", "show"], arguments: ["-demo", "-demo-slow"]).app
    press("Действия")
    see("Архив")
    RunLoop.current.run(until: .now + 0.6)
    press("Загрузить выпуски")
    let count = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'около'")).firstMatch
    XCTAssertTrue(count.waitForExistence(timeout: 20))
    let everything = count.label
    shot("all")
    press("По датам")
    shot("days")
    press("По выпускам")
    press(beginning: "С выпуска")
    shot("list")
    app.buttons.matching(NSPredicate(format: "label CONTAINS '1040'")).firstMatch.tap()
    waitUntil("fewer than \(everything)") { count.exists && count.label != everything }
    shot("episodes")
    if button("Убрать лимит и загрузить").exists { press("Убрать лимит и загрузить") } else { press("Загрузить") }
    see("Загружаем выпуски")
    shot("loading")
    press("Остановить загрузку")
    waitUntil("the end") { !self.button("Остановить загрузку").exists }

    // Over the mobile network they wait, and another start of the app goes on with them.
    app = try DemoApp(["podcasts", "many"], arguments: ["-demo", "-demo-slow", "-demo-net", "cellular"]).app
    if button("Убрать лимит и загрузить").waitForExistence(timeout: 5) { press("Убрать лимит и загрузить") } else { press("Загрузить") }
    see("Ожидание Wi-Fi")
    let left = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Осталось: '")).firstMatch.label.suffix(3)
    shot("waiting")
    app.terminate()
    app = try DemoApp(["podcasts", "many"], arguments: ["-demo", "-demo-again", "-demo-slow"]).app
    see("Загружаем выпуски")
    XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH %@", String(left))).firstMatch.exists, "not \(left)")
    shot("again")
  }

  /// Light, dark and the accent color are chosen in the settings; a sheet follows, and «Авто» goes back to what the phone has.
  func testAppearanceAndAccent() throws {
    continueAfterFailure = false
    app = try DemoApp(["library", "settings"]).app
    func look(_ name: String, isDark: Bool) throws {
      RunLoop.current.run(until: .now + 0.8)
      let picture = XCUIScreen.main.screenshot()
      try? picture.pngRepresentation.write(to: DemoApp.folder("KOTCAST_SHOTS").appending(path: "look-x-x-\(name).png"))
      XCTAssertEqual(DemoApp.isDark(picture), isDark, "\(name): the wrong appearance")
    }
    try look("auto", isDark: false)
    // «Оформление» stands low on the page: its last row brings the whole of it up.
    bringUp(button("Розовый"))
    press("Тёмная")
    try look("dark", isDark: true)
    press("Зелёный")
    XCTAssertTrue(button("Зелёный").isSelected)
    try look("dark-green", isDark: true)
    let endRule = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Когда выпуск закончился")).firstMatch
    waitUntil("the top of the page") {
      // Clear of the bar, where it counts as hittable too.
      if endRule.exists, endRule.isHittable, endRule.frame.minY > 130 { return true }
      self.app.swipeDown()
      return false
    }
    press(beginning: "Когда выпуск закончился")
    try look("dark-sheet", isDark: true)
    press("Закрыть")
    bringUp(button("Розовый"))
    press("Авто")
    try look("auto-again", isDark: false)
    press("Классика")
    press("Розовый")
    press("Светлая")
    try look("light-pink", isDark: false)
    press("Терминал")
    try look("terminal-pink", isDark: false)
    press("Пиксель-арт")
    try look("pixel-pink", isDark: false)
    XCUIDevice.shared.appearance = .dark
    defer { XCUIDevice.shared.appearance = .light }
    try look("light-on-a-dark-phone", isDark: false)
    press("Авто")
    try look("auto-on-a-dark-phone", isDark: true)
  }

  /// A held row brings its menu, and what is chosen there happens without leaving the list.
  func testRowsHaveMenus() throws {
    continueAfterFailure = false
    app = try DemoApp().app
    func hold(_ label: String) {
      let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 20), "no \(label)")
      // Beside the cover, which would open itself.
      row.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)).press(forDuration: 1)
    }
    func shot(_ name: String) throws {
      RunLoop.current.run(until: .now + 0.8)
      try? XCUIScreen.main.screenshot().pngRepresentation.write(to: DemoApp.folder("KOTCAST_SHOTS").appending(path: "menu-x-x-\(name).png"))
    }
    hold("Завтракаст 397")
    try shot("episode")
    press("Воспроизвести следующим")
    see("Выпуск заиграет следующим")
    XCTAssertTrue(button("Календарь").isHittable, "the list was left")
    hold("Завтракаст 397")
    press("Убрать из очереди")
    see("Убрали из очереди")
    button("Подкасты").tap()
    hold("Тихий час")
    try shot("show")
    press("Отписаться")
    see("Отписаться?")
    app = try DemoApp(["podcasts", "search"]).app
    hold("1, Пять минут науки")
    try shot("found")
    press("Подписаться")
    see("Вы подписались")
    XCTAssertTrue(app.textFields.firstMatch.isHittable, "the search was left")
  }

  /// A book of the server from its list into the queue: one row for all of its files, played part after part.
  func testABookPlaysFromTheQueue() throws {
    continueAfterFailure = false
    func shot(_ name: String) {
      RunLoop.current.run(until: .now + 0.8)
      try? XCUIScreen.main.screenshot().pngRepresentation.write(to: DemoApp.folder("KOTCAST_SHOTS").appending(path: "book-x-x-\(name).png"))
    }
    app = try DemoApp(["library", "empty-queue"], arguments: ["-demo", "-demo-server"]).app
    press(beginning: "Аудиокниги")
    let field = app.textFields["Поиск"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 20))
    // On the other keyboard, from the title and the author.
    field.tap()
    field.typeText("jcnhjd cnbdtycjy")
    see("1 книга")
    press(beginning: "Остров сокровищ")
    see("Часть 4 из 34")
    press("В очередь")
    see("В очереди")
    shot("page")
    press("Назад")
    press("Назад")

    // One row in the queue, with what is left of the whole.
    press("Очередь")
    let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Остров сокровищ'"))
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
    XCTAssertEqual(rows.allElementsBoundByIndex.count { $0.isHittable }, 1)
    let words = rows.allElementsBoundByIndex.last { $0.isHittable }?.label ?? ""
    XCTAssertTrue(words.contains("осталось 7") && words.contains("Часть 4 из 34"), words)
    shot("queue")

    // An episode is put behind it, then the book is played.
    press("Добавить")
    // The first: the last ones lie under the dock.
    let other = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Добавить в очередь: '")).firstMatch
    XCTAssertTrue(other.waitForExistence(timeout: 10))
    let another = String(other.label.dropFirst("Добавить в очередь: ".count))
    other.tap()
    see("Убрать из очереди: \(another)")
    press("Назад")
    press(beginning: "Остров сокровищ")
    press("Продолжить")
    see("Назад 15 секунд")
    waitUntil("the sound moves") { self.place > 492 }
    see("Морской сундук")
    see("До конца книги 7")
    see("Дальше")
    shot("player")

    // Another part, from the list and by the arrow.
    press("Часть 4 из 34")
    see("Части")
    shot("parts")
    press(beginning: "7, Я еду в Бристоль")
    waitUntil("the seventh part begins") { self.button("Часть 7 из 34").exists && (0..<60).contains(self.place) }
    press("Следующая часть")
    waitUntil("the eighth part begins") { self.button("Часть 8 из 34").exists && (0..<60).contains(self.place) }

    // At the end of the part the book goes on; the queue waits for the end of the book.
    seek(to: 0.985)
    waitUntil("the ninth part", for: 60) { self.button("Часть 9 из 34").exists && self.place < 100 }
    press("Очередь")
    see("Убрать из очереди: \(another)")
    XCTAssertFalse(app.buttons["Убрать из очереди: Остров сокровищ"].exists, "the book is in the player and in the queue")
    shot("after")
  }

  /// The server is entered, with a wrong password first, and left again.
  func testTheServerForm() throws {
    continueAfterFailure = false
    func shot(_ name: String) {
      RunLoop.current.run(until: .now + 0.8)
      try? XCUIScreen.main.screenshot().pngRepresentation.write(to: DemoApp.folder("KOTCAST_SHOTS").appending(path: "server-x-x-\(name).png"))
    }
    app = try DemoApp(["library"]).app
    let link = button("Audiobookshelf")
    bringUp(link)
    link.tap()
    let (address, user, password) = (app.textFields["Адрес"].firstMatch, app.textFields["Пользователь"].firstMatch, app.secureTextFields["Пароль"].firstMatch)
    XCTAssertTrue(address.waitForExistence(timeout: 20))
    let enter = button("Войти")
    XCTAssertFalse(enter.isEnabled)
    func type(_ text: String, into field: XCUIElement, insteadOf old: Int = 0) {
      // Behind the last letter.
      field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
      field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old) + text)
      XCTAssertEqual(field.value as? String, text)
    }
    /// On the keys of the screen: what `typeText` sends never comes to a secure field, and it says nothing of that.
    func typePassword(_ text: String) {
      password.tap()
      // With a keyboard of the Mac the one on the screen hides at every new field, until something is typed.
      password.typeText(XCUIKeyboardKey.delete.rawValue)
      for key in text {
        let key = app.keys[String(key)]
        waitUntil("the key") { key.exists && key.frame.maxY < self.app.frame.height && key.isHittable }
        key.tap()
      }
    }
    type("ftp://books", into: address)
    type("anna", into: user)
    // The server of the demo takes any password of four letters.
    typePassword("йцу")
    waitUntil("everything is typed") { enter.isEnabled }
    enter.tap()
    see("Проверьте адрес сервера.")
    type("books.example.org", into: address, insteadOf: 11)
    waitUntil("the error goes when something is typed") { !self.app.staticTexts["Проверьте адрес сервера."].exists }
    enter.tap()
    see("Неверное имя пользователя или пароль.")
    shot("wrong")
    typePassword("йцук")
    enter.tap()
    see("Аудиокниги")
    XCTAssertFalse(address.exists, "the form stays")
    see("Продолжить")
    shot("library")

    press("Сервер")
    see("https://books.example.org")
    press("Выйти")
    see("Выйти из Audiobookshelf?")
    press(NSPredicate(format: "label == 'Выйти'"), "Выйти", #filePath, #line)
    XCTAssertTrue(button("Audiobookshelf").waitForExistence(timeout: 20))
    XCTAssertFalse(button("Сервер").exists)
  }

  // MARK: - Fingers and eyes

  private func button(_ label: String) -> XCUIElement { app.buttons[label].firstMatch }

  /// Pages under the one in front may have the same button.
  private func press(_ predicate: NSPredicate, _ name: String, _ file: StaticString, _ line: UInt) {
    var found: XCUIElement?
    waitUntil("a button \(name)", file, line) {
      found = self.app.buttons.matching(predicate).allElementsBoundByIndex.last { $0.isHittable }
      return found != nil
    }
    found?.tap()
  }

  private func press(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    press(NSPredicate(format: "label == %@", label), label, file, line)
  }

  private func press(beginning label: String, file: StaticString = #filePath, line: UInt = #line) {
    press(NSPredicate(format: "label BEGINSWITH %@", label), label, file, line)
  }

  /// Scrolls down to it. Under the glass of the dock it counts as hittable too, but the finger does not reach it there.
  private func bringUp(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    var last: CGFloat?
    waitUntil("\(element) above the dock", file, line) {
      if element.exists, element.isHittable {
        // At its end the page leaves everything above the dock.
        let place = element.frame.midY
        if place < self.app.frame.height * 0.75 || place == last { return true }
        last = place
      }
      let start = self.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
      start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: .slow, thenHoldForDuration: 0.2)
      return false
    }
  }

  private func see(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
    let found = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    XCTAssertTrue(found.waitForExistence(timeout: 20), "no \(label)", file: file, line: line)
  }

  private var timeline: XCUIElement { app.descendants(matching: .any)["Позиция"].firstMatch }

  private func seek(to share: Double) {
    timeline.coordinate(withNormalizedOffset: CGVector(dx: share, dy: 0.5)).tap()
  }

  /// Seconds, from what VoiceOver says: «4 минуты 57 секунд из 8 минут 15 секунд». -1 when there is no player.
  private var place: Int {
    guard timeline.exists, let words = timeline.value as? String, let now = words.components(separatedBy: " из ").first else { return -1 }
    let parts = now.split(whereSeparator: \.isWhitespace)
    return zip(parts, parts.dropFirst()).reduce(0) { sum, part in
      guard let number = Int(part.0) else { return sum }
      return sum + number * (part.1.hasPrefix("час") ? 3600 : part.1.hasPrefix("мин") ? 60 : 1)
    }
  }

  private func waitUntil(
    _ what: String, for seconds: TimeInterval = 30, _ file: StaticString = #filePath, _ line: UInt = #line,
    _ isTrue: @escaping () -> Bool
  ) {
    let end = Date.now + seconds
    while !isTrue() {
      guard Date.now < end else { return XCTFail("not in \(Int(seconds)) s: \(what), place \(place)", file: file, line: line) }
      RunLoop.current.run(until: .now + 0.2)
    }
  }
}
