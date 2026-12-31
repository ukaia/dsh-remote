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
        .alert("Pairing link not recognized", isPresented: Binding { app.linkError != nil } set: { if !$0 { app.linkError = nil } }) {
            Button("OK") {}
        } message: {
            Text(app.linkError ?? "")
        }
    }
}

/// Everything about the selected Mac.
struct MacView: View {
    let session: MacSession
    @State private var router = Router()

    var body: some View {
        TabView(selection: $router.tab) {
            Tab("Chats", systemImage: "bubble.left.and.text.bubble.right", value: AppTab.chats) { ChatsTab() }
                .badge(session.requests.count)
            Tab("Projects", systemImage: "folder", value: AppTab.projects) { ProjectsTab() }
            Tab("Manage", systemImage: "slider.horizontal.3", value: AppTab.manage) { ManageTab() }
        }
        .environment(session)
        .environment(router)
    }
}
