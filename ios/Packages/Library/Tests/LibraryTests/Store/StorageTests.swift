import AudioCore
import Foundation
import Testing

@testable import Library

@Suite struct StorageTests {
  /// «Загрузить выпуски» after another start of the app, and what may be deleted by itself.
  @Test func manyAreWantedUntilTheyAreHereOrStopped() async throws {
    let test = try TestLibrary()
    let library = test.library
    try await library.merge(feed([item(1), item(2), item(3), item(4)]), from: mainURL)
    let (a, b, c, d) = (episodeID(1), episodeID(2), episodeID(3), episodeID(4))
    try await library.setFinished(c, true)
    try await library.markCleared([a], byHand: true)
    try await library.markMany([d, c, a])
    try await library.markMany([b, EpisodeID(rawValue: "unknown")])
    #expect(try await Library(directory: test.directory).manyWanted() == [d, c, a, b])
    #expect(try await library.clearedIDs() == [])
    var facts = try await library.audioFacts([a, b, c, d])
    #expect(facts.values.filter(\.isKept).count == 4)

    // Heard, it may go; one that was heard before stays.
    try await library.setFinished(d, true)
    facts = try await library.audioFacts([c, d])
    #expect(facts[c]?.isKept == true && facts[d]?.isKept == false)
    _ = try await library.finishedLongAgo(among: [c, d])
    #expect(try await library.finishedLongAgo(among: [c, d], now: .now + 2 * 86400) == [d])

    try await library.forgetMany([d, a, b], stored: [a])
    #expect(try await library.manyWanted() == [c])
    facts = try await library.audioFacts([a, b])
    #expect(facts[a]?.isKept == true && facts[b]?.isKept == false)
    try await library.markCleared([c, a], byHand: true)
    #expect(try await library.manyWanted() == [])
    #expect(try await library.audioFacts([a])[a]?.isKept == false)
  }

  private let base: TestLibrary
  private var library: Library { base.library }
  private let show: ShowID
  private let start = Date(timeIntervalSinceReferenceDate: 1000)

  init() async throws {
    base = try TestLibrary()
    show = try await base.library.merge(feed((1...6).map { item($0) }), from: mainURL)
    try await base.library.subscribe(show)
  }

  @Test func factsOfAutomaticWantedAndSavedOnes() async throws {
    let (a, b, c) = (episodeID(1), episodeID(2), episodeID(3))
    try await library.markAutomatic([a, b], at: start)
    try await library.markWanted(b, at: start + 5)
    try await library.setSaved(c, true)
    try await library.setFinished(c, true)
    let facts = try await library.audioFacts([a, b, c, EpisodeID(rawValue: "unknown")])
    #expect(facts[a] == AudioFacts(isAutomatic: true, lastUsed: start))
    #expect(facts[b] == AudioFacts(lastUsed: start))
    #expect(facts[c] == AudioFacts(isFinished: true, isSaved: true))
    #expect(facts.count == 4)
  }

  @Test func aFinishedEpisodeGoesAfterADay() async throws {
    let ids = Set([1, 2, 3].map { episodeID($0) })
    for number in 1...4 { try await library.setFinished(episodeID(number), true) }
    try await library.setSaved(episodeID(2), true)
    #expect(try await library.finishedLongAgo(among: ids, now: start) == [])
    // The mark is taken back for a while: its day begins anew.
    try await library.setFinished(episodeID(3), false)
    #expect(try await library.finishedLongAgo(among: ids, now: start + 1000) == [])
    try await library.setFinished(episodeID(3), true)
    #expect(try await library.finishedLongAgo(among: ids, now: start + 24 * 3600 - 1) == [])
    #expect(try await library.finishedLongAgo(among: ids, now: start + 24 * 3600) == [episodeID(1)])
  }

  @Test func clearedUntilItIsWantedAgain() async throws {
    try await library.markAutomatic([episodeID(1)])
    try await library.markCleared([episodeID(1), episodeID(2)], byHand: true)
    try await library.markCleared([episodeID(1), episodeID(3)], byHand: false)
    #expect(try await library.clearedIDs() == [episodeID(1), episodeID(2)])
    try await library.markAutomatic([episodeID(1)])
    try await library.markWanted(episodeID(2))
    #expect(try await library.clearedIDs() == [episodeID(1)])
  }

  /// «Загрузить» after another start of the app: until the load is stopped, the audio is gone, or the episode is heard.
  @Test func askedUntilStopped() async throws {
    let (a, b, c, d) = (episodeID(1), episodeID(2), episodeID(3), episodeID(4))
    try await library.markCleared([a], byHand: true)
    try await library.markAsked(a, at: start)
    try await library.markAsked(b, at: start + 1)
    try await library.markAsked(c, at: start + 2)
    try await library.markAsked(d, at: start + 3)
    try await library.markWanted(b)  // played: still asked
    #expect(try await Library(directory: base.directory).askedIDs() == [a, b, c, d])
    #expect(try await library.clearedIDs() == [])

    try await library.markCleared([a], byHand: true)
    try await library.markCleared([b], byHand: false)
    try await library.setFinished(c, true)
    try await library.forgetAsked(d)
    #expect(try await library.askedIDs() == [])
  }

  /// Begun by themselves: they go on, but not when played, stopped, heard, or their show is set to «Никогда».
  @Test func startedByThemselvesGoOn() async throws {
    let ids = (1...6).map { episodeID($0) }
    try await library.markAutomatic(ids)
    try await library.markWanted(ids[1])
    try await library.markCleared([ids[2]], byHand: true)
    try await library.setFinished(ids[3], true)
    #expect(try await library.startedByItself(among: Set(ids.prefix(5))) == [ids[4], ids[0]])
    #expect(try await library.startedByItself(among: []) == [])
    try await library.setAutoDownload(.always, for: show)
    #expect(try await library.startedByItself(among: [ids[0]]) == [ids[0]])
    try await library.setAutoDownload(.never, for: show)
    #expect(try await library.startedByItself(among: [ids[0]]) == [])
  }

  @Test func whatIsFollowedForThePicker() async throws {
    try await library.setAutoDownload(.always, for: show)
    #expect(await library.show(show).current?.autoDownload == .always)
    try await library.setDuration(100, for: episodeID(5))
    try await library.listening.save(ListeningState(position: 60, heard: [HeardRange(from: 0, to: 60)]), for: episodeID(5))
    try await library.setFinished(episodeID(4), true)
    try await library.markCleared([episodeID(6)], byHand: false)
    let followed = try #require(try await library.followedForAutoDownload(complete: [episodeID(1), episodeID(4)]).first)
    #expect(followed.rule == .always && followed.waiting == [episodeID(1)])
    #expect(followed.episodes.map(\.id) == (1...6).reversed().map { episodeID($0) })
    #expect(followed.episodes[0].isCleared && followed.episodes[1].heard == 0.6 && followed.episodes[2].isFinished)
  }

  @Test func theSettingsAreKept() async throws {
    #expect(try library.currentSettings().audioLimit == .gb5 && !(try library.currentSettings().loadsNewOverMobileData))
    try await library.updateSettings { ($0.audioLimit, $0.loadsNewOverMobileData) = (.none, true) }
    #expect(try library.currentSettings().audioLimit == .none && library.currentSettings().loadsNewOverMobileData)
  }

  @Test func theLimitCanBeAnySize() async throws {
    try await library.updateSettings { $0.audioLimit = .gigabytes(37) }
    #expect(try library.currentSettings().audioLimit.bytes == 37_000_000_000)
    #expect(AudioLimit(named: "gb37") == .gigabytes(37) && AudioLimit(named: "none") == AudioLimit.none)
    for name in ["gb0", "gb2001", "gb", "gb-3", "37", ""] { #expect(AudioLimit(named: name) == nil) }
    #expect(AudioLimit(named: nil) == nil)
  }

  /// Build 6 and older kept the number of the choice.
  @Test func anOldLimitIsRead() throws {
    let old = try JSONDecoder().decode([AudioLimit].self, from: Data("[0, 1, 2, 3]".utf8))
    #expect(old == [.gb5, .gb10, .gb15, .none])
    #expect(throws: DecodingError.self) { try JSONDecoder().decode([AudioLimit].self, from: Data("[4]".utf8)) }
    #expect(throws: DecodingError.self) { try JSONDecoder().decode([AudioLimit].self, from: Data("[-1]".utf8)) }
  }
}
