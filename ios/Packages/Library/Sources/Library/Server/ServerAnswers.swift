import AudioCore
import Foundation

/// What Audiobookshelf answers, only what is needed here. Every field may be missing: the server grew over years.
enum ServerAnswer {
  struct Status: Decodable {
    var app: String?
    var serverVersion: String?
    var isInit: Bool?
    /// Old servers do not say their name.
    var isAudiobookshelf: Bool { app == "audiobookshelf" || app == nil && isInit != nil }
  }

  /// Of `/login` and `/auth/refresh`.
  struct Login: Decodable {
    struct User: Decodable {
      var username: String?
      /// Does not run out. Before 2.26 the only one.
      var token: String?
      var accessToken: String?
      var refreshToken: String?
    }
    var user: User
  }

  struct Refusal: Decodable { var error: String }

  struct Libraries: Decodable {
    struct Library: Decodable {
      var id: String
      var name: String
      var mediaType: String
    }
    var libraries: Several<Library>
  }

  struct Items: Decodable { var results: Several<Item> }

  struct Item: Decodable {
    var id: String
    var libraryId: String?
    var relPath: String?
    var mediaType: String
    var isMissing: Bool?
    var isInvalid: Bool?
    var addedAt: Double?
    var updatedAt: Double?
    var size: Double?
    var media: Media
  }

  struct Media: Decodable {
    var metadata: Metadata
    var coverPath: String?
    var duration: Double?
    var size: Double?
    var numTracks: Int?
    var numEpisodes: Int?
    var audioFiles: Several<AudioFile>?
    var chapters: Several<Chapter>?
    var episodes: Several<Episode>?
  }

  struct Metadata: Decodable {
    var title: String?
    /// Of a book.
    var authorName: String?
    var narratorName: String?
    var seriesName: String?
    var publishedYear: Text?
    /// Of a podcast.
    var author: String?
    var description: String?
  }

  struct AudioFile: Decodable {
    struct Metadata: Decodable {
      var filename: String?
      var relPath: String?
      var size: Double?
    }
    struct Tags: Decodable { var tagTitle: String? }
    var ino: Text
    var metadata: Metadata?
    var duration: Double?
    var mimeType: String?
    var metaTags: Tags?
    var exclude: Bool?
  }

  struct Chapter: Decodable {
    var start: Double
    var title: String?
  }

  struct Episode: Decodable {
    var id: String
    var title: String?
    var description: String?
    var publishedAt: Double?
    var duration: Double?
    var size: Double?
    var chapters: Several<Chapter>?
    var audioFile: AudioFile?
  }

  struct Me: Decodable {
    struct Progress: Decodable {
      var libraryItemId: String?
      var episodeId: String?
      var currentTime: Double?
      var duration: Double?
      var isFinished: Bool?
      var hideFromContinueListening: Bool?
      var lastUpdate: Double?
    }
    var mediaProgress: Several<Progress>
  }

  struct Sessions: Decodable {
    struct Result: Decodable {
      var id: String
      var success: Bool
    }
    var results: Several<Result>
  }

  /// A list without those that cannot be read: one odd book must not take the others away.
  struct Several<Element: Decodable>: Decodable {
    private struct Maybe: Decodable {
      var value: Element?
      init(from decoder: any Decoder) throws { value = try? Element(from: decoder) }
    }
    var all: [Element]
    init(from decoder: any Decoder) throws { all = try [Maybe](from: decoder).compactMap(\.value) }
  }

  /// A text that some servers give as a number.
  struct Text: Decodable {
    var value: String
    init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()
      value = try (try? container.decode(String.self)) ?? String(container.decode(Int64.self))
    }
  }
}

// MARK: - As the library knows it

extension ServerAnswer.Item {
  /// It can be listened to: not an e-book, and its files are there.
  var isAudible: Bool { isMissing != true && isInvalid != true && kind != nil && (kind == .podcasts || count > 0) }

  private var kind: ServerLibrary.Kind? { ServerLibrary.Kind(mediaType) }
  private var files: [ServerAnswer.AudioFile] { media.audioFiles?.all.filter { $0.exclude != true } ?? [] }
  private var count: Int {
    kind == .podcasts ? media.numEpisodes ?? media.episodes?.all.count ?? 0 : media.numTracks ?? files.count
  }

  /// `nil`: neither a book nor a podcast.
  func item(in library: String? = nil) -> ServerItem? {
    guard let kind else { return nil }
    let title = [media.metadata.title?.asName, relPath?.fileTitle.asName].compactMap(\.self).first { !$0.isEmpty }
    var item = ServerItem(id: id, libraryID: libraryId ?? library ?? "", kind: kind, title: title ?? id)
    item.author = media.metadata.authorName?.asNames ?? media.metadata.author?.asName ?? ""
    item.narrator = media.metadata.narratorName?.asNames.nonEmpty
    item.series = media.metadata.seriesName?.asNames.nonEmpty
    item.addedAt = addedAt.map(Date.init(milliseconds:))
    item.updatedAt = updatedAt.map(Date.init(milliseconds:))
    item.duration = kind == .books ? media.duration : nil
    item.count = count
    item.bytes = (media.size ?? size).flatMap(Int64.init(exactly:))
    item.hasCover = media.coverPath?.isEmpty == false
    return item
  }

  var book: ServerBook? {
    guard kind == .books, let item = item() else { return nil }
    let (files, chapters) = (files, media.chapters?.all.asChapters ?? [])
    let starts = files.reduce(into: [0.0]) { $0.append($0.last! + ($1.duration ?? 0)) }
    // Only where the chapters are the files: the first one of many in a file is a wrong name for all of it.
    let areFiles = chapters.count == files.count && zip(chapters, starts).allSatisfy { abs($0.start - $1) < 1 }
    // Many books have their own title in the tags of every file.
    let haveTitles = files.count == 1 || Set(files.map(\.tagTitle)).count > 1
    let parts = files.enumerated().map { index, file in
      ServerBook.Part(
        path: file.path, file: file.ino.value,
        title: areFiles ? chapters[index].title : (haveTitles ? file.tagTitle : nil) ?? file.name ?? Self.partTitle(index + 1),
        duration: file.duration ?? 0, bytes: file.metadata?.size.flatMap(Int64.init(exactly:)), mimeType: file.mimeType)
    }
    return ServerBook(item: item, summary: summary, year: media.metadata.publishedYear?.value.nonEmpty, parts: parts, chapters: chapters)
  }

  var podcast: ServerPodcast? {
    guard kind == .podcasts, let item = item() else { return nil }
    let episodes = media.episodes?.all.enumerated().compactMap { index, episode -> ServerPodcast.Episode? in
      guard let file = episode.audioFile else { return nil }
      let title = episode.title?.asName.nonEmpty ?? file.tagTitle ?? file.name ?? InterfaceLanguage.text("Выпуск \(index + 1)", "Episode \(index + 1)")
      var result = ServerPodcast.Episode(id: episode.id, file: file.ino.value, title: title)
      result.publishedAt = episode.publishedAt.map(Date.init(milliseconds:))
      result.duration = episode.duration ?? file.duration
      result.bytes = (episode.size ?? file.metadata?.size).flatMap(Int64.init(exactly:))
      result.mimeType = file.mimeType
      result.notes = episode.description?.repairedCyrillic ?? ""
      result.chapters = episode.chapters?.all.asChapters ?? []
      return result
    }
    return ServerPodcast(item: item, summary: summary, episodes: episodes ?? [])
  }

  private static func partTitle(_ number: Int) -> String { InterfaceLanguage.text("Часть \(number)", "Part \(number)") }
  private var summary: String { media.metadata.description.map { NotesText.plain($0).repairedCyrillic } ?? "" }
}

extension ServerAnswer.AudioFile {
  /// `ino` where the server names no file: it changes when the file is replaced.
  fileprivate var path: String { metadata?.relPath?.nonEmpty ?? metadata?.filename?.nonEmpty ?? ino.value }

  fileprivate var tagTitle: String? { metaTags?.tagTitle?.asName.nonEmpty }
  fileprivate var name: String? { (metadata?.filename ?? metadata?.relPath)?.fileTitle.asName.nonEmpty }
}

extension [ServerAnswer.Chapter] {
  fileprivate var asChapters: [Chapter] {
    enumerated().map { index, chapter in
      Chapter(
        start: chapter.start, title: chapter.title?.asName.nonEmpty ?? InterfaceLanguage.text("Глава \(index + 1)", "Chapter \(index + 1)"))
    }
  }
}

extension ServerAnswer.Me.Progress {
  /// `nil`: of an e-book, or of nothing.
  var place: ServerPlace? {
    let (position, duration, isFinished) = (currentTime ?? 0, duration ?? 0, isFinished ?? false)
    guard let item = libraryItemId, let lastUpdate, position > 0 || duration > 0 || isFinished else { return nil }
    return ServerPlace(
      item: item, episode: episodeId?.nonEmpty, position: position, duration: duration, isFinished: isFinished,
      isHidden: hideFromContinueListening ?? false, updatedAt: Date(milliseconds: lastUpdate))
  }
}

extension ServerLibrary.Kind {
  init?(_ mediaType: String) {
    switch mediaType {
    case "book": self = .books
    case "podcast": self = .podcasts
    default: return nil
    }
  }
}

extension Date {
  init(milliseconds: Double) { self.init(timeIntervalSince1970: milliseconds / 1000) }
  var milliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}

extension String {
  var nonEmpty: String? { isEmpty ? nil : self }

  /// Several in one text. Each may have come from another tag.
  fileprivate var asNames: String { components(separatedBy: ", ").map(\.asName).filter { !$0.isEmpty }.joined(separator: ", ") }

  /// The last part of a path without the extension.
  fileprivate var fileTitle: String {
    let name = String(split(separator: "/").last ?? "")
    guard let dot = name.lastIndex(of: "."), dot > name.startIndex, name[dot...].count <= 5, !name[dot...].contains(" ") else { return name }
    return String(name[..<dot])
  }
}
