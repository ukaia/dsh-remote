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
    @Test func aHelperRequestBlocksItsParent() {
        let helper = ChatSummary(id: "helper")
        helper.apply(summary: ["origin": "subagent", "parentSessionId": "parent"])
        let request = PendingRequest(id: "request", chatID: helper.id, callID: nil, kind: .approval(tool: "bash", reason: "Allow"))
        let requests = [request]
        #expect(ChatActivityRequestResolver.isWaiting(on: "parent", requests: requests, chats: [helper.id: helper]))
        #expect(!ChatActivityRequestResolver.isWaiting(on: "another", requests: requests, chats: [helper.id: helper]))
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
