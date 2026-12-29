# The file `.kotcast`

Everything a listener has put into the app, in one open text file: «Настройки» → «Импорт и экспорт» → «Все данные». No audio, no proxy settings, no passwords.

UTF-8, JSON Lines: one JSON object on each line, lines end with `\n`. Times are seconds, dates ISO 8601 in UTC with milliseconds. Fields without a value are left out.
A reader ignores lines of a `type` and fields it does not know. Other programs may write the file too: required is only what is named so below.

1. The header, always the first line: `{"format":"kotcast","version":1,"createdAt":"2026-12-25T08:00:00.000Z"}`. A change that old readers would get wrong raises `version`.
2. `"type":"settings"`, at most one: `theme`, `appearance` (`light`, `dark`), `accent`, `rate`, `pitch` (of the voice, in semitones from -3 to 3, in halves; at the same speed), `equalizer` (`off`, `spokenWord`, `bassBooster`, `bassReducer`, `trebleBooster`, `trebleReducer`, `loudness`, `smallSpeakers`, `manual`), `equalizerGains` (the listener's own for `manual`: six numbers from -12 to 12, decibels at 60, 150, 400, 1000, 2500 and 8000 Hz), `deesser` (`off`, `light`, `medium`, `strong`), `skipBack`, `skipForward` (seconds of the buttons «назад» and «вперёд»: 10, 15, 30, 45 or 60; another number becomes the nearest of these), `endRule`, `usesMobileData`, `loadsNew`, `loadsNewOverMobileData`, `audioLimit` (`gb5`, any number of gigabytes from 1 to 2000, or `none`), `transcribesAll`, `transcribesOnCharger`, `showsCalendar`, `country`. The app takes them only into an empty library.
3. `"type":"show"`: required `feed` (the address the show was first found by) and `title`; `currentFeed`, `archiveFeed`, `addresses`, `author`, `summary`, `artwork`, `site`, `isSubscribed`,
   `endRule`, `autoDownload`, `rate` and `pitch` (its own speed and pitch of the voice, taken only where it has none yet), `declinesSpeed` (`true`: never offer it a speed of its own), `speechLanguage`, `transcribesNew`, `isLeftOutOfTranscripts`.
4. `"type":"episode"`, only episodes with something of the listener's: required `feed` (that of its show, whose line stands before), `guid`, `title`, `audio`; `byteCount`, `mimeType`, `publishedAt`,
   `duration`, `artwork`, `description` (HTML), `chapters` (`start`, `title`), `chaptersFile`, `isGone`, and:
   - `listening`: `position`, `isFinished`, `sessions` (`startedAt`, `from`, `to`), all required; `heard` (`from`, `to`), `flag`, `furthest`.
   - `queue`: its place, a number that only gives the order. `savedAt`.
   - `transcript`: `language`, `model`, `madeAt`, `phrases` (`start`, `end`, `text`, `voice`: 1, 2…), all but `voice` required; `duration`, `voices`: the names by number, `{"1":"Умпутун"}`.
   - `notes`: `text`, `start`, `end`, `createdAt` required; `comment`, `voices`.

An import only adds. Histories of one episode are joined, the place is that of the later listening; a transcript that is there stays; the same file a second time changes nothing.

## The other formats
- Subscriptions: OPML 2.0, out and in.
- History: CSV (RFC 4180, comma, UTF-8 with a mark), out and in. A row for each stretch of listening; the columns are in the first row. For a way in `feed_url`, `guid` and `audio_url` are required; `;` between the columns and `,` in numbers are read too.
- Transcripts: WebVTT with voices, a file for each episode; one transcript as text from the actions of its episode. Notes: Markdown. Only out.
