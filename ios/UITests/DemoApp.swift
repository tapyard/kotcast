import XCTest

/// The app over the demo library, without any network. `scripts/shots.sh` makes the library and names the folders in the environment:
/// `KOTCAST_DEMO_FOLDER`, and `KOTCAST_SHOTS` for the pictures.
@MainActor struct DemoApp {
  static func folder(_ name: String) throws -> URL {
    guard let path = ProcessInfo.processInfo.environment[name] else { throw XCTSkip("\(name) is not set: use scripts/shots.sh") }
    return URL(filePath: path)
  }

  let app = XCUIApplication()

  /// Returns when the app has gone to all of `places`, whose names are in `Demo.swift`.
  init(_ places: [String] = [], arguments: [String] = ["-demo"], language: String = "ru") throws {
    let ready = FileManager.default.temporaryDirectory.appending(path: "ready-\(UUID().uuidString)")
    app.launchArguments = arguments + ["-demo-folder", try Self.folder("KOTCAST_DEMO_FOLDER").path, "-demo-ready", ready.path, "-AppleLanguages", "(\(language))"]
    if !places.isEmpty { app.launchArguments += ["-demo-open", places.joined(separator: ",")] }
    app.launch()
    let isReady = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: ready.path) }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [isReady], timeout: 120), .completed, "the demo did not get to \(places)")
    try? FileManager.default.removeItem(at: ready)
  }

  /// The picture once nothing moves any more: two in a row look the same. `nil` when that does not happen in `limit` seconds.
  func stillPicture(limit: TimeInterval = 30) -> XCUIScreenshot? {
    let end = Date.now + limit
    var last = XCUIScreen.main.screenshot()
    while Date.now < end {
      RunLoop.current.run(until: .now + 0.4)
      let new = XCUIScreen.main.screenshot()
      if Self.looksSame(last, new) { return new }
      last = new
    }
    return nil
  }

  /// The bar of a download grows by a part of a pixel every second, so a few pixels may differ: one in 10,000.
  private static func looksSame(_ one: XCUIScreenshot, _ other: XCUIScreenshot) -> Bool {
    guard let a = pixels(one), let b = pixels(other), a.count == b.count else { return false }
    let different = a.withUnsafeBufferPointer { a in
      b.withUnsafeBufferPointer { b in
        var count = 0
        for index in 0..<a.count where a[index] != b[index] { count += 1 }
        return count
      }
    }
    return different <= a.count / 10_000
  }

  /// The share of clearly different pixels in a part of the screen, in points.
  static func difference(_ one: XCUIScreenshot, _ other: XCUIScreenshot, in frame: CGRect) -> Double {
    guard let a = pixels(one), let b = pixels(other), a.count == b.count, let image = one.image.cgImage else { return 1 }
    let scale = CGFloat(image.width) / XCUIApplication().frame.width
    let part = frame.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
    var count = 0
    for y in Int(part.minY)..<min(Int(part.maxY), image.height) {
      for x in Int(part.minX)..<min(Int(part.maxX), image.width) where abs(Int(a[y * image.width + x] & 0xFF) - Int(b[y * image.width + x] & 0xFF)) > 24 {
        count += 1
      }
    }
    return Double(count) / Double(part.width * part.height)
  }

  /// Of most pixels.
  static func isDark(_ screenshot: XCUIScreenshot) -> Bool {
    guard let pixels = pixels(screenshot) else { return false }
    // Red, the lowest byte, stands for the brightness. Under a sheet the page is dimmed, in light to about 200.
    return pixels.count { $0 & 0xFF < 100 } > pixels.count / 2
  }

  private static func pixels(_ screenshot: XCUIScreenshot) -> [UInt32]? {
    guard let image = screenshot.image.cgImage else { return nil }
    var pixels = [UInt32](repeating: 0, count: image.width * image.height)
    let isDrawn = pixels.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    return isDrawn ? pixels : nil
  }
}
