/// A fetcher at work, with everything it is told in the order it was told.
@MainActor final class Download {
  let file: EpisodeFile
  private(set) var state = Fetcher.State.idle
  private(set) var hostMode = HostPolicy.Mode.normal
  var onState: (() -> Void)?
  /// Nothing more will come from it unless it is started again.
  var isOver: Bool { hasRun && state != .running && state != .waitingForNetwork }

  private typealias Command = @Sendable (Fetcher) async -> Void
  private let commands: AsyncStream<Command>.Continuation
  private var hasRun = false
  private var lastDemands: Demands?

  init(_ fetcher: Fetcher, file: EpisodeFile) {
    self.file = file
    let (stream, commands) = AsyncStream.makeStream(of: Command.self)
    self.commands = commands
    Task { for await command in stream { await command(fetcher) } }
    // Ends with the first state after this object is gone, or with the fetcher.
    Task { [weak self, states = fetcher.states()] in
      for await state in states {
        guard let self else { return }
        report(state)
      }
    }
  }

  deinit {
    commands.yield { await $0.stop() }
    commands.finish()
  }

  private func report(_ new: Fetcher.State) {
    state = new
    if new != .idle { hasRun = true }
    onState?()
  }

  /// `done` comes when no request can write any more. A `start()` after this goes on with the same fetcher.
  func stop(_ done: @escaping @MainActor () -> Void) {
    commands.yield {
      await $0.stop()
      await done()
    }
  }

  func start() { commands.yield { await $0.start() } }

  func hedge() { commands.yield { await $0.hedge() } }

  func hurry() { commands.yield { await $0.hurry() } }

  func setPlayhead(_ offset: Int64, bytesPerSecond: Double?) {
    commands.yield { await $0.setPlayhead(offset, bytesPerSecond: bytesPerSecond) }
  }

  func setDemands(_ demands: Demands) {
    lastDemands = demands
    commands.yield { await $0.setDemands(demands) }
  }

  /// The player reads another episode now.
  func clearDemands() {
    guard var demands = lastDemands, !demands.offsets.isEmpty else { return }
    demands.seq += 1
    demands.offsets = []
    setDemands(demands)
  }

  func askHostMode(_ policy: HostPolicyStore) {
    commands.yield { [weak self] fetcher in
      guard let host = await fetcher.policyHost else { return }
      let mode = await policy.mode(for: host)
      Task { @MainActor in self?.hostMode = mode }
    }
  }
}
