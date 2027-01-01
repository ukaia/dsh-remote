import SwiftUI

enum ChatGrouping: String { case recent, project }

/// Projects, every chat, and the controls within reach of a thumb: in a row at the bottom,
/// or in the side strip of a closed iPhone Duo, where they cover no chats.
struct Sidebar: View {
    @Environment(MacSession.self) private var session
    @Binding var selection: Place?
    @AppStorage("sidebarGrouping") private var grouping = ChatGrouping.recent
    @AppStorage("areProjectsCollapsed") private var areProjectsCollapsed = false
    @AppStorage("isPinnedCollapsed") private var isPinnedCollapsed = false
    @State private var search = ChatSearch()
    @State private var runner = ActionRunner()
    @State private var isShowingArchive = false
    @State private var isShowingMacs = false
    @State private var isShowingAttention = false
    @State private var isSearchOpen = false
    @Environment(\.sideRail) private var sideRail
    @Environment(\.isSplit) private var isSplit
    @Environment(Router.self) private var router

    var body: some View {
        ZStack {
            switch router.sidePath.last {
            case nil: chatList.transition(.move(edge: .leading))
            case .projects: ProjectsColumn().transition(.move(edge: .trailing))
            case .project(let id): ProjectColumn(id: id, selection: $selection).id(id).transition(.move(edge: .trailing))
            }
        }
        .animation(.snappy, value: router.sidePath)
        .overlay(alignment: .trailing) {
            if isSplit { Rectangle().fill(Theme.outline).frame(width: 0.5).ignoresSafeArea().allowsHitTesting(false) }
        }
        .background(isSplit ? Theme.sidebar : Theme.base, ignoresSafeAreaEdges: .all)
        .toolbarTitleDisplayMode(.inline)
    }

    private var chatList: some View {
        List(selection: $selection) {
            if !session.isOnline { ConnectionNotice().padding(.vertical, 8).sidebarRow() }
            if search.isActive {
                SearchResults(search: search, selection: router.openPlace)
            } else {
                WaitingSection(selection: router.openPlace)
                projects
                if !session.pinnedChats.isEmpty {
                    SidebarHeader("Pinned") {
                        FoldButton(title: isPinnedCollapsed ? "Show Pinned" : "Hide Pinned", isFolded: $isPinnedCollapsed)
                    }
                    if !isPinnedCollapsed { ChatRows(chats: session.pinnedChats, runner: runner, selection: router.openPlace) }
                }
                chats
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden).background(isSplit ? Theme.sidebar : Theme.base, ignoresSafeAreaEdges: .all)
        .scrollDismissesKeyboard(.immediately)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .bottom) {
            if sideRail == 0 || isSearchOpen { SidebarBar(query: $search.query, selection: $selection, isSearchOpen: $isSearchOpen) }
        }
        .sideRail {
            RailButton(title: "Needs Attention", symbol: "bell", badge: session.requests.count) { isShowingAttention = true }
            DefaultProviderUsageButton()
            RailButton(title: "Settings", symbol: "gearshape") { router.isShowingSettings = true }
            RailButton(title: "Search", symbol: "magnifyingglass") { isSearchOpen = true }
            NewChatButton(selection: $selection, size: RailButton.size)
        }
        .overlay {
            if session.isOnline, session.hasLoadedChats, session.recentChats.isEmpty, !search.isActive {
                ContentUnavailableView("No chats yet", systemImage: "bubble.left", description: Text("Start a chat to put DSH to work."))
            }
        }
        .navigationTitle(session.name)
        .task(id: search.query) { await search.run(in: session) }
        .toolbar { ToolbarItem(placement: .principal) { Wordmark { isShowingMacs = true } } }
        .sheet(isPresented: $isShowingMacs) { MacsSheet() }
        .sheet(isPresented: $isShowingAttention) { NeedsAttentionView() }
        .sheet(isPresented: $isShowingArchive) { ArchivedChatsView() }
        .errorAlert(runner)
    }

    /// In the order DSH keeps them. A project opens on its chats and files.
    @ViewBuilder private var projects: some View {
        SidebarHeader("Projects") { FoldButton(title: areProjectsCollapsed ? "Show Projects" : "Hide Projects", isFolded: $areProjectsCollapsed) }
        if !areProjectsCollapsed {
            ForEach(session.projects.prefix(6)) { project in
                Button { router.sidePath = [.project(project.id)] } label: { ProjectRow(project: project).contentShape(.rect) }
                    .buttonStyle(.plain).sidebarRow()
            }
            Button { router.sidePath = [.projects] } label: {
                Text(session.projects.isEmpty ? "Add a Project" : "All Projects").font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).sidebarRow()
        }
    }

    @ViewBuilder private var chats: some View {
        switch grouping {
        case .recent:
            SidebarHeader("Recents") { viewOptions }
            ChatRows(chats: session.recentChats.filter { !session.pinnedIDs.contains($0.id) }, runner: runner, selection: router.openPlace)
        case .project:
            SidebarHeader("Chats by Project") { viewOptions }
            ForEach(session.projects) { project in
                if let chats = session.chatsByProject[project.id] {
                    SidebarHeader(verbatim: project.title)
                    ChatRows(chats: chats, runner: runner, limit: 6, selection: router.openPlace)
                }
            }
            if !session.looseChats.isEmpty {
                SidebarHeader("No Project")
                ChatRows(chats: session.looseChats, runner: runner, limit: 6, selection: router.openPlace)
            }
        }
    }

    private var viewOptions: some View {
        Menu("View Options", systemImage: "line.3.horizontal.decrease") {
            Picker("Group by", selection: $grouping) {
                Label("By Date", systemImage: "clock").tag(ChatGrouping.recent)
                Label("By Project", systemImage: "folder").tag(ChatGrouping.project)
            }
            Button("Archived Chats", systemImage: "archivebox") { isShowingArchive = true }
        }
    }
}

private struct FoldButton: View {
    let title: LocalizedStringKey
    @Binding var isFolded: Bool

    var body: some View {
        Button(title, systemImage: "chevron.down") { withAnimation(.snappy) { isFolded.toggle() } }.rotationEffect(.degrees(isFolded ? -90 : 0))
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

private struct RailButton: View {
    static let size: CGFloat = 50
    let title: LocalizedStringKey
    let symbol: String
    var badge = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).font(.title3).frame(width: Self.size, height: Self.size).contentShape(.circle)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
        .overlay(alignment: .topTrailing) {
            if badge > 0 {
                Text(badge > 99 ? "99+" : "\(badge)")
                    .font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(Theme.onFill)
                    .padding(.horizontal, badge > 9 ? 4 : 0).frame(minWidth: 18, minHeight: 18)
                    .background(Theme.danger, in: .capsule).offset(x: 4, y: -4)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityValue(badge > 0 ? Text("\(badge) waiting") : Text(verbatim: ""))
    }
}

/// The default model provider's remaining allowance. The full account screen
/// owns errors and refreshing; the rail stays neutral when no percentage exists.
private struct DefaultProviderUsageButton: View {
    @Environment(MacSession.self) private var session
    @State private var account: ProviderAccount?
    @State private var isShowingAccount = false

    private struct LoadKey: Equatable {
        var provider: String?
        var connection: ObjectIdentifier?
    }

    private var provider: String? { session.defaultModel?.provider }
    private var remaining: Double? { account?.remainingAllowancePercent }

    var body: some View {
        Button { isShowingAccount = true } label: {
            ToolbarImage.allowance(remaining)
                .frame(width: RailButton.size, height: RailButton.size).contentShape(.circle)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
        .disabled(provider == nil || !session.isOnline).opacity(provider == nil || !session.isOnline ? 0.4 : 1)
        .accessibilityLabel("Usage Allowance")
        .accessibilityValue(remaining.map { Text("\(ProviderAccount.formatRemaining($0)) remaining") } ?? Text("Not reported"))
        .accessibilityHint("Shows the default model provider's account and usage")
        .task(id: LoadKey(provider: provider, connection: session.connection.map(ObjectIdentifier.init))) { await load() }
        .sheet(isPresented: $isShowingAccount, onDismiss: { Task { await load() } }) {
            if let provider {
                NavigationStack {
                    ProviderAccountView(provider: provider, name: account?.name ?? session.providerName(provider))
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    private func load() async {
        account = nil
        guard let provider, session.isOnline else { return }
        do {
            let reply = try await session.call(
                "bridge/providerAccount",
                ["provider": JSON(provider), "range": JSON(ProviderAccount.Range.week.rawValue)]
            )
            guard !Task.isCancelled else { return }
            account = ProviderAccount(reply)
        } catch {
            // Opening the account screen gives the error and a way to retry.
        }
    }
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
        .buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.xLarge).accessibilityHint("Shows your Macs")
    }
}

private struct SidebarHeader<Accessory: View>: View {
    let title: Text
    @ViewBuilder let accessory: Accessory

    init(_ title: LocalizedStringKey, @ViewBuilder accessory: () -> Accessory) {
        self.title = Text(title)
        self.accessory = accessory()
    }

    var body: some View {
        HStack {
            title.font(.footnote.weight(.medium)).foregroundStyle(.secondary).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            accessory.labelStyle(.iconOnly).buttonStyle(.plain).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                .frame(minWidth: 32, minHeight: 32).contentShape(.rect)
        }
        .padding(.top, 14)
        .sidebarRow()
    }
}

extension SidebarHeader where Accessory == EmptyView {
    init(_ title: LocalizedStringKey) { self.init(title) { EmptyView() } }
    init(verbatim title: String) { self.title = Text(verbatim: title); accessory = EmptyView() }
}

private extension View {
    /// One flat row. The choice shows as a softly rounded fill, inset from the edges.
    func sidebarRow(isSelected: Bool = false) -> some View {
        modifier(SidebarRow(isSelected: isSelected))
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

/// Settings, search and New Chat. The list fades out beneath them.
private struct SidebarBar: View {
    @Binding var query: String
    @Binding var selection: Place?
    /// Set by the search button in the side strip, which leaves only the field here.
    @Binding var isSearchOpen: Bool
    @Environment(Router.self) private var router
    @FocusState private var isFocused: Bool

    private var isSearching: Bool { isFocused || isSearchOpen || !query.isEmpty }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if !isSearching {
                    Button { router.isShowingSettings = true } label: {
                        Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly).font(.body.weight(.medium)).frame(width: 44, height: 44).contentShape(.circle)
                    }
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
                }
                HStack(spacing: 6) {
                    TextField("Search", text: $query, prompt: Text("Search")).focused($isFocused).submitLabel(.search).autocorrectionDisabled()
                    if isSearching {
                        Button("Cancel Search", systemImage: "xmark.circle.fill") { query = ""; isFocused = false; isSearchOpen = false }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16).frame(minHeight: 44).contentShape(.capsule).onTapGesture { isFocused = true }
                .glassEffect(.regular.interactive(), in: .capsule)
                if !isSearching { NewChatButton(selection: $selection) }
            }
        }
        .foregroundStyle(Theme.label)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .animation(.snappy, value: isSearching)
        .onAppear { if isSearchOpen { isFocused = true } }
        .onChange(of: isFocused) { if !isFocused, query.isEmpty { isSearchOpen = false } }
    }
}

private struct NewChatButton: View {
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @Binding var selection: Place?
    var size: CGFloat = 44

    var body: some View {
        Menu {
            ForEach(session.projects) { project in
                Button(project.title, systemImage: "folder") { selection = .chat(.new(in: project.id)) }
            }
            Divider()
            Button("Without a Project", systemImage: "bubble.left") { selection = .chat(.new(in: nil)) }
        } label: {
            Label("New Chat", systemImage: "square.and.pencil").labelStyle(.iconOnly).font(.body.weight(.semibold))
                .foregroundStyle(Theme.onFill).frame(width: size, height: size).background(Theme.label, in: .circle)
        } primaryAction: {
            selection = .chat(.new(in: currentProject))
        }
        .buttonStyle(.plain)
        .disabled(!session.isOnline).opacity(session.isOnline ? 1 : 0.4)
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
            SidebarHeader("Waiting for you")
            ForEach(session.requests) { request in
                NavigationLink(value: Place.chat(id: request.chatID)) { WaitingRow(request: request).padding(.vertical, 8) }
                    .sidebarRow()
            }
        }
    }
}

private struct WaitingRow: View {
    let request: PendingRequest
    @Environment(MacSession.self) private var session

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isApproval ? "exclamationmark.shield.fill" : "questionmark.bubble.fill").foregroundStyle(Theme.warning).font(.title3)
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

/// Approvals and questions across all chats, opened from the side rail's bell.
private struct NeedsAttentionView: View {
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(session.requests) { request in
                    Button {
                        router.open(.chat(request.chatID))
                        dismiss()
                    } label: {
                        WaitingRow(request: request).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .listCanvas()
            .overlay {
                if session.requests.isEmpty {
                    ContentUnavailableView("All Caught Up", systemImage: "checkmark.circle", description: Text("Approvals and questions from your chats will appear here."))
                }
            }
            .navigationTitle("Needs Attention").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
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
            Button("Show More") { extra += 30 }.font(.subheadline).foregroundStyle(.secondary).buttonStyle(.plain)
                .frame(minHeight: 44).sidebarRow()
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

/// The top of a page further into the list: the way back, its title, and what can be done there.
private struct ColumnHeader: ViewModifier {
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Back", systemImage: "chevron.left") { if !router.sidePath.isEmpty { router.sidePath.removeLast() } }
            }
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
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 0)
            .scrollContentBackground(.hidden).background(isSplit ? Theme.sidebar : Theme.base, ignoresSafeAreaEdges: .all)
            .scrollDismissesKeyboard(.immediately)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .modifier(ColumnHeader())
    }
}

/// The dark pill at the foot of a page, for the one thing it makes.
private struct MakeButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "plus").font(.body.weight(.semibold)).foregroundStyle(Theme.onFill)
                .padding(.horizontal, 20).frame(minHeight: 48).background(Theme.label, in: .capsule)
        }
        .buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.xxLarge)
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
                Button { router.sidePath.append(.project(project.id)) } label: {
                    HStack {
                        ProjectRow(project: project)
                        if let latest = session.chatsByProject[project.id]?.first { ShortTime(date: latest.updatedAt) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).sidebarRow()
            }
        }
        .overlay {
            if session.projects.isEmpty, session.isOnline {
                if session.hasLoadedProjects { ContentUnavailableView("No projects", systemImage: "folder", description: Text("Add a folder from your Mac to start working in it.")) } else { ProgressView() }
            }
        }
        .columnPage()
        .navigationTitle("Projects")
        .safeAreaBar(edge: .bottom) {
            HStack(spacing: 8) {
                TextField("Search", text: $query, prompt: Text("Search projects")).submitLabel(.search).autocorrectionDisabled()
                    .padding(.horizontal, 16).frame(minHeight: 48).glassEffect(.regular.interactive(), in: .capsule)
                MakeButton(title: "New Project") { isAdding = true }.disabled(!session.isOnline)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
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
        let chats = session.chatsByProject[id] ?? []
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
                if !chats.isEmpty {
                    NavigationLink(value: Place.files(id)) {
                        Label("Files", systemImage: "folder").foregroundStyle(Theme.label).tint(Theme.label).frame(minHeight: 44)
                    }
                    .sidebarRow(isSelected: router.openPlace == .files(id))
                }
                SidebarHeader("Chats")
                ChatRows(chats: chats, runner: runner, selection: router.openPlace)
                if chats.isEmpty { Text("No chats yet in \(project.title)").foregroundStyle(.secondary).frame(minHeight: 44).sidebarRow() }
            } else if session.hasLoadedProjects {
                Text("This project was removed").foregroundStyle(.secondary).sidebarRow()
            }
        }
        .columnPage()
        .navigationTitle(isSplit ? "" : project?.title ?? "")
        .toolbar {
            if let project {
                if !isSplit {
                    ToolbarItem(placement: .principal) {
                        Button { router.settingsProject = id } label: { TitlePill(title: project.title, projectID: id) }
                            .buttonStyle(.plain).accessibilityHint("Shows this project's settings")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { ProjectMenu(project: project) }
            }
        }
        .safeAreaBar(edge: .bottom) {
            HStack {
                Spacer()
                MakeButton(title: "New Chat") { router.open(.new(in: id)) }.disabled(!session.isOnline || project == nil)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .errorAlert(runner)
    }
}
