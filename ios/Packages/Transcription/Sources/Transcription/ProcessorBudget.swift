import Foundation

/// How long to rest in the background, where only the sound keeps the app alive. There iOS ends an app that has used the processor for more than
/// about 48 s in 60 s, and the sound ends with it. All of the process counts: the player and the downloads too.
enum ProcessorBudget {
  /// The time of the processor that the process has used up to a moment. Both in seconds.
  struct Sample: Equatable, Sendable {
    var at: TimeInterval
    var used: TimeInterval
  }

  static let window: TimeInterval = 60
  /// No more than this in the last `window` when a piece of work begins.
  static let calm: TimeInterval = 24
  /// And no more than this when it ends. The rest up to 48 is for what nobody foresees.
  static let most: TimeInterval = 40
  /// A piece that takes more than this has no place in the background.
  static let longestPiece: TimeInterval = 30

  /// The rest before a piece of work that is expected to use `next` seconds; 0: begin. `nil`: not in the background.
  ///
  /// `samples`: in order, the last one is now. What was used between two of them counts as used at the later one, so gaps make the rest longer
  /// and never shorter. While resting the process goes on using a little: ask again after it.
  static func rest(before next: TimeInterval, _ samples: [Sample]) -> TimeInterval? {
    guard next <= longestPiece else { return nil }
    guard let now = samples.last else { return window }
    let allowed = min(calm, most - next)
    // As soon as everything up to this sample has left the window, no more than `allowed` is in it.
    guard now.used > allowed, let old = samples.first(where: { now.used - $0.used <= allowed }) else { return 0 }
    return max(0, old.at + window - now.at)
  }

  /// Of the last `window` seconds up to the last sample, counted the same way.
  static func used(_ samples: [Sample]) -> TimeInterval {
    guard let now = samples.last else { return 0 }
    return now.used - (samples.last { $0.at <= now.at - window }?.used ?? 0)
  }
}

/// Measures the process and keeps the samples of the last minutes.
actor ProcessorMeter {
  private var samples: [ProcessorBudget.Sample] = []
  /// Of the last pieces of each kind of work.
  private var costs: [Work: [TimeInterval]] = [:]
  private var begun: TimeInterval?
  private let read: @Sendable () -> ProcessorBudget.Sample

  enum Work: Sendable { case text, voices }

  init(read: @escaping @Sendable () -> ProcessorBudget.Sample = ProcessorMeter.process) { self.read = read }

  /// Call it also while nobody rests: when the app goes to the background, the minute before counts.
  @discardableResult func look() -> ProcessorBudget.Sample {
    let now = read()
    samples.append(now)
    // One older than the window has to stay: it says how much was used before.
    while samples.count > 2, samples[1].at < now.at - 2 * ProcessorBudget.window { samples.removeFirst() }
    return now
  }

  func begin() { begun = look().used }

  func end(_ work: Work) {
    guard let begun else { return }
    costs[work] = ((costs[work] ?? []) + [look().used - begun]).suffix(8)
    self.begun = nil
  }

  /// `nil`: this work is too much for the background.
  func rest(before work: Work) -> TimeInterval? {
    look()
    // The first piece is not known yet: rather too much.
    return ProcessorBudget.rest(before: costs[work]?.max() ?? 20, samples)
  }

  /// The work of all threads of the app, in the app and in the system for it.
  static let process: @Sendable () -> ProcessorBudget.Sample = {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func seconds(_ time: timeval) -> TimeInterval { TimeInterval(time.tv_sec) + TimeInterval(time.tv_usec) / 1e6 }
    // Goes on while the phone sleeps, as the window of iOS does.
    let now = TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9
    return ProcessorBudget.Sample(at: now, used: seconds(usage.ru_utime) + seconds(usage.ru_stime))
  }
}
