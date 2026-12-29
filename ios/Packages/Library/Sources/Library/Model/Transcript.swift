import AudioCore
import Foundation

/// A piece of the text of an episode, a sentence or two: the unit that is highlighted, tapped and found.
public struct Phrase: Identifiable, Equatable, Sendable {
  /// Its place in the transcript: 0, 1, 2… without holes.
  public var number: Int
  public var start: TimeInterval
  public var end: TimeInterval
  public var text: String
  /// 1, 2…: «Голос 1»; `nil` while the voices are not told apart.
  public var voice: Int?

  public var id: Int { number }

  public init(number: Int, start: TimeInterval, end: TimeInterval, text: String, voice: Int? = nil) {
    self.number = number
    self.start = start
    self.end = end
    self.text = text
    self.voice = voice
  }
}

/// How far the text of an episode is, without the text.
public struct TranscriptInfo: Identifiable, Equatable, Sendable {
  public enum State: Int, Codable, Sendable {
    /// The listener stopped it; what is ready stays.
    case paused
    /// To be done as soon as it can.
    case wanted
    /// The whole text is there.
    case complete
  }

  public var id: EpisodeID
  /// Of Whisper: «ru».
  public var language: String
  /// The name of the model.
  public var model: String
  public var state: State
  /// Everything before this second is in the text.
  public var doneUntil: TimeInterval
  /// Of the audio, as measured while reading it; `nil` before.
  public var duration: TimeInterval?
  /// Asked for by «Расшифровывать новые выпуски» and not by a press: only on the charger.
  public var isAutomatic: Bool
  /// Changes when the text is made anew.
  public var startedAt: Date
  /// The voices were looked for, with whatever result.
  public var hasVoicesDone = false

  public init(
    id: EpisodeID, language: String, model: String, state: State = .wanted, doneUntil: TimeInterval = 0,
    duration: TimeInterval? = nil, isAutomatic: Bool = false, startedAt: Date = .now
  ) {
    self.id = id
    self.language = language
    self.model = model
    self.state = state
    self.doneUntil = doneUntil
    self.duration = duration
    self.isAutomatic = isAutomatic
    self.startedAt = startedAt
  }
}

/// A row of «Хранилище» → «Расшифровки».
public struct TranscriptRow: Identifiable, Equatable, Sendable {
  public var id: EpisodeID { info.id }
  public var info: TranscriptInfo
  public var title: String
  public var showTitle: String
  /// Of the text.
  public var byteCount: Int64

  public init(info: TranscriptInfo, title: String, showTitle: String, byteCount: Int64) {
    self.info = info
    self.title = title
    self.showTitle = showTitle
    self.byteCount = byteCount
  }
}

/// A phrase that was found.
public struct PhraseHit: Identifiable, Equatable, Sendable {
  public struct ID: Hashable, Sendable {
    public var episode: EpisodeID
    public var number: Int
  }
  public var id: ID { ID(episode: episode.id, number: phrase.number) }
  public var episode: EpisodeRow
  public var phrase: Phrase
  /// The name the listener gave the voice.
  public var voiceName: String?
  /// What to mark in `phrase.text`, in order, in UTF-16.
  public var marks: [Range<Int>]

  public init(episode: EpisodeRow, phrase: Phrase, voiceName: String? = nil, marks: [Range<Int>]) {
    self.episode = episode
    self.phrase = phrase
    self.voiceName = voiceName
    self.marks = marks
  }
}

/// What a show is transcribed with.
public struct ShowSpeech: Equatable, Sendable {
  /// Of Whisper, chosen by the listener; `nil`: «Автоматически».
  public var language: String?
  /// `<language>` of the feed as Whisper calls it: «ru» for «ru-RU»; `nil` when the feed does not say.
  public var feedLanguage: String?
  /// By the texts of the feed.
  public var detectedLanguage: String?
  /// What an episode is transcribed in; `nil`: the listener has to say it.
  public var used: String? { language ?? automatic }
  /// What it is while the listener says nothing.
  public var automatic: String? { detectedLanguage ?? feedLanguage }
  /// «Расшифровывать новые выпуски»
  public var transcribesNew = false
  /// Of «Все загруженные выпуски» this show is not.
  public var isLeftOut = false

  /// Whether its episodes are transcribed by themselves. `all`: «Все загруженные выпуски» is on.
  public func goesByItself(all: Bool) -> Bool { !isLeftOut && (all || transcribesNew && used != nil) }

  public init() {}
}

/// What is transcribed without a press.
public struct AutomaticTranscripts: Equatable, Sendable {
  /// Without a transcript, also not a deleted one, in the order of the work.
  public var waiting: [EpisodeRow] = []
  /// Of the transcripts that were begun so those that still may go on.
  public var begun: Set<EpisodeID> = []

  public init() {}
}
