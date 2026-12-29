import AudioCore
import Foundation
import Observation

/// The one Audiobookshelf server the listener has entered, and the key to it. It tells `AppNetwork` both, so everything it says of the
/// server is true there as soon as it returns. After a start it is as it was, and nothing is asked for that.
@MainActor @Observable public final class ServerAccount {
  public enum State: Equatable, Sendable {
    case none, ready
    /// The server does not take the key any more. What is on the phone still plays.
    case needsLogin
  }

  public private(set) var state = State.none
  public var address: URL? { settings?.address }
  public var userName: String? { settings?.userName }
  /// Without a server, and while a login is needed, it throws `needsLogin`.
  public var client: any ServerAsking {
    AudiobookshelfClient(
      send: { [weak self] in try await self?.send($0) ?? { throw ServerError.needsLogin }() },
      renew: { [weak self] in try await self?.renewKey() }, device: { [weak self] in await self?.key?.device })
  }

  /// For `AppSettings.server`.
  @ObservationIgnored public var onSettings: (@MainActor (ServerSettings?) -> Void)?

  private var settings: ServerSettings?
  @ObservationIgnored private var key: ServerKey?
  @ObservationIgnored private var renewing: Task<Void, any Error>?
  @ObservationIgnored private var renewedAt: ContinuousClock.Instant?
  @ObservationIgnored private let network: AppNetwork
  @ObservationIgnored private let readKey: @MainActor () -> String?
  @ObservationIgnored private let writeKey: @MainActor (String?) -> Void
  @ObservationIgnored private let log = Log("server")

  /// So long after a new key a refusal is one of the key before it.
  private static let freshFor: Duration = .seconds(30)
  /// So long `https` may take before `http` is tried, and that before `https` gets all its time.
  private static let (firstLook, plainLook): (Duration, Duration) = (.seconds(6), .seconds(10))
  /// So long the listener may think about whether the app may look around in the home network. Until then iOS says that there is none.
  private static let permission: Duration = .seconds(20)

  /// `settings`: those that were kept. `readKey`, `writeKey`: one secret text; `nil` takes it away.
  public init(
    network: AppNetwork, settings: ServerSettings?, readKey: @escaping @MainActor () -> String?,
    writeKey: @escaping @MainActor (String?) -> Void
  ) {
    self.network = network
    self.settings = settings
    self.readKey = readKey
    self.writeKey = writeKey
    restore()
  }

  private func restore() {
    guard let settings else { return }
    key = settings.needsLogin ? nil : ServerKey(stored: readKey())
    state = key == nil ? .needsLogin : .ready
    network.setServer(address: settings.address, token: key?.access)
  }

  // MARK: - The listener

  /// Throws only `ServerError`. Until it has worked nothing changes. The password is not kept.
  public func connect(address typed: String, user: String, password: String) async throws {
    do {
      let address = try await find(typed)
      let request = try login(at: address, user, password)
      let answer = try await ask(request)
      switch answer.status {
      case 200: break
      case 400, 401: throw ServerError.wrongLogin
      default: throw ServerError.failed
      }
      guard let login = try? JSONDecoder().decode(ServerAnswer.Login.self, from: answer.data),
        let key = ServerKey(login.user, now: .now, device: self.key?.device ?? UUID())
      else { throw ServerError.failed }
      take(key)
      keep(ServerSettings(address: address, userName: login.user.username ?? user))
      state = .ready
      network.setServer(address: address, token: key.access)
      log.info("connected, the key runs out: \(key.refresh != nil)")
    } catch let error as ServerError {
      log.info("not connected: \(String(describing: error), privacy: .public)")
      throw error
    } catch {
      throw ServerError.failed
    }
  }

  /// At once on the phone; the server is told if it can be reached.
  public func disconnect() async {
    let (address, refresh) = (settings?.address, key?.refresh)
    (key, renewing, renewedAt) = (nil, nil, nil)
    writeKey(nil)
    keep(nil)
    state = .none
    network.setServer(address: nil, token: nil)
    guard let address, let refresh, var request = try? RangeRequest(json: address.appending(path: "logout"), method: "POST", body: [String: String]())
    else { return }
    request.headers["x-refresh-token"] = refresh
    _ = try? await network.ask(request, within: .seconds(5))
  }

  private func login(at address: URL, _ user: String, _ password: String) throws -> RangeRequest {
    var request = try RangeRequest(
      json: address.appending(path: "login"), method: "POST", body: ["username": user, "password": password])
    request.headers["x-return-tokens"] = "true"
    return request
  }

  private func keep(_ new: ServerSettings?) {
    guard new != settings else { return }
    settings = new
    onSettings?(new)
  }

  /// Kept before anything else: the one before it is worth nothing now.
  private func take(_ new: ServerKey) {
    writeKey(new.stored)
    (key, renewedAt) = (new, .now)
  }

  // MARK: - The address

  private enum Look: Equatable { case server(URL), other, silent, unreached, offline }

  private func find(_ typed: String) async throws -> URL {
    let choices = ServerAddress.choices(typed)
    guard let first = choices.first else { throw ServerError.notReached }
    let permission = ContinuousClock.now + Self.permission
    var looks = [await look(at: first, within: choices.count > 1 ? Self.firstLook : .seconds(30), permission)]
    if case .server(let url) = looks[0] { return url }
    if choices.count > 1 {
      looks.append(await look(at: choices[1], within: Self.plainLook, permission))
      if case .server(let url) = looks[1] { return url }
      if looks[0] == .silent {
        looks.append(await look(at: first, within: .seconds(30), permission))
        if case .server(let url) = looks[2] { return url }
      }
    }
    if looks.contains(.other) { throw ServerError.notAServer }
    throw looks.contains(.offline) ? ServerError.offline : .notReached
  }

  /// Whether a server is there. `/status` needs no login, and its redirects end where the server really is.
  private func look(at address: URL, within limit: Duration, _ permission: ContinuousClock.Instant) async -> Look {
    let request = RangeRequest(url: address.appending(path: "status"))
    while true {
      do {
        let answer = try await network.ask(request, within: limit)
        guard answer.status == 200, (try? JSONDecoder().decode(ServerAnswer.Status.self, from: answer.data))?.isAudiobookshelf == true,
          let root = ServerAddress.root(ofStatus: answer.finalURL)
        else { return .other }
        return .server(root)
      } catch BodyError.offline {
        guard network.state.isOnline, address.isInHomeNetwork else { return .offline }
        guard ContinuousClock.now < permission, (try? await Task.sleep(for: .seconds(1))) != nil else { return .unreached }
      } catch BodyError.timedOut {
        return .silent
      } catch {
        return .unreached
      }
    }
  }

  // MARK: - Requests of the client

  private func ask(_ request: RangeRequest) async throws -> SmallAnswer {
    do {
      return try await network.ask(request)
    } catch let error as BodyError {
      switch error {
      case .offline: throw ServerError.offline
      case .timedOut, .failed: throw ServerError.notReached
      default: throw ServerError.failed
      }
    }
  }

  private func send(_ request: RangeRequest) async throws -> Data {
    var used = try currentKey()
    if used.isRunningOut(at: .now) {
      // It still opens the door for a while, if the server only cannot make a new one now.
      do { try await renew(insteadOf: used) } catch ServerError.failed {}
      used = try currentKey()
    }
    var answer = try await ask(request)
    if answer.status == 401 {
      try await renew(insteadOf: used)
      answer = try await ask(request)
    }
    switch answer.status {
    case 200..<300: return answer.data
    case 403, 404: throw ServerError.notFound
    default:
      log.info("status \(answer.status)")
      throw ServerError.failed
    }
  }

  /// Before the phone was unlocked for the first time the Keychain is closed: then it is read later.
  private func currentKey() throws -> ServerKey {
    if key == nil, settings?.needsLogin == false { restore() }
    guard let key else { throw ServerError.needsLogin }
    return key
  }

  // MARK: - The key

  /// For the fetchers, which only know that they were refused.
  private func renewKey() async throws {
    let used = try currentKey()
    if renewing == nil, let renewedAt, ContinuousClock.now - renewedAt < Self.freshFor { return }
    try await renew(insteadOf: used)
  }

  /// One at a time for all: a key for the next one is good for one time. It goes on when the caller is cancelled.
  private func renew(insteadOf used: ServerKey) async throws {
    if let renewing { return try await renewing.value }
    guard try currentKey() == used else { return }
    let task = Task { try await askForKey(insteadOf: used) }
    renewing = task
    defer { if renewing == task { renewing = nil } }
    try await task.value
  }

  private func askForKey(insteadOf used: ServerKey) async throws {
    guard let address, let refresh = used.refresh else { return try refused(used) }
    var request = try RangeRequest(json: address.appending(path: "auth/refresh"), method: "POST", body: [String: String]())
    request.headers["x-refresh-token"] = refresh
    let answer = try await ask(request)
    // Meanwhile the listener has left the server or logged in anew.
    guard key == used else { throw ServerError.failed }
    if answer.status == 200, let login = try? JSONDecoder().decode(ServerAnswer.Login.self, from: answer.data), login.user.refreshToken != nil,
      let new = ServerKey(login.user, now: .now, device: used.device)
    {
      take(new)
      network.setServer(address: address, token: new.access)
      return log.info("a new key")
    }
    log.info("no new key, status \(answer.status)")
    // Only in the words of the server: a login page of a hotel or of a proxy says 401 too.
    guard answer.status == 401, (try? JSONDecoder().decode(ServerAnswer.Refusal.self, from: answer.data)) != nil else { throw ServerError.failed }
    try refused(used)
  }

  private func refused(_ used: ServerKey) throws {
    guard key == used else { throw ServerError.failed }
    key = nil
    writeKey(nil)
    state = .needsLogin
    if var settings {
      settings.needsLogin = true
      keep(settings)
      network.setServer(address: settings.address, token: nil)
    }
    throw ServerError.needsLogin
  }
}
