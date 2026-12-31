import SwiftUI

struct ChatScreen: View {
    @State private var chat: ChatModel
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()
    @State private var height: CGFloat = 600
    @Environment(\.horizontalSizeClass) private var width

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
            .navigationTitle(chat.summary?.displayTitle ?? String(localized: "New chat"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ChatToolbar(chat: chat, runner: runner) }
            .toolbarVisibility(width == .compact ? .hidden : .automatic, for: .tabBar)
            .onChange(of: FollowKey(chatID: chat.chatID, connection: session.connection.map(ObjectIdentifier.init)), initial: true) { chat.follow(session.connection) }
            .onChange(of: chat.summary?.isUnread, initial: true) { if let summary = chat.summary { session.markRead(summary) } }
            .errorAlert(runner)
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

    /// Marks the end of the chat, so jumps land there whatever the rows above measure.
    private static let end = "end"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if chat.hasMore { EarlierButton(chat: chat, isFollowing: $isFollowing) }
                    ForEach(chat.items) { item in ChatItemView(item: item, chat: chat, runner: runner) }
                    LiveTail(chat: chat, runner: runner)
                }
                .contentColors()
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: 780).frame(maxWidth: .infinity)
                Color.clear.frame(height: 0).id(Self.end).accessibilityHidden(true)
            }
            // Starts over once the messages are there, so the chat opens at its end.
            .id(chat.hasLoaded)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // The scroll view keeps the end in view itself, as part of layout. Scrolling
            // in answer to a size change makes the lazy rows change size again, without
            // end, and a ScrollPosition set to an edge keeps moving past the composer.
            .defaultScrollAnchor(isFollowing ? .bottom : .top, for: .sizeChanges)
            .defaultScrollAnchor(.top, for: .alignment)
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
                        withAnimation { proxy.scrollTo(Self.end, anchor: .bottom) }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.glass).buttonBorderShape(.circle).padding(.bottom, 10)
                    .transition(.opacity.combined(with: .scale))
                }
            }
            .animation(.snappy, value: isFollowing)
            .overlay { EmptyTranscript(chat: chat) }
            // The first guess at the height of the rows can be short enough to fit, and
            // then the chat opens at its start. One jump, once they are measured.
            .onChange(of: chat.hasLoaded, initial: true) {
                guard chat.hasLoaded else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(30))
                    if isFollowing, !isAtBottom { proxy.scrollTo(Self.end, anchor: .bottom) }
                    try? await Task.sleep(for: .milliseconds(300))
                    hasOpened = true
                }
            }
            // Earlier messages go in above; the one that was first stays in view.
            .onChange(of: chat.items.first?.id) { old, _ in
                if !isFollowing, let old { proxy.scrollTo(old, anchor: .top) }
            }
            .onChange(of: chat.outgoing.count) { old, new in
                guard new > old else { return }
                isFollowing = true
                if !isAtBottom { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
        }
    }
}

private struct EmptyTranscript: View {
    let chat: ChatModel
    @Environment(MacSession.self) private var session

    private var title: some View {
        Text("What should DSH do?").font(.title2.weight(.medium)).multilineTextAlignment(.center)
    }

    var body: some View {
        if let error = chat.loadError, chat.items.isEmpty {
            ContentUnavailableView("Couldn't open this chat", systemImage: "exclamationmark.bubble", description: Text(error))
        } else if !chat.hasLoaded {
            if session.isOnline { ProgressView() } else { ConnectionNotice().padding() }
        } else if chat.items.isEmpty, chat.live.isEmpty, chat.outgoing.isEmpty {
            VStack(spacing: 12) {
                // Beside the title as in DSH, above it when the two do not fit on one line.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { Narwhal(width: 40, relativeTo: .title2); title.lineLimit(1) }
                    VStack(spacing: 12) { Narwhal(width: 56, relativeTo: .title2); title }
                }
                .foregroundStyle(Theme.label)
                if let directory = chat.directory {
                    Text("Working in \(session.shortPath(directory))").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding(24)
        }
    }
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

private struct ChatToolbar: ToolbarContent {
    let chat: ChatModel
    let runner: ActionRunner
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @State private var sheet: ChatSheet?
    @State private var isRenaming = false
    @State private var title = ""

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis") {
                if let id = chat.chatID {
                    Section {
                        Button("Details", systemImage: "info.circle") { sheet = .details }
                        Button("Files", systemImage: "folder") { sheet = .files }
                        Button("Terminal", systemImage: "terminal") { sheet = .terminal }
                        Button("Subagents", systemImage: "person.2") { sheet = .subagents }
                        Button("Background Tasks", systemImage: "gearshape.2") { sheet = .jobs }
                    }
                    Section {
                        Button(isPinned(id) ? "Unpin" : "Pin", systemImage: isPinned(id) ? "pin.slash" : "pin") { runner.run { try await session.setPinned(!isPinned(id), chatID: id) } }
                        Button("Rename", systemImage: "pencil") { title = chat.summary?.title ?? ""; isRenaming = true }
                        Button("Duplicate", systemImage: "arrow.triangle.branch") { runner.run { router.open(.chat(try await session.fork(id))) } }
                        Button("Compact History", systemImage: "arrow.down.right.and.arrow.up.left") { runner.run { try await chat.run(command: "/compact") } }
                        Button("Archive", systemImage: "archivebox") { runner.run { try await session.archive(id); router.chat = nil } }
                    }
                } else {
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

    private func isPinned(_ id: String) -> Bool { session.pinnedIDs.contains(id) }
}

enum ChatSheet: String, Identifiable {
    case details, files, terminal, subagents, jobs
    var id: String { rawValue }
}

private struct ChatSheetView: View {
    let sheet: ChatSheet
    let chat: ChatModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch sheet {
                case .details: ChatDetailsView(chat: chat)
                case .files:
                    if let id = chat.chatID, let directory = chat.directory { FileListView(scopeID: id, path: directory, title: (directory as NSString).lastPathComponent) }
                case .terminal: if let id = chat.chatID { TerminalScreen(chatID: id) }
                case .subagents: if let id = chat.chatID { SubagentsView(chatID: id) }
                case .jobs: if let id = chat.chatID { JobsView(chatID: id) }
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
    }
}
