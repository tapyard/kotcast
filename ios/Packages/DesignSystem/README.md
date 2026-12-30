# DesignSystem

Tokens and components of kotcast in four themes: «Стекло» (iOS 26), «Классика», «Терминал», «Пиксель-арт». Screens are built only from these; they never call `TabView`, system bars, `.sheet`, `.glassEffect` or `Image(systemName:)`.
Look at everything: `DesignGallery` (Debug), launch arguments `-gallery player -theme classic -scheme dark -text ax5`; the sections are in `DesignGallery.Section`.

**Rules.** The app sets `.environment(\.theme, …)` once, above `Shell`. Texts of the interface are literals (`LocalizedStringResource`, they land in the catalog of the app); names and
other data go in as `String`, or as `.verbatim(name)` where a text is asked for. Covers are an `Image?`: loading them is the work of the app. Dynamic Type, contrast, transparency, motion
and VoiceOver are handled inside. Colors: `.foregroundStyle(.ink)`, `.muted`, `.accent`, `.background(.soft)`, … (`Paint`); text: `.textRole(.body)`, `.note`, `.strong`, `.section`, …

**Themes.** `theme.isGlass`: bars float; the three others share the bars at the edges and the sheets of our own. `theme.isDrawn` («Терминал», «Пиксель-арт»): nothing is round or soft. A new component never draws a
`Capsule`, a `Circle` or a rounded corner by itself: `.plate(.soft, radius)` or `.plate(.soft, in: Circle())` for a surface (frame and hard shadow come with the theme), `theme.form(…)` / `theme.rounded(…)` for an outline,
`ShareBar` for a share, `RowLine` and `Hairline` for lines, `.textRole` for text, `theme.font` / `theme.uiFont` where a role does not fit. Icons of «Пиксель-арт» are made from the same paths. The typeface of «Пиксель-арт» is Handjet
(SIL Open Font License, text beside it in `Resources`); its zero was changed here. Colors: `Palette`, `DrawnColors.swift`; `TokenTests` checks the contrast of all.

## Frame
- `Shell(tabs:selection:select:search:player:toast:) { tab in … } mini: { … } fullPlayer: { … }`: the window: tabs, dock, player layer, toast. `select` comes for every press, also of the chosen tab.
- `PlayerLayer(isOpen:showsPage:open:close:)`: state of the player layer; the router owns it. `open` shows the player itself (empties its path), `showsPage` is `!path.isEmpty`.
- `ShellSearch(field:open:close:)`: the round button beside the tabs («Классика»: the fourth tab). While the page of the search is in front give it a `Field(prompt:text:isTyping:)`: it stands in place of
  the tabs and above the keyboard. `isTyping` is the keyboard: set it to `false` before another page or a sheet comes.
- `@Environment(\.showOnPage)`: `showOnPage(id, nil)` scrolls the page just so far that the view with this `.id(…)` is seen, `showOnPage(id, .center)` to the middle.
- UI tests: a tab button is found twice (the trait of a tab bar does it), use `.firstMatch`. Pages under the player and in other tabs are not in the tree.
- `TabItem(.new, "Новое", .waves)`; `MiniPlayer(title:status:cover:isPlaying:toggle:back:skip:kind:previous:next:)`: build it in a small view of its own, it reads the position. Held for half a second, «назад» and «вперёд» turn into the chapter before and after and name it above the bar (`previous`, `next`: `MiniPlayer.Step(name) { go }`; `nil` holds nothing).
- `.environment(\.skipSeconds, SkipSeconds(back:forward:))` once beside the theme: the numbers in the icons of «назад» and «вперёд» and their names everywhere.
- `PageStack(path: $path) { root } destination: { route in … }`: pushes pages, swipe back included.
- `Page(.root("Новое"), refresh: …) { … } actions: { BarButton(.gear, "Настройки") { … } }`: scrolling page. Its blocks are all made at once; only `EpisodeRows` are lazy. Titles: `.root`, `.large`, `.inline`, `.none`; `isGrouped: true` for settings; `spacing:` above its sections, 24 if not given.
- `.designSheet($item) { item in Sheet("Главы") { … } }`: another item changes the open sheet in place. Put it on `Shell`.
- `.confirmation($question)` with `Confirmation("Отписаться?", message:button:isDangerous:action:)`; «Отмена» is there by itself, and the button is red unless `isDangerous: false`.

## Lists
- `PageSection("Выпуски", footer:) { … } trailing: { TextButton("Изменить", isSmall: true) { … } }`: title, content, muted foot.
- `Card { … }`: rows on a surface; `Rows { … }`: rows on the page or in a sheet. Both draw the lines between rows.
- `Row("Прокси", subtitle:icon:value:accessory:) { … }`: `.disclosure`, `.check(isOn)`, `.none`.
- `SwitchRow("При прослушивании", subtitle:, isOn: $on)`; `SegmentedControl([Choice(.glass, "Стекло"), …], selection: $theme)`; in a `Card` it turns into rows with a tick at accessibility sizes.
- Settings: one `PageSection` per group, by how often it is needed: «Воспроизведение» («Когда выпуск закончился», «Перемотка», «Скорость подкастов»), «Автозагрузка», «Хранилище и сеть», «Звук», «Деэссер», «Расшифровка» alone, «Оформление», «Прокси», then «Импорт и экспорт» with «Журнал»; the fields of the proxy and «Сохранить» are on the pushed page only.
- `DateRow("С", date: $date, in: days)`: a day, with the calendar of the system.
- `ThemeRows([Choice(.glass, "Стекло"), …], selection:, unavailable:) { choose }`: in a `Card`, each theme with a small sample.
- `AccentRow("Цвет акцента", [Choice(nil, "Стандартный"), …], selection:) { choose }`: in a `Card`. `.environment(\.accent, …)` stands beside the theme, `.appearance(.dark)` sets light or dark for the whole window.
- `Field("Название подкаста", text: $text, kind: .search) { submit }`; in a card `FieldRow("Порт", text: $port, kind: .number)`; `InlineError("Неверный пароль")` below either.
- `EpisodeRows` for every list that can be long. The height of a row follows from its item alone: a row that loads something and grows sends a lazy list into endless layout.
- `EpisodeRows(shows, hasFullLines: true)` for rows of podcasts.
- `EpisodeRows(episodes) { EpisodeRow($0.row, variant: .list(isPlaying: false), open: { … }) { play } }`: long lists. Variants: `.list`, `.next`, `.queue`, `.pick(isChosen:)`.
- `EpisodeRowData(title:cover:date:progress:download:)`: `progress` is `.fresh(duration?)`, `.left(seconds)`, `.finished`; `download` is a `DownloadState`.
- `DownloadState`: `.none`, `.downloaded`, `.loading(share)`, `.partial(share)`, `.waitingForNetwork(share)`, `.waitingForWiFi(share)`; the table of spec section 9.
- `ReorderableRows(queue) { from, to in … } row: { EpisodeRow($0.row, variant: .queue, …) }`: `to` is the final index. The screen changes **its own copy at once**, `queue.insert(queue.remove(at: from), at: to)`, and saves after that; a list that changes only when the database answers makes the row jump back and forth.
- `ShowRow(name:subtitle:cover:) { … }`; `ShowHeader(name:about:cover:isSubscribed:) { toggle }`; `EpisodeHeader(title:show:cover:date:duration:) { openShow }`; `Cover(art, side: 57)`: `CoverArt(image, url:)` comes from the app. Held, a cover opens over the whole screen: `CoverViewer(full:)` in `.environment(\.coverViewer, …)`, once above `Shell`; nothing to do for a new component.
- A book: `BookHeader(title:author:facts:cover:)`, `BookProgress("Часть 4 из 34", left:share:)` (follows the sound: a view of its own), `PartRow(4, of: 34, title:duration:mark:)` in
  `EpisodeRows(…, hasFullLines: true)`: hundreds of them, with `.heard`, `.place`, `.sounding`. `EpisodeRowData(…, label: "Часть 5")` stands where an episode has its date.
- `SortLine("134 книги", order: "По названию") { choose }` below a `Field`; `InfoRow("Пользователь", name)` in a `Card`: only read.
- `ChapterRows([ChapterItem(start:title:)], current: index, shown: index) { index in … }`: brings its own `Rows`, all names begin at one line; `shown` is scrolled to and blinks twice; `HistoryRow(date:from:to:) { … }`; `LoadedRangeRow(from:to:)`.
- «Хранилище»: `UsageBlock(Format.size(…), of: "из 5 ГБ", share: 0.4)`; `StepSlider("Лимит кэша", steps: […], place: 1) { step in … }` tells when the finger leaves it and goes back if `place` did not follow,
  `place: 2.25, own: "20 ГБ"`: a value between the steps; `OrderRow(1, "Прослушанные", subtitle:)` in a `Card`: an order that is only read;
  `StoredShowRow(name:size:cover:) { … }`; `EpisodeRow(…, variant: .storage(size:))` with «Управление выпуском».
- `EqualizerSliders([60, 150, …], gains: […]) { gains in … } ended: { save }` in a `Card`: tells all gains while the finger moves, in whole decibels, and shows only what it is given, so the screen keeps its own copy.
  The sliders stand upright and take the finger from the page; at accessibility sizes they lie one below the other.
- `SofteningMeter("Приглушает сейчас", value: Format.decibels(-6), share: 6 / 16)` in the `Card` of «Деэссер», below its choice: how far it turns down now; `value: nil` while nothing plays. A view of its own polls it.
- `Shelf("Недавние", items, emptyText:) { open } row: { ShelfRow(data, show:, place:, isPlaying:) { open } play: { … } }`: a title that opens the list, two rows; `ShelfRows(items)` for the whole list;
  `ShelfCard("Audiobookshelf") { Card { … } } beside: { TextButton("Сервер", isSmall: true) { … } }`: what is no list of episodes, between the shelves; `ShelfLinks { ShelfLink("Загруженные", .download) { … } }` below the shelves.
- `MonthCalendar(selected:today:releases:calendar:select:move:)`: days are starts of days; `DayReleases(covers:count:)`; `MonthGrid.day(_:movedBy:…)` for another month.
- `Filters { FilterButton("Жанр", value, .genre) { … } }`; `Notice("Один из каталогов недоступен", button: "Повторить") { … }` above a list that is not whole.
- `Row(…, isOn: true)`: in the accent color, for «Не сохранять». `EpisodeRowData(…, isSaved:hasTranscript:isQueued:work:)`: the marks before the date and the line under the title. `ShowRow(…, rank: 1)`: the most popular; `ShowRow(name:latest:cover:)`: one that is followed, with its latest episode.
- `.heldMenu(EpisodeMenu(…))` on a row: the menu of the system when it is held, a view of `MenuButton("В очередь", .queue) { … }` and `SubMenu("Автозагрузка", .download) { … }`. It is `Equatable` and carries plain values: an open menu blinks when it is made anew. A `.task` in it never runs.
- A modifier with work (`.task`) goes on one view that is always there, never on a `Group`, a `PageSection` or rows: it would run for each child, or not at all without any.
- Failure over rows that stay: `FailureState` **above the first row**, before `Rows` or `EpisodeRows`. `LoadingState` only on the first load, never together with rows.
- `EmptyState("Что послушаем?", text:mood:) { buttons }`; `LoadingState(height:)`; `FailureState("Не удалось загрузить подкаст") { retry }`; `Note(…)`; `Prose(attributed)`.
- `DownloadStatus(state, size: Format.size(bytes: n), whole: "Часть загружена")`: the state in words.

## Buttons and pictures
- `ActionButton("Слушать", icon: .play, kind: .primary, isWide: true) { … }` (`.soft`, `.plain`, `.danger`); `ButtonPair { … }`; `MainAction { play } beside: { queue }`: the button that starts an episode and the round one, never a plain `HStack`; `RoundButton(.queue, "В очередь", isOn:, isAccent:) { … }` (`isAccent: true` beside the main button of an episode); `TextButton("Добавить", icon: .plus) { … }`.
- `Icon(.moon, size: 22)`; `CatView(.listening)`.

## Player
- `PlayerPage { top } note: { … } controls: { … } more: { … } actions: { … }`: root of the player's stack; keeps the buttons on the first screen, its bar is always there. `SleepTimerLine` belongs to `more`, not to `controls`.
- `PlayerHeader(title:show:cover:date:duration:openShow:openEpisode:)`, or `details: { Note(…) }` for the date and the length; `ChapterLine(title, kind: .parts, previous:next:open:)`: `nil` hides an arrow; without chapters leave the line out.
- `Timeline(TimelineData(…)) { seek to } returnToFlag: { … }`: shares 0...1; `levels` has `Timeline.barCount` values; the time and `chapterNames` stand over the finger while it drags; a finger that rests for a second zooms the track in, the flag holds it; `TimelineData(…, rate:)` other than 1 adds the real time left below. **Only a view of its own may read the position**, or the whole player redraws four times a second.
- `TransportRow(isPlaying:rate:output:speedOffer:openSpeed:back:toggle:forward:)`: the audio device opens the list of the system by itself. `speedOffer: SpeedOffer(show:rate:pitch:) { remember } decline: { … } dismiss: { … }` stands above the row with a tail to the speed, «Запомнить» and «Больше не спрашивать»; it goes after ten seconds by itself (`dismiss`, no answer), not for VoiceOver.
- `ToolsRow(transcript:timeLeft:openTimer:openChapters:)`: `transcript` is a `TranscriptTool(state) { … }`; `openChapters: nil` without chapters; `SleepTimerLine(timeLeft:) { extend }`. Both read a clock: give them their own view too.
- `SpeedWheel(rate: $rate)` in `Sheet("Скорость")`, then `SavedSpeedLine(show:) { forget }` when the podcast keeps its own, then `PitchSlider(semitones:) { new in … } ended: { keep }` (−3…+3 in halves, «0» resets it; the screen keeps its own copy); `LoadedBar(data)` in `Sheet("Загрузка")`.

## Transcript
- `ReaderPage("Расшифровка", subtitle:) { search } content: { covered in … } dock: { ReaderDock(…) }`: the page with its own player; the app gives `Shell` `hidesDock: true` for it. `MatchRow(index:count:previous:next:)` below the field.
- `TranscriptText(phrases, chapters:currentChapter:voiceNames:marks:isFollowing:target:bottomInset:actions:)`: a `UICollectionView` in the layout of ChatLayout, a cell for each phrase and one for the name of each chapter, held at the top while its phrases go by
  (the layout pins it); the chapter that sounds has the waves. Rows are not phrases: `TranscriptRows`. New phrases are inserted at the end while it scrolls. Heights are guessed and
  told by the cell before it is seen. Words are selected inside one phrase; more phrases are picked with «Выделить фразы» in the menu. Never decide in it which touches the scrolling gets: a filter that asked `isDragging` once froze it for good.
- `ReaderDock(data, isPlaying:note:follow:…)`: reads the position, so a view of its own. `TranscriptStatus("Распознаём речь · 40%", share: 0.4)`: the work in words with a bar.
- A toast with a button: `Shell(toastAction: ToastAction("Открыть", icon: .notes) { … })`.

## First launch
- `WelcomePage(steps: [1, 0.5, 0], place:back:skip:) { … } actions: { ActionButton(…, isWide: true) { … } }`: a page in place of `Shell`; how much of each step is done, the buttons at the bottom. `.toasts($toast)` around the pages.
- `WelcomeGreeting(name:title:text:) { Promises([…]); PromiseLink("Код открыт:", address:, url:) }` with `place: .bottom`; `WelcomeTitle("С чего начнём?", text:)` on the others.
- `WelcomeSlides([WelcomeSlide(.sound, title:, text:)], episode:, selection: $slide, isLive:) { scene in … } below: { scene in ActionButton(…) }` with `place: .fills`; `episode: nil` while it is looked for. With `isLive` the components of the player that the app gives stand on the same paper (`PlayerCard(scene, title:) { … }`) in place of the script of `.sound`. Each has a `PlayerShow(.sound, episode:, isRunning:)`: `Timeline`, `TransportRow`, `SpeedWheel`, `PitchSlider`, `TranscriptText`
  as in the player, moved by a script over an episode of the listener or `PlayerShow.Episode.invented`; the transcript is always an invented one and says so. `showHand` is a finger on the `Timeline`, `isShow` keeps ticks and VoiceOver away. A change in one of these components is seen there too: look at `-gallery shows`.
- `HintRow("Overcast", value: "OPML", hint:)` in a `Card`; `PickShowRow(name:subtitle:cover:rank:isChosen:isLit:) { toggle }` in `EpisodeRows(…, hasFullLines: true)`; `CoverGrid(covers)`; `DoneRow("Подкасты", "23")` in `Rows`; `Hint(.globe, "Сейчас нет сети", text:)`.

## Texts
`Format`: `clock` 33:18, `clockLeft` −2:12:09, `duration` 2 ч 45 мин, `spent` 15 мин, `left` осталось …, `spoken` 33 минуты 18 секунд, `size(bytes:)` 2,09 ГБ, `percent`, `rate` 1,5×, `gain` +3, `decibels` +3 дБ, `frequency` 2,5 кГц, `when` Сегодня, 9:26, `date`, `shortDate`, `plural(5, "выпуск", "выпуска", "выпусков", english: "episode")`, `smallSize(bytes:)` 12 КБ. Russian or English, as the app is shown.
