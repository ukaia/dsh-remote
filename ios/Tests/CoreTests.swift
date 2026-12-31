import CryptoKit
import Foundation
import Testing
@testable import DSHRemote

@Suite("Pairing link") struct PairingLinkTests {
    private static let fingerprint = String(repeating: "ab", count: 32)
    private static func text(_ changes: [String: String?] = [:]) -> String {
        var fields: [String: String?] = ["v": "1", "id": "host", "name": "Studio%20Mac", "port": "7878", "hosts": "192.0.2.1,studio.local", "fp": fingerprint, "ticket": "abc"]
        fields.merge(changes) { $1 }
        return "dshremote://pair?" + fields.compactMap { key, value in value.map { "\(key)=\($0)" } }.joined(separator: "&")
    }

    @Test func readsEveryField() throws {
        let link = try #require(PairingLink("  \(Self.text())\n"))
        #expect(link.name == "Studio Mac")
        #expect(link.port == 7878)
        #expect(link.hosts == ["192.0.2.1", "studio.local"])
        #expect(link.fingerprint == Self.fingerprint)
    }

    @Test(arguments: [
        ["v": "2"], ["id": ""], ["port": "0"], ["port": "70000"], ["hosts": ""], ["fp": "abcd"],
        ["fp": String(repeating: "zz", count: 32)], ["ticket": ""], ["ticket": nil],
    ] as [[String: String?]])
    func refusesBrokenLinks(changes: [String: String?]) {
        #expect(PairingLink(Self.text(changes)) == nil)
    }

    @Test func refusesOtherLinks() {
        #expect(PairingLink("https://example.com/pair?v=1") == nil)
        #expect(PairingLink("hello") == nil)
    }
}

@Suite("Bridge errors") struct BridgeErrorTests {
    @Test func explainsHowToGetPastAStuckReload() {
        let stuck = BridgeError.remote(code: "gateway/internal", message: "HMR transactions cannot be nested")
        #expect(stuck.errorDescription?.contains("reopen DSH") == true)
        #expect(BridgeError.remote(code: "x", message: "No such model.").errorDescription == "No such model.")
    }

    @Test func plugInFailuresKeepTheReasonDSHGave() {
        let result: JSON = ["application": "failed", "error": ["code": "operation-error", "diagnostic": "No space left"]]
        #expect(throws: BridgeError.failed("No space left")) { try PluginChange.describe(result) }
    }

    @Test(arguments: [("files", true), ("my_server-2", true), ("my server", false), ("", false), (String(repeating: "a", count: 33), false)])
    func acceptsTheServerNamesDSHAccepts(name: String, isValid: Bool) {
        #expect(ServerName.isValid(name) == isValid)
    }
}

@Suite("JSON") struct JSONTests {
    @Test func roundTrips() throws {
        let text = #"{"a":[1,2.5,true,null,"x"],"b":{"c":false}}"#
        let value = try #require(JSON(text: text))
        #expect(value.a.array[0].int == 1)
        #expect(value.a.array[2].bool == true)
        #expect(value.a.array[0].bool == nil)
        #expect(value.b.c.bool == false)
        #expect(value.missing.deeper.string == nil)
        #expect(try JSON(data: value.encoded()) == value)
    }

    /// DSH refuses a request with an explicit null where a field is optional.
    @Test func compactLeavesOutEmptyFields() {
        let value = JSON(compact: ["kept": "yes", "missing": nil, "null": .some(.null)])
        #expect(value.object.keys.sorted() == ["kept"])
    }

    @Test func readsBothDateForms() {
        #expect(JSON.number(1000).date == Date(timeIntervalSince1970: 1))
        #expect(JSON.string("1970-01-01T00:00:01Z").date == Date(timeIntervalSince1970: 1))
        #expect(JSON.string("1970-01-01T00:00:01.000Z").date == Date(timeIntervalSince1970: 1))
    }
}

@Suite("Command line words") struct CommandLineTests {
    @Test(arguments: [
        ("npx -y server", ["npx", "-y", "server"]),
        (#"run "two words" 'and $this'"#, ["run", "two words", "and $this"]),
        (#"a\ b "" c"#, ["a b", "", "c"]),
        ("   ", []),
    ])
    func splits(text: String, words: [String]) { #expect(CommandLineWords.split(text) == words) }
}

/// The expected values were made by the plug-in's side (Node).
@Suite("Plug-in interop") struct InteropTests {
    @Test func opensWhatTheMacSealed() throws {
        let sealed = "AwMDAwMDAwMDAwMDXtzXIWAKCisOLCZ+x3WdLtcerorR8edQVrHyn8HJYtuTnV9RqtmJYqaqcSfloZQxBVmtgP4ofwe87xMAt2hRrW2g"
        let box = try AES.GCM.SealedBox(combined: #require(Data(base64Encoded: sealed)))
        let plain = try AES.GCM.open(box, using: SymmetricKey(data: Data(repeating: 7, count: 32)))
        let alert = try JSONDecoder().decode(PushAlert.self, from: plain)
        #expect([alert.title, alert.body, alert.chat, alert.host] == ["Title", "Needs you.", "s1", "host"])
    }

    @Test func showsTheSameApprovalCode() {
        #expect(approvalCode(for: Data(repeating: 1, count: 91)) == "535120")
    }
}
