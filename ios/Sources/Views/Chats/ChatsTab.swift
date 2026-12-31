import SwiftUI

struct ChatsTab: View {
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        TwoColumns(selection: router.chat) {
            ChatList(selection: $router.chat)
        } detail: {
            if let route = router.chat {
                ChatScreen(session: session, route: route).id(route)
            } else {
                ContentUnavailableView("No chat selected", systemImage: "bubble.left.and.text.bubble.right", description: Text("Choose a chat or start a new one.")).emptyCanvas()
            }
        }
    }
}

enum ChatGrouping: String { case project, recent }

struct ChatList: View {
    @Environment(MacSession.self) private var session
    @Binding var selection: ChatRoute?
    @AppStorage("chatGrouping") private var grouping = ChatGrouping.project
    @State private var search = ChatSearch()
    @State private var runner = ActionRunner()
    @State private var isShowingArchive = false

    var body: some View {
        List(selection: $selection) {
            if !session.isOnline { Section { ConnectionNotice() } }
            if search.isActive {
                SearchResults(search: search)
            } else {
                WaitingSection()
                if !session.pinnedChats.isEmpty { ChatSectionView(title: "Pinned", chats: session.pinnedChats, runner: runner) }
                switch grouping {
                case .recent:
                    ChatSectionView(title: "Recent", chats: session.recentChats, runner: runner, limit: 200)
                case .project:
                    ForEach(session.projects) { project in
                        if let chats = session.chatsByProject[project.id] {
                            ChatSectionView(title: project.title, chats: chats, runner: runner, projectID: project.id, limit: 6)
                        }
                    }
                    if !session.looseChats.isEmpty { ChatSectionView(title: "No project", chats: session.looseChats, runner: runner, limit: 6) }
                }
            }
        }
        .listCanvas()
        .listStyle(.sidebar)
        .overlay {
            if session.isOnline, session.hasLoadedChats, session.recentChats.isEmpty, !search.isActive {
                ContentUnavailableView("No chats yet", systemImage: "bubble.left", description: Text("Start a chat to put DSH to work."))
            }
        }
        .navigationTitle(session.name)
        .searchable(text: $search.query, prompt: "Search all chats")
        .task(id: search.query) { await search.run(in: session) }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { MacMenu() }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("View Options", systemImage: "line.3.horizontal.decrease") {
                    Picker("Group by", selection: $grouping) {
                        Label("By Project", systemImage: "folder").tag(ChatGrouping.project)
                        Label("By Date", systemImage: "clock").tag(ChatGrouping.recent)
                    }
                    Button("Archived Chats", systemImage: "archivebox") { isShowingArchive = true }
                }
            }
            ToolbarItem(placement: .topBarTrailing) { NewChatMenu(selection: $selection) }
        }
        .sheet(isPresented: $isShowingArchive) { ArchivedChatsView() }
        .errorAlert(runner)
    }
}

private struct NewChatMenu: View {
    @Environment(MacSession.self) private var session
    @Binding var selection: ChatRoute?

    var body: some View {
        Menu {
            ForEach(session.projects) { project in
                Button(project.title, systemImage: "folder") { selection = .new(in: project.id) }
            }
            Divider()
            Button("Without a Project", systemImage: "bubble.left") { selection = .new(in: nil) }
        } label: {
            Label("New Chat", systemImage: "square.and.pencil")
        } primaryAction: {
            selection = .new(in: currentProject)
        }
        .disabled(!session.isOnline)
    }

    /// The project in use, so a new chat usually starts in the right place.
    private var currentProject: String? {
        if case .chat(let id)? = selection, let project = session.project(containing: id) { return project.id }
        return session.recentChats.lazy.compactMap { session.project(containing: $0.id)?.id }.first ?? session.projects.first?.id
    }
}

/// Approvals and questions from every chat, first in the list.
private struct WaitingSection: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        if !session.requests.isEmpty {
            Section("Waiting for you") {
                ForEach(session.requests) { request in
                    NavigationLink(value: ChatRoute.chat(request.chatID)) { WaitingRow(request: request) }
                }
            }
        }
    }
}

private struct WaitingRow: View {
    let request: PendingRequest
    @Environment(MacSession.self) private var session

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isApproval ? "hand.raised.fill" : "questionmark.bubble.fill").foregroundStyle(Theme.warning).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.chats[request.chatID]?.displayTitle ?? "Chat").font(.headline).lineLimit(1)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var isApproval: Bool { if case .approval = request.kind { true } else { false } }

    private var detail: String {
        switch request.kind {
        case .approval(_, let reason): reason
        case .questions(let questions): questions.first?.text ?? ""
        }
    }
}

struct ChatSectionView: View {
    let title: String
    let chats: [ChatSummary]
    let runner: ActionRunner
    var projectID: String?
    var limit = 50
    @State private var isShowingAll = false

    var body: some View {
        Section(title) {
            ForEach(isShowingAll ? chats[...] : chats.prefix(limit)) { chat in
                ChatRow(chat: chat, runner: runner)
            }
            if chats.count > limit, !isShowingAll {
                Button("Show \(chats.count - limit) More") { isShowingAll = true }.font(.subheadline)
            }
        }
    }
}

struct ChatRow: View {
    let chat: ChatSummary
    let runner: ActionRunner
    @Environment(MacSession.self) private var session
    @State private var isRenaming = false
    @State private var title = ""
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        NavigationLink(value: ChatRoute.chat(chat.id)) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if chat.isUnread { Circle().fill(.tint).frame(width: 8, height: 8).accessibilityLabel("Unread") }
                        Text(chat.displayTitle).font(.body.weight(chat.isUnread ? .semibold : .regular)).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                        Spacer(minLength: 4)
                        if !chat.isRunning, !textSize.isAccessibilitySize { ChatTime(date: chat.updatedAt) }
                    }
                    if chat.isRunning {
                        Label("Working…", systemImage: "circle.dotted").symbolEffect(.rotate, options: .repeat(.continuous))
                            .font(.subheadline).foregroundStyle(.tint)
                    } else if chat.hasFailed {
                        Label("Stopped with an error", systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(Theme.danger)
                    } else if !chat.preview.isEmpty {
                        Text(chat.preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if textSize.isAccessibilitySize, !chat.isRunning { ChatTime(date: chat.updatedAt) }
                }
            }
            .padding(.vertical, 2)
        }
        .swipeActions(edge: .trailing) {
            Button("Archive", systemImage: "archivebox") { runner.run { try await session.archive(chat.id) } }.tint(.orange)
        }
        .swipeActions(edge: .leading) {
            Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") { runner.run { try await session.setPinned(!isPinned, chatID: chat.id) } }.tint(.accentColor)
        }
        .contextMenu {
            Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") { runner.run { try await session.setPinned(!isPinned, chatID: chat.id) } }
            Button("Rename", systemImage: "pencil") { title = chat.title; isRenaming = true }
            if !chat.isUnread { Button("Mark as Unread", systemImage: "circle.badge") { runner.run { try await session.markUnread(chat.id) } } }
            Button("Duplicate", systemImage: "arrow.triangle.branch") { runner.run { _ = try await session.fork(chat.id) } }
            Button("Archive", systemImage: "archivebox") { runner.run { try await session.archive(chat.id) } }
        }
        .alert("Rename Chat", isPresented: $isRenaming) {
            TextField("Title", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { runner.run { try await session.rename(chat.id, to: title) } }.disabled(title.isEmpty)
        }
    }

    private var isPinned: Bool { session.pinnedIDs.contains(chat.id) }
}

private struct ChatTime: View {
    let date: Date

    var body: some View {
        Group {
            if Calendar.current.isDateInToday(date) { Text(date, format: .dateTime.hour().minute()) } else { Text(date, format: .dateTime.month(.abbreviated).day()) }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

/// Full-text search runs on the Mac.
@MainActor @Observable
final class ChatSearch {
    struct Hit: Identifiable, Hashable {
        var id: String
        var title: String
        var snippet: AttributedString
    }

    var query = ""
    private(set) var hits: [Hit] = []
    private(set) var isSearching = false
    private(set) var error: String?

    var isActive: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    func run(in session: MacSession) async {
        error = nil
        guard isActive else { hits = []; return }
        isSearching = true
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled, let connection = session.connection else { return }
        do {
            let stream = try await connection.open("session/searchStream", ["request": ["query": JSON(query)]])
            var found: [Hit] = []
            for try await frame in stream.items where frame.type.string == "matches" {
                for item in frame.items.array {
                    guard let id = item.sessionId.string, !found.contains(where: { $0.id == id }) else { continue }
                    found.append(Hit(id: id, title: item.title.string ?? "Chat", snippet: Self.highlight(item)))
                }
                hits = found
            }
            if !Task.isCancelled { hits = found; isSearching = false }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription; isSearching = false }
        }
    }

    /// DSH counts highlight positions in UTF-16 units.
    private static func highlight(_ item: JSON) -> AttributedString {
        let text = item.snippet.string ?? ""
        let styled = NSMutableAttributedString(string: text)
        for range in item.highlights.array {
            guard let start = range.start.int, let end = range.end.int, start >= 0, end > start, end <= styled.length else { continue }
            styled.addAttribute(.inlinePresentationIntent, value: InlinePresentationIntent.stronglyEmphasized.rawValue, range: NSRange(location: start, length: end - start))
        }
        return (try? AttributedString(styled, including: \.foundation)) ?? AttributedString(text)
    }
}

private struct SearchResults: View {
    let search: ChatSearch

    var body: some View {
        if let error = search.error {
            Text(error).foregroundStyle(.secondary)
        } else if search.hits.isEmpty {
            if search.isSearching { HStack { ProgressView(); Text("Searching…").foregroundStyle(.secondary) } } else { ContentUnavailableView.search(text: search.query) }
        } else {
            ForEach(search.hits) { hit in
                NavigationLink(value: ChatRoute.chat(hit.id)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(hit.title).font(.headline).lineLimit(1)
                        Text(hit.snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
    }
}

private struct ArchivedChatsView: View {
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var runner = ActionRunner()

    var body: some View {
        NavigationStack {
            List(session.archivedChats) { chat in
                Button { router.open(.chat(chat.id)); dismiss() } label: {
                    VStack(alignment: .leading) {
                        Text(chat.displayTitle).foregroundStyle(.primary).lineLimit(1)
                        Text(session.shortPath(chat.directory)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .swipeActions { Button("Restore", systemImage: "arrow.uturn.backward") { runner.run { try await session.unarchive(chat.id) } }.tint(.green) }
            }
            .listCanvas()
            .overlay { if session.archivedChats.isEmpty { ContentUnavailableView("No archived chats", systemImage: "archivebox") } }
            .navigationTitle("Archived Chats").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
            .errorAlert(runner)
        }
    }
}
