import Foundation
import Synchronization

/// «Журнал»: the log in a file, for the one who is to find out what went wrong. Off until the listener switches it on.
///
/// Every line is with the system before the next one: iOS may end the app at any moment in the background, and what came just before that
/// is what matters. Two files of at most `most` bytes, so that it never fills the phone.
public final class Journal: Sendable {
  public static let shared = Journal()
  static let most = 4_000_000

  private struct State {
    var folder: URL?
    var file: FileHandle?
    var size = 0
  }

  private let most: Int
  private let state = Mutex(State())

  init(most: Int = Journal.most) { self.most = most }

  public var isOn: Bool { state.withLock { $0.file != nil } }

  /// Goes on in the file that is there.
  public func open(_ folder: URL) {
    state.withLock { state in
      guard state.file == nil else { return }
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      state.folder = folder
      Self.begin(&state)
    }
  }

  public func close() {
    state.withLock { state in
      try? state.file?.close()
      state.file = nil
    }
  }

  private static func begin(_ state: inout State) {
    guard let file = state.folder.map(current) else { return }
    if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
    state.file = try? FileHandle(forWritingTo: file)
    state.size = Int((try? state.file?.seekToEnd()) ?? 0)
  }

  private static func current(_ folder: URL) -> URL { folder.appending(path: "journal.txt") }
  private static func older(_ folder: URL) -> URL { folder.appending(path: "journal-old.txt") }

  /// What is there of it, the older first.
  public static func files(in folder: URL) -> [URL] {
    [older(folder), current(folder)].filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  public static func size(in folder: URL) -> Int64 {
    files(in: folder).reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
  }

  /// It goes on from nothing if it is on.
  public func clear(_ folder: URL) {
    state.withLock { state in
      let wasOn = state.file != nil
      try? state.file?.close()
      state.file = nil
      for file in Self.files(in: folder) { try? FileManager.default.removeItem(at: file) }
      state.folder = folder
      if wasOn { Self.begin(&state) }
    }
  }

  public func write(_ text: String, _ category: String) {
    guard isOn else { return }
    let time = Date.now.formatted(Self.time)
    let line = Data("\(time) [\(category)] \(Self.withoutAddresses(text))\n".utf8)
    state.withLock { state in
      guard let file = state.file, let folder = state.folder else { return }
      try? file.write(contentsOf: line)
      state.size += line.count
      guard state.size > most else { return }
      try? file.close()
      try? FileManager.default.removeItem(at: Self.older(folder))
      try? FileManager.default.moveItem(at: Self.current(folder), to: Self.older(folder))
      Self.begin(&state)
    }
  }

  private static let time = Date.VerbatimFormatStyle(
    format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
    locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian))

  /// Errors of the system name the whole address, and that of a paid feed or its audio is a secret. The name of the server stays.
  static func withoutAddresses(_ text: String) -> String {
    text.replacing(/([a-zA-Z][a-zA-Z0-9+.\-]*:\/\/)([^\/\s?#"'<>)\]},]*)([^\s"'<>)\]},]*)/) { match in
      let host = match.output.2.split(separator: "@").last ?? ""
      return "\(match.output.1)\(host)\(match.output.3.isEmpty ? "" : "/…")"
    }
  }
}
