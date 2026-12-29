import Foundation
import Testing
@testable import AudioCore

@Suite struct DownloadRouteTests {
  private let source = URL(string: "https://feed.example.com/a.mp3")!
  private let final = URL(string: "https://cdn.example.com/a.mp3")!

  private func known() -> DownloadRoute {
    var route = DownloadRoute()
    route.accepted(from: final, source: source)
    return route
  }

  @Test func theFinalURLGoesFirstOnceKnown() {
    #expect(DownloadRoute().next == .source)
    #expect(known().next == .final)
  }

  @Test func theFinalURLOfAnEarlierRunIsLikeOneOfThisRun() {
    #expect(DownloadRoute(finalURL: final) == known())
    #expect(DownloadRoute(finalURL: nil) == DownloadRoute())
  }

  @Test func theyTakeTurnsUntilAHeadIsAccepted() {
    var route = known()
    for _ in 0..<5 {
      route.gaveNothing(.final)
      #expect(route.next == .source)
      route.gaveNothing(.source)
      #expect(route.next == .final)
    }
    route.gaveNothing(.final, refused: true)
    #expect(route.next == .source, "a refusal is no end either")
    let node = URL(string: "https://node.example.com/a.mp3")!
    route.accepted(from: node, source: source)
    #expect(route.next == .final && route.finalURL == node)
  }

  @Test func requestsThatFailTogetherGiveTheTurnOnce() {
    var route = known()
    for _ in 0..<4 { route.gaveNothing(.final) }
    #expect(route.next == .source)
  }

  @Test func aSourceThatAnswersItselfIsTheOnlyURL() {
    var route = known()
    route.accepted(from: source, source: source)
    #expect(route.next == .source && route.finalURL == nil)
    route.gaveNothing(.source)
    #expect(route.next == .source)
    let answer1 = route.believesChange(from: .source)
    #expect(answer1)
  }

  @Test func theFinalURLIsBelievedAtOnce() {
    var route = known()
    let answer2 = route.believesChange(from: .final)
    #expect(answer2)
  }

  @Test func theSourceIsNotBelievedBeforeTheFinalURLWasAsked() {
    var route = known()
    route.gaveNothing(.final)
    route.gaveNothing(.final, refused: true)
    let answer3 = route.believesChange(from: .source)
    #expect(!answer3, "what it said before the question does not count")
    #expect(route.next == .final)
    let answer4 = route.believesChange(from: .source)
    #expect(!answer4)
  }

  @Test func oneRefusalOrTwoSilencesAreEnough() {
    var refused = known()
    let answer5 = refused.believesChange(from: .source)
    #expect(!answer5)
    refused.gaveNothing(.final, refused: true)
    #expect(refused.next == .source)
    let answer6 = refused.believesChange(from: .source)
    #expect(answer6)

    var silent = known()
    let answer7 = silent.believesChange(from: .source)
    #expect(!answer7)
    silent.gaveNothing(.final)
    let answer8 = silent.believesChange(from: .source)
    #expect(!answer8)
    silent.gaveNothing(.final)
    let answer9 = silent.believesChange(from: .source)
    #expect(answer9)
  }

  @Test func anOutageOfBothSaysNothingAboutTheFinalURL() {
    var route = known()
    for _ in 0..<5 {
      let answer10 = route.believesChange(from: .source)
      #expect(!answer10)
      route.gaveNothing(.final)
      route.gaveNothing(.source)
      route.gaveNothing(.final)
    }
  }

  @Test func anotherNetworkOrAnAcceptedHeadAsksAnew() {
    var route = known()
    _ = route.believesChange(from: .source)
    route.gaveNothing(.final, refused: true)
    route.networkChanged()
    let answer11 = route.believesChange(from: .source)
    #expect(!answer11)
    route.gaveNothing(.final, refused: true)
    route.accepted(from: final, source: source)
    let answer12 = route.believesChange(from: .source)
    #expect(!answer12)
  }
}
