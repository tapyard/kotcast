import BackgroundTasks
import DesignSystem
import SwiftUI
import UIKit

@main
struct KotcastApp: App {
  @UIApplicationDelegateAdaptor private var delegate: AppDelegate
  private var start: AppStart { delegate.start }

  var body: some Scene {
    WindowGroup {
      #if DEBUG
        if CommandLine.arguments.contains("-lab") {
          LabView()
        } else if CommandLine.arguments.contains("-gallery") {
          DesignGallery(arguments: CommandLine.arguments)
        } else {
          AppStartView(start: start)
        }
      #else
        AppStartView(start: start)
      #endif
    }
    .backgroundTask(.appRefresh(BackgroundRefresh.name)) { await start.refreshInBackground() }
  }
}

/// The model is made while the app launches and not with the first window: iOS may start the app in the background for a play command
/// of headphones, and the commands and what they open must stand before the first one is delivered.
final class AppDelegate: NSObject, UIApplicationDelegate {
  let start = AppStart()

  func application(
    _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    #if DEBUG
      if CommandLine.arguments.contains(where: ["-lab", "-gallery"].contains) { return true }
      if SpeechTry.begin(CommandLine.arguments) { return true }
    #endif
    JournalKeeper.shared.begin(options: options?.keys.map(\.rawValue) ?? [])
    start.begin()
    TranscriptionBackground.register { [start] in start.transcribeInBackground($0) }
    return true
  }

  /// iOS has loaded episodes while the app slept. `AppModel` makes the session anew, and it says when everything is told.
  func application(
    _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void
  ) {
    guard let app = start.app else { return completionHandler() }
    app.downloads.onToldAll = {
      completionHandler()
      app.downloads.onToldAll = nil
    }
    // More of many may follow what has come.
    Task { await app.resumeMany() }
  }
}

enum BackgroundRefresh {
  /// As in `project.yml`.
  static let name = "com.tapyard.kotcast.refresh"

  /// iOS alone decides when, after this time at the earliest. The newest wish replaces the one before.
  static func ask() {
    let request = BGAppRefreshTaskRequest(identifier: name)
    request.earliestBeginDate = .now.addingTimeInterval(3600)
    try? BGTaskScheduler.shared.submit(request)
  }
}

/// Makes the one `AppModel` of the process.
@MainActor @Observable final class AppStart {
  /// Shown at once, before it has read anything: a library that cannot be read must not leave an empty window.
  private(set) var app: AppModel?
  private(set) var isBroken = false
  @ObservationIgnored private var task: Task<Void, Never>?

  func begin() {
    guard task == nil else { return }
    isBroken = false
    #if DEBUG
      let demo = Demo(CommandLine.arguments)
      let isDemo = demo != nil
    #else
      let isDemo = false
    #endif
    if !isDemo {
      app = try? AppModel(
        folder: .applicationSupportDirectory.appending(path: "Kotcast"), background: "com.tapyard.kotcast.episodes")
      isBroken = app == nil
      if isBroken { return }
    }
    task = Task {
      do {
        #if DEBUG
          if let demo { app = try await demo.makeApp() }
        #endif
        guard let new = app else { return }
        await new.start()
        #if DEBUG
          await demo?.open(in: new)
        #endif
      } catch {
        isBroken = true
        task = nil
      }
    }
  }
}

extension AppStart {
  func transcribeInBackground(_ task: BGTask) {
    begin()
    guard let app else { return task.setTaskCompleted(success: false) }
    app.transcriptionTime.run(task) {
      await app.start()
      _ = await app.feeds.refreshIfStale()
    }
  }

  func refreshInBackground() async {
    BackgroundRefresh.ask()
    begin()
    await app?.refreshInBackground()
  }
}

private struct AppStartView: View {
  var start: AppStart

  var body: some View {
    Group {
      if let app = start.app {
        RootView().environment(app).environment(app.router)
      } else if start.isBroken {
        FailureState("Не удалось открыть библиотеку") { start.begin() }
      } else {
        Color.clear.background(.page)
      }
    }
  }
}
