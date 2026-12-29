import Testing
import AudioCore

@Suite struct CoreTypesTests {
  @Test func episodeIDHashesToAFileName() {
    #expect(EpisodeID(hashing: "abc").rawValue == "ba7816bf8f01cfea414140de5dae2223")
    #expect(EpisodeID(rawValue: "as-given").rawValue == "as-given")
  }
}
