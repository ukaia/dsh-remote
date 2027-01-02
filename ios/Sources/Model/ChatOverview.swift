/// What the other chats are doing: those that need an answer, those that work, and the last ones used.
@MainActor
struct ChatOverview {
    /// The oldest open request of each chat.
    let waiting: [PendingRequest]
    let working: [ChatSummary]
    let recent: [ChatSummary]

    var activeCount: Int { waiting.count + working.count }

    /// `openID` is the chat on screen, which needs no way to itself.
    init(_ session: MacSession, besides openID: String? = nil, limit: Int = 10) {
        var asking: Set<String> = []
        waiting = session.requests.filter { request in
            let owner = session.mainChat(of: request.chatID)
            return request.chatID != openID && owner != openID && asking.insert(owner).inserted
        }
        let others = session.recentChats.filter { $0.id != openID && !asking.contains($0.id) }
        working = others.filter(\.isRunning)
        recent = Array(others.lazy.filter { !$0.isRunning }.prefix(limit))
    }
}

extension MacSession {
    /// The chat a person started, for one that its agents did.
    func mainChat(of chatID: String) -> String {
        var id = chatID
        var seen: Set<String> = []
        while seen.insert(id).inserted, let chat = chats[id], chat.isSubagent, let parent = chat.parentID { id = parent }
        return id
    }
}

extension ChatSummary {
    /// How far the to-dos are, and the one in hand. DSH sends the text of a reply only once it
    /// is finished, so without to-dos this is what was asked.
    var progress: String {
        guard !todos.isEmpty else { return preview }
        let done = todos.count { $0.status == "completed" }
        let count = String(localized: "\(done) of \(todos.count)")
        guard let current = todos.first(where: { $0.status == "in_progress" })?.text, !current.isEmpty else { return count }
        return "\(count) · \(current)"
    }
}
