import Foundation
import os

/// The log of the app: to the system as ever, and into the file of `Journal` while the listener has that switched on. Written like `Logger`:
/// numbers as they are, texts only with `privacy: .public`.
public struct Log: Sendable {
  private let logger: Logger
  private let category: String

  public init(_ category: String) {
    self.category = category
    logger = Logger(subsystem: "com.tapyard.kotcast", category: category)
  }

  public func info(_ text: LogText) {
    logger.info("\(text.open, privacy: .public)")
    Journal.shared.write(text.open, category)
  }

  public func error(_ text: LogText) {
    logger.error("\(text.open, privacy: .public)")
    Journal.shared.write("ERROR " + text.open, category)
  }
}

/// A line of the log without what is nobody's business.
public struct LogText: ExpressibleByStringInterpolation, Sendable {
  public enum Privacy: Sendable { case `public`, `private` }

  let open: String

  public init(stringLiteral value: String) { open = value }
  public init(stringInterpolation: StringInterpolation) { open = stringInterpolation.text }

  public struct StringInterpolation: StringInterpolationProtocol {
    var text = ""

    public init(literalCapacity: Int, interpolationCount: Int) { text.reserveCapacity(literalCapacity + 16 * interpolationCount) }

    public mutating func appendLiteral(_ literal: String) { text += literal }
    public mutating func appendInterpolation(_ value: some BinaryInteger) { text += String(value) }
    public mutating func appendInterpolation(_ value: some BinaryFloatingPoint) { text += String((Double(value) * 100).rounded() / 100) }
    public mutating func appendInterpolation(_ value: Bool) { text += value ? "true" : "false" }
    public mutating func appendInterpolation(_ value: String, privacy: Privacy = .private) { text += privacy == .public ? value : "<private>" }
  }
}
