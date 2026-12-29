import Foundation
import Synchronization

/// Asks for the first bytes of an episode before iOS is trusted with the whole of it: a background download cannot be done in small
/// pieces, so it is only for a host that lets a long answer through on this network. Tells also where the file is and how long.
struct HostCheck: Sendable {
  enum Answer: Equatable, Sendable {
    case file(BackgroundLoader.Order.File)
    /// A silenced host, or an answer that is not a file of audio.
    case no
    /// Nobody said anything in time: it may be asked again.
    case unknown
  }

  /// More than a network lets pass that silences a connection (`HostPolicy.enoughToPass`).
  private static let length: Int64 = 98_304
  /// A redirect and a host without TLS 1.3 are three handshakes; on a loaded line 8 s were not enough for them (iPhone 13, 2026-12-25).
  private static let patience: Duration = .seconds(20)

  private final class Received: Sendable {
    let state: Mutex<(bytes: Int64, host: String, last: ContinuousClock.Instant)>
    init(_ host: String) { state = Mutex((0, host, .now)) }

    /// It began well and went silent, which is what a silencing network does.
    var isStalled: Bool { state.withLock { $0.bytes > 0 && ContinuousClock.now - $0.last >= Fetcher.stallLimit } }
  }

  let transport: any Transport
  let policy: HostPolicyStore

  func ask(_ url: URL) async -> Answer {
    // iOS knows neither the address of the server nor how to renew the key to it.
    if url.isOfServer { return .no }
    let host = url.host() ?? ""
    guard policy.currentMode(for: host) == .normal else { return .no }
    let sent = policy.date
    let received = Received(host)
    let answer = await withTaskGroup(of: Answer.self) { group in
      group.addTask { [transport, policy] in
        let request = RangeRequest(url: url, range: 0..<Self.length, isHostSuspected: policy.isSuspected(host))
        var file: BackgroundLoader.Order.File?
        do {
          for try await event in transport.send(request) {
            switch event {
            case .head(let head):
              guard head.status == 206, head.info.total > Self.length, Fetcher.canBeAudio(head.info.mimeType) else { return .no }
              file = BackgroundLoader.Order.File(url: head.finalURL, info: head.info)
              received.state.withLock { $0.host = head.finalURL.host() ?? host }
            case .data(let data): received.state.withLock { $0 = ($0.bytes + Int64(data.count), $0.host, .now) }
            }
          }
        } catch { return .unknown }
        return file.flatMap { Task.isCancelled ? nil : .file($0) } ?? .unknown
      }
      group.addTask {
        let end = ContinuousClock.now + Self.patience
        while !Task.isCancelled, ContinuousClock.now < end, !received.isStalled { try? await Task.sleep(for: .milliseconds(250)) }
        return .unknown
      }
      let first = await group.next() ?? .unknown
      group.cancelAll()
      return first
    }
    let (bytes, final, _) = received.state.withLock { $0 }
    if final != host { policy.redirected(from: host, to: final) }
    if case .file(let file) = answer {
      if file.url.scheme == "https" { policy.hasPassed(final) }
      policy.record(host: final, mode: .normal, outcome: .succeeded, received: bytes, sent: sent)
    } else if received.isStalled, bytes < HostPolicy.enoughToPass {
      policy.record(host: final, mode: .normal, outcome: .stalled, received: bytes, sent: sent)
      return .no
    }
    return answer
  }
}
