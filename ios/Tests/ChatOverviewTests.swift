import Foundation
import Testing
@testable import DSHRemote

@MainActor @Suite("Recent chats") struct ChatOverviewTests {
    private func chat(_ id: String, at time: Double, running: Bool = false, parent: String? = nil, values: JSON = [:]) -> JSON {
        var item: [String: JSON] = ["sessionId": JSON(id), "updatedAt": .number(time * 1000), "running": .bool(running), "projections": ["values": values]]
        if let parent { item["parentSessionId"] = JSON(parent); item["origin"] = "subagent" }
        return .object(item)
    }

    private func session(_ chats: [JSON], asking: [String] = [], archived: [JSON] = []) async -> MacSession {
        let session = MacSession(mac: SavedMac(id: "sample", name: "Mac", port: 1, hosts: [], fingerprint: "", deviceID: "", key: Data())) { _ in }
        await session.loadPreview(
            workspace: ["type": "baseline", "value": ["items": [], "archivedSessionIds": .array(archived)]],
            list: ["items": .array(chats)], statuses: ["type": "baseline", "items": []],
            events: asking.enumerated().map { index, id in
                ["type": "waterfall", "event": "approval/request", "eventId": JSON("ask\(index)"), "agentId": JSON(id), "request": ["toolName": "bash", "reason": "r"]]
            },
            status: .online
        )
        return session
    }

    @Test func putsWaitingThenWorkingThenTheLastUsed() async {
        let session = await session([
            chat("old", at: 1), chat("asks", at: 2, running: true), chat("works", at: 3, running: true), chat("new", at: 4), chat("gone", at: 5, running: true),
        ], asking: ["asks"], archived: ["gone"])
        let overview = ChatOverview(session)
        #expect(overview.waiting.map(\.chatID) == ["asks"])
        #expect(overview.working.map(\.id) == ["works"])
        #expect(overview.recent.map(\.id) == ["new", "old"])
        #expect(overview.activeCount == 2)
    }

    @Test func leavesOutTheChatOnScreen() async {
        let session = await session([chat("a", at: 1, running: true), chat("b", at: 2)], asking: ["a"])
        #expect(ChatOverview(session, besides: "a").activeCount == 0)
        #expect(ChatOverview(session, besides: "a").recent.map(\.id) == ["b"])
        #expect(ChatOverview(session, besides: "b").recent.isEmpty)
    }

    /// The request opens the agent that asks, and its main chat is not listed a second time.
    @Test func listsAChatOnceWhenItsAgentAsks() async {
        let session = await session([chat("main", at: 2, running: true), chat("agent", at: 1, running: true, parent: "main")], asking: ["agent", "main"])
        let overview = ChatOverview(session)
        #expect(overview.waiting.map(\.chatID) == ["agent"])
        #expect(overview.working.isEmpty)
        #expect(ChatOverview(session, besides: "main").activeCount == 0)
    }

    @Test func showsTenRecentChats() async {
        let session = await session((1...14).map { chat("c\($0)", at: Double($0)) })
        #expect(ChatOverview(session).recent.map(\.id) == (5...14).reversed().map { "c\($0)" })
    }

    @Test func followsAChatThatStopsWorking() async throws {
        let session = await session([chat("a", at: 1, running: true)])
        #expect(ChatOverview(session).working.count == 1)
        try #require(session.chats["a"]).setRunning(false)
        #expect(ChatOverview(session).working.isEmpty)
        #expect(ChatOverview(session).recent.map(\.id) == ["a"])
    }

    @Test func saysHowFarAChatIs() {
        let chat = ChatSummary(id: "a")
        chat.apply(key: "preview", value: "Fix the tests")
        #expect(chat.progress == "Fix the tests")
        chat.apply(key: "todos", value: [["content": "Read", "status": "completed"], ["content": "Repair", "status": "in_progress"], ["content": "Check", "status": "pending"]])
        #expect(chat.progress == "1 of 3 · Repair")
        chat.apply(key: "todos", value: [["content": "Read", "status": "completed"]])
        #expect(chat.progress == "1 of 1")
    }
}
