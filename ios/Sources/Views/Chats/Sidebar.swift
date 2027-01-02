import SwiftUI

enum ChatGrouping: String { case recent, project }

/// Every chat, and the project pages further in.
struct Sidebar: View {
    @Binding var selection: Place?
    @Environment(\.isSplit) private var isSplit
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.sidePath) {
            ChatList(selection: $selection)
                .navigationDestination(for: SidePage.self) { page in
                    switch page {
                    case .projects: ProjectsColumn()
                    case .project(let id): ProjectColumn(id: id, selection: $selection)
                    }
                }
        }
        .overlay(alignment: .trailing) {
            if isSplit { Rectangle().fill(Theme.outline).frame(width: 0.5).ignoresSafeArea().allowsHitTesting(false) }
        }
    }
}

/// Projects and chats. The system places the bottom controls: in a bar within reach of a thumb,
/// or in the side strip of a closed iPhone Duo, where they cover no chats.
private struct ChatList: View {
    @Environment(MacSession.self) private var session
    @Binding var selection: Place?
    @AppStorage("sidebarGrouping") private var grouping = ChatGrouping.recent
    @AppStorage("areProjectsCollapsed") private var areProjectsCollapsed = false
    @AppStorage("isPinnedCollapsed") private var isPinnedCollapsed = false
    @State private var search = ChatSearch()
    @State private var runner = ActionRunner()
    @State private var isShowingArchive = false
    @State private var isShowingMacs = false
    @State private var isAddingProject = false
    @Environment(\.hasVerticalBar) private var hasVerticalBar
    @Environment(Router.self) private var router

    var body: some View {
        List(selection: $selection) {
            if !session.isOnline { ConnectionNotice().padding(.vertical, 8).sidebarRow() }
            if search.isActive {
                SearchResults(search: search, selection: router.openPlace)
            } else {
                WaitingSection(selection: router.openPlace)
                projects
                if !session.pinnedChats.isEmpty {
                    Section(isExpanded: Binding { !isPinnedCollapsed } set: { isPinnedCollapsed = !$0 }) {
                        ChatRows(chats: session.pinnedChats, runner: runner, selection: router.openPlace)
                    } header: { Text("Pinned").sidebarHeader() }
                }
                chats
            }
        }
        .columnPage()
        .overlay {
            if session.isOnline, session.hasLoadedChats, session.recentChats.isEmpty, !search.isActive {
                ContentUnavailableView("No chats yet", systemImage: "bubble.left", description: Text("Start a chat to put DSH to work."))
            }
        }
        .navigationTitle(session.name)
        .searchable(text: $search.query, prompt: "Search")
        .task(id: search.query) { await search.run(in: session) }
        .toolbar {
            ToolbarItem(placement: .principal) { Wordmark { isShowingMacs = true } }
            if hasVerticalBar { GlobalToolbarControls() }
            ToolbarItem(placement: .bottomBar) {
                Button("Settings", systemImage: "gearshape") { router.isShowingSettings = true }
            }
            // Otherwise the bar draws both in one shape. The side strip spaces its groups itself.
            if !hasVerticalBar { ToolbarSpacer(.fixed, placement: .bottomBar) }
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) { NewChatButton(selection: $selection) }
        }
        .sheet(isPresented: $isShowingMacs) { MacsSheet() }
        .sheet(isPresented: $isShowingArchive) { ArchivedChatsView() }
        .sheet(isPresented: $isAddingProject) {
            FolderPicker { path in runner.run { router.sidePath = [.project(try await session.addProject(path: path))] } }
        }
        .errorAlert(runner)
    }

    /// The projects that fit above the chats. Any more are on a page of their own.
    private static let projectLimit = 6

    /// In the order DSH keeps them, which dragging a row changes. A project opens on its chats and files.
    /// These set the path themselves: in a list with a selection, a link pushes its page twice.
    private var projects: some View {
        Section(isExpanded: Binding { !areProjectsCollapsed } set: { areProjectsCollapsed = !$0 }) {
            ForEach(session.projects.prefix(Self.projectLimit)) { project in
                Button { router.sidePath = [.project(project.id)] } label: { ProjectRow(project: project).contentShape(.rect) }
                    .buttonStyle(.plain).sidebarRow()
            }
            .movesProjects(in: session, runner: runner, isEnabled: session.isOnline)
            if session.projects.count > Self.projectLimit {
                FooterRow(title: "Show All Projects") { router.sidePath = [.projects] }
            } else {
                FooterRow(title: "New Project") { isAddingProject = true }.disabled(!session.isOnline)
            }
        } header: { Text("Projects").sidebarHeader() }
    }

    @ViewBuilder private var chats: some View {
        switch grouping {
        case .recent:
            Section {
                ChatRows(chats: session.recentChats.filter { !session.pinnedIDs.contains($0.id) }, runner: runner, selection: router.openPlace)
            } header: { ChatsHeader(title: "Recents", grouping: $grouping, isShowingArchive: $isShowingArchive) }
        case .project:
            Section {} header: { ChatsHeader(title: "Chats by Project", grouping: $grouping, isShowingArchive: $isShowingArchive) }
            ForEach(session.projects) { project in
                if let chats = session.chatsByProject[project.id] {
                    Section { ChatRows(chats: chats, runner: runner, limit: 6, selection: router.openPlace) } header: { Text(verbatim: project.title).sidebarHeader() }
                }
            }
            if !session.looseChats.isEmpty {
                Section { ChatRows(chats: session.looseChats, runner: runner, limit: 6, selection: router.openPlace) } header: { Text("No Project").sidebarHeader() }
            }
        }
    }
}

/// The chats' section header, with how they are grouped and the way to archived ones.
private struct ChatsHeader: View {
    let title: LocalizedStringKey
    @Binding var grouping: ChatGrouping
    @Binding var isShowingArchive: Bool

    var body: some View {
        HStack {
            Text(title).sidebarHeader()
            Spacer(minLength: 8)
            Menu {
                Picker("Group by", selection: $grouping) {
                    Label("By Date", systemImage: "clock").tag(ChatGrouping.recent)
                    Label("By Project", systemImage: "folder").tag(ChatGrouping.project)
                }
                Button("Archived Chats", systemImage: "archivebox") { isShowingArchive = true }
            } label: {
                Label("View Options", systemImage: "line.3.horizontal.decrease").labelStyle(.iconOnly).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(.rect)
            }
        }
    }
}

@MainActor private extension DynamicViewContent {
    /// Hold a project and drag it. The rows must start with the first project.
    func movesProjects(in session: MacSession, runner: ActionRunner, isEnabled: Bool) -> some DynamicViewContent {
        onMove(perform: isEnabled ? { offsets, destination in
            guard let move = session.moveProject(from: offsets, to: destination) else { return }
            runner.run { try await session.save(move) }
        } : nil)
    }
}

private struct ProjectRow: View {
    let project: Project
    @Environment(MacSession.self) private var session
    @ScaledMetric(relativeTo: .body) private var iconWidth = 26

    var body: some View {
        let chats = session.chatsByProject[project.id] ?? []
        HStack(spacing: 14) {
            ProjectIcon(projectID: project.id).frame(width: iconWidth)
            Text(project.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if chats.contains(where: \.isRunning) { StateRing(state: .working).accessibilityLabel("Working") }
        }
        .modifier(RowHeight())
    }
}

/// A little more air where the list has the screen to itself.
private struct RowHeight: ViewModifier {
    @Environment(\.isSplit) private var isSplit

    func body(content: Content) -> some View { content.padding(.vertical, 6).frame(minHeight: isSplit ? 44 : 52) }
}

/// The narwhal and the Mac's name, where DSH shows its own mark. Opens the list of Macs.
private struct Wordmark: View {
    let open: () -> Void
    @Environment(MacSession.self) private var session

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Narwhal(width: 30, relativeTo: .headline)
                Text(session.name).font(.headline).lineLimit(1)
                if !session.isOnline { StatusDot(status: session.status) }
            }
            .foregroundStyle(Theme.label).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.xLarge).accessibilityHint("Shows your computers")
    }
}

private extension View {
    /// One flat row. The choice shows as a softly rounded fill, inset from the edges.
    func sidebarRow(isSelected: Bool = false) -> some View {
        modifier(SidebarRow(isSelected: isSelected))
    }

    /// The quiet heading every section of the list shares.
    func sidebarHeader() -> some View {
        font(.footnote.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
    }
}

private struct SidebarRow: ViewModifier {
    let isSelected: Bool
    @Environment(\.isSplit) private var isSplit

    func body(content: Content) -> some View {
        content
            .navigationLinkIndicatorVisibility(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(
                RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(isSelected && isSplit ? Theme.selection : .clear).padding(.horizontal, 8)
            )
    }
}

private struct NewChatButton: View {
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @Binding var selection: Place?

    var body: some View {
        Menu("New Chat", systemImage: "square.and.pencil") {
            ForEach(session.projects) { project in
                Button(project.title, systemImage: "folder") { selection = .chat(.new(in: project.id)) }
            }
            Divider()
            Button("Without a Project", systemImage: "bubble.left") { selection = .chat(.new(in: nil)) }
        } primaryAction: {
            selection = .chat(.new(in: currentProject))
        }
        .buttonStyle(.borderedProminent).tint(Theme.label)
        .disabled(!session.isOnline)
    }

    /// The project in use. A new chat started anywhere else belongs to none until one is chosen.
    private var currentProject: String? {
        let shownProject: String? = if case .project(let id) = router.sidePath.last { id } else { nil }
        return switch router.openPlace {
        case .chat(.chat(let id)): session.project(containing: id)?.id
        case .files(let id): id
        default: shownProject
        }
    }
}

/// Approvals and questions from every chat, first in the list.
private struct WaitingSection: View {
    let selection: Place?
    @Environment(MacSession.self) private var session

    var body: some View {
        if !session.requests.isEmpty {
            Section {
                ForEach(session.requests) { request in
                    NavigationLink(value: Place.chat(id: request.chatID)) { WaitingRow(request: request).padding(.vertical, 8) }
                        .sidebarRow()
                }
            } header: { Text("Waiting for you").sidebarHeader() }
        }
    }
}

/// The quiet last row of a section, for what comes after its rows.
private struct FooterRow: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).sidebarRow()
    }
}

/// The first chats of a group, and a way to the rest.
private struct ChatRows: View {
    let chats: [ChatSummary]
    let runner: ActionRunner
    var limit = 12
    let selection: Place?
    @State private var extra = 0

    var body: some View {
        ForEach(chats.prefix(limit + extra)) { chat in
            ChatRow(chat: chat, runner: runner, isSelected: selection == .chat(id: chat.id))
        }
        if chats.count > limit + extra {
            FooterRow(title: "Show More") { extra += 30 }
        }
    }
}

private struct ChatRow: View {
    let chat: ChatSummary
    let runner: ActionRunner
    let isSelected: Bool
    @Environment(MacSession.self) private var session
    @State private var isRenaming = false
    @State private var title = ""
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        NavigationLink(value: Place.chat(id: chat.id)) {
            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(chat.displayTitle).fontWeight(chat.isUnread ? .semibold : .regular).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ChatState(chat: chat)
            }
            .modifier(RowHeight())
        }
        .sidebarRow(isSelected: isSelected)
        .swipeActions(edge: .trailing) {
            Button("Archive", systemImage: "archivebox") { runner.run { try await session.archive(chat.id) } }.tint(.orange)
        }
        .swipeActions(edge: .leading) {
            Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") { runner.run { try await session.setPinned(!isPinned, chatID: chat.id) } }.tint(.accentColor)
        }
        .contextMenu {
            Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") { runner.run { try await session.setPinned(!isPinned, chatID: chat.id) } }
            Button("Rename", systemImage: "pencil") { title = chat.title; isRenaming = true }
            if !chat.isUnread { Button("Mark as Unread", systemImage: "circlebadge") { runner.run { try await session.markUnread(chat.id) } } }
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

/// The one thing worth knowing about a chat in the list: that it works, failed or
/// has news, and otherwise when it was last used.
struct ChatState: View {
    let chat: ChatSummary

    var body: some View {
        if chat.isRunning {
            StateRing(state: .working).accessibilityLabel("Working")
        } else if chat.isUnread {
            Circle().fill(Theme.link).frame(width: 9, height: 9).accessibilityLabel("Unread")
        } else if chat.hasFailed {
            Image(systemName: "exclamationmark.circle").font(.footnote).foregroundStyle(Theme.danger).accessibilityLabel("Stopped with an error")
        } else {
            ShortTime(date: chat.updatedAt)
        }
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
        guard !Task.isCancelled else { return }
        guard let connection = session.connection else {
            hits = []
            isSearching = false
            error = String(localized: "Your computer is not connected.")
            return
        }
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
    let selection: Place?

    var body: some View {
        if let error = search.error {
            Text(error).foregroundStyle(.secondary).sidebarRow()
        } else if search.hits.isEmpty {
            Group {
                if search.isSearching { HStack { ProgressView(); Text("Searching…").foregroundStyle(.secondary) } } else { ContentUnavailableView.search(text: search.query) }
            }
            .sidebarRow()
        } else {
            ForEach(search.hits) { hit in
                NavigationLink(value: Place.chat(id: hit.id)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(hit.title).lineLimit(1)
                        Text(hit.snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .padding(.vertical, 8)
                }
                .sidebarRow(isSelected: selection == .chat(id: hit.id))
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

private extension View {
    /// The look every page of the list shares.
    func columnPage() -> some View {
        modifier(ColumnPage())
    }
}

private struct ColumnPage: ViewModifier {
    @Environment(\.isSplit) private var isSplit

    func body(content: Content) -> some View {
        content
            .listStyle(.sidebar)
            // The rows and headers bring the page's own margin.
            .contentMargins(.horizontal, 0, for: .scrollContent)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollContentBackground(.hidden).background(isSplit ? Theme.sidebar : Theme.base, ignoresSafeAreaEdges: .all)
            .scrollDismissesKeyboard(.immediately)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .toolbarTitleDisplayMode(.inline)
    }
}

/// Every project on the Mac.
private struct ProjectsColumn: View {
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @State private var query = ""
    @State private var isAdding = false
    @State private var runner = ActionRunner()

    var body: some View {
        List {
            if !session.isOnline { ConnectionNotice().padding(.vertical, 8).sidebarRow() }
            ForEach(shown) { project in
                NavigationLink(value: SidePage.project(project.id)) {
                    HStack {
                        ProjectRow(project: project)
                        if let latest = session.chatsByProject[project.id]?.first { ShortTime(date: latest.updatedAt) }
                    }
                }
                .sidebarRow()
            }
            // A search leaves rows out, so a place in it says nothing about the whole order.
            .movesProjects(in: session, runner: runner, isEnabled: session.isOnline && query.isEmpty)
        }
        .overlay {
            if session.projects.isEmpty, session.isOnline {
                if session.hasLoadedProjects { ContentUnavailableView("No projects", systemImage: "folder", description: Text("Add a folder from your computer to start working in it.")) } else { ProgressView() }
            } else if shown.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .columnPage()
        .navigationTitle("Projects")
        .searchable(text: $query, prompt: "Search projects")
        .toolbar {
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarSpacer(.fixed, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                MakeButton(title: "New Project", railSymbol: "plus") { isAdding = true }.disabled(!session.isOnline)
            }
        }
        .sheet(isPresented: $isAdding) {
            FolderPicker { path in
                runner.run {
                    let id = try await session.addProject(path: path)
                    router.sidePath = [.projects, .project(id)]
                }
            }
        }
        .errorAlert(runner)
    }

    private var shown: [Project] {
        query.isEmpty ? session.projects : session.projects.filter { $0.title.localizedStandardContains(query) }
    }
}

/// One project's chats and files. In DSH a project is a folder on the Mac that holds separate chats.
private struct ProjectColumn: View {
    let id: String
    @Binding var selection: Place?
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.isSplit) private var isSplit
    @State private var runner = ActionRunner()

    var body: some View {
        let project = session.projects.first { $0.id == id }
        let chats = session.chats(in: id)
        let isEmpty = chats.pinned.isEmpty && chats.others.isEmpty
        List(selection: $selection) {
            if let project {
                // The column beside a chat is too narrow to hold the name between its buttons.
                if isSplit {
                    Button { router.settingsProject = id } label: {
                        HStack(spacing: 10) {
                            ProjectIcon(projectID: id, isCircled: true)
                            Text(project.title).font(.title3.weight(.semibold)).foregroundStyle(Theme.label).lineLimit(2)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain).sidebarRow().accessibilityHint("Shows this project's settings")
                }
                if !isEmpty {
                    NavigationLink(value: Place.files(id)) {
                        Label("Files", systemImage: "folder").foregroundStyle(Theme.label).tint(Theme.label).frame(minHeight: 44)
                    }
                    .sidebarRow(isSelected: router.openPlace == .files(id))
                }
                if !chats.pinned.isEmpty {
                    Section { ChatRows(chats: chats.pinned, runner: runner, selection: router.openPlace) } header: { Text("Pinned").sidebarHeader() }
                }
                if !chats.others.isEmpty || isEmpty {
                    Section {
                        ChatRows(chats: chats.others, runner: runner, selection: router.openPlace)
                        if isEmpty { Text("No chats yet in \(project.title)").foregroundStyle(.secondary).frame(minHeight: 44).sidebarRow() }
                    } header: { Text("Chats").sidebarHeader() }
                }
            } else if session.hasLoadedProjects {
                Text("This project was removed").foregroundStyle(.secondary).sidebarRow()
            }
        }
        .columnPage()
        .navigationTitle(project?.title ?? "")
        .toolbar(removing: isSplit ? .title : nil)
        .toolbar {
            if let project {
                if !isSplit {
                    ToolbarItem(placement: .principal) {
                        ProjectTitleButton(projectID: id, title: project.title)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { ProjectMenu(project: project) }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    MakeButton(title: "New Chat", railSymbol: "square.and.pencil") { router.open(.new(in: id)) }.disabled(!session.isOnline)
                }
            }
        }
        .errorAlert(runner)
    }
}

/// The one thing a page makes: named in a bottom bar, and only a symbol in the side strip.
private struct MakeButton: View {
    let title: LocalizedStringKey
    let railSymbol: String
    let action: () -> Void
    @Environment(\.hasVerticalBar) private var hasVerticalBar

    var body: some View {
        Group {
            if hasVerticalBar { Button(title, systemImage: railSymbol, action: action) } else { Button(title, systemImage: "plus", action: action).labelStyle(.titleAndIcon) }
        }
        .buttonStyle(.borderedProminent).tint(Theme.label)
    }
}
