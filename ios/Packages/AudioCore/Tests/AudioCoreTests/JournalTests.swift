import Foundation
import Testing

@testable import AudioCore

@Suite struct JournalTests {
  private let folder = URL.temporaryDirectory.appending(path: "Journal-\(UUID().uuidString)")

  private func text(_ name: String = "journal.txt") -> String { (try? String(contentsOf: folder.appending(path: name), encoding: .utf8)) ?? "" }

  @Test func aLineIsThereAtOnceAndAfterARestart() {
    let journal = Journal()
    journal.write("nobody asked", "app")
    journal.open(folder)
    journal.write("first", "app")
    // As after a kill: nothing was closed.
    #expect(text().hasSuffix(" [app] first\n") && text().split(separator: "\n").count == 1)
    let next = Journal()
    next.open(folder)
    next.write("second", "player")
    #expect(text().split(separator: "\n").count == 2)
    next.close()
    next.write("off", "player")
    #expect(!next.isOn && text().split(separator: "\n").count == 2)
  }

  @Test func itNeverGrowsOverItsRoom() {
    let journal = Journal(most: 2_000)
    journal.open(folder)
    for number in 0..<500 { journal.write("line \(number)", "app") }
    #expect(Journal.size(in: folder) < 5_000 && Journal.files(in: folder).count == 2)
    #expect((text("journal-old.txt") + text()).hasSuffix("line 499\n"))
    journal.clear(folder)
    #expect(Journal.size(in: folder) == 0)
    journal.write("again", "app")
    #expect(text().hasSuffix("again\n"))
  }

  /// The address of a paid feed is a secret of the listener.
  @Test(arguments: [
    ("NSErrorFailingURLStringKey=https://www.patreon.com/rss/a?auth=SECRET, code 1", "NSErrorFailingURLStringKey=https://www.patreon.com/…, code 1"),
    ("<https://api.boosty.to/v1/blog/a/rss/feed/SECRET>", "<https://api.boosty.to/…>"), ("https://user:SECRET@proxy.example.com:8080", "https://proxy.example.com:8080"),
    ("host cdn.radio-t.com, 12 bytes", "host cdn.radio-t.com, 12 bytes"), ("file:///var/mobile/x.mp3 is gone", "file:///… is gone"),
  ]) func addressesAreCut(line: String, kept: String) {
    #expect(Journal.withoutAddresses(line) == kept)
  }

  @Test func onlyWhatIsPublicIsWritten() {
    let (name, count, share) = ("Радио-Т", 3, 0.61803)
    let text: LogText = "\(name) and \(name, privacy: .public), \(count) of \(share), \(true)"
    #expect(text.open == "<private> and Радио-Т, 3 of 0.62, true")
  }
}
