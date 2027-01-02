import Foundation
import SwiftUI
import Testing
@testable import DSHRemote

private let sample = """
# Plan

Read the *project* files.

1. First
2. Second
   - Nested

```swift
let a = 1

let b = 2
```

| Step | Status |
|---|---|
| Read | Done |

- [x] Finished
- [ ] Open

> A quote

---

Done.
"""

@Suite("Markdown") struct MarkdownTests {
    @Test func readsEveryBlock() {
        let kinds = Markdown.parse(sample).map { block in
            switch block.content {
            case .paragraph: "paragraph"
            case .heading: "heading"
            case .code: "code"
            case .list: "list"
            case .quote: "quote"
            case .table: "table"
            case .rule: "rule"
            case .images: "images"
            }
        }
        #expect(kinds == ["heading", "paragraph", "list", "code", "table", "list", "quote", "rule", "paragraph"])
    }

    @Test func keepsBlankLinesInsideCode() throws {
        let code = Markdown.parse("```swift\na\n\nb\n\n```")
        #expect(code.map(\.content) == [.code(language: "swift", text: "a\n\nb")])
    }

    /// Whatever the pieces an answer arrives in, the finished text looks the same.
    @Test(arguments: [1, 2, 3, 7, 19, 64])
    func streamingMatchesTheWhole(size: Int) {
        var growing = GrowingMarkdown()
        var rest = Substring(sample)
        while !rest.isEmpty {
            growing.append(String(rest.prefix(size)))
            rest = rest.dropFirst(size)
            _ = growing.blocks()
        }
        #expect(growing.blocks().map(\.content) == Markdown.parse(sample).map(\.content))
        #expect(growing.blocks().map(\.id) == Array(0..<growing.blocks().count))
    }

    @Test func plainPreview() {
        #expect(Markdown.plain("The **output** was:\n```sh\nREADME.md `x`") == "The output was: README.md x")
        #expect(Markdown.plain("Read the *project* files, 2 * 3 * 4") == "Read the project files, 2 * 3 * 4")
    }
}

@Suite("Transcript") struct TranscriptTests {
    private func event(_ seq: Int, _ type: String, _ data: JSON) -> JSON {
        ["event": ["seq": JSON(seq), "type": JSON(type), "time": 1000, "data": data]]
    }

    private func call(_ seq: Int, id: String) -> JSON {
        event(seq, "assistant/message", ["message": ["content": [["type": "tool-call", "id": JSON(id), "name": "bash", "arguments": #"{"command":"ls"}"#]]]])
    }

    private func result(_ seq: Int, id: String, isError: Bool = false) -> JSON {
        event(seq, "tool/result", ["message": ["toolCallId": JSON(id), "isError": .bool(isError), "content": [["type": "text", "text": "out"]]]])
    }

    private func steps(_ items: [ChatItem]) -> [ToolStep] {
        items.flatMap { item -> [ToolStep] in if case .activity(let steps) = item.content { steps } else { [] } }
    }

    @Test func resultCompletesItsCall() async {
        let builder = TranscriptBuilder()
        _ = await builder.ingest(["type": "snapshot", "firstSeq": 1, "hasMore": false, "records": .array([call(1, id: "a"), call(2, id: "b"), result(3, id: "a"), result(4, id: "b", isError: true)])])
        let found = steps(await builder.snapshot.items)
        #expect(found.map(\.state) == [.done, .failed])
        #expect(found.first?.output == "out")
    }

    @Test func repeatedEventsAreIgnored() async {
        let builder = TranscriptBuilder()
        let prompt = event(1, "user/message", ["content": [["type": "text", "text": "Hi"]]])
        _ = await builder.ingest(["type": "snapshot", "records": .array([prompt])])
        _ = await builder.ingest(["type": "event", "event": prompt.event])
        #expect(await builder.snapshot.items.count == 1)
    }

    @Test func earlierPageGoesFirst() async {
        let builder = TranscriptBuilder()
        func prompt(_ seq: Int) -> JSON { event(seq, "user/message", ["content": [["type": "text", "text": JSON("m\(seq)")]]]) }
        _ = await builder.ingest(["type": "snapshot", "firstSeq": 5, "hasMore": true, "records": .array([prompt(5), prompt(6)])])
        await builder.prepend(["firstSeq": 1, "hasMore": false, "records": .array([prompt(1), prompt(2)])])
        let snapshot = await builder.snapshot
        #expect(snapshot.items.map(\.seq) == [1, 2, 5, 6])
        #expect(!snapshot.hasMore)
        #expect(await builder.oldestSeq == 1)
    }

    /// Paging can split a call from its result.
    @Test func resultInALaterPageThanItsCall() async {
        let builder = TranscriptBuilder()
        _ = await builder.ingest(["type": "snapshot", "firstSeq": 2, "hasMore": true, "records": .array([result(2, id: "a")])])
        await builder.prepend(["firstSeq": 1, "hasMore": false, "records": .array([call(1, id: "a")])])
        #expect(steps(await builder.snapshot.items).map(\.state) == [.done])
    }

    @Test func liveTextGivesWayToTheMessage() async {
        let builder = TranscriptBuilder()
        _ = await builder.ingest(["type": "assistant-stream", "frame": ["type": "start", "attemptId": "x"]])
        for piece in ["Hel", "lo"] {
            _ = await builder.ingest(["type": "assistant-stream", "frame": ["type": "chunk", "chunk": ["type": "text-delta", "index": 0, "text": JSON(piece)]]])
        }
        guard case .answer(_, let source)? = await builder.snapshot.live.first?.content else { Issue.record("No live answer"); return }
        #expect(source == "Hello")
        _ = await builder.ingest(["type": "event", "event": event(1, "assistant/message", ["message": ["content": [["type": "text", "text": "Hello"]]]]).event])
        let snapshot = await builder.snapshot
        #expect(snapshot.live.isEmpty)
        #expect(snapshot.items.count == 1)
    }
}

@Suite("Terminal") struct TerminalTests {
    private func screen(_ buffer: TerminalBuffer) -> [String] {
        buffer.lines.map { String($0.cells.map(\.character)).replacing(#/\s+$/#, with: "") }
    }

    @Test func wrapsAndScrolls() {
        var buffer = TerminalBuffer(columns: 4, rows: 2)
        buffer.write("abcdef\r\nxy")
        #expect(screen(buffer) == ["abcd", "ef", "xy"])
        #expect(buffer.cursor.row == 1)
        #expect(buffer.cursor.column == 2)
    }

    @Test func movesErasesAndColors() {
        var buffer = TerminalBuffer(columns: 10, rows: 3)
        buffer.write("hello\u{1b}[2D\u{1b}[K\u{1b}[31;1mX\u{1b}[0m")
        #expect(screen(buffer).first == "helX")
        #expect(buffer.lines[0].cells[3].isBold)
        #expect(buffer.lines[0].cells[3].color != 0)
    }

    @Test func fullScreenProgramsRestoreTheShell() {
        var buffer = TerminalBuffer(columns: 10, rows: 3)
        buffer.write("$ vi\u{1b}[?1049h\u{1b}[2J\u{1b}[Hfile")
        #expect(screen(buffer).first == "file")
        buffer.write("\u{1b}[?1049l")
        #expect(screen(buffer).first == "$ vi")
    }

    /// Output arrives cut at any byte count, so sequences can be split.
    @Test func splitSequences() {
        var buffer = TerminalBuffer(columns: 10, rows: 2)
        for scalar in "a\u{1b}[31mb\u{1b}]0;title\u{07}c".unicodeScalars { buffer.write(String(scalar)) }
        #expect(screen(buffer).first == "abc")
    }

    @Test func survivesAnySize() {
        var buffer = TerminalBuffer(columns: 80, rows: 24)
        buffer.write("text\u{1b}[20;70H!")
        for (columns, rows) in [(1, 1), (200, 60), (30, 5), (80, 24)] {
            buffer.resize(columns: columns, rows: rows)
            buffer.write("\u{1b}[999;999Hz\n")
            #expect(buffer.lines.count >= buffer.rows)
            #expect(buffer.lines.allSatisfy { $0.cells.count == buffer.columns })
        }
    }
}

@Suite("Model list") struct ModelListTests {
    private let groups = [ModelGroup(id: "router", name: "Router", models: [.init(id: "a", name: "A", efforts: [])])]

    @Test func findsAModelOnlyUnderItsOwnProvider() {
        #expect(groups.lists(ModelChoice(provider: "router", model: "a", effort: "high")))
        #expect(!groups.lists(ModelChoice(provider: "router", model: "b")))
        #expect(!groups.lists(ModelChoice(provider: "other", model: "a")))
    }

    private let reply: JSON = ["groups": [["id": "ollama", "name": "Ollama Cloud", "models": [
        ["id": "glm-5.4", "name": "glm-5.4", "reasoning": ["efforts": [["id": "low", "name": "Low"], ["id": "high", "name": "High"]]]],
        ["id": "hy4", "name": "hy4"],
    ]]]]

    @MainActor private func makeSession() -> MacSession {
        MacSession(
            mac: SavedMac(id: "pc", name: "PC", port: 7878, hosts: [], fingerprint: "", deviceID: "device", key: Data()),
            onChange: { _ in }
        )
    }

    /// Without a second try, no model or reasoning level can be chosen until the app reconnects.
    @MainActor @Test func aFailedRequestIsRetriedAndBringsTheModelsAndTheirLevels() async {
        let session = makeSession()
        let reply = reply
        var attempts = 0

        await session.loadModels(request: {
            attempts += 1
            if attempts == 1 { throw BridgeError.closed }
            return reply
        }, retryDelay: 0)

        #expect(attempts == 2)
        #expect(session.modelCatalogState == .loaded)
        #expect(session.modelGroups.first?.models.map { $0.efforts.map(\.id) } == [["low", "high"], []])
    }

    @MainActor @Test func aFailedRefreshKeepsTheLastGoodList() async {
        let session = makeSession()
        let reply = reply
        await session.loadModels(request: { reply })
        var attempted = false

        await session.loadModels(request: {
            attempted = true
            throw BridgeError.closed
        }, isCurrent: { !attempted }, retryDelay: 0)

        #expect(session.modelCatalogState == .failed)
        #expect(session.modelGroups.first?.models.map(\.id) == ["glm-5.4", "hy4"])
    }
}

@Suite("Settings") struct SettingsTests {
    @Test func namesFieldsForPeople() {
        #expect(SettingsGroup.title("maxOutputBytes") == "Max output bytes")
        #expect(SettingsGroup.title("time_zone") == "Time zone")
    }

    @Test func numbersKnowTheirLimits() throws {
        let item: JSON = ["ns": "web", "autoGenerate": true, "schema": ["uid": 1, "refs": [
            "1": ["type": "object", "dict": ["count": 2, "delay": 3, "size": 4]], "2": ["type": "number", "meta": ["step": 1, "min": 1, "max": 50]],
            "3": ["type": "number", "meta": ["step": 1, "min": 1, "max": 2147483647]], "4": ["type": "number"],
        ]]]
        let fields = try #require(SettingsGroup(item)).fields
        #expect(fields.map { $0.limits.map { String(localized: $0) } } == ["From 1 to 50", "1 or more", nil])
        #expect(fields[0].kind == .number(whole: true, range: 1...50))
    }

    @Test func fieldsTheAppCannotEditSayWhy() throws {
        let item: JSON = ["ns": "web", "autoGenerate": true, "value": ["on": true, "list": []], "secrets": [["path": ["key"], "set": true]], "schema": ["uid": 1, "refs": [
            "1": ["type": "object", "dict": ["on": 2, "list": 3, "key": 4]], "2": ["type": "boolean"], "3": ["type": "array"], "4": ["type": "string"],
        ]]]
        let fields = try #require(SettingsGroup(item)).fields
        #expect(fields.filter { $0.readOnlyReason != nil }.map(\.id).sorted() == ["key", "list"])
    }
}

@Suite("Project order") struct ProjectOrderTests {
    private let order = ["a", "b", "c", "d"]

    /// Applies a move the way DSH does: take the project out, and put it before the other.
    private func applied(_ move: Project.Move) throws -> [String] {
        var ids = order.filter { $0 != move.id }
        try ids.insert(move.id, at: move.before.map { try #require(ids.firstIndex(of: $0)) } ?? ids.endIndex)
        return ids
    }

    @Test func dshEndsUpWithTheOrderOnScreen() throws {
        for source in order.indices {
            for destination in 0...order.count {
                var shown = order
                shown.move(fromOffsets: [source], toOffset: destination)
                let move = Project.Move(in: order, from: [source], to: destination)
                if shown == order { #expect(move == nil) } else { #expect(try applied(#require(move)) == shown) }
            }
        }
    }

    @Test func theLastPlaceIsBeforeNothing() throws {
        let move = try #require(Project.Move(in: order, from: [0], to: 4))
        #expect(move.id == "a" && move.before == nil)
    }

    /// The list on the first page shows only some projects: dropping below them stays above the rest.
    @Test func theEndOfAShortListIsBeforeTheNextProject() {
        #expect(Project.Move(in: order, from: [0], to: 2)?.before == "c")
    }
}

@Suite("Changed files") struct ChangeSetTests {
    private func changes(_ seq: Int, turn: Int, total: Int) -> JSON {
        ["type": "event", "event": ["seq": JSON(seq), "type": "workspace/changes", "data": ["turn": JSON(turn), "total": JSON(total), "added": 3, "deleted": 1, "files": [["display": "a.txt", "added": 3, "deleted": 1]]]]]
    }

    @Test func laterRecordReplacesTheSameTurn() async {
        let builder = TranscriptBuilder()
        for frame in [changes(1, turn: 1, total: 1), changes(2, turn: 1, total: 2), changes(3, turn: 2, total: 1)] { _ = await builder.ingest(frame) }
        let sets = await builder.snapshot.items.compactMap { item -> ChangeSet? in if case .changes(let set) = item.content { set } else { nil } }
        #expect(sets.map(\.seq) == [2, 3])
        #expect(sets.map(\.total) == [2, 1])
        #expect(sets.first?.files.first?.name == "a.txt")
    }
}

@Suite("Terminal size") struct TerminalResizeTests {
    private func text(_ buffer: TerminalBuffer) -> [String] {
        buffer.lines.map { String($0.cells.map(\.character)).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    @Test func promptStaysInPlaceWhenTheKeyboardComesAndGoes() {
        var buffer = TerminalBuffer(columns: 20, rows: 10)
        buffer.write("$ ")
        for rows in [30, 8, 24] {
            buffer.resize(columns: 20, rows: rows)
            #expect(buffer.cursor.row == 0)
            buffer.write("\r\u{1B}[J$ ")
        }
        #expect(text(buffer) == ["$"])
    }

    @Test func shrinkingKeepsTextAboveTheCursor() {
        var buffer = TerminalBuffer(columns: 20, rows: 6)
        buffer.write("a\r\nb\r\nc\r\nd")
        buffer.resize(columns: 20, rows: 2)
        #expect(buffer.cursor.row == 1)
        #expect(text(buffer) == ["a", "b", "c", "d"])
    }
}

@Suite struct ModelErrorTests {
    private let limit = #"[429] {"error":{"message":"You have exhausted your capacity on this model. Your quota will reset after 1h 13m 41s.","code":429}}"#

    @Test func rateLimitNamesTheTime() {
        #expect(ModelError.resetDelay(in: limit) == 4421)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let result = ModelError.explain(limit, at: start)
        #expect(!result.text.contains("{") && result.text.contains("rate limit"))
        #expect(result.details == limit)
    }

    @Test func rateLimitWithoutATimeMakesNoneUp() {
        #expect(ModelError.resetDelay(in: "[429] rate_limit") == nil)
        #expect(ModelError.explain("[429] rate_limit").text.contains("later"))
    }

    @Test func numbersInPlainTextAreNoStatus() {
        let text = "The file has 429 lines"
        #expect(ModelError.explain(text).text == text)
        #expect(ModelError.explain(text).details == nil)
    }

    @Test func nestedMessagesComeOut() {
        #expect(ModelError.explain(#"{"error":{"message":"Model is not loaded"}}"#).text == "Model is not loaded")
    }
}
