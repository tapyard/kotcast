import Foundation

/// Which hosts each network silences, kept over a restart: learning that anew costs about 6 s of silence at the first sound. Pure.
struct HostMemory: Codable, Equatable, Sendable {
  private struct Network: Codable, Equatable {
    var interfaces: Set<String>
    var gateways: Set<String>
    /// When each verdict was last proven: by the first small piece that passed, or by a trial that did not.
    var hosts: [String: Date]

    var newest: Date { hosts.values.max() ?? .distantPast }

    func isSame(as path: NetworkPath) -> Bool {
      path.isSameNetwork(as: NetworkPath(isSatisfied: true, interfaces: interfaces, gateways: gateways))
    }
  }

  static let mostNetworks = 20
  static let mostHosts = 50
  /// Only the fetchers try the normal mode again. A host that is asked for small bodies alone would stay in small pieces for ever.
  static let longestAge: TimeInterval = 7 * 24 * 3_600

  private var networks: [Network] = []

  /// Without a gateway one network cannot be told from another of its kind. Behind the proxy of the listener it is the proxy that
  /// talks to the hosts, and its number (`ProxyWay`) means nothing after a restart.
  static func knows(_ path: NetworkPath) -> Bool {
    !path.gateways.isEmpty && !path.interfaces.contains { $0.hasPrefix("proxy") }
  }

  /// What is known of this network. The gateways of one network come one by one, so two entries may turn out to be the same: they
  /// become one here, with the gateways it has now.
  mutating func hosts(on path: NetworkPath, at now: Date) -> [String: Date] {
    guard Self.knows(path) else { return [:] }
    let known = networks.filter { $0.isSame(as: path) }
    guard !known.isEmpty else { return [:] }
    var hosts: [String: Date] = [:]
    for network in known { hosts.merge(network.hosts) { max($0, $1) } }
    // `abs`: the clock may have been set back.
    hosts = hosts.filter { abs(now.timeIntervalSince($0.value)) <= Self.longestAge }
    replace(path, hosts)
    return hosts
  }

  /// `nil`: the verdict was taken back.
  mutating func set(_ host: String, _ date: Date?, on path: NetworkPath) {
    guard Self.knows(path) else { return }
    var hosts = networks.first { $0.isSame(as: path) }?.hosts ?? [:]
    hosts[host] = date
    replace(path, hosts)
  }

  private mutating func replace(_ path: NetworkPath, _ hosts: [String: Date]) {
    networks.removeAll { $0.isSame(as: path) }
    guard !hosts.isEmpty else { return }
    let newest = hosts.sorted { $0.value > $1.value }.prefix(Self.mostHosts)
    networks.append(
      Network(
        interfaces: path.interfaces, gateways: path.gateways, hosts: Dictionary(uniqueKeysWithValues: Array(newest))))
    networks = Array(networks.sorted { $0.newest > $1.newest }.prefix(Self.mostNetworks))
  }
}
