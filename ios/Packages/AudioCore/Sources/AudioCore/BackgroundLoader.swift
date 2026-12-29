import Foundation
import Synchronization

/// `BackgroundLoader`, or a script in tests.
protocol BackgroundLoading: Sendable {
  var news: AsyncStream<BackgroundLoader.News> { get }
  func start(_ order: BackgroundLoader.Order)
  func running() async -> [EpisodeID]
  func cancel(_ id: EpisodeID) async
  func setResting(_ isResting: Bool) async
}

/// Loads whole episodes through iOS, also while the app sleeps. The one background session of the app: make one of it, at every start,
/// or iOS has nobody to give the results to.
///
/// Only for episodes with nothing on disk: an own `Range` header is lost when iOS begins a transfer anew, so a rest cannot be told from
/// the whole. And only for hosts that let a long connection through (`HostCheck`), so the usual TLS greeting is right for them: requiring
/// TLS 1.3 is ignored by iOS 18, and with iOS 27 it shuts Завтракаст out.
///
/// Measured on both phones on 2026-12-25: `proxyConfigurations` is ignored here, so with a proxy the app loads by itself. A transfer goes
/// on at full speed while the app sleeps and after it was killed; its end does not wake the app, which finds the file when it runs again.
public final class BackgroundLoader: NSObject, URLSessionDownloadDelegate, BackgroundLoading {
  struct Order: Sendable {
    struct File: Equatable, Sendable {
      /// Where the redirects ended.
      var url: URL
      var info: RemoteInfo
    }
    var id: EpisodeID
    var file: File
    var allowsMobileData: Bool
  }

  enum News: Equatable, Sendable {
    case progress(EpisodeID, bytes: Int64, total: Int64)
    /// Nothing more comes of it. `hasArrived`: `EpisodeFiles.adopt` finds the file.
    case ended(EpisodeID, hasArrived: Bool)
    /// iOS has told everything it woke the app for.
    case toldAll
  }

  private struct State {
    var arrived: Set<EpisodeID> = []
    var told: [EpisodeID: ContinuousClock.Instant] = [:]
  }

  let news: AsyncStream<News>
  private let teller: AsyncStream<News>.Continuation
  private let files: EpisodeFiles
  private let identifier: String
  private let state = Mutex(State())
  private let made = Mutex<URLSession?>(nil)
  private let log = Log("background")

  public init(identifier: String, files: EpisodeFiles) {
    self.identifier = identifier
    self.files = files
    (news, teller) = AsyncStream.makeStream()
    super.init()
    _ = session
  }

  private var session: URLSession {
    made.withLock { made in
      if let made { return made }
      let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
      configuration.isDiscretionary = false
      configuration.sessionSendsLaunchEvents = true
      configuration.urlCache = nil
      configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
      configuration.timeoutIntervalForResource = 24 * 3600
      let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
      made = session
      return session
    }
  }

  func start(_ order: Order) {
    var request = URLRequest(url: order.file.url)
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.allowsCellularAccess = order.allowsMobileData
    let task = session.downloadTask(with: request)
    task.taskDescription = order.id.rawValue
    task.countOfBytesClientExpectsToReceive = order.file.info.total
    task.resume()
    log.info("started, host \(order.file.url.host() ?? "-", privacy: .public)")
  }

  /// What iOS works on from before the last start of the app, also what is done and not told yet: `ended` follows for all of them.
  func running() async -> [EpisodeID] {
    await session.allTasks.filter { $0.state != .canceling }.compactMap(\.episode)
  }

  /// `ended` follows, unless it was never started.
  func cancel(_ id: EpisodeID) async {
    for task in await session.allTasks where task.episode == id { task.cancel() }
  }

  /// The line belongs to the sound for a while.
  func setResting(_ isResting: Bool) async {
    for task in await session.allTasks { if isResting { task.suspend() } else if task.state == .suspended { task.resume() } }
  }

  // MARK: - iOS

  public func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData written: Int64, totalBytesWritten bytes: Int64,
    totalBytesExpectedToWrite total: Int64
  ) {
    guard let id = downloadTask.episode else { return }
    let isDue = state.withLock { state in
      let now = ContinuousClock.now
      if let last = state.told[id], now - last < .seconds(1) { return false }
      state.told[id] = now
      return true
    }
    if isDue { teller.yield(.progress(id, bytes: bytes, total: max(total, 0))) }
  }

  public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
    guard let id = downloadTask.episode else { return }
    let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.int64Value ?? 0
    guard let info = Self.whole(downloadTask.response, size: size), Self.isNoPage(location) else {
      return log.info("not an episode: \(size) bytes, status \((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)")
    }
    do {
      try files.receive(location, for: id, info)
      state.withLock { _ = $0.arrived.insert(id) }
    } catch { log.error("cannot keep a loaded file: \(String(describing: error), privacy: .public)") }
  }

  public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    guard let id = task.episode else { return }
    let hasArrived = state.withLock { state in
      state.told[id] = nil
      return state.arrived.remove(id) != nil
    }
    log.info("ended, arrived \(hasArrived), error \((error as NSError?)?.code ?? 0)")
    teller.yield(.ended(id, hasArrived: hasArrived))
  }

  public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) { teller.yield(.toldAll) }

  /// The whole file from a plain 200, with every byte the server announced; else `nil`.
  static func whole(_ response: URLResponse?, size: Int64) -> RemoteInfo? {
    guard let response, let url = response.url, size > 0,
      let head = try? ResponseHead.parse(response, for: RangeRequest(url: url)), head.status == 200, head.info.total == size,
      Fetcher.canBeAudio(head.info.mimeType)
    else { return nil }
    return head.info
  }

  /// A page of a hotel or an error, whatever type it claims.
  private static func isNoPage(_ file: URL) -> Bool {
    guard let handle = try? FileHandle(forReadingFrom: file), let start = try? handle.read(upToCount: 64) else { return false }
    return start.first { !$0.isASCIISpace } != UInt8(ascii: "<")
  }
}

extension UInt8 {
  fileprivate var isASCIISpace: Bool { self == 0x20 || (0x09...0x0D).contains(self) }
}

extension URLSessionTask {
  /// The text is kept by iOS over a restart of the app.
  fileprivate var episode: EpisodeID? { taskDescription.map { EpisodeID(rawValue: $0) } }
}
