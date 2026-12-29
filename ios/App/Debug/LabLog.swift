#if DEBUG
  import Foundation

  /// `Documents/lab-<start>.log`, one line per event: `HH:mm:ss.SSS what`. Every line goes to the system at once (no buffer of
  /// ours), so that a kill of the app loses none.
  @MainActor final class LabLog {
    let url: URL
    /// The newest last, for the screen.
    private(set) var recent: [String] = []
    private let handle: FileHandle?
    private let time = DateFormatter()

    init() {
      time.locale = Locale(identifier: "en_US_POSIX")
      time.dateFormat = "yyyyMMdd-HHmmss"
      url = URL.documentsDirectory.appending(path: "lab-\(time.string(from: .now)).log")
      time.dateFormat = "HH:mm:ss.SSS"
      FileManager.default.createFile(atPath: url.path, contents: nil)
      handle = try? FileHandle(forWritingTo: url)
    }

    func write(_ line: String) {
      let stamped = "\(time.string(from: .now)) \(line)"
      try? handle?.write(contentsOf: Data((stamped + "\n").utf8))
      if !line.hasPrefix("tick"), !line.hasPrefix("1s") { recent = recent.suffix(7) + [stamped] }
    }
  }
#endif
