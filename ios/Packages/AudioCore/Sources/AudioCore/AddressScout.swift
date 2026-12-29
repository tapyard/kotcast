import Foundation
import Synchronization

/// Where the redirects of episodes lead, asked before anybody plays them: a redirect may keep a listener waiting for its answer, while the
/// host of the file answers at once. One byte for each episode, one at a time. Kept in memory: such an address may expire within hours, and
/// then the redirect is asked as always.
public final class AddressScout: Sendable {
  private static let goodFor: Duration = .seconds(3 * 3600)
  private static let patience: Duration = .seconds(20)

  private struct Known {
    var url: URL
    var at: ContinuousClock.Instant
  }

  private let transport: any Transport
  private let policy: HostPolicyStore
  private let known = Mutex<[EpisodeID: Known]>([:])

  /// `transport`: that of the fetchers, which is closed while mobile data is not allowed.
  public init(transport: any Transport, policy: HostPolicyStore) {
    self.transport = transport
    self.policy = policy
  }

  /// It may hold a token: never log it.
  public func address(of id: EpisodeID) -> URL? {
    known.withLock { known in known[id].flatMap { ContinuousClock.now - $0.at < Self.goodFor ? $0.url : nil } }
  }

  func learn(_ url: URL, of id: EpisodeID) { known.withLock { $0[id] = Known(url: url, at: .now) } }

  /// Returns at the first episode that must not be asked about any more.
  @MainActor func look(for ids: [EpisodeID], source: (EpisodeID) -> any AudioSource, while mayAsk: () -> Bool) async {
    for id in ids where address(of: id) == nil {
      guard mayAsk() else { return }
      guard let url = try? await source(id).url(refresh: false), !url.isOfServer, let host = url.host(), policy.currentMode(for: host) == .normal,
        let final = await ask(url, host)
      else { continue }
      learn(final, of: id)
    }
  }

  private func ask(_ url: URL, _ host: String) async -> URL? {
    await withTaskGroup(of: URL?.self) { group in
      group.addTask { [transport, policy] in
        let request = RangeRequest(url: url, range: 0..<1, isHostSuspected: policy.isSuspected(host))
        guard let events = try? await transport.send(request).first(where: { _ in true }), case .head(let head) = events,
          head.status == 206, Fetcher.canBeAudio(head.info.mimeType)
        else { return nil }
        return head.finalURL == url ? nil : head.finalURL
      }
      group.addTask {
        try? await Task.sleep(for: Self.patience)
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }
}
