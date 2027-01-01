import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        Group {
            if let session = app.selected {
                MacView(session: session).id(ObjectIdentifier(session))
            } else {
                WelcomeView()
            }
        }
        .sheet(item: $app.pendingLink) { ConfirmPairingView(link: $0) }
        .backupOffer()
        .joinerAlert()
        .alert("Pairing link not recognized", isPresented: Binding { app.linkError != nil } set: { if !$0 { app.linkError = nil } }) {
            Button("OK") {}
        } message: {
            Text(app.linkError ?? "")
        }
    }
}

private struct ProjectID: Identifiable { var id: String }

/// Everything about the selected Mac.
struct MacView: View {
    let session: MacSession
    @State private var router = Router()
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        TwoColumns(selection: $router.place, needsRoom: $router.isShowingActivity, depth: router.placePath.count) {
            Sidebar(selection: $router.place)
        } detail: {
            Group {
                switch router.place {
                case .chat(let route): ChatScreen(session: session, route: route).id(route)
                case .files(let id): NavigationStack(path: $router.placePath) { ProjectFiles(projectID: id) }.id(id)
                case .schedules:
                    NavigationStack(path: $router.placePath) { SchedulesView().navigationTitle("Schedules").navigationBarTitleDisplayMode(.inline) }
                case nil: Color.clear.emptyCanvas()
                }
            }
            .toolbar { SectionToolbar(isShown: router.place == .schedules) }
        }
        // Over the chat the panel is a sheet, which should not follow to the next chat.
        .onChange(of: router.place) { if width == .compact { router.isShowingActivity = false } }
        .onChange(of: router.openPlace, initial: true) {
            if case .chat(.chat(let id)) = router.openPlace { app.visibleChat = id } else { app.visibleChat = nil }
        }
        .onChange(of: app.chatToShow, initial: true) {
            guard let target = app.chatToShow, target.host == session.id else { return }
            router.open(.chat(target.chat))
            app.chatToShow = nil
        }
        // Beside the list there is always a page.
        .onChange(of: width == .regular && router.place == nil, initial: true) { _, isEmpty in if isEmpty { router.goHome() } }
        .sheet(isPresented: $router.isShowingSettings) { SettingsSheet() }
        .sheet(item: Binding { router.settingsProject.map(ProjectID.init) } set: { router.settingsProject = $0?.id }) { ProjectSettingsSheet(projectID: $0.id) }
        .environment(session)
        .environment(router)
    }

}
