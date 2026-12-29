import Testing

@testable import Transcription

@Test func knowsRussian() {
  #expect(SpeechLanguage(code: "ru")?.title == "Русский")
}

/// The languages of the smaller models are those of the big one without Cantonese, which they hear as Chinese.
@Test func everyModelGetsALanguageItKnows() {
  #expect(SpeechLanguage.all.count == 100 && SpeechLanguage.all.contains { $0.code == "yue" })
  for model in SpeechModel.all {
    for language in SpeechLanguage.all {
      let isMissing = language.code == "yue" && model.id != SpeechModel.large
      #expect(model.word(for: language.code) == (isMissing ? "zh" : language.code))
    }
  }
}
