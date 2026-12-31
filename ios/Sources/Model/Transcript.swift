import Foundation

struct ChatImage: Hashable, Sendable, Identifiable {
    var id: String
    var reference: JSON
    var aspectRatio: Double
    var name: String?
}

struct ToolStep: Identifiable, Hashable, Sendable {
    enum State: Hashable, Sendable { case running, done, failed }
    enum Kind: Hashable, Sendable { case thought, tool }

    var id: String
    var kind: Kind
    var name: String
    /// One line that says what the step does, such as the command it runs.
    var summary: String
    /// The full reasoning, or the tool's input.
    var input: String
    var output: String
    var images: [ChatImage] = []
    var state: State

    var title: String { kind == .thought ? "Thought" : ToolNames.title(name) }
    var symbol: String { kind == .thought ? "brain" : ToolNames.symbol(name) }
}

/// The files one turn changed. `seq` names the record DSH compares from.
struct ChangeSet: Hashable, Sendable {
    struct File: Identifiable, Hashable, Sendable {
        var id: Int
        var name: String
        var added: Int
        var deleted: Int
    }

    var seq: Int
    var turn: Int
    var files: [File]
    var total: Int
    var added: Int
    var deleted: Int

    init?(seq: Int, _ data: JSON) {
        guard let turn = data.turn.int, let total = data.total.int, total > 0 else { return nil }
        self.seq = seq
        self.turn = turn
        self.total = total
        added = data.added.int ?? 0
        deleted = data.deleted.int ?? 0
        files = data.files.array.enumerated().map { File(id: $0, name: $1.display.string ?? $1.path.string ?? "", added: $1.added.int ?? 0, deleted: $1.deleted.int ?? 0) }
    }
}

struct ChatItem: Identifiable, Hashable, Sendable {
    enum Notice: Hashable, Sendable { case info, error }
    enum Content: Hashable, Sendable {
        case prompt(text: String, images: [ChatImage], files: [String])
        case answer([MarkdownBlock], source: String)
        case activity([ToolStep])
        /// The last value is the original wording, when the text says it more plainly.
        case notice(Notice, String, details: String? = nil)
        case changes(ChangeSet)
    }

    var id: String
    /// The journal position, used to fork from here.
    var seq: Int?
    var date: Date?
    var content: Content
}

enum ToolNames {
    static func title(_ name: String) -> String {
        switch name {
        case "bash", "shell", "exec": "Run command"
        case "read", "read_file": "Read file"
        case "write", "write_file": "Write file"
        case "edit", "edit_file", "multi_edit", "apply_patch", "str_replace": "Edit file"
        case "grep": "Search text"
        case "glob", "list", "ls": "Find files"
        case "web_search": "Search the web"
        case "web_fetch", "fetch": "Open web page"
        case "ask_user_question": "Asked you"
        case "todo_write", "todo": "Update to-dos"
        case "task", "agent", "subagent", "spawn_agent": "Start subagent"
        case "skill", "read_skill": "Use skill"
        default: name.replacing("mcp__", with: "").replacing("__", with: " · ").replacing("_", with: " ").localizedCapitalized
        }
    }

    static func symbol(_ name: String) -> String {
        switch name {
        case "bash", "shell", "exec": "terminal"
        case "read", "read_file": "doc.text"
        case "write", "write_file": "doc.badge.plus"
        case "edit", "edit_file", "multi_edit", "apply_patch", "str_replace": "pencil.line"
        case "grep", "glob", "list", "ls": "magnifyingglass"
        case "web_search", "web_fetch", "fetch": "globe"
        case "ask_user_question": "questionmark.bubble"
        case "todo_write", "todo": "checklist"
        case "task", "agent", "subagent", "spawn_agent": "person.2"
        case "skill", "read_skill": "wand.and.stars"
        default: name.hasPrefix("mcp__") ? "puzzlepiece.extension" : "wrench.and.screwdriver"
        }
    }

    static func summary(name: String, arguments: String) -> String {
        guard let input = JSON(text: arguments) else { return "" }
        for key in ["description", "command", "file_path", "path", "pattern", "query", "url", "title", "prompt", "name", "objective"] {
            if let text = input[key].string, !text.isEmpty { return firstLine(text) }
        }
        if let question = input.questions.array.first?.question.string { return question }
        return ""
    }

    static func input(name: String, arguments: String) -> String {
        guard let input = JSON(text: arguments) else { return arguments }
        if let command = input.command.string { return command }
        return input.object.isEmpty ? "" : input.prettyText
    }

    static func firstLine(_ text: String) -> String {
        String(text.split(whereSeparator: \.isNewline).first?.prefix(160) ?? "")
    }
}

/// What the screen shows, built from DSH's journal and live stream.
struct TranscriptSnapshot: Sendable {
    var items: [ChatItem] = []
    /// The answer that is being written right now.
    var live: [ChatItem] = []
    var hasMore = false
}

/// Turns journal events into rows. Runs off the main thread; Markdown is
/// parsed here so scrolling never waits for it.
actor TranscriptBuilder {
    private var items: [ChatItem] = []
    private var stepPositions: [String: (item: Int, step: Int)] = [:]
    private var seen: Set<Int> = []
    /// Results whose call is on a page that has not been loaded yet.
    private var waitingResults: [String: JSON] = [:]
    private var hasTurnEnd = false
    private var older: Int?
    private var hasMore = false
    private var attempt: LiveAttempt?

    var snapshot: TranscriptSnapshot {
        TranscriptSnapshot(items: items, live: attempt?.render() ?? [], hasMore: hasMore)
    }

    var oldestSeq: Int? { older }

    /// Reads one `session/follow` frame. Returns true when it should be shown
    /// at once rather than with the next batch of streamed text.
    func ingest(_ frame: JSON) -> Bool {
        switch frame.type.string {
        case "snapshot":
            rebuild(from: frame.records.array.map(\.event))
            older = frame.firstSeq.int
            hasMore = frame.hasMore.bool ?? false
            let active = frame.assistantStream.activeAttempt
            attempt = active.isNull ? nil : LiveAttempt(baseline: active)
            return true
        case "event":
            append(frame.event)
            if frame.event.type.string == "assistant/message" || frame.event.type.string == "turn/end" { attempt = nil }
            return true
        case "assistant-stream":
            let update = frame.frame
            switch update.type.string {
            case "start": attempt = LiveAttempt(id: update.attemptId.string ?? "live")
            case "chunk": attempt?.apply(update.chunk)
            // The finished message arrives as an event and replaces the live text.
            case "end": if update.outcome.eventType.string != "assistant/message" { attempt = nil }
            default: break
            }
            return false
        default: return false
        }
    }

    func prepend(_ page: JSON) {
        let later = items
        let laterSeen = seen
        let laterResults = waitingResults
        let laterTurnEnd = hasTurnEnd
        rebuild(from: page.records.array.map(\.event))
        // A tool result can sit in a later page than its call.
        items += later
        seen.formUnion(laterSeen)
        reindex()
        for (call, data) in laterResults { finish(call, data) }
        if laterTurnEnd { settleRunningSteps() }
        hasTurnEnd = hasTurnEnd || laterTurnEnd
        older = page.firstSeq.int ?? older
        hasMore = page.hasMore.bool ?? false
    }

    private func reindex() {
        stepPositions.removeAll(keepingCapacity: true)
        for (index, item) in items.enumerated() {
            guard case .activity(let steps) = item.content else { continue }
            for (offset, step) in steps.enumerated() { stepPositions[step.id] = (index, offset) }
        }
    }

    private func rebuild(from events: [JSON]) {
        items.removeAll(keepingCapacity: true)
        stepPositions.removeAll(keepingCapacity: true)
        seen.removeAll(keepingCapacity: true)
        waitingResults.removeAll()
        hasTurnEnd = false
        for event in events { append(event) }
    }

    private func append(_ event: JSON) {
        guard let seq = event.seq.int, seen.insert(seq).inserted else { return }
        let data = event.data
        let date = event.time.date
        func add(_ content: ChatItem.Content, part: Int = 0) {
            items.append(ChatItem(id: "\(seq).\(part)", seq: seq, date: date, content: content))
        }
        switch event.type.string {
        case "user/message":
            let (text, images, files) = Self.prompt(data.content.array)
            add(.prompt(text: text, images: images, files: files))
        case "assistant/message":
            for (part, block) in data.message.content.array.enumerated() {
                switch block.type.string {
                case "text":
                    guard let text = block.text.string, !text.allSatisfy(\.isWhitespace) else { continue }
                    add(.answer(Markdown.parse(text), source: text), part: part)
                case "reasoning":
                    guard let text = block.text.string, !text.allSatisfy(\.isWhitespace) else { continue }
                    addStep(Self.thought(id: "\(seq).\(part)", text: text, state: .done), seq: seq, part: part, date: date)
                case "tool-call":
                    let name = block.name.string ?? "tool"
                    let arguments = block.arguments.string ?? ""
                    addStep(ToolStep(
                        id: block.id.string ?? "\(seq).\(part)", kind: .tool, name: name,
                        summary: ToolNames.summary(name: name, arguments: arguments),
                        input: ToolNames.input(name: name, arguments: arguments), output: "", state: .running
                    ), seq: seq, part: part, date: date)
                default: continue
                }
            }
            if data.interrupted.bool == true { add(.notice(.info, "Stopped"), part: 1000) }
        case "tool/result":
            if let call = data.message.toolCallId.string { finish(call, data) }
        case "turn/end":
            // Steps without a result were cut off with the turn.
            settleRunningSteps()
            hasTurnEnd = true
            switch data.reason.kind.string {
            case "error":
                let (text, details) = ModelError.explain(data.reason.error.message.string ?? String(localized: "The model returned an error."), code: data.reason.error.code.string, at: date)
                add(.notice(.error, text, details: details))
            case "aborted", "interrupted": add(.notice(.info, "Stopped"))
            case "max-tokens": add(.notice(.info, "The answer reached the length limit."))
            case "blocked": add(.notice(.info, "The turn was blocked."))
            default: break
            }
        case "workspace/changes":
            guard let changes = ChangeSet(seq: seq, data) else { return }
            // A later record for the same turn replaces the earlier one.
            if let index = items.lastIndex(where: { if case .changes(let old) = $0.content { old.turn == changes.turn } else { false } }) {
                items[index].content = .changes(changes)
            } else { add(.changes(changes)) }
        case "command/run":
            let name = data.name.string ?? ""
            if data.source.kind.string == "user" {
                add(.prompt(text: "/" + name + (data.args.string ?? ""), images: [], files: []))
            }
        case "command/done":
            if let text = data.text.string, !text.isEmpty { add(.notice(data.kind.string == "error" ? .error : .info, text)) }
        case "compaction/end": add(.notice(.info, "Older messages were compacted"))
        default: break
        }
    }

    private func addStep(_ step: ToolStep, seq: Int, part: Int, date: Date?) {
        if let last = items.indices.last, case .activity(var steps) = items[last].content {
            steps.append(step)
            items[last].content = .activity(steps)
            stepPositions[step.id] = (last, steps.count - 1)
        } else {
            items.append(ChatItem(id: "\(seq).\(part)", seq: seq, date: date, content: .activity([step])))
            stepPositions[step.id] = (items.count - 1, 0)
        }
    }

    private func finish(_ call: String, _ data: JSON) {
        guard let position = stepPositions[call], case .activity(var steps) = items[position.item].content else {
            waitingResults[call] = data
            return
        }
        let content = data.message.content.array
        steps[position.step].output = content.compactMap(\.text.string).joined(separator: "\n")
        steps[position.step].images = content.compactMap(Self.image)
        steps[position.step].state = data.message.isError.bool == true ? .failed : .done
        items[position.item].content = .activity(steps)
    }

    private func settleRunningSteps() {
        guard let last = items.lastIndex(where: { if case .activity = $0.content { true } else { false } }),
              case .activity(var steps) = items[last].content, steps.contains(where: { $0.state == .running }) else { return }
        for index in steps.indices where steps[index].state == .running { steps[index].state = .failed }
        items[last].content = .activity(steps)
    }

    static func thought(id: String, text: String, state: ToolStep.State) -> ToolStep {
        ToolStep(id: id, kind: .thought, name: "", summary: ToolNames.firstLine(text), input: text, output: "", state: state)
    }

    static func prompt(_ content: [JSON]) -> (String, [ChatImage], [String]) {
        (
            content.compactMap { $0.type.string == "text" ? $0.text.string : nil }.joined(separator: "\n"),
            content.compactMap(image),
            content.compactMap { $0.type.string == "file" ? $0.attachment.name.string ?? $0.name.string ?? "File" : nil }
        )
    }

    private static func image(_ block: JSON) -> ChatImage? {
        guard block.type.string == "image", let id = block.attachment.attachmentId.string else { return nil }
        let width = block.attachment.width.double ?? 1
        let height = block.attachment.height.double ?? 1
        return ChatImage(id: id, reference: block.attachment, aspectRatio: height > 0 ? width / height : 1, name: block.attachment.name.string)
    }
}

/// The model's answer while it streams.
private struct LiveAttempt {
    private enum Part {
        case text(GrowingMarkdown)
        case thought(String)
        case tool(id: String, name: String, arguments: String)
    }

    let id: String
    private var parts: [Int: Part] = [:]

    init(id: String) { self.id = id }

    /// Rebuilds the answer so far from the packed form DSH sends on connect.
    init(baseline: JSON) {
        id = baseline.attemptId.string ?? "live"
        for record in baseline.stream.array {
            let index = record.index
            switch record.type.string {
            case "text-chunks":
                apply(["type": "text-delta", "index": index, "text": JSON(record.texts.array.compactMap(\.string).joined())])
            case "reasoning-chunks":
                apply(["type": "reasoning-delta", "index": index, "text": JSON(record.texts.array.compactMap(\.string).joined())])
            case "tool-call-chunks":
                apply(["type": "tool-call-delta", "index": index, "id": record.id, "name": record.name,
                       "argumentsDelta": JSON(record.args.array.compactMap(\.string).joined())])
            default: apply(record.chunk)
            }
        }
    }

    mutating func apply(_ chunk: JSON) {
        guard let index = chunk.index.int else { return }
        switch chunk.type.string {
        case "text-delta":
            var markdown = if case .text(let current)? = parts[index] { current } else { GrowingMarkdown() }
            parts[index] = nil
            markdown.append(chunk.text.string ?? "")
            parts[index] = .text(markdown)
        case "reasoning-delta":
            let current = if case .thought(let current)? = parts[index] { current } else { "" }
            parts[index] = .thought(current + (chunk.text.string ?? ""))
        case "tool-call-delta":
            var (id, name, arguments) = if case .tool(let id, let name, let arguments)? = parts[index] { (id, name, arguments) } else { ("", "", "") }
            if let next = chunk.id.string, !next.isEmpty { id = next }
            if let next = chunk.name.string, !next.isEmpty { name = next }
            arguments += chunk.argumentsDelta.string ?? ""
            parts[index] = .tool(id: id, name: name, arguments: arguments)
        default: break
        }
    }

    mutating func render() -> [ChatItem] {
        var items: [ChatItem] = []
        let last = parts.keys.max()
        for index in parts.keys.sorted() {
            guard let part = parts[index] else { continue }
            var step: ToolStep?
            switch part {
            case .text(var markdown):
                let blocks = markdown.blocks()
                parts[index] = .text(markdown)
                if !blocks.isEmpty { items.append(ChatItem(id: "live.\(id).\(index)", content: .answer(blocks, source: markdown.text))) }
            case .thought(let text):
                step = TranscriptBuilder.thought(id: "live.\(id).\(index)", text: text, state: index == last ? .running : .done)
            case .tool(let call, let name, let arguments):
                step = ToolStep(
                    id: call.isEmpty ? "live.\(id).\(index)" : call, kind: .tool, name: name,
                    summary: ToolNames.summary(name: name, arguments: arguments),
                    input: ToolNames.input(name: name, arguments: arguments), output: "", state: .running
                )
            }
            guard let step else { continue }
            if let end = items.indices.last, case .activity(let steps) = items[end].content {
                items[end].content = .activity(steps + [step])
            } else {
                items.append(ChatItem(id: "live.\(id).\(index)", content: .activity([step])))
            }
        }
        return items
    }
}
