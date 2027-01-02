@preconcurrency import ActivityKit
import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import DSHRemote

@Suite("Live Activity payload") struct LiveActivityPayloadTests {
    private let key = Data(repeating: 7, count: 32)
    private let payload = ChatActivityPayload(title: "Release checklist", status: .waiting, startedAt: 1_800_000_000, chat: "chat/42", host: "Studio Mac")

    @Test func roundTripsEncryptedContent() throws {
        let state = try #require(payload.sealed(with: key))
        #expect(!state.sealed.contains("Release checklist"))
        #expect(ChatActivityPayload.open(state, host: payload.host, key: key) == payload)
    }

    @Test func refusesAnotherComputerOrKey() throws {
        let state = try #require(payload.sealed(with: key))
        #expect(ChatActivityPayload.open(state, host: "another", key: key) == nil)
        #expect(ChatActivityPayload.open(state, host: payload.host, key: Data(repeating: 8, count: 32)) == nil)
    }

    /// What the Lock Screen has: the activity itself, and no Keychain item for the computer.
    @Test func aTileIsReadableWithoutTheKeychain() throws {
        let host = "never-paired-\(UUID().uuidString)"
        let tile = ChatActivityPayload(title: "Release checklist", status: .working, startedAt: 1_800_000_000, chat: "c", host: host)
        let state = try #require(tile.sealed(with: key))
        #expect(PushKeys.load(host) == nil)
        #expect(ChatActivityPayload.open(state, attributes: ChatActivityAttributes(host: host, chat: "c", key: key)) == tile)
        #expect(ChatActivityPayload.open(state, attributes: ChatActivityAttributes(host: host, chat: "c", key: nil)) == nil)
    }

    /// The chat a tile shows, and opens, is the one in its content. It can have started with another.
    @Test func aTileThatMovedOpensItsNewChat() throws {
        let state = try #require(payload.sealed(with: key))
        let tile = try #require(ChatActivityPayload.open(state, attributes: ChatActivityAttributes(host: payload.host, chat: "first", key: key)))
        #expect(tile.deepLink.flatMap(ChatActivityLink.init(url:)) == ChatActivityLink(host: payload.host, chat: payload.chat))
    }

    @Test func keepsContentWithinTheActivityLimit() throws {
        let long = ChatActivityPayload(title: String(repeating: "x", count: 500), status: .working, startedAt: 1, chat: "c", host: "h")
        let state = try #require(long.sealed(with: key))
        #expect(long.title.count == 120)
        #expect(try JSONEncoder().encode(state).count < 4_096)
    }

    @Test func opensThePlugInCiphertext() {
        // Node: AES-256-GCM, key bytes 7, nonce bytes 3, then ciphertext and tag.
        let state = ChatActivityAttributes.ContentState(sealed: "AwMDAwMDAwMDAwMDXtzXIWAKCisOLCZ+x3WMLtcel47d4f0eSPyrk4HHeomDlFEA+NmfYr25aSmvpsV/BUx8t/2gQCssZzpgsd2DQsIiyor/XA4=")
        let expected = ChatActivityPayload(title: "Title", status: .waiting, startedAt: 123, chat: "s1", host: "host")
        #expect(ChatActivityPayload.open(state, host: "host", key: key) == expected)
    }
}

@Suite("Live Activity link") struct LiveActivityLinkTests {
    @Test func roundTripsHostAndChat() throws {
        let link = try #require(ChatActivityLink(host: "Studio Mac", chat: "chat/42 & notes"))
        let url = try #require(link.url)
        #expect(ChatActivityLink(url: url) == link)
    }

    @Test(arguments: [
        "https://example.com/chat?host=h&chat=c",
        "dshremote://pair?host=h&chat=c",
        "dshremote://chat?host=h",
        "dshremote://chat?chat=c",
        "dshremote://chat?host=&chat=",
    ])
    func refusesOtherLinks(text: String) {
        #expect(ChatActivityLink(url: URL(string: text)!) == nil)
    }
}

@MainActor @Suite("Live Activity requests") struct LiveActivityRequestTests {
    private func approval(_ id: String, chat: String) -> PendingRequest {
        PendingRequest(id: id, chatID: chat, callID: nil, kind: .approval(tool: "bash", reason: "Allow"), notificationID: "answer-\(id)")
    }

    @Test func aHelperRequestBlocksItsParent() {
        let helper = ChatSummary(id: "helper")
        helper.apply(summary: ["origin": "subagent", "parentSessionId": "parent"])
        let requests = [approval("request", chat: helper.id)]
        #expect(ChatActivityRequestResolver.request(on: "parent", requests: requests, chats: [helper.id: helper])?.id == "request")
        #expect(ChatActivityRequestResolver.request(on: "another", requests: requests, chats: [helper.id: helper]) == nil)
    }

    /// The plug-in does the same, so both put the same request on the tile.
    @Test func theOldestRequestIsTheOneToAnswer() {
        let requests = [approval("other", chat: "b"), approval("first", chat: "a"), approval("second", chat: "a")]
        #expect(ChatActivityRequestResolver.request(on: "a", requests: requests, chats: [:])?.id == "first")
    }
}

@Suite("Live Activity answers") struct LiveActivityAnswerTests {
    private func waiting(_ approval: String?, tool: String? = "bash", what: String? = nil, why: String? = nil) -> ChatActivityPayload {
        ChatActivityPayload(title: "Chat", status: .waiting, startedAt: 1, chat: "c", host: "h", approval: approval, tool: tool, what: what, why: why)
    }

    @Test func buttonsNeedOneExactUnansweredRequest() throws {
        #expect(waiting("one").answerable == "one")
        #expect(waiting(nil).answerable == nil)
        #expect(try #require(waiting("one").answering("one", with: .sending)).answerable == nil)
        #expect(try #require(waiting("one").answering("one", with: .failed)).answerable == nil)
        var working = waiting("one")
        working.status = .working
        #expect(working.answerable == nil)
    }

    @Test func anAnswerNeverTouchesAnotherRequest() {
        #expect(waiting("two").answering("one", with: .sending) == nil)
        #expect(waiting("two").answering("one", with: nil) == nil)
    }

    @Test func aTakenAnswerPutsTheTurnBackToWork() {
        let next = waiting("one", what: "npm ci", why: "To test.").answering("one", with: nil)
        #expect(next == ChatActivityPayload(title: "Chat", status: .working, startedAt: 1, chat: "c", host: "h"))
    }

    @Test func readsWhatThePlugInSends() throws {
        let asked = #"{"t":"Chat","s":"waiting","b":1,"c":"c","h":"h","r":"one","n":"bash"}"#
        #expect(try JSONDecoder().decode(ChatActivityPayload.self, from: Data(asked.utf8)) == waiting("one"))
        let explained = #"{"t":"Chat","s":"waiting","b":1,"c":"c","h":"h","r":"one","n":"bash","w":"npm ci","y":"To test."}"#
        #expect(try JSONDecoder().decode(ChatActivityPayload.self, from: Data(explained.utf8)) == waiting("one", what: "npm ci", why: "To test."))
        let over = #"{"t":"Chat","s":"finished","b":1,"c":"c","h":"h","d":80}"#
        #expect(try JSONDecoder().decode(ChatActivityPayload.self, from: Data(over.utf8)).seconds == 80)
    }

    @Test func theButtonsNeedAnUnlockedPhoneAndStayOutOfShortcuts() {
        #expect(AnswerApprovalIntent.authenticationPolicy == .requiresLocalDeviceAuthentication)
        #expect(!AnswerApprovalIntent.isDiscoverable)
        #expect(PushApproval.outcome(allows: true) == "allowed-once")
        #expect(PushApproval.outcome(allows: false) == "rejected")
    }
}

@Suite("Live Activity completion") struct LiveActivityCompletionTests {
    @Test func waitsForTheTurnsOwnFinalStatus() {
        #expect(!ChatActivityCompletion.isFinal(completedTurn: 4, startedAtTurn: 4, failed: false))
        #expect(ChatActivityCompletion.isFinal(completedTurn: 5, startedAtTurn: 4, failed: false))
        #expect(ChatActivityCompletion.isFinal(completedTurn: 4, startedAtTurn: 4, failed: true))
    }
}

@Suite("Live Activity lifecycle") struct LiveActivityLifecycleTests {
    @Test(arguments: [(ActivityState.active, true), (.stale, true), (.ended, false), (.dismissed, false)])
    func aFinishedTileIsNotReused(state: ActivityState, accepts: Bool) {
        #expect(ChatActivityLifecycle.acceptsUpdates(state, isEnding: false) == accepts)
    }

    @Test func aTileBeingEndedIsNotReused() {
        #expect(!ChatActivityLifecycle.acceptsUpdates(.active, isEnding: true))
    }

    @Test func onlyAMissingChatInAReceivedListIsAnOrphan() {
        #expect(ChatActivityLifecycle.isOrphan(chatExists: false, listReceived: true))
        #expect(!ChatActivityLifecycle.isOrphan(chatExists: false, listReceived: false))
        #expect(!ChatActivityLifecycle.isOrphan(chatExists: true, listReceived: true))
    }

    @Test func keepsOnlyTheNewestRunningTile() {
        let finished = ChatActivityLifecycle.Tile(id: "finished", isLive: false, startedAt: 30)
        let older = ChatActivityLifecycle.Tile(id: "older", isLive: true, startedAt: 10)
        let newer = ChatActivityLifecycle.Tile(id: "newer", isLive: true, startedAt: 20)
        #expect(ChatActivityLifecycle.tileToKeep([finished, older, newer]) == "newer")
        #expect(ChatActivityLifecycle.tileToKeep([finished]) == "finished")
        #expect(ChatActivityLifecycle.tileToKeep([]) == nil)
    }

    @Test func neverKeepsATileThatCannotBeRead() {
        let unreadable = ChatActivityLifecycle.Tile(id: "unreadable", isLive: true, startedAt: nil)
        let finished = ChatActivityLifecycle.Tile(id: "finished", isLive: false, startedAt: 5)
        #expect(ChatActivityLifecycle.tileToKeep([unreadable]) == nil)
        #expect(ChatActivityLifecycle.tileToKeep([unreadable, finished]) == "finished")
    }
}

@Suite("Live Activity color") struct LiveActivityColorTests {
    private func tile(_ status: ChatActivityStatus, tint: Int?) -> ChatActivityPayload {
        ChatActivityPayload(title: "Chat", status: status, startedAt: 1, chat: "c", host: "h", tint: tint)
    }

    @Test(arguments: [ChatActivityStatus.working, .waiting, .finished, .failed])
    func theNarwhalHasTheProjectsColorInEveryState(status: ChatActivityStatus) {
        for tint in ProjectLook.tints.indices { #expect(tile(status, tint: tint).color == ProjectLook.tints[tint]) }
        #expect(tile(status, tint: nil).color == Theme.label)
        // A newer app or plug-in may know more colors.
        #expect(tile(status, tint: 99).color == Theme.label)
        #expect(tile(status, tint: -1).color == Theme.label)
    }

    @Test func readsTheColorThePlugInSends() throws {
        let sent = #"{"t":"Chat","s":"working","c":"c","h":"h","b":1,"p":3}"#
        #expect(try JSONDecoder().decode(ChatActivityPayload.self, from: Data(sent.utf8)) == tile(.working, tint: 3))
    }
}

private nonisolated var canShowTiles: Bool {
    (Bundle.main.object(forInfoDictionaryKey: "PushRelayURL") as? String)?.hasPrefix("https://") == true
        && ActivityAuthorizationInfo().areActivitiesEnabled
}

/// Real Live Activities, driven by the frames DSH sends. Like the tiles, they need a build with a relay.
@MainActor @Suite("Live Activity follows the work", .serialized, .enabled(if: canShowTiles))
struct LiveActivityFollowTests {
    private let session: MacSession
    private let host = "test-\(UUID().uuidString)"

    init() async {
        session = MacSession(mac: SavedMac(id: host, name: "Test Mac", port: 1, hosts: [], fingerprint: "", deviceID: "", key: Data())) { _ in }
        LiveActivities.shared.setActive(true, sessions: [])
        for activity in Activity<ChatActivityAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
        await receive(running: [])
    }

    /// Chats "one" and "two" are each in a project, "loose" is in none. Later ones are newer.
    private func receive(running: Set<String>, finished: Set<String> = [], asking: String? = nil, events: [JSON]? = nil) async {
        let ids = ["one", "two", "loose"]
        await session.loadPreview(
            workspace: ["type": "baseline", "value": ["items": .array(["one", "two"].map {
                ["workspaceId": JSON("project-\($0)"), "title": JSON($0), "path": JSON("/\($0)"), "sessionIds": [JSON($0)]]
            })]],
            list: ["items": .array(ids.enumerated().map { index, id in
                ["sessionId": JSON(id), "updatedAt": .number(Double(index + 1) * 1000), "running": .bool(running.contains(id)),
                 "projections": ["values": ["title": JSON(id)]]]
            })],
            statuses: ["type": "baseline", "items": .array(ids.map {
                ["sessionId": JSON($0), "completedTurn": JSON(finished.contains($0) ? 1 : 0), "readTurn": 0]
            })],
            events: events ?? asking.map { [request(from: $0)] } ?? [],
            status: .online
        )
    }

    private func request(from chat: String) -> JSON {
        ["type": "waterfall", "event": "approval/request", "eventId": "ask", "agentId": JSON(chat), "request": [
            "toolName": "bash", "reason": "audit text", "displayReason": ["en": "DSH says why."],
            "dshRemoteApprovalId": "approval", "dshRemoteApprovalWhat": "npm ci", "dshRemoteApprovalWhy": "To test.",
        ]]
    }

    private var tiles: [Activity<ChatActivityAttributes>] {
        Activity<ChatActivityAttributes>.activities.filter { $0.attributes.host == host && $0.activityState == .active }
    }

    private func shown(_ tile: Activity<ChatActivityAttributes>) -> ChatActivityPayload? {
        ChatActivityPayload.open(tile.content.state, attributes: tile.attributes)
    }

    /// ActivityKit applies changes a moment later.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    private func openApp() {
        LiveActivities.shared.leave()
        LiveActivities.shared.setActive(false, sessions: [session])
        LiveActivities.shared.setActive(true, sessions: [session])
    }

    @Test func openingTheAppShowsWorkThatStartedWithoutIt() async throws {
        openApp()
        await receive(running: ["one", "two"])
        #expect(tiles.count == 1)
        let tile = try #require(tiles.first.flatMap(shown))
        #expect(tile.chat == "two")
        #expect(tile.status == .working)
        #expect(tile.tint == ProjectLook.standard(for: "project-two").tint)
        await LiveActivities.shared.endAll(on: host)
    }

    @Test func aTileSwipedAwayComesBackTheNextTimeTheAppOpens() async throws {
        openApp()
        await receive(running: ["one"])
        let first = try #require(tiles.first)
        await first.end(nil, dismissalPolicy: .immediate)
        #expect(await eventually { tiles.isEmpty })

        // Not by itself, nor after only looking at Notification Center.
        await receive(running: ["one"])
        LiveActivities.shared.setActive(false, sessions: [session])
        LiveActivities.shared.setActive(true, sessions: [session])
        await receive(running: ["one"])
        #expect(tiles.isEmpty)

        openApp()
        await receive(running: ["one"])
        #expect(tiles.count == 1)
        #expect(tiles.first.flatMap(shown)?.chat == "one")
        await LiveActivities.shared.endAll(on: host)
    }

    @Test func aTileMovesOnWhenItsChatIsOverAndEndsWithTheLastOne() async throws {
        openApp()
        await receive(running: ["one", "two"])
        let tile = try #require(tiles.first)
        #expect(shown(tile)?.chat == "two")

        await receive(running: ["one"], finished: ["two"])
        #expect(await eventually { shown(tile)?.chat == "one" })
        #expect(shown(tile)?.status == .working)
        #expect(shown(tile)?.tint == ProjectLook.standard(for: "project-one").tint)
        #expect(tiles.map(\.id) == [tile.id])

        await receive(running: [], finished: ["one", "two"])
        #expect(await eventually { tile.activityState == .ended })
        #expect(shown(tile)?.chat == "one")
        #expect(shown(tile)?.status == .finished)
        await LiveActivities.shared.endAll(on: host)
    }
    @Test func aTileMovesFirstToTheChatThatWaitsForAnAnswer() async throws {
        openApp()
        await receive(running: ["one", "two", "loose"], asking: "one")
        let tile = try #require(tiles.first)
        #expect(shown(tile)?.chat == "loose")
        #expect(shown(tile)?.tint == nil)
        await receive(running: ["one", "two"], finished: ["loose"])
        #expect(await eventually { shown(tile)?.chat == "one" })
        #expect(shown(tile)?.status == .waiting)
        #expect(shown(tile)?.tool == "bash")
        await LiveActivities.shared.endAll(on: host)
    }
    @Test func theTileSaysWhatIsAskedAndWhy() async throws {
        openApp()
        await receive(running: ["one"], asking: "one")
        let tile = try #require(tiles.first)
        #expect(await eventually { shown(tile)?.answerable == "approval" })
        #expect(shown(tile)?.what == "npm ci")
        #expect(shown(tile)?.why == "To test.")
        await LiveActivities.shared.endAll(on: host)
    }

    /// Every new connection starts without requests, and DSH sends the open ones again a moment later.
    @Test func theButtonsStayWhileTheAppReconnects() async throws {
        openApp()
        await receive(running: ["one"], events: [["type": "ready", "clientId": "1"], request(from: "one")])
        let tile = try #require(tiles.first)
        #expect(await eventually { shown(tile)?.answerable == "approval" })

        session.stop()
        LiveActivities.shared.setActive(true, sessions: [session])
        await receive(running: ["one"])
        try await Task.sleep(for: .milliseconds(300))
        #expect(shown(tile)?.answerable == "approval")
        #expect(shown(tile)?.what == "npm ci")

        // Answered somewhere else in the meantime: DSH does not send it again.
        await receive(running: ["one"], events: [["type": "ready", "clientId": "2"]])
        #expect(await eventually { shown(tile)?.status == .working })
        #expect(shown(tile)?.what == nil)
        await LiveActivities.shared.endAll(on: host)
    }

    @Test func anotherChatDoesNotTakeTheTileFromOneThatWaits() async throws {
        openApp()
        await receive(running: ["one"], asking: "one")
        let tile = try #require(tiles.first)
        #expect(await eventually { shown(tile)?.answerable == "approval" })
        let begins: JSON = ["type": "emit", "event": "api-session/status", "args": ["two", true]]
        await receive(running: ["one"], events: [begins])
        try await Task.sleep(for: .milliseconds(300))
        #expect(tiles.map(\.id) == [tile.id])
        #expect(shown(tile)?.answerable == "approval")
        await LiveActivities.shared.endAll(on: host)
    }
}

/// The system cuts off a tile taller than 160 points.
@MainActor @Suite("Live Activity size") struct LiveActivitySizeTests {
    @Test(arguments: [DynamicTypeSize.xSmall, .large, .xLarge, .xxLarge, .accessibility5])
    func aRequestWithItsReasonFits(size: DynamicTypeSize) {
        let long = String(repeating: "scripts/ios.sh test && ", count: 9)
        let payload = ChatActivityPayload(title: long, status: .waiting, startedAt: 1, chat: "c", host: "h", approval: "a", tool: "bash", what: long, why: long)
        for width in [344.0, 370, 408] {
            let host = UIHostingController(rootView: ChatActivityTile(payload: payload).padding(14).dynamicTypeSize(size))
            host.safeAreaRegions = []
            let height = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
            #expect(height <= 160, "\(size) at \(width)")
        }
    }
}
