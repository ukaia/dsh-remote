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
    private(set) var tokensUsed = 0
    fileprivate(set) var completedTurn = 0
    private(set) var isUnread = false
    private(set) var hasFailed = false

    init(id: String) { self.id = id }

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
            set(\.tokensUsed, ["uncachedInputTokens", "outputTokens", "cacheReadTokens", "cacheWriteTokens"].reduce(0) { $0 + (value[$1].int ?? 0) })
        case "contextPressure":
            let used = value.projectedTokens.int ?? value.pressureTokens.int
            let window = value.contextWindow.int.flatMap { $0 > 0 ? $0 : nil }
            set(\.contextTokens, used)
            set(\.contextWindow, window)
            set(\.contextUse, used.flatMap { used in window.map { min(1, Double(used) / Double($0)) } })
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
        let extras = images.count + files.count
        return QueuedPrompt(id: id, text: text.isEmpty ? "\(extras) attachment\(extras == 1 ? "" : "s")" : text, isSteering: isSteering)
    }
}
