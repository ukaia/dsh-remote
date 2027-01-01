import SwiftUI

/// The work around a chat, beside it where there is room: the task board its agents share,
/// its subagents and background tasks, then the other chats of the project.
struct ActivityPanel: View {
    let chat: ChatModel
    let project: Project?
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.isSplit) private var isSplit
    @State private var activity = ChatActivity()
    @State private var runner = ActionRunner()
    @State private var isStoppingTeam = false

    private struct FollowKey: Equatable { var chatID: String?; var connection: ObjectIdentifier? }

    var body: some View {
        NavigationStack {
            List {
                if let parent = chat.summary?.parentID.flatMap({ session.chats[$0] }) {
                    Button { router.open(.chat(parent.id)) } label: {
                        HStack(spacing: 12) { Image(systemName: "arrow.turn.up.left"); Text(parent.displayTitle) }.font(.subheadline.weight(.medium)).lineLimit(1).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain).activityRow()
                }
                TaskBoard(tasks: activity.tasks, chatID: chat.chatID)
                SubagentSection(agents: agents)
                BackgroundSection(tasks: activity.background, chatID: chat.chatID ?? "", runner: runner)
                TodoSection(todos: chat.summary?.todos ?? [])
                if let changes { ChangesSection(changes: changes, chatID: chat.chatID ?? "") }
                if !others.isEmpty { OtherChats(chats: others) }
                if chat.chatID != nil, chat.summary?.isSubagent != true, let isOn = activity.isTeamworkOn { teamwork(isOn) }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollContentBackground(.hidden).background(Theme.base, ignoresSafeAreaEdges: .all)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .overlay {
                if isEmpty { ContentUnavailableView("Nothing in progress", systemImage: "checklist", description: Text("Tasks, subagents and background work appear here while DSH works.")).allowsHitTesting(false) }
            }
            .navigationTitle(project == nil ? "Background Work" : "Activity").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Beside the chat, the button that opened the panel also closes it.
                if !isSplit { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { router.isShowingActivity = false } } }
            }
        }
        .onChange(of: FollowKey(chatID: chat.chatID, connection: session.connection.map(ObjectIdentifier.init)), initial: true) { activity.follow(chatID: chat.chatID, in: session) }
        .errorAlert(runner)
    }

    private func teamwork(_ isOn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Agent teamwork", isOn: Binding { isOn } set: { on in if on { setTeamwork(true) } else { isStoppingTeam = true } })
            Text("Agents share a task board in this chat. Better for complex work, and uses more tokens.").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 20).activityRow()
        .confirmationDialog("Turn off agent teamwork?", isPresented: $isStoppingTeam, titleVisibility: .visible) {
            Button("Turn Off", role: .destructive) { setTeamwork(false) }
        } message: { Text("Agents in this chat stop using the shared tasks. This can affect the task at hand and raise later token use.") }
    }

    private func setTeamwork(_ on: Bool) {
        guard let id = chat.chatID else { return }
        runner.run { try await session.call("agentTeams/setEnabled", ["agentId": JSON(id), "enabled": JSON(booleanLiteral: on)]) }
    }

    private var agents: [ChatSummary] { chat.chatID.map(session.subagents(of:)) ?? [] }
    private var others: [ChatSummary] {
        guard let project else { return [] }
        let chats = (session.chatsByProject[project.id] ?? []).filter { $0.id != chat.chatID && $0.id != chat.summary?.parentID }
        return Array((chats.filter(\.isRunning) + chats.filter { !$0.isRunning }).prefix(8))
    }

    private var changes: ChangeSet? {
        for item in chat.items.reversed() { if case .changes(let changes) = item.content { return changes } }
        return nil
    }

    private var isEmpty: Bool {
        activity.tasks.isEmpty && agents.isEmpty && activity.background.isEmpty && (chat.summary?.todos.isEmpty ?? true) && changes == nil && others.isEmpty
    }
}

/// A small gray heading with a count, that folds its rows away.
private struct ActivitySection<Rows: View>: View {
    let title: LocalizedStringKey
    let count: Int
    var startsClosed = false
    @ViewBuilder let rows: Rows
    @State private var isToggled = false

    var body: some View {
        let isOpen = startsClosed == isToggled
        Button { withAnimation(.snappy) { isToggled.toggle() } } label: {
            HStack(spacing: 6) {
                Text("\(Text(title)) · \(count)")
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).rotationEffect(.degrees(isOpen ? 0 : -90))
            }
            .font(.footnote.weight(.medium)).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).padding(.top, 10).accessibilityHint(isOpen ? "Hides the rows" : "Shows the rows").activityRow()
        if isOpen { rows }
    }
}

private extension View {
    func activityRow() -> some View {
        navigationLinkIndicatorVisibility(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16)).listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

/// State, title, the current step, and when.
private struct ActivityRow: View {
    let state: StateRing.State
    let title: String
    var detail: String?
    var date: Date?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            StateRing(state: state).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).lineLimit(2).foregroundStyle(state == .done ? .secondary : .primary).frame(maxWidth: .infinity, alignment: .leading)
                    if let date { ShortTime(date: date) }
                }
                if let detail, !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
            }
        }
        .padding(.vertical, 8).contentShape(.rect)
        .accessibilityElement(children: .combine).accessibilityValue(label)
    }

    private var label: Text {
        switch state {
        case .waiting: Text("Pending")
        case .working: Text("In progress")
        case .blocked: Text("Blocked")
        case .done: Text("Completed")
        case .failed: Text("Failed")
        }
    }
}

private struct TaskBoard: View {
    let tasks: [TeamTask]
    let chatID: String?

    var body: some View {
        group("In progress", .inProgress)
        group("Pending", .pending)
        group("Completed", .completed, startsClosed: true)
    }

    @ViewBuilder private func group(_ title: LocalizedStringKey, _ status: TeamTask.Status, startsClosed: Bool = false) -> some View {
        let tasks = tasks.filter { $0.status == status }
        if !tasks.isEmpty {
            ActivitySection(title: title, count: tasks.count, startsClosed: startsClosed) { ForEach(tasks) { TaskRow(task: $0, chatID: chatID).activityRow() } }
        }
    }
}

private struct TaskRow: View {
    let task: TeamTask
    let chatID: String?
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ActivityRow(state: state, title: task.subject, detail: task.isBlocked ? String(localized: "Blocked by other tasks") : task.detail)
            if let id = task.ownerID, id != chatID, let owner = session.chats[id] {
                // The agent that works on it, tied to its task.
                Button { router.open(.chat(id)) } label: {
                    HStack(spacing: 6) { Image(systemName: "person"); Text(task.ownerName ?? owner.displayTitle).lineLimit(1) }.font(.footnote).padding(.horizontal, 10).padding(.vertical, 5).background(Theme.inset, in: .capsule)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).padding(.leading, 28).padding(.bottom, 8)
                .overlay(alignment: .topLeading) {
                    Path { path in
                        path.move(to: CGPoint(x: 8, y: -22)); path.addLine(to: CGPoint(x: 8, y: 6))
                        path.addQuadCurve(to: CGPoint(x: 16, y: 14), control: CGPoint(x: 8, y: 14)); path.addLine(to: CGPoint(x: 24, y: 14))
                    }
                    .stroke(Theme.outline, lineWidth: 1.5).accessibilityHidden(true)
                }
            }
        }
    }

    private var state: StateRing.State {
        switch task.status {
        case .inProgress: .working
        case .pending: task.isBlocked ? .blocked : .waiting
        case .completed: .done
        }
    }
}

private extension ChatSummary {
    var workState: StateRing.State { isRunning ? .working : hasFailed ? .failed : .done }
}

private struct SubagentSection: View {
    let agents: [ChatSummary]
    @Environment(Router.self) private var router

    var body: some View {
        if !agents.isEmpty {
            ActivitySection(title: "Subagents", count: agents.count) {
                ForEach(agents) { agent in
                    Button { router.open(.chat(agent.id)) } label: {
                        ActivityRow(state: agent.workState, title: agent.displayTitle, detail: agent.preview, date: agent.updatedAt)
                    }
                    .buttonStyle(.plain).activityRow()
                }
            }
        }
    }
}

private struct BackgroundSection: View {
    let tasks: [BackgroundTask]
    let chatID: String
    let runner: ActionRunner
    @Environment(MacSession.self) private var session

    var body: some View {
        if !tasks.isEmpty {
            ActivitySection(title: "Background tasks", count: tasks.count) {
                ForEach(tasks) { task in
                    NavigationLink { JobOutputView(chatID: chatID, job: task) } label: {
                        ActivityRow(state: task.isRunning ? .working : task.hasFailed ? .failed : .done, title: task.label, detail: task.status.localizedCapitalized, date: task.startedAt)
                    }
                    .activityRow()
                    .swipeActions {
                        if task.isRunning { Button("Stop", systemImage: "stop", role: .destructive) { runner.run { try await session.call("job/kill", ["request": ["sessionId": JSON(chatID), "jobId": JSON(task.id)]]) } } }
                    }
                }
            }
        }
    }
}

private struct TodoSection: View {
    let todos: [TodoEntry]

    var body: some View {
        if !todos.isEmpty {
            ActivitySection(title: "To-dos", count: todos.count) {
                ForEach(todos) { todo in
                    ActivityRow(state: todo.status == "completed" ? .done : todo.status == "in_progress" ? .working : .waiting, title: todo.text).activityRow()
                }
            }
        }
    }
}

private struct ChangesSection: View {
    let changes: ChangeSet
    let chatID: String
    @Environment(MacSession.self) private var session

    var body: some View {
        ActivitySection(title: "Files changed last", count: changes.total) {
            NavigationLink { ChangedFilesView(changes: changes, chatID: chatID) } label: {
                HStack(spacing: 12) {
                    Text(changes.files.prefix(3).map { RemotePath.lastComponent(of: $0.name, platform: session.platform) }, format: .list(type: .and, width: .narrow)).lineLimit(1)
                    Spacer(minLength: 8)
                    LineCounts(added: changes.added, deleted: changes.deleted)
                }
                .padding(.vertical, 8).contentShape(.rect)
            }
            .activityRow()
        }
    }
}

private struct OtherChats: View {
    let chats: [ChatSummary]
    @Environment(Router.self) private var router

    var body: some View {
        ActivitySection(title: "Other chats in this project", count: chats.count) {
            ForEach(chats) { chat in
                Button { router.open(.chat(chat.id)) } label: { ActivityRow(state: chat.workState, title: chat.displayTitle, detail: chat.isRunning ? chat.preview : nil, date: chat.updatedAt) }
                    .buttonStyle(.plain).activityRow()
            }
        }
    }
}
