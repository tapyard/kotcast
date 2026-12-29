import Foundation
import Synchronization

/// Decides for every request between the proxy of the listener and the direct way. It is a transport and also the app's one source of
/// paths: a change of the way is told as a change of the network, so whoever loads sends anew at once and the verdicts about hosts are
/// forgotten.
///
/// Only a proxy that has just proven itself is used; until then, and when it fails, everything goes directly. It is asked by a probe
/// of its own: when it is entered, when something loaded through it fails or is silent, and once a minute while anything is loaded.
///
/// A host may refuse or ignore the address of the proxy. A request that fails or is refused before it has begun is sent again directly
/// at once, and a host that brought nothing twice while the proxy works gets the direct way for good.
final class ProxyWay: Transport, NetworkStatus {
  typealias Shown = AppNetwork.State.Proxy
  fileprivate typealias Events = AsyncThrowingStream<TransportEvent, any Error>

  /// So long a request may be silent before the proxy is asked. It must come before the limit of `SecureFirstTransport`.
  static let patience: Duration = .seconds(3)
  static let probeAfter: Duration = .seconds(60)
  /// Between two probes for a reason: many requests fail together, and a host may fail for reasons of its own.
  static let shortestPause: Duration = .seconds(5)
  /// So often a host may bring nothing through the proxy.
  static let mostInVain = 2
  /// What a host says to an address it does not like.
  private static let refusals = [403, 451]

  private struct State {
    var server: ProxyServer?
    /// `nil`: not proven yet.
    var health: ProxyProbe.Answer?
    /// Grows with every other proxy: two proxies are two ways.
    var number = 0
    var path: NetworkPath?
    var lastSatisfied: NetworkPath?
    /// Grows when the network changes or returns: a probe that lived through that is not believed.
    var epoch = 0
    var lastProbe: Duration?
    var isProbing = false
    /// There was a reason to ask too soon after the last probe: the next look does.
    var isDoubted = false
    /// The listener has just entered the proxy and waits for a word.
    var isAwaited = false
    var hasBeenSet = false
    /// When something last came through the proxy.
    var lastByte: Duration?
    /// Hosts that brought nothing through a proxy that works, and how often in a row.
    var vain: [String: Int] = [:]
    /// Those that wait for the word of the probe.
    var doubted: Set<String> = []

    var used: ProxyServer? { health == .works ? server : nil }
  }

  private let base: any Transport
  private let host: @Sendable (URL) -> String?
  private let elapsed: @Sendable () -> Duration
  private let clock: any Clock<Duration>
  private let probe: @Sendable (ProxyServer) async -> ProxyProbe.Answer
  private let onChange: @Sendable (Shown) -> Void
  private let state = Mutex(State())
  /// One change at a time, so that paths go out in their order. Taken before `state`.
  private let order = Mutex(())
  private let shown = Broadcast<NetworkPath>()
  private let listener = Mutex<Task<Void, Never>?>(nil)

  /// `host`: where a request goes in the end, if the address does not say it.
  init(
    _ base: any Transport, _ status: any NetworkStatus, clock: any Clock<Duration>, host: @escaping @Sendable (URL) -> String? = { $0.host() },
    probe: @escaping @Sendable (ProxyServer) async -> ProxyProbe.Answer, onChange: @escaping @Sendable (Shown) -> Void = { _ in }
  ) {
    self.base = base
    self.host = host
    self.clock = clock
    self.probe = probe
    self.onChange = onChange
    elapsed = clock.stopwatch()
    listener.withLock {
      $0 = Task { [weak self] in for await path in status.paths() { self?.pathReported(path) } }
    }
  }

  deinit { listener.withLock { $0?.cancel() } }

  func paths() -> AsyncStream<NetworkPath> { shown.stream() }

  /// Asks the proxy at once. Until it answers a new one is not used, and one that was in use stays so. The first call only restores
  /// what was saved: iOS may have started the app in the background, so the first load asks.
  func setProxy(_ settings: ProxySettings?, password: String?) {
    let settings = settings.flatMap { $0.isOn ? $0 : nil }
    let server = settings.flatMap { ProxyServer($0, password: password) }
    update { state in
      if state.server != server || server == nil {
        state.server = server
        state.number += 1
        state.isProbing = false
        // What cannot be an address at all will not answer either.
        state.health = settings != nil && server == nil ? .notAnswering : nil
        state.vain = [:]
        state.doubted = []
      }
      state.isAwaited = state.hasBeenSet
      state.hasBeenSet = true
    }
    if state.withLock({ $0.isAwaited }) { startProbe(after: .zero) }
  }

  private func pathReported(_ path: NetworkPath) {
    var isAwaited = false
    update { state in
      let isReturn = path.isSatisfied && state.path?.isSatisfied == false
      let isChange = path.isSatisfied && state.lastSatisfied.map { !path.isSameNetwork(as: $0) } ?? false
      if isReturn || isChange || !path.isSatisfied {
        state.epoch += 1
        state.isProbing = false
        // With something to load the next look asks; else nobody needs to know.
        state.lastProbe = nil
      }
      // The verdicts about hosts are forgotten then too.
      if isChange { state.vain = [:] }
      isAwaited = path.isSatisfied && state.isAwaited && state.lastProbe == nil
      if path.isSatisfied { state.lastSatisfied = path.following(state.lastSatisfied) }
      state.path = path
    }
    if isAwaited { startProbe(after: .zero) }
  }

  /// The way first, then the word of it: whoever hears of the path is sent the way it says.
  private func update(_ change: (inout State) -> Void) {
    order.withLock { _ in
      let state = state.withLock { state in
        change(&state)
        return state
      }
      if var path = state.path {
        if state.used != nil { path.interfaces.insert("proxy \(state.number)") }
        if path != shown.value { shown.send(path) }
      }
      switch state.health {
      case nil: onChange(.off)
      case .works: onChange(.works)
      case .wrongPassword: onChange(.wrongPassword)
      case .notAnswering, .noNetwork: onChange(.notAnswering)
      }
    }
  }

  // MARK: - Probes

  /// Something that went through the proxy failed or is silent.
  fileprivate func doubt(_ host: String?) {
    state.withLock { state in
      state.isDoubted = true
      if let host { state.doubted.insert(host) }
    }
    startProbe(after: Self.probeAfter)
  }

  /// Unless one is under way or the last one was less than `pause` ago.
  fileprivate func startProbe(after pause: Duration) {
    let now = elapsed()
    let begun = state.withLock { state -> (ProxyServer, number: Int, epoch: Int)? in
      guard let server = state.server, !state.isProbing, state.path?.isSatisfied != false,
        state.lastProbe.map({ now - $0 >= (state.isDoubted ? min(pause, Self.shortestPause) : pause) }) ?? true
      else { return nil }
      state.isProbing = true
      state.isDoubted = false
      state.lastProbe = now
      return (server, state.number, state.epoch)
    }
    guard let (server, number, epoch) = begun else { return }
    Task { [weak self, probe] in
      let answer = await probe(server)
      self?.update { state in
        guard state.number == number, state.epoch == epoch else { return }
        state.isProbing = false
        // On a line that a download fills the probe may be too slow. Bytes that came meanwhile are the better proof.
        let answer = answer == .notAnswering && state.lastByte.map { $0 > now } ?? false ? .works : answer
        if answer == .works { for host in state.doubted { state.vain[host, default: 0] += 1 } }
        state.doubted = []
        guard answer != .noNetwork else {
          // An outage does not change the way. The listener who has just entered the proxy gets an answer all the same.
          state.lastProbe = now - Self.probeAfter + Self.shortestPause
          state.health = state.health ?? .noNetwork
          return
        }
        state.isAwaited = false
        if state.health != answer { state.vain = [:] }
        state.health = answer
      }
    }
  }

  // MARK: - Requests

  func send(_ request: RangeRequest) -> AsyncThrowingStream<TransportEvent, any Error> {
    let host = host(request.url) ?? ""
    let (server, used) = state.withLock { ($0.server, $0.vain[host, default: 0] < Self.mostInVain ? $0.used : nil) }
    guard server != nil, !ProxyServer.isLocal(host) else { return base.send(request) }
    startProbe(after: Self.probeAfter)
    // Nothing is read ahead, so the back pressure of the consumer reaches the network.
    let ride = Ride(request, host, through: used, base, elapsed)
    ride.watch(self, clock)
    return AsyncThrowingStream { [weak self] in try await ride.next(self) }
  }

  /// The first answer of a request came through the proxy.
  private func reached(_ host: String) {
    state.withLock { state in
      state.vain[host] = nil
      state.doubted.remove(host)
    }
  }

  /// One request while a proxy is entered. Held by the stream of the consumer alone.
  private final class Ride: Sendable {
    private struct State {
      var events: Events
      var isProxied: Bool
      var hasBegun = false
      /// The host refused the proxy, and was asked directly.
      var isRefused = false
      /// Its silence was reported already.
      var isDoubted = false
    }

    private let state: Mutex<State>
    private let request: RangeRequest
    private let host: String
    private let base: any Transport
    private let elapsed: @Sendable () -> Duration
    /// When the consumer began to wait for the next event.
    private let waitingSince = Mutex<Duration?>(nil)
    private let watcher = Mutex<Task<Void, Never>?>(nil)

    init(
      _ request: RangeRequest, _ host: String, through proxy: ProxyServer?, _ base: any Transport,
      _ elapsed: @escaping @Sendable () -> Duration
    ) {
      var first = request
      first.proxy = proxy
      state = Mutex(State(events: base.send(first), isProxied: proxy != nil))
      self.request = request
      self.host = host
      self.base = base
      self.elapsed = elapsed
    }

    deinit { watcher.withLock { $0?.cancel() } }

    func next(_ way: ProxyWay?) async throws -> TransportEvent? {
      waitingSince.withLock { $0 = elapsed() }
      defer { waitingSince.withLock { $0 = nil } }
      let now = state.withLock { $0 }
      do {
        var iterator = now.events.makeAsyncIterator()
        guard let event = try await iterator.next() else { return nil }
        if now.isProxied { way?.state.withLock { $0.lastByte = elapsed() } }
        guard !now.hasBegun, case .head(let head) = event else { return event }
        let isRefusal = ProxyWay.refusals.contains(head.status)
        if now.isProxied, isRefusal { return try await goDirectly(way, isRefused: true) }
        state.withLock { $0.hasBegun = true }
        if now.isProxied { way?.reached(host) }
        // Only now is it known that the address of the proxy was the reason.
        if now.isRefused, !isRefusal { way?.state.withLock { $0.vain[host, default: 0] += 1 } }
        return event
      } catch {
        // A `TransportError` is about the answer of the server, which did come.
        guard now.isProxied, !Task.isCancelled, !(error is TransportError) else { throw error }
        way?.doubt(takeDoubt())
        guard !now.hasBegun else { throw error }
        return try await goDirectly(way, isRefused: false)
      }
    }

    private func goDirectly(_ way: ProxyWay?, isRefused: Bool) async throws -> TransportEvent? {
      var direct = request
      // What the host proved through the proxy it proved there.
      direct.isHostSuspected = true
      let events = base.send(direct)
      state.withLock { $0 = State(events: events, isProxied: false, isRefused: isRefused) }
      return try await next(way)
    }

    /// The host, if it has brought nothing and that was not told yet.
    private func takeDoubt() -> String? {
      state.withLock { state in
        guard !state.hasBegun, !state.isDoubted else { return nil }
        state.isDoubted = true
        return host
      }
    }

    /// While it runs, silence and the minute are noticed here, so with nothing to load nothing is asked.
    func watch(_ way: ProxyWay, _ clock: any Clock<Duration>) {
      let task = Task { [weak self, weak way] in
        var pause = ProxyWay.patience
        while (try? await clock.sleep(for: pause)) != nil, let self, let way { pause = look(way) }
      }
      watcher.withLock { $0 = task }
    }

    private func look(_ way: ProxyWay) -> Duration {
      way.startProbe(after: ProxyWay.probeAfter)
      guard state.withLock({ $0.isProxied }), let since = waitingSince.withLock({ $0 }) else { return ProxyWay.patience }
      let left = since + ProxyWay.patience - elapsed()
      if left > .zero { return left }
      way.doubt(takeDoubt())
      return ProxyWay.patience
    }
  }
}

extension Clock where Duration == Swift.Duration {
  /// Time since now.
  func stopwatch() -> @Sendable () -> Duration {
    let start = now
    return { start.duration(to: now) }
  }
}
