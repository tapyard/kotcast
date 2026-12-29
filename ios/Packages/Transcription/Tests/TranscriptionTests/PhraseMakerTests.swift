import Testing

@testable import Transcription

struct PhraseMakerTests {
  private func phrases(_ parts: [(Double, Double, String)], at base: Double = 0) -> [String] {
    PhraseMaker.phrases(parts.map { HeardText(start: $0.0, end: $0.1, text: $0.2) }, at: base).map(\.text)
  }

  @Test func joinsPartsOfASentence() {
    let all = PhraseMaker.phrases(
      [
        HeardText(start: 0, end: 1, text: "И я с этим ощущением борюсь"), HeardText(start: 1, end: 3, text: "только тем, что я замеряю всё подряд."),
        HeardText(start: 3.2, end: 4, text: "Ну, вот"),
      ], at: 100)
    #expect(all.map(\.text) == ["И я с этим ощущением борюсь только тем, что я замеряю всё подряд.", "Ну, вот"])
    #expect(all[0].start == 100 && all[0].end == 103 && all[1].start == 103.2)
    #expect(all.map(\.number) == [0, 1])
  }

  @Test func aPauseAndALimitEndAPhrase() {
    #expect(phrases([(0, 1, "Раз"), (3, 4, "два")]) == ["Раз", "два"])
    let long = String(repeating: "слово ", count: 30)
    #expect(phrases([(0, 1, long), (1, 2, long + "да")]).count == 2)
  }

  @Test func dropsWhatWhisperInvents() {
    #expect(phrases([(0, 1, "Субтитры сделал DimaTorzok"), (1, 2, "Продолжение следует..."), (2, 3, "♪♪"), (3, 4, "Привет")]) == ["Привет"])
    #expect(phrases([(0, 1, "Да."), (1, 2, "Да."), (2, 3, "Да.")]) == ["Да."])
    #expect(!PhraseMaker.isInvented("Продолжение следует из первой части"))
  }

  @Test func cutsWhereItIsQuiet() {
    var sound = [Float](repeating: 0.2, count: 40 * SpeechAudio.rate)
    for index in 25 * SpeechAudio.rate..<Int(25.5 * Double(SpeechAudio.rate)) { sound[index] = 0 }
    let cut = Double(SpeechCutter.cut(sound)) / Double(SpeechAudio.rate)
    #expect(cut > 25 && cut < 25.5)
    #expect(SpeechCutter.cut([Float](repeating: 0.2, count: 100)) == 100)
    #expect(SpeechCutter.isSilent([Float](repeating: 0, count: 16_000)) && !SpeechCutter.isSilent(sound))
  }

  @Test func choosesTheModelByTheChipAndTheRoom() {
    let new = SpeechModel.fitting(machine: "iPhone14,5")
    #expect(new.map(\.id) == [SpeechModel.large, SpeechModel.small, SpeechModel.base])
    #expect(SpeechModel.choose(from: new, free: 60_000_000_000).id == SpeechModel.large)
    #expect(SpeechModel.choose(from: new, free: 2_400_000_000).id == SpeechModel.small)
    #expect(SpeechModel.choose(from: new, free: 1_400_000_000).id == SpeechModel.small)
    #expect(SpeechModel.choose(from: new, free: 1_200_000_000).id == SpeechModel.base)
    #expect(SpeechModel.fitting(machine: "iPhone12,1").map(\.id) == [SpeechModel.base])
    #expect(SpeechModel.fitting(machine: "arm64").map(\.id) == [SpeechModel.base])
    #expect(SpeechModel.all.allSatisfy { !$0.files.isEmpty })
  }
}
