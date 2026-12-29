import Foundation

/// Everything the app knows of the network. One instance.
public final class AppNetwork: Sendable {
  public struct State: Equatable, Sendable {
    public enum Proxy: Equatable, Sendable { case off, works, wrongPassword, notAnswering }

    public var isOnline = true
    /// The listener has switched the network off for the app: «Офлайн-режим». It looks as if there were none.
    public var isOff = false
    /// There is a network, but only the mobile one, and the listener does not allow it for episodes.
    public var isHeldForWiFi = false
    /// Nothing but the mobile network is there.
    public var isMobileOnly = false
    /// The last one: when it changes, what hosts did before says nothing.
    public var path: NetworkPath?
    /// `.off` also while a proxy that was just entered has not answered yet, a few seconds at most, or nobody had a reason to
    /// ask it since the start of the app, or there is no network to ask it over. Whatever it is, the app loads: without a working proxy directly.
    public var proxy = Proxy.off

    public init() {}
  }

  /// Feeds, covers, search: also over the mobile network.
  public let bodies: any BodyLoading
  /// For the fetchers only, both: closed and "no network" while mobile data is not allowed and nothing else is there.
  public let episodes: any Transport
  public let episodesStatus: any NetworkStatus

  /// Below everything else but the address of the server: past it nothing leaves the app.
  private let offSwitch: OffSwitch
  private let server: ServerTransport
  private let policy: HostPolicyStore
  private let small: SmallRequest
  private let running: RunningLoads
  private let way: ProxyWay
  private let gate: NetworkGate
  private let current = Broadcast(State())

  /// `status` and `policy`: the one of each that the app has. Mobile data is allowed until `setMobileData` says otherwise, so call
  /// that before the first fetcher starts.
  public convenience init(
    transport: any Transport, status: any NetworkStatus, policy: HostPolicyStore, clock: any Clock<Duration>
  ) {
    self.init(transport: transport, status: status, policy: policy, clock: clock, probe: ProxyProbe(clock: clock))
  }

  init(
    transport: any Transport, status: any NetworkStatus, policy: HostPolicyStore, clock: any Clock<Duration>, probe: ProxyProbe
  ) {
    self.policy = policy
    server = ServerTransport(transport)
    offSwitch = OffSwitch(server, status)
    way = ProxyWay(offSwitch, offSwitch, clock: clock, host: { [server] in server.place(of: $0)?.host() }, probe: { await probe.ask($0) }) { [current] proxy in
      current.update { $0.proxy = proxy }
    }
    let transport = SecureFirstTransport(way, clock: clock)
    running = RunningLoads { [offSwitch] in offSwitch.isOff }
    bodies = SwitchedBodies(base: BodyLoader(transport: transport, policy: policy, network: way, clock: clock), running: running)
    small = SmallRequest(transport: way, clock: clock)
    gate = NetworkGate(transport, way) { [current] isHeld, path in
      current.update {
        $0.isOnline = path?.isSatisfied ?? true
        $0.isHeldForWiFi = isHeld
        $0.isMobileOnly = path?.isMobileOnly ?? false
        $0.path = path
      }
    }
    (episodes, episodesStatus) = (gate, gate)
  }

  public func setMobileData(allowed: Bool) { gate.setMobileData(allowed: allowed) }

  /// Ends what is running and lets nothing out until it is switched back. Downloads that iOS has are not ours to end here:
  /// `Downloads.isNetworkOff`.
  public func setOff(_ isOff: Bool) {
    current.update { $0.isOff = isOff }
    // First the way out, then what runs.
    offSwitch.set(isOff)
    gate.setOff(isOff)
    if isOff { running.endAll() }
  }

  /// The one server of the listener (`ServerTransport`): what is asked for at `audiobookshelf://…` goes there, with the token. Without an
  /// address such a request is refused with a 401. The token is kept in memory only.
  public func setServer(address: URL?, token: String?) { server.set(address, token: token) }

  /// One small request over any network, tried once and only at the address it names: `http` is not asked for as `https` first. Throws
  /// only `BodyError` and `CancellationError`; a status is no error.
  public func ask(_ request: RangeRequest, within limit: Duration = .seconds(30)) async throws -> SmallAnswer {
    var request = request
    request.isWholeBody = true
    // As to the server of the listener: a login asks before anybody knows that it is one.
    request.isHostSuspected = true
    return try await running.run { [small, request] in try await small.send(request, within: limit) }
  }

  /// `nil`, or one that is not on: directly. The proxy is asked at once and `states()` tells what it said; that it does also when
  /// nothing has changed. The very first call only restores what was saved: nothing is asked before something loads. The password is
  /// kept in memory only.
  public func setProxy(_ settings: ProxySettings?, password: String?) { way.setProxy(settings, password: password) }

  public var state: State { current.value ?? State() }
  /// The current state first, then every change.
  public func states() -> AsyncStream<State> { current.stream() }
}
