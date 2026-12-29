import SwiftUI
import UIKit

/// iOS startet die App für die Ortung auch im Hintergrund, ohne dass eine View
/// erscheint. Die Aufzeichnung muss deshalb hier weiterlaufen.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        SystemControls.neutralize()
        LocationTracker.shared.resumeIfEnabled()
        return true
    }
}

@main
struct PulseApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background:
                        model.scheduleBackgroundRefresh()
                    case .active:
                        if model.launchedLocked { model = AppModel() }
                        model.maybeShowJournalPrompt()
                        Task { await model.resumeHistoryIfNeeded() }
                    default:
                        break
                    }
                }
        }
        .backgroundTask(.appRefresh(AppModel.refreshTaskID)) {
            await model.performBackgroundRefresh()
        }
    }
}
