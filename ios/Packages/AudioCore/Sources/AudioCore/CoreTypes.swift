import CryptoKit
import Foundation

public struct EpisodeID: Hashable, Sendable, Codable, RawRepresentable {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  /// Safe as a file name, whatever the input is (a feed GUID, a URL).
  public init(hashing string: String) {
    let digest = SHA256.hash(data: Data(string.utf8))
    rawValue = String(digest.map { String(format: "%02x", $0) }.joined().prefix(32))
  }
}

public struct RemoteInfo: Equatable, Sendable, Codable {
  public var total: Int64
  public var validator: String?
  public var mimeType: String?
  public var acceptsRanges: Bool

  public init(total: Int64, validator: String?, mimeType: String?, acceptsRanges: Bool) {
    self.total = total
    self.validator = validator
    self.mimeType = mimeType
    self.acceptsRanges = acceptsRanges
  }
}

public enum EngineStatus: Equatable, Sendable {
  case idle, waiting, playing, paused, ended, broken
}

/// What the player waits for. The engine names at most one place, the read the sound needs next; empty when no read misses bytes.
public struct Demands: Equatable, Sendable {
  public var id: EpisodeID
  /// Grows with every `load` of the engine.
  public var load: Int
  /// Grows with every report of one load. A report with a smaller (`load`, `seq`) is older and is ignored.
  public var seq: Int
  public var offsets: [Int64]

  public init(id: EpisodeID, load: Int, seq: Int, offsets: [Int64]) {
    self.id = id
    self.load = load
    self.seq = seq
    self.offsets = offsets
  }
}
