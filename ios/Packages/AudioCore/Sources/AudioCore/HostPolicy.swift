import Foundation
import Synchronization

/// How to talk to each host. Some networks silence a connection to some hosts after about 16 KB, while small requests on
/// connections of their own pass.
public struct HostPolicy: Sendable {
  public enum Mode: Equatable, Sendable {
    case normal
    /// `pieceSize` bytes each, `piecesAtOnce` at a time.
    case smallPieces
  }

  public enum Outcome: Equatable, Sendable { case succeeded, stalled, failed }

  static let pieceSize: Int64 = 8_192
  static let piecesAtOnce = 4
  /// A connection that brought this much is not a silenced one.
  static let enoughToPass: Int64 = 65_536
  /// What a trial must bring to end the small pieces, and so the smallest hole worth a trial.
  static let enoughForNormal: Int64 = 262_144
  /// The first trial comes soon: an outage at the wrong moment looks like a silenced host.
  static let firstTrialAfter: TimeInterval = 60
  static let trialAfter: TimeInterval = 600
  static let weakTrialAfter: TimeInterval = 10
  /// Where a silencing network cuts (10,017 to 20,480 bytes were measured). An outage hardly ends two connections in a row here.
  static let cut: ClosedRange<Int64> = 8_192...24_576

  private enum Entry: Equatable {
    /// `cuts`: how many of the stalls came where a silencing network cuts.
    case normal(stalls: Int, lastStall: Date?, cuts: Int = 0)
    /// `since`: when a small piece first succeeded, or the last trial ended; `nil` until a piece has succeeded.
    /// `isWeak`: it may as well have been an outage, and the pieces passed only because that was over. `wasCut`: its last trial
    /// ended with an error where a silencing network cuts.
    case smallPieces(since: Date?, isTried: Bool, isWeak: Bool = false, wasCut: Bool = false)
  }

  private var entries: [String: Entry] = [:]
  /// Hosts that had their one connection of the usual kind on this network, and those that let a long request through since their
  /// last stall. This only decides how a connection is opened (see `isSuspected`); the verdict above comes later.
  private var opened: Set<String> = []
  private var passed: Set<String> = []

  public init() {}

  /// The result of one request that was made in `mode`. A result of another mode than the current one is ignored, except that
  /// of a trial. Requests silent at the same time saw one outage, so a stall counts only if its request was `sent` after
  /// the last one that counted. Not for requests that ended without a network, nor for cancelled ones, unless they had
  /// been silent for long.
  public mutating func record(
    host: String, mode: Mode, outcome: Outcome, received: Int64, sent: Date, at now: Date
  ) {
    switch (entries[host] ?? .normal(stalls: 0, lastStall: nil), mode) {
    case (.normal(let stalls, let last, let cuts), .normal):
      if received >= Self.enoughToPass {
        entries[host] = .normal(stalls: 0, lastStall: last)
      } else if outcome == .stalled {
        // A last stall in the future means that the clock was set back.
        if let last, sent < last, last <= now { return }
        passed.remove(host)
        let cuts = cuts + (Self.cut.contains(received) ? 1 : 0)
        entries[host] =
          stalls == 0
          ? .normal(stalls: 1, lastStall: now, cuts: cuts) : .smallPieces(since: nil, isTried: false, isWeak: cuts < 2)
      }
    // A short success or an error in between says nothing about silenced connections, so the count stays.

    case (.smallPieces(nil, _, let isWeak, _), .smallPieces):
      switch outcome {
      case .succeeded: entries[host] = .smallPieces(since: now, isTried: false, isWeak: isWeak)
      case .stalled: entries[host] = .normal(stalls: 0, lastStall: now)  // these do not pass either: it was an outage
      case .failed: break
      }

    case (.smallPieces(_, _, let isWeak, let wasCut), .normal) where isTrialDue(for: host, at: now):
      // Without proof the trial is judged as any normal request: only silence speaks against the host, and not after so much. But
      // two errors in a row where a silencing network cuts are no accident.
      if outcome == .succeeded && received >= Self.enoughForNormal || isWeak && received >= Self.enoughToPass {
        entries[host] = .normal(stalls: 0, lastStall: nil)
      } else {
        let isCut = Self.cut.contains(received)
        let saysNothing = isWeak && outcome == .failed && !(isCut && wasCut)
        entries[host] = .smallPieces(since: now, isTried: !saysNothing, isWeak: saysNothing, wasCut: isCut)
      }

    case (.smallPieces, _), (.normal, .smallPieces):
      break
    }
  }

  /// The host of a request turned out to redirect: what was learned about it was learned about the new one.
  mutating func redirected(from host: String, to final: String) {
    if entries[final] == nil { entries[final] = entries[host] }
    // The request that was redirected has greeted both.
    if opened.contains(host) { opened.insert(final) }
  }

  /// Another network silences other hosts: forget everything.
  public mutating func networkChanged() {
    entries = [:]
    opened = []
    passed = []
  }

  /// Stays `smallPieces` during a trial, until that has passed.
  public func mode(for host: String) -> Mode {
    if case .smallPieces = entries[host] { .smallPieces } else { .normal }
  }

  /// Asked for every connection that is about to be opened: whether it has to avoid the first TLS message that the system usually
  /// sends (see `URLSessionTransport`). A network may count these messages, whatever becomes of the connections, so each host gets
  /// one, and more only after a long request has passed. Never in `smallPieces`: a trial may bring that much and still not end them.
  mutating func isSuspected(_ host: String) -> Bool {
    let isFirst = opened.insert(host).inserted
    return mode(for: host) == .smallPieces || !isFirst && !passed.contains(host)
  }

  /// `enoughToPass` bytes have come on one connection.
  mutating func hasPassed(_ host: String) { passed.insert(host) }

  /// A long request has passed, and nothing speaks against the host since.
  func isProven(_ host: String) -> Bool { passed.contains(host) && mode(for: host) == .normal }

  /// Since when it is proven that the network silences the host: a small piece has passed, and it was hardly an outage.
  func silencedSince(_ host: String) -> Date? {
    if case .smallPieces(let since, _, false, _) = entries[host] { since } else { nil }
  }

  var silencedHosts: [String] { entries.keys.filter { silencedSince($0) != nil } }

  /// Silenced on this network at an earlier time. The first trial comes as after a fresh verdict. `false`: a long request has passed
  /// since the start, so it is not true any more.
  mutating func restore(_ host: String, at now: Date) -> Bool {
    guard !passed.contains(host) else { return false }
    if silencedSince(host) == nil { entries[host] = .smallPieces(since: now, isTried: false) }
    return true
  }

  /// Whether one normal request may be tried on a host that is in `smallPieces`.
  func isTrialDue(for host: String, at now: Date) -> Bool {
    guard case .smallPieces(let since?, let isTried, let isWeak, _) = entries[host] else { return false }
    // Also after the clock was set back.
    let pause = isTried ? Self.trialAfter : isWeak ? Self.weakTrialAfter : Self.firstTrialAfter
    return abs(now.timeIntervalSince(since)) >= pause
  }

  /// Small pieces without proof, and no trial has gone silent yet.
  func isWeak(_ host: String) -> Bool {
    if case .smallPieces(_, _, true, _) = entries[host] { true } else { false }
  }
}

/// The policy shared by all fetchers and the `BodyLoader`. With a file it knows the silenced hosts of each network over a restart.
public actor HostPolicyStore {
  private struct Shared {
    var policy = HostPolicy()
    var lastPath: NetworkPath?
    /// `nil` without a file: then every network is new.
    var memory: HostMemory?
    var isSaveScheduled = false
  }

  // Behind a lock and not the actor's isolation, so that a fetcher decides without an `await` in the middle.
  private let shared = Mutex(Shared())
  private let now: @Sendable () -> Date
  private let file: URL?
  private let saveDelay: TimeInterval
  /// Serial, so that an older state never replaces a newer one.
  private let saving = DispatchQueue(label: "kotcast.host-policy", qos: .utility)

  /// A file that is missing or cannot be read is an empty one. Without a file nothing is remembered.
  public init(file: URL? = nil) {
    self.init(file: file, now: { Date() })
  }

  init(file: URL? = nil, saveDelay: TimeInterval = 1, now: @escaping @Sendable () -> Date) {
    self.now = now
    self.file = file
    self.saveDelay = saveDelay
    guard let file else { return }
    let memory = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(HostMemory.self, from: $0) }
    shared.withLock { $0.memory = memory ?? HostMemory() }
  }

  public func mode(for host: String) -> HostPolicy.Mode {
    currentMode(for: host)
  }

  nonisolated func currentMode(for host: String) -> HostPolicy.Mode {
    shared.withLock { $0.policy.mode(for: host) }
  }

  nonisolated func isTrialDue(for host: String) -> Bool {
    shared.withLock { $0.policy.isTrialDue(for: host, at: now()) }
  }

  nonisolated func isSuspected(_ host: String) -> Bool { shared.withLock { $0.policy.isSuspected(host) } }

  nonisolated func hasPassed(_ host: String) { shared.withLock { $0.policy.hasPassed(host) } }

  nonisolated func isProven(_ host: String) -> Bool { shared.withLock { $0.policy.isProven(host) } }

  nonisolated func isWeak(_ host: String) -> Bool { shared.withLock { $0.policy.isWeak(host) } }

  nonisolated var date: Date { now() }

  nonisolated func record(
    host: String, mode: HostPolicy.Mode, outcome: HostPolicy.Outcome, received: Int64, sent: Date
  ) {
    change(host) { $0.record(host: host, mode: mode, outcome: outcome, received: received, sent: sent, at: now()) }
  }

  /// For all but the fetchers. A normal result of a host in small pieces would be judged as a trial, and trials are theirs.
  nonisolated func recordBody(
    host: String, mode: HostPolicy.Mode, outcome: HostPolicy.Outcome, received: Int64, sent: Date
  ) {
    change(host) {
      guard mode == .smallPieces || $0.mode(for: host) == .normal else { return }
      $0.record(host: host, mode: mode, outcome: outcome, received: received, sent: sent, at: now())
    }
  }

  nonisolated func redirected(from host: String, to final: String) {
    change(final) { $0.redirected(from: host, to: final) }
  }

  /// Every fetcher and the `BodyLoader` report every path; only a satisfied one that differs from the last satisfied one makes it forget.
  nonisolated func observe(_ path: NetworkPath) {
    guard path.isSatisfied else { return }
    remember { shared in
      let last = shared.lastPath
      if let last, !path.isSameNetwork(as: last) { shared.policy.networkChanged() }
      let network = path.following(last)
      shared.lastPath = network
      if network != last { recall(network, &shared) }
    }
  }

  /// What was learned about this network before, and what was learned since the start, while nobody could say which one it is.
  private nonisolated func recall(_ network: NetworkPath, _ shared: inout Shared) {
    guard let known = shared.memory?.hosts(on: network, at: now()) else { return }
    for host in known.keys where !shared.policy.restore(host, at: now()) { shared.memory?.set(host, nil, on: network) }
    // The others keep their date: to be recalled is no proof.
    for host in shared.policy.silencedHosts where known[host] == nil {
      shared.memory?.set(host, shared.policy.silencedSince(host), on: network)
    }
  }

  /// Every result about a host goes through here, so that a proven verdict, and the end of one, is remembered.
  private nonisolated func change(_ host: String, _ change: (inout HostPolicy) -> Void) {
    remember { shared in
      let before = shared.policy.silencedSince(host)
      change(&shared.policy)
      let after = shared.policy.silencedSince(host)
      if after != before, let network = shared.lastPath { shared.memory?.set(host, after, on: network) }
    }
  }

  // MARK: - File

  private nonisolated func remember(_ change: (inout Shared) -> Void) {
    let schedule = shared.withLock { shared in
      let before = shared.memory
      change(&shared)
      guard shared.memory != before, !shared.isSaveScheduled else { return false }
      shared.isSaveScheduled = true
      return true
    }
    // Holds the instance until it has run.
    if schedule { saving.asyncAfter(deadline: .now() + saveDelay) { self.save() } }
  }

  /// Not synced: what a power loss takes is learned again. After an error the next change writes everything.
  private nonisolated func save() {
    let memory = shared.withLock { shared in
      shared.isSaveScheduled = false
      return shared.memory
    }
    guard let file, let memory, let data = try? JSONEncoder().encode(memory) else { return }
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? data.write(to: file, options: .atomic)
  }
}
