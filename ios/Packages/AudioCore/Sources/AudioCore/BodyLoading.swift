import Foundation

/// What a server says to recognise a version of a body by. Kept word for word, also a weak ETag.
public struct BodyValidator: Codable, Equatable, Sendable {
  public var etag: String?
  public var lastModified: String?

  public init(etag: String? = nil, lastModified: String? = nil) {
    self.etag = etag
    self.lastModified = lastModified
  }
}

/// One whole small file: a feed, a cover, an answer of the directory.
public struct Body: Equatable, Sendable {
  /// Empty when `isNotModified`.
  public var data: Data
  public var finalURL: URL
  public var mimeType: String?
  public var validator: BodyValidator?
  public var isNotModified: Bool

  public init(
    data: Data, finalURL: URL, mimeType: String? = nil, validator: BodyValidator? = nil, isNotModified: Bool = false
  ) {
    self.data = data
    self.finalURL = finalURL
    self.mimeType = mimeType
    self.validator = validator
    self.isNotModified = isNotModified
  }
}

/// Sets the size limit, the time limit and the place in the queue.
public enum BodyKind: Equatable, Sendable { case search, page, chapters, feed, archive, cover }

public enum BodyError: Error, Equatable { case offline, timedOut, tooLarge, status(Int), badAddress, failed }

public protocol BodyLoading: Sendable {
  /// Throws only `BodyError` and `CancellationError`.
  func load(_ url: URL, as kind: BodyKind, validator: BodyValidator?) async throws -> Body
}

extension BodyLoading {
  public func load(_ url: URL, as kind: BodyKind) async throws -> Body { try await load(url, as: kind, validator: nil) }
}
