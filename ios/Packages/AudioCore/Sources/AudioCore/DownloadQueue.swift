/// What a row or a page says about the audio of an episode. The numbers are shares of the file, 0...1.
public enum DownloadState: Equatable, Sendable {
  case none
  case loading(Double)
  /// The sound waits for bytes, or it would load, but there is no network and nothing is here yet.
  case waiting(Double)
  /// A part is there, and nobody loads the rest.
  case partly(Double)
  case complete
}

/// Decides which episode is loaded beside the player: the one that plays next, then those the listener asked for, then many asked for at
/// once, then those that load by themselves, one at a time and never one the player works on or iOS loads in the background. Pure: it is told what happened and answers what to do.
///
/// One fetcher for one file: an episode is started only after `stopped` for the one before, and the player may open an episode only
/// when `isFree` says so. The wishes end with the app; what is on disk stays, and the listener goes on with it.
public struct DownloadQueue: Equatable, Sendable {
  public enum Command: Equatable, Sendable {
    case start(EpisodeID)
    /// Answer with `stopped` when its fetcher writes no more.
    case stop(EpisodeID)
    /// The player loads it beside the open one and shall stop: `PlayerController.stopLoading`.
    case letGo(EpisodeID)
    /// Answer with `removed`.
    case remove(EpisodeID)
  }

  /// What matters of the `PlayerController`.
  public struct Player: Equatable, Sendable {
    public var current: EpisodeID?
    /// The open episode is complete on disk.
    public var hasAllOfCurrent: Bool
    /// `PlayerController.downloading`
    public var downloading: Set<EpisodeID>
    /// The open episode needs the whole line.
    public var isWaitingForNetwork: Bool

    public init(
      current: EpisodeID? = nil, hasAllOfCurrent: Bool = false, downloading: Set<EpisodeID> = [],
      isWaitingForNetwork: Bool = false
    ) {
      self.current = current
      self.hasAllOfCurrent = hasAllOfCurrent
      self.downloading = downloading
      self.isWaitingForNetwork = isWaitingForNetwork
    }
  }

  /// Asked for and not complete, in this order. A wish outlives the time the player has the episode.
  public private(set) var wishes: [EpisodeID] = []
  /// The one with a fetcher of ours, until that has stopped.
  public private(set) var loading: EpisodeID?
  /// The disk was full. Nothing starts until something is deleted or the listener asks again.
  public private(set) var isFull = false
  /// The server refused them. Left when the listener asks again or plays them.
  public private(set) var refused: Set<EpisodeID> = []
  /// «Загрузить выпуски»: many asked for at once, in this order, and whether the network of now is one they may use.
  public private(set) var bulk: [EpisodeID] = []
  public private(set) var mayLoadBulk = true
  /// New episodes that load without being asked for, and whether the network of now is one they may use.
  public private(set) var automatic: [EpisodeID] = []
  private var mayLoadAutomatic = true
  /// Lent to a background download: nobody else works on them until `returned`.
  public private(set) var lent: Set<EpisodeID> = []
  /// Nothing came for them for a long time, for example because the server at home is off: they let the others go first. The one that waits
  /// longest for its next turn stands first.
  private var silent: [EpisodeID] = []
  /// The limit left no room for them. Left when the listener asks again, or something is deleted.
  private var roomless: Set<EpisodeID> = []

  private var isStopping = false
  private(set) var player = Player()
  /// The player is about to open it.
  private(set) var opening: EpisodeID?
  private(set) var next: EpisodeID?
  /// Paused or deleted by the listener: not loaded again only because it plays next.
  private var declined: Set<EpisodeID> = []
  private var removing: Set<EpisodeID> = []
  private var complete: Set<EpisodeID> = []

  public init() {}

  // MARK: - The listener

  /// «Загрузить», «Продолжить загрузку»
  public mutating func ask(for id: EpisodeID) -> [Command] {
    if !wishes.contains(id) { wishes.append(id) }
    declined.remove(id)
    refused.remove(id)
    complete.remove(id)
    automatic.removeAll { $0 == id }
    bulk.removeAll { $0 == id }
    silent = []
    roomless = []
    isFull = false
    return plan()
  }

  /// «Загрузить выпуски». They come after the ones that wait already.
  public mutating func askForMany(_ ids: [EpisodeID]) -> [Command] {
    let new = Set(ids).subtracting(wishes).subtracting(bulk)
    bulk += ids.filter(new.contains)
    declined.subtract(new)
    refused.subtract(new)
    complete.subtract(new)
    automatic.removeAll(where: new.contains)
    silent = []
    roomless = []
    isFull = false
    return plan()
  }

  /// The rest of them is not wanted any more. What is on disk stays.
  public mutating func forgetMany(_ ids: Set<EpisodeID>) -> [Command] {
    bulk.removeAll(where: ids.contains)
    return plan()
  }

  public mutating func setMayLoadBulk(_ isAllowed: Bool) -> [Command] {
    mayLoadBulk = isAllowed
    return plan()
  }

  /// The listener deleted them once: they are not loaded only because they play next.
  public mutating func decline(_ ids: Set<EpisodeID>) -> [Command] {
    declined.formUnion(ids)
    return plan()
  }

  /// It was put into the queue by hand: it may be loaded again when it plays next.
  public mutating func allow(_ id: EpisodeID) -> [Command] {
    declined.remove(id)
    return plan()
  }

  /// «Приостановить загрузку». The open episode loads on.
  public mutating func pause(_ id: EpisodeID) -> [Command] {
    giveUp(id)
    let isBehindThePlayer = id != player.current && player.downloading.contains(id)
    return (isBehindThePlayer ? [.letGo(id)] : []) + plan()
  }

  /// «Удалить загрузку». Refused for the open episode. `declines`: by the listener, so it is not loaded only because it plays next.
  public mutating func delete(_ id: EpisodeID, declines: Bool = true) -> [Command] {
    guard canDelete(id), removing.insert(id).inserted else { return [] }
    let wasDeclined = declined.contains(id)
    giveUp(id)
    if !declines, !wasDeclined { declined.remove(id) }
    complete.remove(id)
    return plan() + [.remove(id)]
  }

  public func canDelete(_ id: EpisodeID) -> Bool { id != player.current && id != opening }

  // MARK: - The player

  /// The player is about to open the episode: wait for `isFree`. The newest call counts.
  public mutating func handOver(_ id: EpisodeID) -> [Command] {
    opening = id == player.current ? nil : id
    return plan()
  }

  /// No fetcher of ours works on it, iOS does not, and it is not being deleted.
  public func isFree(_ id: EpisodeID) -> Bool { loading != id && !lent.contains(id) && !removing.contains(id) }
  public func isRemoving(_ id: EpisodeID) -> Bool { removing.contains(id) }

  /// `false`: the player opens another one by now.
  public func isHandedOver(_ id: EpisodeID) -> Bool { opening == id || player.current == id }

  public mutating func playerIs(_ new: Player) -> [Command] {
    if let current = new.current {
      if current != player.current {
        declined.remove(current)
        refused.remove(current)
      }
      if current == opening { opening = nil }
      if new.hasAllOfCurrent { finished(current) }
    }
    player = new
    // Also from what the player loads itself. One that was asked for comes back by its wish.
    let others = new.isWaitingForNetwork ? new.downloading.filter { $0 != new.current } : []
    return others.sorted { $0.rawValue < $1.rawValue }.map { .letGo($0) } + plan()
  }

  /// The episode that plays after the open one. It is loaded once the open one is complete, ahead of the wishes.
  public mutating func setNext(_ id: EpisodeID?) -> [Command] {
    next = id
    return plan()
  }

  // MARK: - By themselves, and in the background

  /// In this order; replaces the ones from before.
  public mutating func loadByItself(_ ids: [EpisodeID]) -> [Command] {
    automatic = ids.filter { !wishes.contains($0) && !bulk.contains($0) && !declined.contains($0) && !refused.contains($0) && !complete.contains($0) }
    return plan()
  }

  public mutating func setMayLoadAutomatic(_ isAllowed: Bool) -> [Command] {
    mayLoadAutomatic = isAllowed
    return plan()
  }

  /// Gives an episode to a background download, for `returned` to take it back. `false`: somebody works on it.
  public mutating func lend(_ id: EpisodeID) -> Bool {
    guard loading != id, mayLoad(id) else { return false }
    lent.insert(id)
    return true
  }

  public mutating func returned(_ id: EpisodeID, isComplete: Bool) -> [Command] {
    lent.remove(id)
    if isComplete { finished(id) }
    return plan()
  }

  // MARK: - The work

  /// The limit has no room for it, and nothing that may go.
  public mutating func noRoom(for id: EpisodeID) -> [Command] {
    drop(id)
    roomless.insert(id)
    return plan()
  }

  /// What the fetcher of `loading` says after its start.
  public mutating func fetcherIs(_ state: Fetcher.State, for id: EpisodeID) -> [Command] {
    guard id == loading, !isStopping else { return [] }
    switch state {
    case .running, .waitingForNetwork: break
    case .complete: finished(id)
    case .noSpace: isFull = true
    case .gone:
      drop(id)
      refused.insert(id)
    case .idle: giveUp(id)  // somebody deleted the file
    }
    return plan()
  }

  /// The one that loads gets nothing, and `ids` will not either: they come from the same place. When nothing else is left to load they have
  /// their turn again.
  public mutating func passOver(_ ids: Set<EpisodeID>) -> [Command] {
    guard let loading else { return [] }
    let all = (wishes + bulk + automatic + [next].compactMap(\.self)).filter { ids.contains($0) && $0 != loading && !silent.contains($0) }
    var seen: Set<EpisodeID> = []
    silent = silent.filter { $0 != loading } + all.filter { seen.insert($0).inserted } + [loading]
    return plan()
  }

  /// Something has come from there, or the network is another one: nobody is silent any more.
  public mutating func isHeard() -> [Command] {
    guard !silent.isEmpty else { return [] }
    silent = []
    return plan()
  }

  public mutating func stopped(_ id: EpisodeID) -> [Command] {
    guard id == loading else { return [] }
    loading = nil
    isStopping = false
    return plan()
  }

  public mutating func removed(_ id: EpisodeID) -> [Command] {
    removing.remove(id)
    roomless = []
    isFull = false
    return plan()
  }

  // MARK: - Decisions

  private mutating func drop(_ id: EpisodeID) {
    wishes.removeAll { $0 == id }
    bulk.removeAll { $0 == id }
    automatic.removeAll { $0 == id }
  }

  private mutating func giveUp(_ id: EpisodeID) {
    drop(id)
    declined.insert(id)
  }

  private mutating func finished(_ id: EpisodeID) {
    drop(id)
    complete.insert(id)
  }

  private mutating func plan() -> [Command] {
    let wanted = choice()
    if let loading {
      guard !isStopping, wanted != loading else { return [] }
      isStopping = true
      return [.stop(loading)]
    }
    guard let wanted else { return [] }
    loading = wanted
    return [.start(wanted)]
  }

  private func choice() -> EpisodeID? {
    guard !isFull, !player.isWaitingForNetwork else { return nil }
    var isNextWanted = false
    if let next, player.hasAllOfCurrent, mayLoad(next), !declined.contains(next), !refused.contains(next),
      !complete.contains(next), !roomless.contains(next)
    {
      isNextWanted = true
      if !silent.contains(next) { return next }
    }
    let lists = [(wishes, true), (bulk, mayLoadBulk), (automatic, mayLoadAutomatic)].filter(\.1).map(\.0)
    // One that comes back from the player waits for its turn.
    for ids in lists {
      if let loading, ids.contains(loading), mayLoad(loading), !silent.contains(loading) { return loading }
      if let first = ids.first(where: { mayLoad($0) && !silent.contains($0) }) { return first }
    }
    func isWanted(_ id: EpisodeID) -> Bool { mayLoad(id) && (lists.contains { $0.contains(id) } || isNextWanted && id == next) }
    // Nobody else waits: it may as well go on waiting itself.
    if let loading, silent.contains(loading), isWanted(loading) { return loading }
    return silent.first(where: isWanted)
  }

  private func mayLoad(_ id: EpisodeID) -> Bool {
    id != player.current && id != opening && !player.downloading.contains(id) && !removing.contains(id)
      && !lent.contains(id)
  }

  // MARK: - What is shown

  /// The table of section 9 of the spec.
  /// - Parameters:
  ///   - hasNetwork: there is one that episodes may use.
  ///   - isSoundWaiting: it is the open episode, and its sound waits for bytes.
  ///   - hasGivenUp: the player cannot load it: the server refuses it or the phone is full. No network would help.
  public func state(
    of id: EpisodeID, stored: StoredEpisode?, hasNetwork: Bool, isSoundWaiting: Bool = false, hasGivenUp: Bool = false
  ) -> DownloadState {
    if stored?.isComplete == true { return .complete }
    let share = stored.flatMap { stored in stored.total.map { min(1, Double(stored.bytes) / Double($0)) } } ?? 0
    let rest: DownloadState = stored == nil ? .none : .partly(share)
    if hasGivenUp { return rest }
    if isSoundWaiting { return .waiting(share) }
    let isInBulk = bulk.contains(id)
    let isWanted = lent.contains(id) || !isFull && (wishes.contains(id) || isInBulk || loading == id && !isStopping)
    guard isWanted || player.downloading.contains(id) else { return rest }
    if hasNetwork, !isInBulk || mayLoadBulk { return .loading(share) }
    // What is here is said first.
    return share > 0 ? rest : .waiting(0)
  }
}
