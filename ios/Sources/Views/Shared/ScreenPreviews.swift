import Observation
import SwiftUI

// The main screens with made-up chats, so a layout change can be seen without a paired computer.
// Nothing here is connected: whatever asks the computer for more fails the way it does offline.
#if DEBUG
#Preview("Chats", traits: .modifier(PreviewSession())) {
    PreviewWindow()
}

#Preview("Chats — Offline", traits: .modifier(PreviewSession(isOffline: true))) {
    PreviewWindow()
}

#Preview("Projects", traits: .modifier(PreviewSession())) {
    PreviewWindow(sidePath: [.projects])
}

#Preview("Project", traits: .modifier(PreviewSession())) {
    PreviewWindow(sidePath: [.projects, .project("garden")])
}

#Preview("Chat", traits: .modifier(PreviewSession())) {
    PreviewWindow(chatID: "notes")
}

#Preview("Chat — Approval", traits: .modifier(PreviewSession())) {
    PreviewWindow(chatID: "tests")
}

#Preview("Settings", traits: .modifier(PreviewSession())) {
    SettingsSheet()
}

#Preview("Models — Offline", traits: .modifier(PreviewSession(isOffline: true))) {
    NavigationStack { ModelsView() }
}

#Preview("Recent Chats", traits: .modifier(PreviewSession())) {
    RecentChatsView()
}

@MainActor @Observable
private final class PreviewData {
    let app = AppModel()
    let router = Router()
    let online: MacSession
    let offline: MacSession
    let chats: [String: ChatModel]

    init() async {
        online = await Self.session(.online)
        offline = await Self.session(.offline("Studio Mac could not be reached."))
        let notes = ChatModel(session: online, chatID: "notes")
        await notes.loadPreview(PreviewFrames.notes)
        let tests = ChatModel(session: online, chatID: "tests")
        await tests.loadPreview(PreviewFrames.tests)
        chats = ["notes": notes, "tests": tests]
    }

    private static func session(_ status: MacSession.Status) async -> MacSession {
        let mac = SavedMac(id: "preview", name: "Studio Mac", port: 1, hosts: [], fingerprint: "", deviceID: "", key: Data())
        let session = MacSession(mac: mac) { _ in }
        await session.loadPreview(
            workspace: PreviewFrames.workspace, list: PreviewFrames.list, statuses: PreviewFrames.statuses,
            events: status == .online ? [PreviewFrames.approval] : [], status: status
        )
        return session
    }
}

private struct PreviewSession: PreviewModifier {
    var isOffline = false

    static func makeSharedContext() async throws -> PreviewData { await PreviewData() }

    func body(content: Content, context: PreviewData) -> some View {
        content
            .environment(context)
            .environment(context.app)
            .environment(isOffline ? context.offline : context.online)
            .environment(context.router)
    }
}

/// The same columns as `MacView`, which decide where the bars go.
private struct PreviewWindow: View {
    let chatID: String?
    @State private var router: Router
    @Environment(PreviewData.self) private var data

    init(chatID: String? = nil, sidePath: [SidePage] = []) {
        self.chatID = chatID
        let router = Router()
        router.place = chatID.map(Place.chat(id:))
        router.sidePath = sidePath
        _router = State(initialValue: router)
    }

    var body: some View {
        TwoColumns(selection: $router.place, needsRoom: $router.isShowingActivity, depth: router.placePath.count) {
            Sidebar(selection: $router.place)
        } detail: {
            if let chat = chatID.flatMap({ data.chats[$0] }) { ChatScreen(previewing: chat) } else { Color.clear.emptyCanvas() }
        }
        .environment(router)
    }
}

/// What DSH would send, in the shapes the app reads.
private enum PreviewFrames {
    static let workspace: JSON = ["type": "baseline", "value": [
        "items": [
            ["workspaceId": "garden", "title": "Garden Planner", "path": "/Users/me/Garden Planner", "sessionIds": ["notes", "tests", "beds"]],
            ["workspaceId": "site", "title": "Recipe Site", "path": "/Users/me/Recipe Site", "sessionIds": ["images"]],
        ],
        "archivedSessionIds": [], "pinnedSessionIds": ["notes"],
    ]]

    static let list: JSON = ["items": [
        chat("notes", "Write the release notes", minutesAgo: 4),
        chat("tests", "Fix the watering schedule tests", minutesAgo: 1, isRunning: true),
        chat("beds", "Copy beds from last year", minutesAgo: 2, isRunning: true, todos: [
            ["content": "Read last year's plan", "status": "completed"],
            ["content": "Match the beds by name", "status": "in_progress"],
            ["content": "Run the tests", "status": "pending"],
        ]),
        chat("images", "Make recipe photos load faster on slow connections", minutesAgo: 95),
        chat("trip", "Packing list for the weekend", minutesAgo: 60 * 26),
    ]]

    static let statuses: JSON = ["type": "baseline", "items": [
        ["sessionId": "images", "completedTurn": 3, "readTurn": 2],
        ["sessionId": "trip", "completedTurn": 1, "readTurn": 1, "failed": true],
    ]]

    static let approval: JSON = ["type": "waterfall", "event": "approval/request", "eventId": "approval", "agentId": "tests", "request": [
        "toolName": "bash", "callId": "run", "reason": "This command changes files outside the project.",
    ]]

    static let notes: JSON = ["type": "snapshot", "firstSeq": 1, "hasMore": false, "records": [
        event(1, "user/message", ["content": [text("Write release notes for version 2.1 from the changes since the last tag.")]]),
        event(2, "assistant/message", ["message": ["content": [
            text("I'll read the history first."), call("log", "git log --oneline v2.0..HEAD"),
        ]]]),
        event(3, "tool/result", ["message": ["toolCallId": "log", "isError": false, "content": [text("12 commits")]]]),
        event(4, "assistant/message", ["message": ["content": [text("""
        ## Garden Planner 2.1

        - **Watering reminders** now follow the forecast.
        - Beds can be copied from last year.
        - Fixed a crash when a plant had no name.

        | Area | Changes |
        |---|---|
        | Reminders | 5 |
        | Beds | 4 |

        ```sh
        git tag v2.1
        ```
        """)]]]),
        event(5, "turn/end", ["reason": ["kind": "completed"]]),
    ]]

    static let tests: JSON = ["type": "snapshot", "firstSeq": 1, "hasMore": false, "records": [
        event(1, "user/message", ["content": [text("The watering schedule tests fail. Can you fix them?")]]),
        event(2, "assistant/message", ["message": ["content": [
            text("The saved test data is out of date. I need to rebuild it."), call("run", "rm -rf ../shared/fixtures && npm run fixtures"),
        ]]]),
    ]]

    private static func chat(_ id: String, _ title: String, minutesAgo: Double, isRunning: Bool = false, todos: JSON = []) -> JSON {
        ["sessionId": JSON(id), "updatedAt": .number((Date.now.timeIntervalSince1970 - minutesAgo * 60) * 1000), "running": .bool(isRunning),
         "projections": ["values": ["title": JSON(title), "todos": todos]]]
    }

    private static func event(_ seq: Int, _ type: String, _ data: JSON) -> JSON {
        ["event": ["seq": JSON(seq), "type": JSON(type), "time": .number(Date.now.timeIntervalSince1970 * 1000), "data": data]]
    }

    private static func text(_ text: String) -> JSON { ["type": "text", "text": JSON(text)] }

    private static func call(_ id: String, _ command: String) -> JSON {
        ["type": "tool-call", "id": JSON(id), "name": "bash", "arguments": JSON(#"{"command":"\#(command)"}"#)]
    }
}
#endif
