import Foundation
import Synchronization

/// Loads whole small files for the app: at most three at once, searches beside them, and at most four connections for small pieces,
/// whoever asks.
public final class BodyLoader: BodyLoading {
  static let bodiesAtOnce = 3
  /// Of these for covers and archives, so that nobody who opens a show waits for a slow cover.
  static let patientBodiesAtOnce = 2
  /// So many covers that were given up are kept as far as they came.
  static let mostParts = 8

  private let transport: any Transport
  private let policy: HostPolicyStore
  let network: BodyNetwork
  private let clock: any Clock<Duration>
  private let bodies: Turnstile
  /// Places of their own: at home the feeds of a refresh may take a minute each.
  private let searches = Turnstile(BodyLoader.bodiesAtOnce)
  private let pieces = Turnstile(HostPolicy.piecesAtOnce)
  /// The newest last.
  private let parts = Mutex<[(url: URL, part: BodyDownload.Part)]>([])

  public init(
    transport: any Transport, policy: HostPolicyStore, network: any NetworkStatus, clock: any Clock<Duration>
  ) {
    self.transport = transport
    self.policy = policy
    self.network = BodyNetwork(network, policy)
    self.clock = clock
    bodies = Turnstile(Self.bodiesAtOnce, patient: Self.patientBodiesAtOnce) { policy.isProven($0) }
  }

  /// The time limit runs from its turn on, not while others are ahead of it.
  public func load(_ url: URL, as kind: BodyKind, validator: BodyValidator?) async throws -> Body {
    guard ["http", "https", ServerTransport.scheme].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false else { throw BodyError.badAddress }
    let places = kind == .search ? searches : bodies
    // One cover at a time from a host that may be silenced: those of others must not wait for all of its.
    let host = kind == .cover ? url.policyHost : nil
    try await places.enter(rank: kind.rank, host: host)
    defer { places.leave(rank: kind.rank, host: host) }
    let download = BodyDownload(
      url, kind, validator, part: takePart(url), transport: transport, policy: policy, network: network, pieces: pieces, clock: clock)
    do {
      return try await download.run()
    } catch {
      // Covers are asked for again soon, and through a silenced host each byte has cost much.
      if kind == .cover, let part = await download.part(after: error) {
        parts.withLock { $0 = $0.suffix(Self.mostParts - 1) + [(url, part)] }
      }
      throw error
    }
  }

  private func takePart(_ url: URL) -> BodyDownload.Part? {
    parts.withLock { parts in parts.firstIndex { $0.url == url }.map { parts.remove(at: $0).part } }
  }
}

extension BodyKind {
  var timeLimit: Duration {
    switch self {
    case .search: .seconds(15)
    case .page, .chapters: .seconds(30)
    // 1.7 MB in small pieces take 46 s on a network that silences the host, 4.2 MB two minutes (measured).
    case .feed, .cover: .seconds(180)
    case .archive: .seconds(300)
    }
  }

  /// In bytes, unpacked.
  var sizeLimit: Int64 {
    switch self {
    case .search, .page, .chapters: 5 << 20
    case .cover: 20 << 20
    // A common show has a feed of 36 MB (measured).
    case .feed, .archive: 50 << 20
    }
  }

  /// Place in the queues: the smallest goes first.
  var rank: Int {
    switch self {
    case .search: 0
    case .page, .chapters, .feed: 1
    case .archive: Turnstile.patientRank
    case .cover: 3
    }
  }
}

/// The path as the loads need it. It also reports each one to the policy: with no episode open no fetcher does that.
final class BodyNetwork: Sendable {
  struct State: Sendable {
    var isSatisfied = true
    /// Grows when the network goes, returns or changes: a request that lived through that says nothing about its host.
    var epoch = 0
    var returns = 0
    var changes = 0
  }

  private let current = Broadcast(State())
  private let listener: Task<Void, Never>

  init(_ status: any NetworkStatus, _ policy: HostPolicyStore) {
    listener = Task { [current] in
      var state = State()
      var last: NetworkPath?
      for await path in status.paths() {
        policy.observe(path)
        let isReturn = path.isSatisfied && !state.isSatisfied
        let isChange = path.isSatisfied && last.map { !path.isSameNetwork(as: $0) } ?? false
        if isReturn || isChange || !path.isSatisfied { state.epoch += 1 }
        if isReturn { state.returns += 1 }
        if isChange { state.changes += 1 }
        state.isSatisfied = path.isSatisfied
        if path.isSatisfied { last = path.following(last) }
        current.send(state)
      }
    }
  }

  deinit { listener.cancel() }

  var state: State { current.value ?? State() }
  func states() -> AsyncStream<State> { current.stream() }
}

/// Lets so many through at once, and fewer of those with a patient rank. The rest wait: the smallest rank goes first, then who came
/// first. All state is under `state`.
final class Turnstile: Sendable {
  private struct Waiter {
    var id: Int
    var rank: Int
    var host: String?
    var continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var free: Int
    var freeForPatient: Int
    var made = 0
    var waiting: [Waiter] = []
    /// Of those inside; a host may be there twice.
    var hosts: [String] = []

    func hasPlace(_ rank: Int) -> Bool { free > 0 && (rank < Turnstile.patientRank || freeForPatient > 0) }

    mutating func enter(_ rank: Int, _ host: String?) {
      free -= 1
      if rank >= Turnstile.patientRank { freeForPatient -= 1 }
      if let host { hosts.append(host) }
    }

    mutating func leave(_ rank: Int, _ host: String?) {
      free += 1
      if rank >= Turnstile.patientRank { freeForPatient += 1 }
      if let host, let index = hosts.firstIndex(of: host) { hosts.remove(at: index) }
    }
  }

  static let patientRank = 2

  private let state: Mutex<State>

  /// Whether a host may be inside more than once.
  private let mayShare: @Sendable (String) -> Bool

  init(_ places: Int, patient: Int? = nil, mayShare: @escaping @Sendable (String) -> Bool = { _ in true }) {
    state = Mutex(State(free: places, freeForPatient: patient ?? places))
    self.mayShare = mayShare
  }

  private func mayEnter(_ state: State, _ rank: Int, _ host: String?) -> Bool {
    state.hasPlace(rank) && (host.map { !state.hosts.contains($0) || mayShare($0) } ?? true)
  }

  /// Throws only `CancellationError`. Without an error a `leave()` must follow.
  func enter(rank: Int, host: String? = nil) async throws {
    let id = state.withLock { state in
      state.made += 1
      return state.made
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let result = state.withLock { state -> Result<Void, any Error>? in
          // Under the lock: a cancel that comes later finds the waiter.
          if Task.isCancelled { return .failure(CancellationError()) }
          if mayEnter(state, rank, host) {
            state.enter(rank, host)
            return .success(())
          }
          state.waiting.append(Waiter(id: id, rank: rank, host: host, continuation: continuation))
          return nil
        }
        if let result { continuation.resume(with: result) }
      }
    } onCancel: {
      let waiter = state.withLock { state in
        state.waiting.firstIndex { $0.id == id }.map { state.waiting.remove(at: $0) }
      }
      waiter?.continuation.resume(throwing: CancellationError())
    }
  }

  func leave(rank: Int, host: String? = nil) {
    let next = state.withLock { state in
      state.leave(rank, host)
      var next: [Waiter] = []
      // More than one may come in: those of a host that has proven itself meanwhile.
      while let first = state.waiting.indices.filter({ mayEnter(state, state.waiting[$0].rank, state.waiting[$0].host) })
        .min(by: { (state.waiting[$0].rank, $0) < (state.waiting[$1].rank, $1) })
      {
        let waiter = state.waiting.remove(at: first)
        state.enter(waiter.rank, waiter.host)
        next.append(waiter)
      }
      return next
    }
    for waiter in next { waiter.continuation.resume() }
  }
}
