import AppIntents
import SwiftUI

@main
struct DSHRemoteApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var app: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let app = AppModel()
        _app = State(initialValue: app)
        // Notification actions can arrive before the first view appears on a cold launch.
        delegate.model = app
        AppDependencyManager.shared.add(dependency: ApprovalResponder { await app.answerFromTile($0, on: $1, outcome: $2) })
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .onOpenURL { app.open($0) }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            LiveActivities.shared.setActive(phase == .active, sessions: app.sessions)
            if phase == .active { app.wake() }
            if phase == .background { LiveActivities.shared.leave() }
        }
    }
}
