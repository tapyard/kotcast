import Network
import Synchronization

/// What the fetcher needs to know about the way to the network.
public struct NetworkPath: Equatable, Sendable {
  public var isSatisfied: Bool
  public var interfaces: Set<String>
  public var gateways: Set<String>

  public init(isSatisfied: Bool, interfaces: Set<String> = [], gateways: Set<String> = []) {
    self.isSatisfied = isSatisfied
    self.interfaces = interfaces
    self.gateways = gateways
  }

  /// The same kinds of interface and a common gateway. The gateways of one Wi-Fi come one by one (IPv4, then IPv6), so a
  /// missing one does not make another network.
  func isSameNetwork(as other: NetworkPath) -> Bool {
    interfaces == other.interfaces
      && (gateways.isEmpty || other.gateways.isEmpty || !gateways.isDisjoint(with: other.gateways))
  }

  /// This path, with the gateways of the last one while it has none of its own.
  func following(_ last: NetworkPath?) -> NetworkPath {
    guard let last, gateways.isEmpty, isSameNetwork(as: last) else { return self }
    var path = self
    path.gateways = last.gateways
    return path
  }
}

public protocol NetworkStatus: Sendable {
  /// The current path first, if it is known, then every change.
  func paths() -> AsyncStream<NetworkPath>
}

/// The real one. One instance serves the whole app.
public final class SystemNetworkStatus: NetworkStatus {
  private let monitor = NWPathMonitor()
  private let current = Broadcast<NetworkPath>()

  public init() {
    monitor.pathUpdateHandler = { [current] in current.send(NetworkPath($0)) }
    monitor.start(queue: DispatchQueue(label: "SystemNetworkStatus"))
  }

  deinit { monitor.cancel() }

  public func paths() -> AsyncStream<NetworkPath> { current.stream() }
}

extension NetworkPath {
  fileprivate init(_ path: NWPath) {
    let types: [NWInterface.InterfaceType] = [.wifi, .cellular, .wiredEthernet, .loopback, .other]
    var used = Set(types.filter(path.usesInterfaceType).map { "\($0)" })
    // The preferred interface; a VPN shows here as `other`.
    if let first = path.availableInterfaces.first { used.insert("\(first.type)") }
    self.init(
      isSatisfied: path.status == .satisfied, interfaces: used,
      gateways: Set(path.gateways.map { $0.debugDescription }))
  }
}

/// A value that changes, for any number of listeners: each gets the current value first, then every later one.
/// All state is under `state`, and values are yielded under it, so that no listener sees them out of order.
final class Broadcast<Value: Sendable>: Sendable {
  private struct State {
    var value: Value?
    var listeners: [Int: AsyncStream<Value>.Continuation] = [:]
    var made = 0
  }

  private let state: Mutex<State>

  init(_ value: Value? = nil) {
    state = Mutex(State(value: value))
  }

  deinit {
    for listener in state.withLock({ Array($0.listeners.values) }) { listener.finish() }
  }

  var value: Value? { state.withLock { $0.value } }

  func send(_ value: Value) {
    state.withLock { state in
      state.value = value
      for listener in state.listeners.values { listener.yield(value) }
    }
  }

  /// Tells the listeners only of a real change. Nothing happens while there is no value.
  func update(_ change: (inout Value) -> Void) where Value: Equatable {
    state.withLock { state in
      guard var value = state.value else { return }
      change(&value)
      guard value != state.value else { return }
      state.value = value
      for listener in state.listeners.values { listener.yield(value) }
    }
  }

  func stream() -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
    let key = state.withLock { state in
      state.made += 1
      state.listeners[state.made] = continuation
      if let value = state.value { continuation.yield(value) }
      return state.made
    }
    // On another turn: a cancel runs this under the lock of the listening task, and `send` takes that lock under `state`.
    continuation.onTermination = { [weak self] _ in
      DispatchQueue.global().async { [weak self] in self?.state.withLock { $0.listeners[key] = nil } }
    }
    return stream
  }
}
