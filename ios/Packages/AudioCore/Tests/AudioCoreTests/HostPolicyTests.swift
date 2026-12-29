import Foundation
import Synchronization
import Testing
@testable import AudioCore

@Suite struct HostPolicyTests {
  private let host = "cdn.example.com"
  private let start = Date(timeIntervalSince1970: 1_000_000)
  private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

  private func afterStalls(_ count: Int) -> HostPolicy {
    var policy = HostPolicy()
    for _ in 0..<count {
      policy.record(host: host, mode: .normal, outcome: .stalled, received: 14_000, sent: start, at: start)
    }
    return policy
  }

  /// Two stalls, then a small piece that passed at `start`.
  private func confirmed() -> HostPolicy {
    var policy = afterStalls(2)
    policy.record(host: host, mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: start, at: start)
    return policy
  }

  @Test func oneStallKeepsNormalAndTwoSwitch() {
    #expect(afterStalls(1).mode(for: host) == .normal)
    #expect(afterStalls(2).mode(for: host) == .smallPieces)
    #expect(afterStalls(2).mode(for: "other.example.com") == .normal)
  }

  @Test func aHostGetsOneConnectionOfTheUsualKindUntilALongRequestPasses() {
    var policy = HostPolicy()
    func ask(_ name: String? = nil) -> Bool { policy.isSuspected(name ?? host) }
    #expect([ask(), ask(), ask()] == [false, true, true])
    #expect(!ask("other.example.com"))
    policy.hasPassed(host)
    #expect([ask(), ask(), ask()] == [false, false, false])
    // The network may begin to silence it at any time.
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 14_000, sent: start, at: start)
    #expect(ask())
    policy.networkChanged()
    #expect([ask(), ask()] == [false, true])
  }

  @Test func aRedirectTargetWasGreetedToo() {
    var policy = HostPolicy()
    let first = policy.isSuspected(host)
    policy.redirected(from: host, to: "edge.example.com")
    let next = policy.isSuspected("edge.example.com")
    #expect(!first && next)
  }

  @Test func aStallAfterEnoughBytesStartsTheCountAnew() {
    var policy = afterStalls(1)
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 65_536, sent: start, at: start)
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 65_535, sent: start, at: start)
    #expect(policy.mode(for: host) == .normal)
  }

  @Test func aFailureIsNotAStall() {
    var policy = afterStalls(1)
    for _ in 0..<5 { policy.record(host: host, mode: .normal, outcome: .failed, received: 0, sent: start, at: start) }
    #expect(policy.mode(for: host) == .normal)
  }

  @Test func fourPiecesStalledTogetherWereAnOutage() {
    var policy = afterStalls(2)
    for _ in 0..<4 { policy.record(host: host, mode: .smallPieces, outcome: .stalled, received: 0, sent: start, at: start) }
    #expect(policy.mode(for: host) == .normal)
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: start, at: start)
    #expect(policy.mode(for: host) == .normal, "the pieces did not count as normal stalls")
  }

  @Test func confirmedSmallPiecesSurviveAStall() {
    var policy = confirmed()
    for _ in 0..<4 { policy.record(host: host, mode: .smallPieces, outcome: .stalled, received: 0, sent: at(5), at: at(5)) }
    #expect(policy.mode(for: host) == .smallPieces)
  }

  /// A network cuts every connection at 10 to 20 KB. An outage ends them anywhere, and then the pieces prove only that it is over.
  @Test(arguments: [([Int64(14_000), 20_480], false), ([10_017, 17_133], false), ([0, 0], true), ([14_000, 0], true), ([38_656, 0], true)])
  func aVerdictWithoutTheUsualCutsGetsItsTrialSoon(received: [Int64], isWeak: Bool) {
    var policy = HostPolicy()
    for bytes in received { policy.record(host: host, mode: .normal, outcome: .stalled, received: bytes, sent: start, at: start) }
    #expect(policy.mode(for: host) == .smallPieces, "as soon as ever")
    #expect(!policy.isTrialDue(for: host, at: at(1_000)), "not before a piece has passed")
    policy.record(host: host, mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: start, at: start)
    #expect(policy.isWeak(host) == isWeak)
    #expect(!policy.isTrialDue(for: host, at: at(isWeak ? 9 : 59)) && policy.isTrialDue(for: host, at: at(isWeak ? 10 : 60)))
    // The trial decides: after it the verdict is as good as any.
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 14_000, sent: at(60), at: at(66))
    #expect(!policy.isWeak(host) && !policy.isTrialDue(for: host, at: at(665)) && policy.isTrialDue(for: host, at: at(666)))
  }

  /// The next outage may well end the trial. On a slow line that is long before it has brought 256 KB.
  @Test func anOutageDuringTheTrialOfAWeakVerdictDoesNotCostTenMinutes() {
    var weak = HostPolicy()
    for _ in 1...2 { weak.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: start, at: start) }
    weak.record(host: host, mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: start, at: start)

    var policy = weak
    policy.record(host: host, mode: .normal, outcome: .failed, received: 23_808, sent: at(10), at: at(15))
    #expect(policy.mode(for: host) == .smallPieces && policy.isWeak(host))
    #expect(!policy.isTrialDue(for: host, at: at(24)) && policy.isTrialDue(for: host, at: at(25)), "an error says nothing")
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 65_535, sent: at(25), at: at(30))
    #expect(!policy.isWeak(host) && !policy.isTrialDue(for: host, at: at(629)), "silence does")

    for outcome in [HostPolicy.Outcome.stalled, .failed] {
      var policy = weak
      policy.record(host: host, mode: .normal, outcome: outcome, received: 65_536, sent: at(10), at: at(15))
      #expect(policy.mode(for: host) == .normal, "so much passes on no silenced connection")
    }
  }

  /// Some networks cut with an error. Such trials would go on for ever.
  @Test(arguments: [(14_000, true), (100, false)]) func twoErrorsInARowWhereItCutsCloseTheHost(received: Int64, isClosed: Bool) {
    var policy = HostPolicy()
    for _ in 1...2 { policy.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: start, at: start) }
    policy.record(host: host, mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: start, at: start)
    for (time, received) in [(10.0, 14_000), (20, 100), (30, 14_000), (40, received)] {
      #expect(policy.isWeak(host) && policy.isTrialDue(for: host, at: at(time)))
      policy.record(host: host, mode: .normal, outcome: .failed, received: received, sent: at(time), at: at(time))
    }
    #expect(policy.isWeak(host) == !isClosed && policy.isTrialDue(for: host, at: at(639)) == !isClosed)
  }

  @Test func theFirstTrialComesAfterAMinuteAndEndsTheSmallPieces() {
    var policy = confirmed()
    #expect(!policy.isTrialDue(for: host, at: at(59)))
    policy.record(host: host, mode: .normal, outcome: .succeeded, received: 262_144, sent: at(59), at: at(59))
    #expect(policy.mode(for: host) == .smallPieces, "a late result of the old mode")

    policy.record(host: host, mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: at(50), at: at(50))
    #expect(policy.isTrialDue(for: host, at: at(60)), "only the first piece starts the minute")
    policy.record(host: host, mode: .normal, outcome: .succeeded, received: 262_144, sent: at(61), at: at(61))
    #expect(policy.mode(for: host) == .normal)
  }

  @Test func requestsSilentTogetherAreOneStall() {
    var policy = HostPolicy()
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: at(0), at: at(6))
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: at(5), at: at(11))
    #expect(policy.mode(for: host) == .normal)
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: at(6), at: at(12))
    #expect(policy.mode(for: host) == .smallPieces)
  }

  @Test func aClockSetBackDoesNotHideStalls() {
    var policy = HostPolicy()
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: at(3_600), at: at(3_606))
    policy.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: at(7), at: at(13))
    #expect(policy.mode(for: host) == .smallPieces)
  }

  @Test(arguments: [HostPolicy.Outcome.stalled, .failed, .succeeded])
  func aTrialThatDoesNotPassWaitsTenMinutes(outcome: HostPolicy.Outcome) {
    var policy = confirmed()
    policy.record(host: host, mode: .normal, outcome: outcome, received: 262_143, sent: at(700), at: at(700))
    #expect(policy.mode(for: host) == .smallPieces)
    #expect(!policy.isTrialDue(for: host, at: at(1_299)))
    #expect(policy.isTrialDue(for: host, at: at(1_300)))
  }

  @Test func aChangeOfNetworkForgets() {
    var policy = confirmed()
    policy.networkChanged()
    #expect(policy.mode(for: host) == .normal)
  }

  @Test func aRedirectTakesTheKnowledgeAlong() {
    var policy = afterStalls(2)
    policy.redirected(from: host, to: "edge.example.com")
    #expect(policy.mode(for: "edge.example.com") == .smallPieces)
  }

  @Test func theStoreForgetsOnlyOnAnotherNetwork() async {
    let store = HostPolicyStore()
    let wifi = NetworkPath(isSatisfied: true, interfaces: ["wifi"], gateways: ["192.168.1.1", "fe80::1"])
    store.observe(wifi)
    for _ in 0..<2 { store.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: store.date) }

    store.observe(NetworkPath(isSatisfied: false))
    store.observe(NetworkPath(isSatisfied: true, interfaces: ["wifi"]))
    store.observe(NetworkPath(isSatisfied: true, interfaces: ["wifi"], gateways: ["192.168.1.1"]))
    store.observe(wifi)
    #expect(await store.mode(for: host) == .smallPieces, "the same network, lost and regained")

    store.observe(NetworkPath(isSatisfied: true, interfaces: ["wifi"], gateways: ["10.0.0.1"]))
    #expect(await store.mode(for: host) == .normal)
    store.observe(wifi)
    #expect(await store.mode(for: host) == .normal, "without a file nothing is remembered")
  }
}

/// The verdicts of the store over a restart.
@Suite struct HostPolicyFileTests {
  private final class Folder: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(path: "HostPolicyTests-\(UUID().uuidString)")
    deinit { try? FileManager.default.removeItem(at: url) }
    var file: URL { url.appending(path: "hosts.json") }
  }

  private let host = "cdn.example.com"
  private let start = Date(timeIntervalSince1970: 1_000_000)
  private let folder = Folder()
  private let home = NetworkPath(isSatisfied: true, interfaces: ["wifi"], gateways: ["192.168.1.1"])
  private let cafe = NetworkPath(isSatisfied: true, interfaces: ["wifi"], gateways: ["10.0.0.1"])

  private func store(at seconds: TimeInterval = 0) -> HostPolicyStore {
    let date = start.addingTimeInterval(seconds)
    return HostPolicyStore(file: folder.file, saveDelay: 0) { date }
  }

  private func silence(_ host: String, _ store: HostPolicyStore, received: Int64 = 14_000) {
    for _ in 0..<2 { store.record(host: host, mode: .normal, outcome: .stalled, received: received, sent: store.date) }
    store.record(host: host, mode: .smallPieces, outcome: .succeeded, received: 8_192, sent: store.date)
  }

  private func isSaved(_ condition: (String) -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition((try? String(contentsOf: folder.file, encoding: .utf8)) ?? "") {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  /// A store that has learned at home that the host is silenced, and is gone.
  private func learnt() async throws {
    let first = store()
    first.observe(home)
    silence(host, first)
    try await isSaved { $0.contains(host) }
  }

  @Test func aProvenVerdictComesBackOnItsNetworkOnly() async throws {
    try await learnt()
    let next = store(at: 3_600)
    #expect(next.currentMode(for: host) == .normal)
    next.observe(home)
    #expect(next.currentMode(for: host) == .smallPieces && next.isSuspected(host) && !next.isWeak(host))
    #expect(next.currentMode(for: "other.example.com") == .normal)
    next.observe(cafe)
    #expect(next.currentMode(for: host) == .normal && !next.isSuspected(host))
    next.observe(home)
    #expect(next.currentMode(for: host) == .smallPieces, "also after a change of network")
  }

  @Test func theTrialComesAfterAMinuteAndTakesTheVerdictBack() async throws {
    try await learnt()
    let seconds = Mutex(3_600.0)
    let next = HostPolicyStore(file: folder.file, saveDelay: 0) { [start] in start.addingTimeInterval(seconds.withLock { $0 }) }
    next.observe(home)
    #expect(!next.isTrialDue(for: host))
    seconds.withLock { $0 += 60 }
    #expect(next.isTrialDue(for: host))
    next.record(host: host, mode: .normal, outcome: .succeeded, received: 262_144, sent: next.date)
    #expect(next.currentMode(for: host) == .normal)
    try await isSaved { !$0.isEmpty && !$0.contains(host) }
    let last = store(at: 3_700)
    last.observe(home)
    #expect(last.currentMode(for: host) == .normal)
  }

  @Test func whatIsNotProvenIsNotSaved() async throws {
    let first = store()
    first.observe(home)
    silence("weak.example.com", first, received: 0)
    for _ in 0..<2 {
      first.record(host: "new.example.com", mode: .normal, outcome: .stalled, received: 14_000, sent: first.date)
    }
    #expect(first.currentMode(for: "weak.example.com") == .smallPieces && first.currentMode(for: "new.example.com") == .smallPieces)
    silence(host, first)
    try await isSaved { $0.contains(host) }
    try await isSaved { !$0.contains("weak") && !$0.contains("new.") }
  }

  /// The first requests go out before the system names the network, and its gateway may come later still.
  @Test func aLatePathLosesNothing() async throws {
    try await learnt()
    let next = store(at: 60)
    _ = next.isSuspected(host)
    next.record(host: host, mode: .normal, outcome: .stalled, received: 0, sent: next.date)
    silence("late.example.com", next)
    next.observe(NetworkPath(isSatisfied: true, interfaces: ["wifi"]))
    #expect(next.currentMode(for: host) == .normal, "no gateway, no network")
    next.observe(home)
    #expect(next.currentMode(for: host) == .smallPieces && next.currentMode(for: "late.example.com") == .smallPieces)
    try await isSaved { $0.contains(host) && $0.contains("late.example.com") }
  }

  @Test func aHostThatHasPassedBeforeThePathCameStaysNormal() async throws {
    try await learnt()
    let next = store(at: 60)
    next.record(host: host, mode: .normal, outcome: .succeeded, received: 70_000, sent: next.date)
    next.hasPassed(host)
    next.observe(home)
    #expect(next.currentMode(for: host) == .normal)
    try await isSaved { !$0.isEmpty && !$0.contains(host) }
  }

  @Test func theProxyIsAnotherNetworkAndIsNotRemembered() async throws {
    try await learnt()
    var proxied = home
    proxied.interfaces.insert("proxy 1")
    let next = store(at: 60)
    next.observe(proxied)
    #expect(next.currentMode(for: host) == .normal)
    silence("proxied.example.com", next)
    next.observe(home)
    #expect(next.currentMode(for: host) == .smallPieces && next.currentMode(for: "proxied.example.com") == .normal)
    silence("last.example.com", next)
    try await isSaved { $0.contains("last.example.com") }
    try await isSaved { !$0.contains("proxied") && !$0.contains("proxy") }
  }

  @Test func theHostBehindARedirectIsRememberedToo() async throws {
    let first = store()
    first.observe(home)
    silence(host, first)
    first.redirected(from: host, to: "edge.example.com")
    try await isSaved { $0.contains("edge.example.com") }
  }

  @Test func aBrokenFileIsAnEmptyOne() async throws {
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    try Data("{\"networks\":[{\"hosts\":3".utf8).write(to: folder.file)
    let first = store()
    first.observe(home)
    #expect(first.currentMode(for: host) == .normal)
    silence(host, first)
    try await isSaved { $0.contains(host) }
    let next = store()
    next.observe(home)
    #expect(next.currentMode(for: host) == .smallPieces)
  }

  /// Many results in a short time are one write.
  @Test func aBurstIsWrittenOnce() async throws {
    let first = HostPolicyStore(file: folder.file, saveDelay: 0.5) { [start] in start }
    first.observe(home)
    silence("a.example.com", first)
    silence("b.example.com", first)
    #expect(!FileManager.default.fileExists(atPath: folder.file.path), "nobody waits for the disk")
    try await isSaved { $0.contains("a.example.com") && $0.contains("b.example.com") }
  }
}

@Suite struct HostMemoryTests {
  private let start = Date(timeIntervalSince1970: 1_000_000)
  private func wifi(_ gateways: String...) -> NetworkPath {
    NetworkPath(isSatisfied: true, interfaces: ["wifi"], gateways: Set(gateways))
  }

  @Test func theOldestHostsAndNetworksGo() {
    var memory = HostMemory()
    for number in 0..<60 { memory.set("h\(number)", start.addingTimeInterval(Double(number)), on: wifi("home")) }
    let hosts = memory.hosts(on: wifi("home"), at: start)
    #expect(hosts.count == 50 && hosts["h9"] == nil && hosts["h10"] != nil)
    for number in 0..<20 { memory.set("h", start.addingTimeInterval(Double(100 + number)), on: wifi("\(number)")) }
    #expect(memory.hosts(on: wifi("home"), at: start).isEmpty)
    #expect((0..<20).allSatisfy { memory.hosts(on: wifi("\($0)"), at: start).count == 1 })
  }

  @Test func gatewaysThatComeOneByOneAreOneNetwork() {
    var memory = HostMemory()
    memory.set("a", start, on: wifi("v4"))
    memory.set("b", start, on: wifi("v6"))
    #expect(Set(memory.hosts(on: wifi("v4", "v6"), at: start).keys) == ["a", "b"])
    #expect(memory.hosts(on: wifi("v6"), at: start).count == 2)
    var other = wifi("v6")
    other.interfaces = ["wifi", "other"]
    #expect(memory.hosts(on: other, at: start).isEmpty && memory.hosts(on: wifi(), at: start).isEmpty)
  }

  @Test func aVerdictEndsAfterAWeek() {
    var memory = HostMemory()
    memory.set("old", start, on: wifi("v4"))
    memory.set("new", start.addingTimeInterval(86_400), on: wifi("v4"))
    #expect(Set(memory.hosts(on: wifi("v4"), at: start.addingTimeInterval(7.5 * 86_400)).keys) == ["new"])
  }
}
