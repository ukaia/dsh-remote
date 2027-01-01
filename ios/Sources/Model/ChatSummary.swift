import Foundation
import Observation

struct ModelChoice: Hashable, Codable, Sendable {
    var provider: String
    var model: String
    var effort: String?

    init(provider: String, model: String, effort: String? = nil) {
        self.provider = provider
        self.model = model
        self.effort = effort
    }

    init?(_ json: JSON) {
        guard let provider = json.provider.string, let model = json.model.string else { return nil }
        self.init(provider: provider, model: model, effort: json.reasoningEffort.string)
    }
}

struct QueuedPrompt: Identifiable, Hashable, Sendable {
    var id: String
    var text: String
    /// Steering messages go into the turn that is running.
    var isSteering: Bool
    var attachmentCount = 0
    /// DSH takes only text for an edit and replaces the whole message with it, attachments included.
    var isTextOnly = true
    var label: String { text.isEmpty ? attachmentLabel : text }
    var attachmentLabel: String { "\(attachmentCount) attachment\(attachmentCount == 1 ? "" : "s")" }
}

struct TodoEntry: Identifiable, Hashable, Sendable {
    var id: Int
    var text: String
    var status: String
}

struct Goal: Hashable, Sendable {
    var objective: String
    var phase: String
    var blockedReason: String?
}

/// One chat as the list shows it. Each chat is its own observable object, so
/// an update to one row leaves the others alone.
@MainActor @Observable
final class ChatSummary: Identifiable {
    nonisolated let id: String
    private(set) var title = ""
    /// The title without markup. DSH may use the first words of a message as they are.
    private var shownTitle = ""
    private(set) var preview = ""
    private(set) var directory = ""
    private(set) var updatedAt = Date.distantPast
    private(set) var isRunning = false
    private(set) var isBlank = false
    private(set) var isSubagent = false
    private(set) var parentID: String?
    private(set) var model: ModelChoice?
    private(set) var permission: String?
    private(set) var isAskingQuestion = false
    private(set) var queue: [QueuedPrompt] = []
    private(set) var todos: [TodoEntry] = []
    private(set) var goal: Goal?
    private(set) var isPlanning = false
    /// How full the context is. Nil when the provider names no limit for the model.
    private(set) var contextUse: Double?
    private(set) var contextTokens: Int?
    private(set) var contextWindow: Int?
    /// Provider-reported usage for this chat, split into disjoint buckets.
    /// `inputTokens` is DSH's uncached input, so the four buckets add up to `tokensUsed`.
    private(set) var inputTokens = 0
    private(set) var outputTokens = 0
    private(set) var cacheReadTokens = 0
    private(set) var cacheWriteTokens = 0
    /// The sum of the four buckets. Zero when the provider has not reported usage.
    private(set) var tokensUsed = 0
    /// DSH sends `tokenUsage` with zero buckets even before a provider reports a
    /// sample. A context-pressure reading is only present once it has, so it is
    /// the second sign that the zeros are real rather than "not reported yet".
    private(set) var hasProviderUsageSample = false
    fileprivate(set) var completedTurn = 0
    private(set) var isUnread = false
    private(set) var hasFailed = false

    init(id: String) { self.id = id }

    /// Whether this chat has provider-reported token usage to show. The empty
    /// `tokenUsage` projection DSH sends for a chat with no sample is not usage.
    var hasTokenUsage: Bool { tokensUsed > 0 || hasProviderUsageSample }

    /// What its main chat calls a subagent. DSH gives subagents no title of their own.
    var agentName: String?
    var displayTitle: String { !shownTitle.isEmpty ? shownTitle : agentName ?? String(localized: "New chat") }

    /// Skips writes that change nothing, so views are not redrawn for them.
    private func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<ChatSummary, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    func apply(summary: JSON) {
        if let date = summary.updatedAt.date { set(\.updatedAt, date) }
        set(\.isRunning, summary.running.bool ?? false)
        set(\.isBlank, summary.blank.bool ?? false)
        set(\.isSubagent, summary.origin.string == "subagent" || summary.parentSessionId.string != nil && summary.origin.string != nil)
        set(\.parentID, summary.parentSessionId.string)
        if let directory = summary.cwd.string { set(\.directory, directory) }
        for (key, value) in summary.projections["values"].object { apply(key: key, value: value) }
    }

    func apply(key: String, value: JSON) {
        switch key {
        case "title":
            set(\.title, value.string ?? "")
            set(\.shownTitle, Markdown.title(title))
        case "preview": set(\.preview, Markdown.plain(value.string ?? ""))
        case "sessionListMetadata": if let blank = value.blank.bool { set(\.isBlank, blank) }
        case "modelSelection": set(\.model, ModelChoice(value.next) ?? ModelChoice(value.lastUsed))
        case "permissions": set(\.permission, value.currentValue.string)
        case "userQuestions": set(\.isAskingQuestion, !value.active.array.isEmpty)
        case "inbox":
            let steering = value["next-step"].array.compactMap { Self.queued($0, isSteering: true) }
            set(\.queue, steering + value["next-turn"].array.compactMap { Self.queued($0, isSteering: false) })
        case "todos":
            let items = value.array.isEmpty ? value.todos.array : value.array
            set(\.todos, items.enumerated().map { TodoEntry(id: $0, text: $1.content.string ?? "", status: $1.status.string ?? "pending") })
        case "goal":
            let goal = value.goal.isNull ? value : value.goal
            set(\.goal, goal.objective.string.map { Goal(objective: $0, phase: goal.phase.string ?? "active", blockedReason: goal.blockedReason.message.string) })
        case "plan": set(\.isPlanning, value.active.bool ?? false)
        case "tokenUsage":
            let input = value.uncachedInputTokens.int ?? 0
            let output = value.outputTokens.int ?? 0
            let cacheRead = value.cacheReadTokens.int ?? 0
            let cacheWrite = value.cacheWriteTokens.int ?? 0
            set(\.inputTokens, input)
            set(\.outputTokens, output)
            set(\.cacheReadTokens, cacheRead)
            set(\.cacheWriteTokens, cacheWrite)
            set(\.tokensUsed, input + output + cacheRead + cacheWrite)
        case "contextPressure":
            let pressure = value.pressureTokens.int
            let projected = value.projectedTokens.int
            let used = projected ?? pressure
            let window = value.contextWindow.int.flatMap { $0 > 0 ? $0 : nil }
            set(\.contextTokens, used)
            set(\.contextWindow, window)
            set(\.contextUse, used.flatMap { used in window.map { min(1, Double(used) / Double($0)) } })
            // Both readings are absent until a provider reports usage; a window
            // can be known from the model list before any request is made.
            set(\.hasProviderUsageSample, pressure != nil || projected != nil)
        default: break
        }
    }

    func apply(status: JSON) {
        set(\.completedTurn, status.completedTurn.int ?? 0)
        set(\.hasFailed, status.failed.bool ?? false)
        set(\.isUnread, status.manualUnread.bool == true || (status.completedTurn.int ?? 0) > (status.readTurn.int ?? 0))
    }

    func setRunning(_ running: Bool) { set(\.isRunning, running) }
    func setUpdated(_ date: Date) { set(\.updatedAt, max(date, updatedAt)) }
    func markReadLocally() { set(\.isUnread, false) }

    private static func queued(_ message: JSON, isSteering: Bool) -> QueuedPrompt? {
        guard message.source.kind.string == "user", let id = message.id.string else { return nil }
        let (text, images, files) = TranscriptBuilder.prompt(message.content.array)
        return QueuedPrompt(id: id, text: text, isSteering: isSteering, attachmentCount: images.count + files.count,
                            isTextOnly: message.content.array.allSatisfy { $0.type.string == "text" })
    }
}
