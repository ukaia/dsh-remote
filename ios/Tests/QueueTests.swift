import Foundation
import Testing
@testable import DSHRemote

@MainActor private func makeSession(workspace: JSON = ["type": "baseline", "value": [:]], list: JSON = ["items": []]) async -> MacSession {
    let mac = SavedMac(id: "test", name: "Test Mac", port: 1, hosts: [], fingerprint: "", deviceID: "", key: Data())
    let session = MacSession(mac: mac) { _ in }
    await session.loadPreview(workspace: workspace, list: list, statuses: ["type": "baseline", "items": []], events: [], status: .online)
    return session
}

@MainActor @Suite("Queued messages") struct QueuedMessageTests {
    private func queue(_ content: JSON) -> [QueuedPrompt] {
        let chat = ChatSummary(id: "chat")
        chat.apply(key: "inbox", value: ["next-turn": [["id": "one", "source": ["kind": "user"], "content": content]]])
        return chat.queue
    }

    private let image: JSON = ["type": "image", "attachment": ["attachmentId": "a", "width": 4, "height": 3]]

    /// DSH replaces the whole message with the edited text, so an edit would throw the image away.
    @Test func aMessageWithAnImageIsNotTextOnly() throws {
        let prompt = try #require(queue([["type": "text", "text": "Look at this"], image]).first)
        #expect(!prompt.isTextOnly)
        #expect(prompt.attachmentCount == 1)
        #expect(prompt.label == "Look at this")
    }

    @Test func anImageAloneHasNoTextToEdit() throws {
        let prompt = try #require(queue([image]).first)
        #expect(!prompt.isTextOnly)
        #expect(prompt.text.isEmpty)
        #expect(prompt.label == "1 attachment")
    }

    @Test func plainTextCanBeEdited() throws {
        let prompt = try #require(queue([["type": "text", "text": "First\nSecond"]]).first)
        #expect(prompt.isTextOnly)
        #expect(prompt.text == "First\nSecond")
    }

    /// Nobody is connected here, so the edit fails the way it does when the message is already on its way.
    @Test func anEditThatFailsGoesToTheMessageBox() async {
        let session = await makeSession()
        let prompt = QueuedPrompt(id: "one", text: "Old", isSteering: false)
        let chat = ChatModel(session: session, chatID: "empty box")
        await #expect(throws: (any Error).self) { try await chat.edit(prompt, to: "New words") }
        #expect(chat.draft == "New words")

        let busy = ChatModel(session: session, chatID: "full box")
        busy.draft = "Already typing"
        await #expect(throws: (any Error).self) { try await busy.edit(prompt, to: "New words") }
        #expect(busy.draft == "Already typing\nNew words")
    }
}

@Suite("Copied chats") struct CopiedChatTests {
    /// The names DSH's own app gives.
    @Test(arguments: [
        ("Plan", [], "Plan (1)"),
        ("Plan", ["Plan (1)"], "Plan (2)"),
        ("Plan (1)", ["Plan", "Plan (1)"], "Plan (2)"),
        ("Plan (9)", [], "Plan (10)"),
        ("計画（1）", [], "計画（2）"),
    ] as [(String, Set<String>, String)])
    func aCopyGetsTheNextNumber(title: String, taken: Set<String>, expected: String) {
        #expect(MacSession.copyTitle(of: title, taken: taken) == expected)
    }
}

@MainActor @Suite("Pinned in a project") struct PinnedInProjectTests {
    @Test func pinnedChatsComeFirstAndOnlyOnce() async {
        let session = await makeSession(
            workspace: ["type": "baseline", "value": [
                "items": [
                    ["workspaceId": "garden", "title": "Garden", "path": "/garden", "sessionIds": ["new", "old", "older"]],
                    ["workspaceId": "site", "title": "Site", "path": "/site", "sessionIds": ["elsewhere"]],
                ],
                "archivedSessionIds": [], "pinnedSessionIds": ["elsewhere", "older"],
            ]],
            list: ["items": .array([("new", 400), ("old", 300), ("elsewhere", 200), ("older", 100)].map { id, time in
                ["sessionId": JSON(id), "updatedAt": .number(time * 1000)]
            })]
        )
        let garden = session.chats(in: "garden")
        #expect(garden.pinned.map(\.id) == ["older"])
        #expect(garden.others.map(\.id) == ["new", "old"])
        let site = session.chats(in: "site")
        #expect(site.pinned.map(\.id) == ["elsewhere"])
        #expect(site.others.isEmpty)
    }
}
