import Foundation

/// One small file per episode. `save` returns once the state is on the medium itself, not only in the cache of the drive.
/// An actor on its own queue, because a full sync may take long.
public actor FileListeningStore: ListeningStore {
  private let directory: URL
  private let ops: FileOps
  private let queue = DispatchSerialQueue(label: "kotcast.listening-store", qos: .userInitiated)

  public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  public init(directory: URL) {
    self.init(directory: directory, ops: Self.durable)
  }

  init(directory: URL, ops: FileOps) {
    self.directory = directory
    self.ops = ops
  }

  static let durable = FileOps(sync: { _, fd in fcntl(fd, F_FULLFSYNC) })

  /// `nil` when nothing was saved yet. A file that cannot be read or understood throws: it is not "listened to nothing".
  public func load(_ id: EpisodeID) throws -> ListeningState? {
    let data: Data
    do { data = try Data(contentsOf: url(id)) } catch CocoaError.fileReadNoSuchFile { return nil }
    return try JSONDecoder().decode(ListeningState.self, from: data)
  }

  /// The file holds either the old state or the new one, whatever happens in between.
  public func save(_ state: ListeningState, for id: EpisodeID) throws {
    let data = try JSONEncoder().encode(state)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = url(id).path
    try withDescriptor(path + ".tmp", O_WRONLY | O_CREAT | O_TRUNC) { fd in
      // The position is also saved with the phone locked. The system default, unless the app asks for more.
      try? FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: path + ".tmp")
      try data.withUnsafeBytes { bytes in
        var written = 0
        while written < bytes.count {
          let rest = UnsafeRawBufferPointer(rebasing: bytes[written...])
          let result = ops.pwrite(.data, fd, rest, Int64(written))
          if result > 0 { written += result } else { try retryIfInterrupted(result) }
        }
      }
      try sync(.data, fd)
    }
    guard ops.rename(path + ".tmp", path) == 0 else { throw POSIXError.last }
    try withDescriptor(directory.path, O_RDONLY) { try sync(.directory, $0) }
  }

  private func url(_ id: EpisodeID) -> URL { directory.appending(path: "\(id.rawValue).json") }

  private func withDescriptor(_ path: String, _ flags: Int32, _ body: (Int32) throws -> Void) throws {
    let fd = open(path, flags, 0o600)
    guard fd >= 0 else { throw POSIXError.last }
    defer { close(fd) }
    try body(fd)
  }

  private func sync(_ target: FileOps.Target, _ fd: Int32) throws {
    while true {
      let result = ops.sync(target, fd)
      if result == 0 { return }
      try retryIfInterrupted(Int(result))
    }
  }

  private func retryIfInterrupted(_ result: Int) throws {
    guard result != 0 else { throw POSIXError(.EIO) }
    guard errno == EINTR else { throw POSIXError.last }
  }
}

extension POSIXError {
  fileprivate static var last: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
