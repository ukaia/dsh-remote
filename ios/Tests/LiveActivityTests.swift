import ActivityKit
import CryptoKit
import Foundation
import Testing
@testable import DSHRemote

@Suite("Live Activity payload") struct LiveActivityPayloadTests {
    private let key = Data(repeating: 7, count: 32)
    private let payload = ChatActivityPayload(title: "Release checklist", status: .waiting, startedAt: 1_800_000_000, chat: "chat/42", host: "Studio Mac")

    @Test func roundTripsEncryptedContent() throws {
        let state = try #require(payload.sealed(with: key))
        #expect(!state.sealed.contains("Release checklist"))
        #expect(ChatActivityPayload.open(state, host: payload.host, chat: payload.chat, key: key) == payload)
    }

    @Test func refusesAnotherActivityOrKey() throws {
        let state = try #require(payload.sealed(with: key))
        #expect(ChatActivityPayload.open(state, host: payload.host, chat: "another", key: key) == nil)
        #expect(ChatActivityPayload.open(state, host: "another", chat: payload.chat, key: key) == nil)
        #expect(ChatActivityPayload.open(state, host: payload.host, chat: payload.chat, key: Data(repeating: 8, count: 32)) == nil)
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
        #expect(ChatActivityPayload.open(state, host: "host", chat: "s1", key: key) == expected)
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
    private func waiting(_ approval: String?, tool: String? = "bash") -> ChatActivityPayload {
        ChatActivityPayload(title: "Chat", status: .waiting, startedAt: 1, chat: "c", host: "h", approval: approval, tool: tool)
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
        let next = waiting("one").answering("one", with: nil)
        #expect(next == ChatActivityPayload(title: "Chat", status: .working, startedAt: 1, chat: "c", host: "h"))
    }

    @Test func readsWhatThePlugInSends() throws {
        let asked = #"{"t":"Chat","s":"waiting","b":1,"c":"c","h":"h","r":"one","n":"bash"}"#
        #expect(try JSONDecoder().decode(ChatActivityPayload.self, from: Data(asked.utf8)) == waiting("one"))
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
