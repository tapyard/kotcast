
/// Brings listening states to the store: one save at a time, and of each episode only the newest state, so a slow disk delays a
/// save but never lets an old one land after a new one.
@MainActor final class ListeningWriter {
  private let store: any ListeningStore
  private let log = Log("listening")
  /// Not known to be in the store yet, the longest waiting first.
  private var unsaved: [(id: EpisodeID, state: ListeningState)] = []
  private var isSaving = false
  private var waiting: [CheckedContinuation<Void, Never>] = []
  /// The store is free again: a good moment to bring what is newer by now.
  var onSaved: (() -> Void)?

  init(_ store: any ListeningStore) {
    self.store = store
  }

  func save(_ state: ListeningState, for id: EpisodeID) {
    if let index = unsaved.firstIndex(where: { $0.id == id }) {
      unsaved[index].state = state
    } else {
      unsaved.append((id, state))
    }
    resume()
  }

  /// Returns when everything is in the store, or when a save has failed.
  func finish() async {
    if !unsaved.isEmpty { await withCheckedContinuation { waiting.append($0) } }
  }

  private func release() {
    for continuation in waiting { continuation.resume() }
    waiting = []
  }

  /// Newer than what the store gives, if there is one.
  func unsavedState(of id: EpisodeID) -> ListeningState? { unsaved.first { $0.id == id }?.state }

  /// Also tries again what failed. Does nothing while a save is under way.
  func resume() {
    guard !isSaving, let (id, state) = unsaved.first else { return }
    isSaving = true
    // Holds the writer: the last state must reach the disk even if the controller is gone.
    Task {
      do {
        try await store.save(state, for: id)
        isSaving = false
        if unsaved[0].state == state { unsaved.removeFirst() } else { unsaved.append(unsaved.removeFirst()) }
        onSaved?()
        if unsaved.isEmpty { release() }
        resume()
      } catch {
        log.error("cannot save the position: \(String(describing: error), privacy: .public)")
        isSaving = false
        release()
        unsaved.append(unsaved.removeFirst())  // one bad episode must not hold up the others
      }
    }
  }
}
