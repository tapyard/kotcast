import AudioCore
import Foundation

/// The file behind `podcast:chapters`.
public enum ChapterJSON {
  /// The chapters behind `Episode.chaptersURL`; empty when the file has none. Throws `BodyError` when it did not
  /// load, so that it can be asked again, and `CancellationError`.
  public static func load(_ url: URL, bodies: any BodyLoading) async throws -> [Chapter] {
    chapters(from: try await bodies.load(url, as: .chapters).data)
  }

  public static func chapters(from data: Data) -> [Chapter] {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let list = root["chapters"] as? [Any]
    else { return [] }
    var chapters: [Chapter] = []
    for case let entry as [String: Any] in list.prefix(1000) {
      // `toc: false` marks a picture or a link for a moment, not a chapter.
      guard entry["toc"] as? Bool != false else { continue }
      let start = (entry["startTime"] as? NSNumber)?.doubleValue ?? (entry["startTime"] as? String).flatMap(Double.init)
      guard let start, start >= 0, start.isFinite, let title = (entry["title"] as? String)?.trimmed, !title.isEmpty
      else { continue }
      chapters.append(Chapter(start: start, title: title))
    }
    return chapters.sorted { $0.start < $1.start }
  }
}
