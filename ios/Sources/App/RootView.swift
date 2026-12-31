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
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        TwoColumns(selection: router.place, needsRoom: router.isShowingActivity) {
            Sidebar(selection: $router.place)
        } detail: {
            switch router.place {
            case .chat(let route): ChatScreen(session: session, route: route).id(route)
            case .projects: ProjectsView()
            case nil: NothingOpen()
            }
        }
        // Over the chat the panel is a sheet, which should not follow to the next chat.
        .onChange(of: router.place) { if width == .compact { router.isShowingActivity = false } }
        .sheet(isPresented: $router.isShowingSettings) { SettingsSheet() }
        .environment(session)
        .environment(router)
    }
}

private struct NothingOpen: View {
    var body: some View {
        ContentUnavailableView {
            VStack(spacing: 12) {
                Narwhal(width: 56, relativeTo: .title2)
                Text("No chat open").font(.title3.weight(.medium))
            }
            .foregroundStyle(Theme.label)
        } description: { Text("Choose a chat or start a new one.") }
        .emptyCanvas()
    }
}
