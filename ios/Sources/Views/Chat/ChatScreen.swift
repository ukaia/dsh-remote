import SwiftUI

struct ChatScreen: View {
    @State private var chat: ChatModel
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()
    @State private var height: CGFloat = 600
    @State private var rail: CGFloat = 0
    @Environment(\.isSplit) private var isSplit
    @Environment(Router.self) private var router

    init(session: MacSession, route: ChatRoute) {
        switch route {
        case .chat(let id): _chat = State(initialValue: ChatModel(session: session, chatID: id))
        case .new(let projectID, _): _chat = State(initialValue: ChatModel(session: session, chatID: nil, projectID: projectID))
        }
    }

    private struct FollowKey: Equatable { var chatID: String?; var connection: ObjectIdentifier? }

    var body: some View {
        TranscriptView(chat: chat, runner: runner)
            .safeAreaInset(edge: .bottom, spacing: 0) { ChatFooter(chat: chat, runner: runner).environment(\.requestHeight, max(90, height * 0.36)) }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .background(Theme.base)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { ChatTitle(title: title, project: project, isHidden: isSplit || router.isHome) }
                if rail == 0 { ChatToolbar(chat: chat, runner: runner, isInProject: project != nil) }
            }
            // In the side strip the chat's buttons are drawn with the chat, so the round
            // activity button is beside it from the start instead of joining late.
            .railStack(rail: $rail, count: railButtonCount) {
                ChatRailButtons(chat: chat, runner: runner, isInProject: project != nil)
            }
            .listButton(isShown: router.isHome)
            .inspector(isPresented: showsActivity(beside: true)) {
                // A hidden panel would still add its close button to the chat's bar.
                Group { if router.isShowingActivity, isSplit { ActivityPanel(chat: chat, project: project) } }
                    .inspectorColumnWidth(min: 260, ideal: 320, max: 380)
            }
            // On a narrow screen an inspector turns into a sheet without its title and close button.
            .sheet(isPresented: showsActivity(beside: false)) {
                ActivityPanel(chat: chat, project: project).environment(\.isSplit, false).presentationDetents([.medium, .large])
            }
            .onChange(of: FollowKey(chatID: chat.chatID, connection: session.connection.map(ObjectIdentifier.init)), initial: true) { chat.follow(session.connection) }
            .onChange(of: chat.chatID) { router.startedChatID = chat.chatID }
            .onChange(of: chat.summary?.isUnread, initial: true) { if let summary = chat.summary { session.markRead(summary) } }
            .errorAlert(runner)
    }

    private func showsActivity(beside: Bool) -> Binding<Bool> {
        Binding { router.isShowingActivity && isSplit == beside } set: { if isSplit == beside { router.isShowingActivity = $0 } }
    }

    private var title: String { chat.summary?.displayTitle ?? String(localized: "New chat") }
    /// How many round buttons the chat puts in the side strip: activity and More in a
    /// project, otherwise usage (once it has a chat), Macs and More.
    private var railButtonCount: Int { project != nil ? 2 : (chat.chatID == nil ? 2 : 3) }
    private var project: Project? {
        if let id = chat.chatID, let project = session.project(containing: id) { return project }
        return session.projects.first { $0.id == chat.projectID }
    }
}

/// A chat in a project floats under the project's icon and name. Any other chat has no
/// title of its own beside the list, where its row is highlighted already.
private struct ChatTitle: View {
    let title: String
    let project: Project?
    let isHidden: Bool
    @Environment(Router.self) private var router

    var body: some View {
        if let project {
            Button { router.settingsProject = project.id } label: { TitlePill(title: project.title, subtitle: title, projectID: project.id) }
                .buttonStyle(.plain).accessibilityHint("Shows this project's settings")
        } else if !isHidden { TitlePill(title: title) } else { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
    }
}

struct TitlePill: View {
    let title: String
    var subtitle: String?
    var projectID: String?

    var body: some View {
        HStack(spacing: 8) {
            if let projectID { ProjectIcon(projectID: projectID, isCircled: true) }
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.label)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
        }
        .padding(.leading, projectID == nil ? 16 : 8).padding(.trailing, 16).frame(minHeight: 44)
        .frame(maxWidth: 300).fixedSize(horizontal: true, vertical: false)
        .glassEffect(.regular, in: .capsule)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

extension EnvironmentValues {
    /// How tall the scrolling part of a request may grow, so the chat, the
    /// buttons, and the composer always fit: with the keyboard open, on a small
    /// or half-folded screen, and with large text.
    @Entry var requestHeight: CGFloat = 240
}

struct TranscriptView: View {
    let chat: ChatModel
    let runner: ActionRunner
    @State private var isAtBottom = true
    /// New text keeps the end in view until the person scrolls away from it.
    @State private var isFollowing = true
    /// Set once the chat has settled at its end.
    @State private var hasOpened = false

    private static func isAtEnd(_ geometry: ScrollGeometry, within distance: CGFloat = 60) -> Bool {
        // The container size already leaves out the bars and the composer.
        geometry.contentOffset.y + geometry.contentInsets.top + geometry.containerSize.height >= geometry.contentSize.height - distance
    }

    /// The last answer of each finished turn, which is where the actions go.
    private var turnEnds: Set<String> {
        var ends: Set<String> = []
        var last: String?
        for item in chat.items {
            switch item.content {
            case .answer: last = item.id
            case .prompt: if let last { ends.insert(last) }; last = nil
            default: break
            }
        }
        if let last, !chat.isRunning { ends.insert(last) }
        return ends
    }

    /// Marks the end of the chat, so jumps land there whatever the rows above measure.
    private static let end = "end"

    /// Scrolls to the newest row itself, so the lazy stack measures and shows it. A sentinel
    /// after the stack can sit in space that was only guessed for rows not drawn yet.
    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        let target = chat.outgoing.last?.id ?? chat.live.last?.id ?? chat.items.last?.id ?? Self.end
        proxy.scrollTo(target, anchor: .bottom)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Lazy rows, so opening a long chat only draws what is on screen. Anchoring
                // a lazy stack to the bottom by itself landed in guessed space below the real
                // rows when answers were tall; the scroll to the last row below does it right.
                LazyVStack(alignment: .leading, spacing: 22) {
                    if chat.hasMore { EarlierButton(chat: chat, isFollowing: $isFollowing) }
                    let ends = turnEnds
                    ForEach(chat.items) { item in ChatItemView(item: item, chat: chat, runner: runner, endsTurn: ends.contains(item.id)) }
                    LiveTail(chat: chat, runner: runner)
                }
                .contentColors()
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: 780).frame(maxWidth: .infinity)
                Color.clear.frame(height: 0).id(Self.end).accessibilityHidden(true)
            }
            // Starts over once the messages are there, so the chat opens at its end.
            // The first layout aims for the bottom; if lazy rows were only guessed, the
            // scroll to the last row in onChange(of: hasLoaded) puts it in the right place.
            .id(chat.hasLoaded)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // The scroll view keeps the end in view itself, as part of layout. Scrolling
            // in answer to a size change makes the lazy rows change size again, without
            // end, and a ScrollPosition set to an edge keeps moving past the composer.
            .defaultScrollAnchor(isFollowing ? .bottom : .top, for: .sizeChanges)
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self, of: { Self.isAtEnd($0) }) { _, atBottom in isAtBottom = atBottom }
            // A tap on the status bar leaves the end without a drag or a scroll phase.
            .onScrollGeometryChange(for: Bool.self, of: { Self.isAtEnd($0, within: $0.containerSize.height) }) { _, isNear in
                if !isNear, hasOpened { isFollowing = false }
            }
            .onScrollPhaseChange { old, new, context in
                if new == .interacting { isFollowing = false }
                if new == .idle, old != .idle, old != .animating { isFollowing = Self.isAtEnd(context.geometry) }
            }
            .overlay(alignment: .bottom) {
                if !isAtBottom, !isFollowing, !chat.items.isEmpty {
                    Button("Jump to Latest", systemImage: "arrow.down") {
                        isFollowing = true
                        withAnimation { scrollToEnd(proxy) }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle).padding(.bottom, 10)
                    .transition(.opacity.combined(with: .scale))
                }
            }
            .animation(.snappy, value: isFollowing)
            .overlay { EmptyTranscript(chat: chat) }
            // Opens at the end: once the messages are there, scroll to the last row itself.
            // Anchoring the first layout to the bottom guessed wrong when rows were tall,
            // and scrolled past the real rows into empty space; reaching for the last row
            // makes the lazy stack measure and draw it. A second go catches rows above it
            // that changed height once they were drawn.
            .onChange(of: chat.hasLoaded, initial: true) {
                guard chat.hasLoaded else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(30))
                    if isFollowing { scrollToEnd(proxy) }
                    try? await Task.sleep(for: .milliseconds(120))
                    if isFollowing { scrollToEnd(proxy) }
                    try? await Task.sleep(for: .milliseconds(150))
                    hasOpened = true
                }
            }
            // Earlier messages go in above; the one that was first stays in view.
            .onChange(of: chat.items.first?.id) { old, _ in
                if !isFollowing, let old { proxy.scrollTo(old, anchor: .top) }
            }
            .onChange(of: chat.outlineTarget) {
                guard let target = chat.outlineTarget else { return }
                chat.outlineTarget = nil
                isFollowing = false
                withAnimation { proxy.scrollTo(target, anchor: .top) }
            }
            .onChange(of: chat.outgoing.count) { old, new in
                guard new > old else { return }
                isFollowing = true
                if !isAtBottom { scrollToEnd(proxy) }
            }
        }
    }
}

private struct EmptyTranscript: View {
    let chat: ChatModel
    @Environment(MacSession.self) private var session

    @Environment(Router.self) private var router

    private var greeting: LocalizedStringKey {
        guard router.isHome else { return "What should DSH do?" }
        return switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    private var title: some View {
        Text(greeting).font(.title2.weight(.medium)).multilineTextAlignment(.center)
    }

    var body: some View {
        if let error = chat.loadError, chat.items.isEmpty {
            ContentUnavailableView("Couldn't open this chat", systemImage: "exclamationmark.bubble", description: Text(error))
        } else if !chat.hasLoaded {
            if session.isOnline { ProgressView() } else { ConnectionNotice().padding() }
        } else if chat.items.isEmpty, chat.live.isEmpty, chat.outgoing.isEmpty {
            VStack(spacing: 12) {
                VStack(spacing: 12) { Narwhal(width: 56, relativeTo: .title2); title }.foregroundStyle(Theme.label)
                if chat.chatID == nil { ProjectChoice(chat: chat) }
            }
            .padding(24)
        }
    }
}

/// Which project a new chat starts in, or none.
private struct ProjectChoice: View {
    @Bindable var chat: ChatModel
    @Environment(MacSession.self) private var session

    var body: some View {
        if !session.projects.isEmpty {
            Menu {
                Picker("Project", selection: $chat.projectID) {
                    Label("No Project", systemImage: "bubble.left").tag(String?.none)
                    ForEach(session.projects) { project in Label(project.title, systemImage: "folder").tag(String?.some(project.id)) }
                }
            } label: {
                HStack(spacing: 8) {
                    if let project { ProjectIcon(projectID: project.id); Text(project.title).lineLimit(1) } else { Image(systemName: "folder"); Text("No Project") }
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 14).frame(minHeight: 44).contentShape(.capsule)
            }
            .buttonStyle(.plain).accessibilityLabel(Text("Project: \(project?.title ?? String(localized: "No Project"))"))
        }
    }

    private var project: Project? { session.projects.first { $0.id == chat.projectID } }
}

private struct EarlierButton: View {
    let chat: ChatModel
    @Binding var isFollowing: Bool

    var body: some View {
        Button {
            isFollowing = false
            Task { await chat.loadOlder() }
        } label: {
            if chat.isLoadingOlder { ProgressView() } else { Label("Earlier Messages", systemImage: "arrow.up") }
        }
        .buttonStyle(.dsh).controlSize(.small).frame(maxWidth: .infinity).disabled(chat.isLoadingOlder)
    }
}

/// The part that changes while DSH writes. Kept apart so streaming redraws
/// these rows and not the whole transcript.
private struct LiveTail: View {
    let chat: ChatModel
    let runner: ActionRunner

    var body: some View {
        ForEach(chat.outgoing) { item in ChatItemView(item: item, chat: chat, runner: runner).opacity(0.6) }
        ForEach(chat.live) { item in ChatItemView(item: item, chat: chat, runner: runner) }
        if chat.isRunning, chat.live.isEmpty {
            WorkingIndicator().id("working")
        }
    }
}

private struct WorkingIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            if reduceMotion {
                Narwhal(width: 22, relativeTo: .subheadline)
            } else {
                // Sways like a whale treading water, as DSH's does.
                Narwhal(width: 22, relativeTo: .subheadline).phaseAnimator([-6.0, 5.0]) { whale, angle in
                    whale.rotationEffect(.degrees(angle), anchor: .init(x: 0.5, y: 0.6)).offset(y: angle < 0 ? -1 : 1)
                } animation: { _ in .easeInOut(duration: 0.9) }
            }
            Text("Working")
        }
        .font(.subheadline).foregroundStyle(.secondary)
    }
}

/// The chat's toolbar buttons where there is no side strip. `ChatRailButtons` mirrors
/// these for the strip of a closed iPhone Duo.
private struct ChatToolbar: ToolbarContent {
    let chat: ChatModel
    let runner: ActionRunner
    let isInProject: Bool
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @State private var sheet: ChatSheet?
    @State private var isShowingUsage = false
    @State private var isRenaming = false
    @State private var title = ""

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if isInProject {
                Button { router.isShowingActivity.toggle() } label: {
                    Label { Text("Project Activity") } icon: { ToolbarImage.activity(isWorking: hasActivity) }
                }
                .accessibilityValue(hasActivity ? Text("Working") : Text(verbatim: ""))
            } else {
                if chat.chatID != nil {
                    Button { isShowingUsage = true } label: { Label { Text("Usage") } icon: { ToolbarImage.usage(chat.summary?.contextUse) } }
                        .accessibilityValue(chat.summary?.contextUse.map { Text("\($0, format: .percent.precision(.fractionLength(0))) of context used") } ?? Text(verbatim: ""))
                        .popover(isPresented: $isShowingUsage) { UsageView(chat: chat) }
                }
                Button("Macs", systemImage: session.isOnline ? "desktopcomputer" : "desktopcomputer.trianglebadge.exclamationmark") { sheet = .macs }
            }
            Menu("More", systemImage: "ellipsis") {
                if let id = chat.chatID { actions(id) } else {
                    Picker("Agent", selection: Binding { chat.draftPreset ?? session.defaultPreset ?? "" } set: { chat.draftPreset = $0 }) {
                        ForEach(session.agentPresets) { Text($0.name).tag($0.id) }
                    }
                }
            }
            .sheet(item: $sheet) { sheet in ChatSheetView(sheet: sheet, chat: chat) }
            .alert("Rename Chat", isPresented: $isRenaming) {
                TextField("Title", text: $title)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { if let id = chat.chatID { runner.run { try await session.rename(id, to: title) } } }.disabled(title.isEmpty)
            }
        }
    }

    @ViewBuilder private func actions(_ id: String) -> some View {
        let isPinned = session.pinnedIDs.contains(id)
        let isSubagent = chat.summary?.isSubagent == true
        Section(chat.summary?.displayTitle ?? "") {
            Button("New Chat", systemImage: "square.and.pencil") { router.open(.new(in: session.project(containing: id)?.id)) }
        }
        if !isSubagent {
            Section {
                Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") { runner.run { try await session.setPinned(!isPinned, chatID: id) } }
            }
        }
        if let parent = chat.summary?.parentID { Button("Main Chat", systemImage: "arrow.turn.up.left") { router.open(.chat(parent)) } }
        Section {
            Button("Outline", systemImage: "list.bullet") { sheet = .outline }
            Button("Goal and Details", systemImage: "target") { sheet = .details }
            Button("Files", systemImage: "folder") { sheet = .files }
            Button("Terminal", systemImage: "terminal") { sheet = .terminal }
            if isInProject {
                Button("Usage", systemImage: "gauge.with.dots.needle.33percent") { sheet = .usage }
                Button("Macs", systemImage: "desktopcomputer") { sheet = .macs }
            } else {
                Button("Background Work", systemImage: "checklist") { router.isShowingActivity = true }
            }
        }
        if !isSubagent {
            Section {
                Button("Rename", systemImage: "pencil") { title = chat.summary?.title ?? ""; isRenaming = true }
                Button("Duplicate", systemImage: "arrow.triangle.branch") { runner.run { router.open(.chat(try await session.fork(id))) } }
                Button("Compact History", systemImage: "arrow.down.right.and.arrow.up.left") { runner.run { try await chat.run(command: "/compact") } }
            }
            Section {
                Button("Archive", systemImage: "archivebox", role: .destructive) { runner.run { try await session.archive(id); router.place = nil } }
            }
        }
    }

    /// Something works for this chat, or in another chat of its project.
    private var hasActivity: Bool {
        guard let id = chat.chatID else { return false }
        if session.subagents(of: id).contains(where: \.isRunning) { return true }
        guard let project = session.project(containing: id) else { return false }
        return session.chatsByProject[project.id]?.contains { $0.id != id && $0.isRunning } ?? false
    }
}

/// The chat's round buttons when they sit in the side strip of a closed iPhone Duo.
/// They are drawn with the chat so they arrive with it, not a moment later.
private struct ChatRailButtons: View {
    let chat: ChatModel
    let runner: ActionRunner
    let isInProject: Bool
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @State private var sheet: ChatSheet?
    @State private var isShowingUsage = false
    @State private var isRenaming = false
    @State private var title = ""

    var body: some View {
        Group {
            if isInProject {
                RailGlassButton(
                    title: "Project Activity", value: hasActivity ? Text("Working") : nil,
                    action: { router.isShowingActivity.toggle() },
                    icon: { ToolbarImage.activity(isWorking: hasActivity) }
                )
            } else {
                if chat.chatID != nil {
                    RailGlassButton(
                        title: "Usage", value: chat.summary?.contextUse.map { Text("\($0, format: .percent.precision(.fractionLength(0))) of context used") },
                        action: { isShowingUsage = true },
                        icon: { ToolbarImage.usage(chat.summary?.contextUse) }
                    )
                    .popover(isPresented: $isShowingUsage) { UsageView(chat: chat) }
                }
                RailGlassButton(
                    title: "Macs",
                    action: { sheet = .macs },
                    icon: { Image(systemName: session.isOnline ? "desktopcomputer" : "desktopcomputer.trianglebadge.exclamationmark") }
                )
            }
            railMore
        }
        .sheet(item: $sheet) { sheet in ChatSheetView(sheet: sheet, chat: chat) }
        .alert("Rename Chat", isPresented: $isRenaming) {
            TextField("Title", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let id = chat.chatID { runner.run { try await session.rename(id, to: title) } } }.disabled(title.isEmpty)
        }
    }

    private var railMore: some View {
        Menu {
            if let id = chat.chatID { actions(id) } else {
                Picker("Agent", selection: Binding { chat.draftPreset ?? session.defaultPreset ?? "" } set: { chat.draftPreset = $0 }) {
                    ForEach(session.agentPresets) { Text($0.name).tag($0.id) }
                }
            }
        } label: {
            Label("More", systemImage: "ellipsis").labelStyle(.iconOnly).frame(width: 38, height: 38).contentShape(.circle)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.small)
        .accessibilityLabel(Text("More"))
    }

    @ViewBuilder private func actions(_ id: String) -> some View {
        let isPinned = session.pinnedIDs.contains(id)
        let isSubagent = chat.summary?.isSubagent == true
        Section(chat.summary?.displayTitle ?? "") {
            Button("New Chat", systemImage: "square.and.pencil") { router.open(.new(in: session.project(containing: id)?.id)) }
        }
        if !isSubagent {
            Section {
                Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") { runner.run { try await session.setPinned(!isPinned, chatID: id) } }
            }
        }
        if let parent = chat.summary?.parentID { Button("Main Chat", systemImage: "arrow.turn.up.left") { router.open(.chat(parent)) } }
        Section {
            Button("Outline", systemImage: "list.bullet") { sheet = .outline }
            Button("Goal and Details", systemImage: "target") { sheet = .details }
            Button("Files", systemImage: "folder") { sheet = .files }
            Button("Terminal", systemImage: "terminal") { sheet = .terminal }
            if isInProject {
                Button("Usage", systemImage: "gauge.with.dots.needle.33percent") { sheet = .usage }
                Button("Macs", systemImage: "desktopcomputer") { sheet = .macs }
            } else {
                Button("Background Work", systemImage: "checklist") { router.isShowingActivity = true }
            }
        }
        if !isSubagent {
            Section {
                Button("Rename", systemImage: "pencil") { title = chat.summary?.title ?? ""; isRenaming = true }
                Button("Duplicate", systemImage: "arrow.triangle.branch") { runner.run { router.open(.chat(try await session.fork(id))) } }
                Button("Compact History", systemImage: "arrow.down.right.and.arrow.up.left") { runner.run { try await chat.run(command: "/compact") } }
            }
            Section {
                Button("Archive", systemImage: "archivebox", role: .destructive) { runner.run { try await session.archive(id); router.place = nil } }
            }
        }
    }

    /// Something works for this chat, or in another chat of its project.
    private var hasActivity: Bool {
        guard let id = chat.chatID else { return false }
        if session.subagents(of: id).contains(where: \.isRunning) { return true }
        guard let project = session.project(containing: id) else { return false }
        return session.chatsByProject[project.id]?.contains { $0.id != id && $0.isRunning } ?? false
    }
}

enum ChatSheet: String, Identifiable {
    case details, files, terminal, outline, usage, macs
    var id: String { rawValue }
}

private struct ChatSheetView: View {
    let sheet: ChatSheet
    let chat: ChatModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch sheet {
        // These bring their own bar.
        case .usage: UsageView(chat: chat)
        case .macs: MacsSheet()
        default:
            NavigationStack {
                Group {
                    switch sheet {
                    case .files:
                        if let id = chat.chatID, let directory = chat.directory { FileListView(scopeID: id, path: directory, title: (directory as NSString).lastPathComponent) }
                    case .terminal: if let id = chat.chatID { TerminalScreen(chatID: id) }
                    case .outline: OutlineView(chat: chat)
                    default: ChatDetailsView(chat: chat)
                    }
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            }
        }
    }
}

/// Every message the person sent, to jump back to one.
private struct OutlineView: View {
    let chat: ChatModel
    @Environment(\.dismiss) private var dismiss

    private struct Entry: Identifiable { var id: String; var text: String; var date: Date? }

    var body: some View {
        let entries = chat.items.compactMap { item -> Entry? in
            guard case .prompt(let text, _, let files) = item.content else { return nil }
            return Entry(id: item.id, text: text.isEmpty ? files.first ?? String(localized: "Image") : text, date: item.date)
        }
        List(entries) { entry in
            Button { chat.outlineTarget = entry.id; dismiss() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(entry.text).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    if let date = entry.date { ShortTime(date: date) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .listCanvas()
        .safeAreaInset(edge: .bottom) { if chat.hasMore { Text("Earlier messages appear here once they are loaded in the chat.").font(.footnote).foregroundStyle(.secondary).padding() } }
        .overlay { if entries.isEmpty { ContentUnavailableView("Nothing sent yet", systemImage: "list.bullet") } }
        .navigationTitle("Outline").navigationBarTitleDisplayMode(.inline)
    }
}
