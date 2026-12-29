#if DEBUG
  import AudioCore
  import Foundation

  struct LabEpisode: Identifiable, Hashable {
    /// The value of `-lab`.
    let name: String
    let title: String
    let show: String
    let url: URL
    /// Of the whole file, for the check of the free space.
    let bytes: Int64
    /// Bytes `-speed` does not slow down: the ID3 tag and some seconds of sound, so that the start is as usual.
    let head: Int

    var id: String { name }
    var episodeID: EpisodeID { EpisodeID(hashing: url.absoluteString) }

    static let radiot = LabEpisode(
      name: "radiot", title: "Радио-Т 1043", show: "Радио-Т",
      url: URL(string: "https://cdn.radio-t.com/rt_podcast1043.mp3")!, bytes: 158_875_971, head: 200_000)
    // The enclosure of the episode in https://zavtracast.ru/feed/podcast; it redirects to the host that has the file.
    static let zavtra = LabEpisode(
      name: "zavtra", title: "Завтракаст 398", show: "Завтракаст",
      url: URL(string: "https://media.blubrry.com/zavtracast/zavtracast.ru/p/zavtracast398-cookie.mp3")!,
      bytes: 277_246_776, head: 1_200_000)
    static let all = [radiot, zavtra]
  }

  /// The launch arguments. `-name value` pairs and a few flags; anything unknown is ignored.
  struct LabArguments {
    struct Outages {
      var seed: UInt64
      var count: Int
      var lengths: ClosedRange<Double>
      /// The short form `-outages <sec>`: cut only once the lab is in the background.
      var waitsForBackground = false
    }

    var episode: LabEpisode?
    var at: Double?
    var volume: Float = 0.03
    var speed: Double?
    var outages: Outages?
    var series = false
    /// Each drawn length of `-outages` comes on top of what is on disk, so that every outage stops the player.
    var beyond = false
    var holeSeeks = 0
    var pauseAfterBackground: Double?
    var resumeOnActive = false
    var resume = false
    /// `-tls standard` or `always`: when TLS 1.3 is required, to compare: never, or for all. Else for suspected hosts.
    var tls: String?
    /// No `SoundProbe` on the player: as the app itself. Outages are then not judged by sound.
    var noProbe = false
    /// Tokens of the script: report the free space, or delete everything, then exit.
    var freeReport: String?
    var clean: String?

    init(_ arguments: [String] = CommandLine.arguments) {
      func value(_ name: String) -> String? {
        arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
      }
      episode = value("-lab").flatMap { name in LabEpisode.all.first { $0.name == name } }
      at = value("-at").flatMap(Double.init)
      if let volume = value("-volume").flatMap(Float.init) { self.volume = min(max(volume, 0), 1) }
      speed = value("-speed").flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil }
      if let parts = value("-outages")?.split(separator: ","), parts.count == 4,
        let seed = UInt64(parts[0]), let count = Int(parts[1]), let low = Double(parts[2]), let high = Double(parts[3]),
        low >= 0, low <= high
      {
        outages = Outages(seed: seed, count: count, lengths: low...high)
      }
      series = arguments.contains("-series")
      beyond = arguments.contains("-beyond")
      // `-outages 90`: one outage of so long on top of what is on disk, with the lab in the background.
      if let length = value("-outages").flatMap(Double.init), length > 0 {
        outages = Outages(seed: 1, count: 1, lengths: length...length, waitsForBackground: true)
        beyond = true
      }
      holeSeeks = value("-hole-seeks").flatMap(Int.init) ?? 0
      noProbe = arguments.contains("-no-probe")
      pauseAfterBackground = value("-pause-after-background").flatMap(Double.init)
      resumeOnActive = arguments.contains("-resume-on-active")
      resume = arguments.contains("-resume")
      tls = value("-tls")
      freeReport = value("-lab-free")
      clean = value("-lab-clean")
    }
  }
#endif
