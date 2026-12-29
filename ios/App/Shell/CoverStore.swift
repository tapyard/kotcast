import AudioCore
import DesignSystem
import ImageIO
import Library
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum CoverSize: String {
  /// Up to 80 pt.
  case row
  /// The lock screen.
  case full

  fileprivate var pixels: Int { self == .row ? 240 : 1200 }
}

/// Covers by address: from memory, from disk, or loaded, once for each address. `image` answers at once and starts what is missing; the
/// view that asked is drawn again when the picture is there.
@MainActor @Observable final class CoverStore {
  @MainActor @Observable fileprivate final class Entry {
    var image: UIImage?
    var misses = 0
    @ObservationIgnored var isLoading = false
    @ObservationIgnored var failedAt: ContinuousClock.Instant?
    @ObservationIgnored var cost = 0
    /// Grows with every look at a cover: the smallest is the one that was not seen for the longest.
    @ObservationIgnored var seen = 0
  }

  private struct Key: Hashable {
    var url: URL
    var size: CoverSize
  }

  /// Of pictures in memory: some 250 of the rows.
  private static let most = 60 << 20

  /// `false`: only from disk. A start in the background asks the network for nothing.
  private var mayLoad = false
  /// Not an `NSCache`: the system empties that whenever the app leaves the screen, and every cover would blink on the way back.
  @ObservationIgnored private var entries: [Key: Entry] = [:]
  @ObservationIgnored private var cost = 0
  @ObservationIgnored private var looks = 0
  /// The same cover by another address.
  private var twins: [URL: URL] = [:]
  @ObservationIgnored private let files: CoverFiles

  init(folder: URL, bodies: any BodyLoading) {
    files = CoverFiles(folder: folder, bodies: bodies)
    _ = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.shrink(to: Self.most / 6) } }
  }

  /// The app is in front, or something plays. Views that miss a picture ask again.
  func allowLoading() { if !mayLoad { mayLoad = true } }

  /// A directory and the feed of a show name different addresses for its cover. The one that was seen in the search stands for the other
  /// until that has come.
  func show(_ known: URL?, insteadOf url: URL?) {
    if let known, let url, known != url, twins[url] != known { twins[url] = known }
  }

  func image(_ url: URL?) -> CoverArt? { uiImage(url, .row).map { CoverArt(Image(uiImage: $0), url: url) } }

  /// Until the picture is there, the best that is in memory: its other size, or its twin.
  func uiImage(_ url: URL?, _ size: CoverSize) -> UIImage? {
    guard let url else { return nil }
    if let image = picture(url, size) { return image }
    if size == .full, let small = entries[Key(url: url, size: .row)]?.image { return small }
    guard let twin = twins[url] else { return nil }
    return entries[Key(url: twin, size: size)]?.image ?? entries[Key(url: twin, size: .row)]?.image
  }

  private func picture(_ url: URL, _ size: CoverSize) -> UIImage? {
    let mayLoad = mayLoad
    let key = Key(url: url, size: size)
    let entry = entries[key] ?? Entry()
    looks += 1
    entry.seen = looks
    let image = entry.image
    _ = entry.misses
    if image == nil, !entry.isLoading, entry.failedAt.map({ .now - $0 > .seconds(60) }) ?? true {
      entry.isLoading = true
      entries[key] = entry
      Task {
        let loaded = await files.picture(url, size, mayLoad: mayLoad)
        entry.isLoading = false
        entry.failedAt = loaded == nil && mayLoad ? .now : nil
        guard let loaded else {
          // Allowed since: whoever asked again meanwhile was told that it is under way.
          if !mayLoad, self.mayLoad { entry.misses += 1 }
          return
        }
        entry.image = loaded
        entry.cost = Int(loaded.size.width * loaded.scale * loaded.size.height * loaded.scale) * 4
        cost += entry.cost
        shrink(to: Self.most)
      }
    }
    return image
  }

  /// Those not seen for the longest go first.
  private func shrink(to most: Int) {
    guard cost > most else { return }
    for (key, entry) in entries.filter({ $0.value.cost > 0 }).sorted(by: { $0.value.seen < $1.value.seen }) {
      entries[key] = nil
      cost -= entry.cost
      if cost <= most { return }
    }
  }
}

/// The files of the covers, in two sizes, outside the backup. Reads, scales and writes off the main thread.
private actor CoverFiles {
  /// Two for each cover.
  private static let most = 800

  private let folder: URL
  private let bodies: any BodyLoading
  private var loads: [URL: Task<Void, Never>] = [:]
  private var isReady = false

  init(folder: URL, bodies: any BodyLoading) {
    self.folder = folder
    self.bodies = bodies
  }

  /// `nil`: not on disk, and it could not be loaded now.
  func picture(_ url: URL, _ size: CoverSize, mayLoad: Bool) async -> UIImage? {
    prepare()
    if let image = read(url, size) { return image }
    guard mayLoad else { return nil }
    let load = loads[url] ?? Task { await self.load(url) }
    loads[url] = load
    await load.value
    loads[url] = nil
    return read(url, size)
  }

  /// Marks the file as used, once a day: the system does not keep the time of reading.
  private func read(_ url: URL, _ size: CoverSize) -> UIImage? {
    let file = file(url, size)
    guard let image = Self.read(file) else { return nil }
    let used = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    if used.map({ $0.timeIntervalSinceNow < -24 * 3600 }) ?? false {
      try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path)
    }
    return image
  }

  private func load(_ url: URL) async {
    guard let data = try? await bodies.load(url, as: .cover).data, CoverData.isComplete(data) else { return }
    for size in [CoverSize.full, .row] { Self.write(data, pixels: size.pixels, to: file(url, size)) }
  }

  private func file(_ url: URL, _ size: CoverSize) -> URL {
    folder.appending(path: "\(EpisodeID(hashing: url.absoluteString).rawValue)-\(size.rawValue).jpg")
  }

  /// Covers of search results come and go: the oldest files make room.
  private func prepare() {
    guard !isReady else { return }
    isReady = true
    let manager = FileManager.default
    try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
    var (folder, values) = (folder, URLResourceValues())
    values.isExcludedFromBackup = true
    try? folder.setResourceValues(values)
    let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    guard files.count > Self.most else { return }
    let used = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
    for (file, _) in used.sorted(by: { $0.1 < $1.1 }).prefix(files.count - Self.most / 2) { try? manager.removeItem(at: file) }
  }

  private static func read(_ file: URL) -> UIImage? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
      .map(UIImage.init(cgImage:))
  }

  private static func write(_ data: Data, pixels: Int, to file: URL) {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: pixels,
    ]
    let output = NSMutableData()
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    if CGImageDestinationFinalize(destination) { try? output.write(to: file, options: .atomic) }
  }
}
