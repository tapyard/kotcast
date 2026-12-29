@testable import AudioCore

/// A network whose path a test sets.
final class TestNetwork: NetworkStatus {
  static let home = NetworkPath(isSatisfied: true, interfaces: ["wifi"], gateways: ["192.168.1.1"])
  static let cellular = NetworkPath(isSatisfied: true, interfaces: ["cellular"], gateways: ["10.0.0.1"])
  static let none = NetworkPath(isSatisfied: false)

  private let current: Broadcast<NetworkPath>

  init(_ path: NetworkPath = TestNetwork.home) {
    current = Broadcast(path)
  }

  func set(_ path: NetworkPath) { current.send(path) }
  func paths() -> AsyncStream<NetworkPath> { current.stream() }
}
