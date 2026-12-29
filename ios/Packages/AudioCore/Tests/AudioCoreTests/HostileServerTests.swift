import Foundation
import Testing

@testable import AudioCore

private let perSecond = Double(AudioFixtures.toneBytesPerSecond)
/// Little more than real time, so that not much stock builds up before the next fault.
private let lineSpeed = 1.5 * perSecond
private let trickleSpeed = 0.1 * perSecond
/// `KOTCAST_HOSTILE=1` adds the long passes.
private let isFullRun = ProcessInfo.processInfo.environment["KOTCAST_HOSTILE"] != nil

/// What `Fixtures/hostile-server.py` can do to the traffic. In a row the trickle comes first: it needs a download under way,
/// and after the resets the fetcher may be in a pause between two attempts.
private enum Spoil: String, CaseIterable {
  case trickle, mute, headers, body, reset
}

/// `Fixtures/hostile-server.py` in a process of its own, serving `tone.mp3`: the real transport, the real TCP, and nothing of
/// it on the threads of the test.
@MainActor private final class HostileServer {
  struct Report: Decodable {
    /// By mode: the requests that arrived in it and the answers that were under way when it began.
    var met: [String: Int]
    /// Ranges of at most 8192 bytes.
    var small: Int
    /// Connections that the network silenced.
    var silenced: Int
    var agents: [String]
  }

  static let python = ["/usr/bin/python3", "/opt/homebrew/bin/python3"].first {
    FileManager.default.isExecutableFile(atPath: $0)
  }

  let url: URL
  /// Every request and what became of it.
  let log = FileManager.default.temporaryDirectory.appending(path: "hostile-server-\(UUID().uuidString).log")
  private let process = Process()
  private let commands = Pipe()
  private let answers = Pipe()

  init(python: String) throws {
    signal(SIGPIPE, SIG_IGN)  // a server that died shows as a failed test, not as a killed one
    let files = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    FileManager.default.createFile(atPath: log.path, contents: nil)
    process.executableURL = URL(filePath: python)
    process.arguments = [
      "-I", files.appending(path: "hostile-server.py").path, files.appending(path: "tone.mp3").path,
      "\(lineSpeed)", "\(trickleSpeed)",
    ]
    process.standardInput = commands
    process.standardOutput = answers
    process.standardError = try FileHandle(forWritingTo: log)
    try process.run()
    let port = try Self.line(answers).split(separator: " ").last.flatMap { Int($0) }
    url = URL(string: "http://127.0.0.1:\(try #require(port, "the server did not start, see its log"))/tone.mp3")!
  }

  deinit { process.terminate() }

  var isRunning: Bool { process.isRunning }

  func send(_ command: String) {
    try? commands.fileHandleForWriting.write(contentsOf: Data("\(command)\n".utf8))
  }

  func report() throws -> Report {
    send("report")
    return try JSONDecoder().decode(Report.self, from: Data(Self.line(answers).utf8))
  }

  /// The server answers only when asked, and at once, so waiting here is short.
  private static func line(_ pipe: Pipe) throws -> String {
    var line = Data()
    while line.last != UInt8(ascii: "\n") {
      let more = pipe.fileHandleForReading.availableData
      try #require(!more.isEmpty, "the server is gone")
      line.append(more)
    }
    return String(decoding: line.dropLast(), as: UTF8.self)
  }
}

/// The player, the real transport and the hostile server. No `OutageTransport`, and the system reports no change of network:
/// only the bytes tell.
@MainActor private struct HostileLift {
  let server: HostileServer
  let judge: Lift

  /// `networkSilences` from the first byte on, and then the start is judged too.
  init(_ python: String, networkSilences: Bool = false) async throws {
    server = try HostileServer(python: python)
    if networkSilences { server.send(Self.silences) }
    judge = try await Lift(
      url: server.url, length: 600, seed: networkSilences ? 1 : 0, transport: URLSessionTransport(),
      network: TestNetwork())
    if !networkSilences { try await judge.settle(for: 3) }
  }

  /// What a provider's DPI does (the server is as well as before): a connection passes 16 KB, then goes silent without a
  /// reset, while new connections pass at the same moment.
  static let silences = "network-silences"
  static let passes = "network-passes"

  /// The network is switched, or stays as it is with `nil`, and the player is watched for that long.
  func watchNetwork(_ name: String, switching command: String?, for seconds: TimeInterval) async throws -> Lift.Outcome {
    try await judge.outage(
      after: 0, .lasting(seconds),
      Lift.Fault(name: " \(name)", begin: { [server] in if let command { server.send(command) } }, end: {}))
  }

  /// The faults one after another, then all is well. The first lasts until the stock is gone and 7 s more, longer than the
  /// fetcher's 6 s stall rule; so does each later one. With `between` the line is well for that long between two faults, too
  /// short to build up a stock.
  @discardableResult func fault(_ spoils: [Spoil], between: TimeInterval? = nil) async throws -> Lift.Outcome {
    var steps: [(lasting: TimeInterval, begin: @MainActor () -> Void)] = []
    for spoil in spoils.dropFirst() {
      if let between { steps.append((between, { [server] in server.send("ok") })) }
      steps.append((7, { [server] in server.send(spoil.rawValue) }))
    }
    let names = spoils.map(\.rawValue).joined(separator: between == nil ? ">" : ">ok>")
    // A server that died looks like a player that stays silent.
    defer { #expect(server.isRunning, "the hostile server died, see \(server.log.path)") }
    return try await judge.outage(
      after: 2, .beyond(7),
      Lift.Fault(
        name: " \(names)", begin: { [server] in server.send(spoils[0].rawValue) }, then: steps,
        end: { [server] in server.send("ok") }))
  }

  /// What the server saw: every mode was really met, and the player itself never asked for anything.
  func checkServer(_ spoils: [Spoil]) throws -> HostileServer.Report {
    let report = try server.report()
    for spoil in spoils { #expect(report.met[spoil.rawValue, default: 0] > 0, "no request met \(spoil)") }
    #expect(!report.agents.contains { $0.contains("AppleCoreMedia") }, "\(report.agents)")
    return report
  }
}

@MainActor private func python() -> String? {
  if HostileServer.python == nil {
    Issue.record("NOT RUN: python3 is missing, and with it the test of the player against a hostile server")
  }
  return HostileServer.python
}

/// The short run of the default suite: all faults in a row, once. `LiftTests` declares it, after its own tests.
@MainActor func hostileServerFaultsInARow() async throws {
  guard let python = python() else { return }
  let lift = try await HostileLift(python)
  try await lift.fault(Spoil.allCases)
  try await lift.judge.checkSavedPlace()
  _ = try lift.checkServer(Spoil.allCases)
}

private func range(_ values: [TimeInterval]) -> String {
  guard let low = values.min(), let high = values.max() else { return "-" }
  return String(format: "%.2f–%.2f", low, high)
}

/// The whole chain against a server and a network that spoil real traffic: no answer, silence after the headers or in the
/// middle of a body with the connection open, resets, a trickle, a network that silences connections, and recovery. Judged by
/// `Lift`, as the lift test is.
///
/// Parts of this are covered without a player by `TransportTests.stallAfterSendsThatManyBytesThenNothing`,
/// `anOfflineServerCutsAndRefuses` and `FetcherTests.aSilencedHostCompletesInSmallPieces`.
extension LiftTests {
  /// The long runs. Inside `LiftTests`, so that they never play beside the players of the lift, whose limits are tight.
  @MainActor @Suite struct HostileServerTests {
    /// Every fault three times, then all of them in a row, directly and with short recoveries. The first time on a clean
    /// network, the second time on one that silences connections from the start.
    @Test(.enabled(if: isFullRun), arguments: [false, true]) func theSoundComesBackAfterEveryFault(
      networkSilences: Bool
    ) async throws {
      guard let python = python() else { return }
      let lift = try await HostileLift(python, networkSilences: networkSilences)
      let network = networkSilences ? "network silences after 16 KB" : "clean network"
      var results: [(name: String, outcomes: [Lift.Outcome])] = Spoil.allCases.map { ($0.rawValue, []) }
      var start: Lift.Outcome?
      print("hostile: \(network), server log \(lift.server.log.path)")
      if networkSilences {
        start = try await lift.watchNetwork("the network silences from the start", switching: nil, for: 30)
        #expect(lift.judge.hostMode == .smallPieces)
      }
      for _ in 1...3 {
        for (index, spoil) in Spoil.allCases.enumerated() {
          results[index].outcomes.append(try await lift.fault([spoil]))
        }
      }
      results.append(("all in a row", [try await lift.fault(Spoil.allCases)]))
      results.append(("all, 1.5 s well between", [try await lift.fault(Spoil.allCases, between: 1.5)]))
      try await lift.judge.checkSavedPlace()

      let report = try lift.checkServer(Spoil.allCases)
      if networkSilences {
        #expect(report.silenced > 0)
        #expect(lift.judge.hostMode == .smallPieces)
      }
      var table = "hostile, \(network): fault | runs | failed | s from recovery to sound | s from 4 s on disk to sound\n"
      for (name, outcomes) in results {
        table += "hostile, \(network): \(name) | \(outcomes.count) | \(outcomes.count { !$0.faults.isEmpty }) | "
        table += "\(range(outcomes.compactMap(\.recovery))) | \(range(outcomes.compactMap(\.late)))\n"
      }
      if let start { table += line(network, "the network silences from the start", start) }
      table += "hostile, \(network): host mode at the end \(lift.judge.hostMode), small requests \(report.small), "
      table += "silenced connections \(report.silenced), met by mode \(report.met.sorted { $0.key < $1.key })"
      print(table)
    }

    /// The DPI of a provider may start and stop at any time on the same network. A player of its own: after other faults the
    /// host may be in small pieces already, and those pass.
    @Test(.enabled(if: isFullRun)) func theNetworkStartsToSilenceDuringPlayback() async throws {
      guard let python = python() else { return }
      let lift = try await HostileLift(python)
      let network = "switched during playback"
      print("hostile: \(network), server log \(lift.server.log.path)")
      _ = try await lift.watchNetwork("a clean network", switching: nil, for: 5)
      #expect(lift.judge.hostMode == .normal)
      let on = try await lift.watchNetwork("the network starts to silence", switching: HostileLift.silences, for: 40)
      #expect(lift.judge.hostMode == .smallPieces)
      let off = try await lift.watchNetwork("the network passes again", switching: HostileLift.passes, for: 10)
      try await lift.judge.checkSavedPlace()
      #expect(try lift.checkServer([]).silenced > 0)
      print(line(network, "the network starts to silence", on) + line(network, "the network passes again", off))
    }

    /// One connection drops to a tenth of what the sound needs and stays so, while a new one would be fast: a weak radio link, or a
    /// network that throttles. Nothing is ever silent for long, so no rule about silence helps.
    @Test(.enabled(if: isFullRun)) func aConnectionThatStaysSlowIsReplaced() async throws {
      guard let python = python() else { return }
      let lift = try await HostileLift(python)
      let network = "one connection crawls"
      print("hostile: \(network), server log \(lift.server.log.path)")
      // The first request is short; the long one after it is the one to slow down.
      _ = try await lift.watchNetwork("a clean network", switching: nil, for: 15)
      var table = ""
      for round in 1...3 {
        let outcome = try await lift.watchNetwork("it crawls", switching: "crawl", for: 60)
        table += line(network, "round \(round)", outcome)
        // Without the rival: a burst of 4 s every 30 s or more.
        #expect(outcome.longestStop < 12, "round \(round)")
        #expect(outcome.stops <= 2, "round \(round)")
      }
      try await lift.judge.checkSavedPlace()
      #expect(try lift.server.report().met["crawl", default: 0] >= 3, "nothing was under way")
      print(table)
    }

    private func line(_ network: String, _ name: String, _ outcome: Lift.Outcome) -> String {
      "hostile, \(network): \(name) | stops \(outcome.stops), longest \(String(format: "%.2f", outcome.longestStop)) s, "
        + "failed \(outcome.faults.isEmpty ? 0 : 1)\n"
    }
  }
}
