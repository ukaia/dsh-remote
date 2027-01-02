import SwiftUI

extension EnvironmentValues {
    /// The system puts toolbars in the strip beside the page, as on a closed iPhone Duo.
    @Entry var hasVerticalBar = false
}

/// The closed-Duo list's upper status controls use native toolbar placement.
struct GlobalToolbarControls: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) { RecentChatsButton() }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) { DefaultProviderUsageButton() }
    }
}

/// The way to the other chats, with how many of them are at work or wait for an answer.
struct RecentChatsButton: View {
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @State private var isShowingChats = false

    var body: some View {
        let active = ChatOverview(session, besides: router.openChatID).activeCount
        Button("Recent Chats", systemImage: "clock") { isShowingChats = true }
            .badge(active)
            .accessibilityValue(active == 0 ? Text(verbatim: "") : Text("\(active) active"))
            .sheet(isPresented: $isShowingChats) { RecentChatsView() }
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
            Label { Text("Usage Allowance") } icon: { ToolbarImage.allowance(remaining) }.labelStyle(.iconOnly)
        }
        .disabled(provider == nil || !session.isOnline)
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

/// The chats that work or wait, and the last ones used. It stays current while it is open.
struct RecentChatsView: View {
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let chats = ChatOverview(session, besides: router.openChatID)
        NavigationStack {
            List {
                if chats.activeCount > 0 {
                    Section("Active") {
                        ForEach(chats.waiting) { request in
                            Button { open(request.chatID) } label: { WaitingRow(request: request).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
                        }
                        ForEach(chats.working) { chat in Button { open(chat.id) } label: { RecentChatRow(chat: chat) } }
                    }
                }
                if !chats.recent.isEmpty {
                    Section("Recent") {
                        ForEach(chats.recent) { chat in Button { open(chat.id) } label: { RecentChatRow(chat: chat) } }
                    }
                }
            }
            .buttonStyle(.plain)
            .listCanvas()
            .overlay {
                if chats.activeCount == 0, chats.recent.isEmpty { ContentUnavailableView("No Other Chats", systemImage: "clock") }
            }
            .navigationTitle("Recent Chats").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func open(_ chatID: String) {
        dismiss()
        router.open(.chat(chatID))
    }
}

private struct RecentChatRow: View {
    let chat: ChatSummary
    @Environment(MacSession.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(chat.displayTitle).fontWeight(chat.isUnread ? .semibold : .regular).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                ChatState(chat: chat)
            }
            if let project = session.project(containing: chat.id) { Text(project.title).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            if chat.isRunning, !chat.progress.isEmpty { Text(chat.progress).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct WaitingRow: View {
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

/// DSH's main sections in the same native toolbar flow as every other Duo control.
struct SectionToolbar: ToolbarContent {
    let isShown: Bool
    @Environment(Router.self) private var router
    @Environment(\.hasVerticalBar) private var hasVerticalBar

    var body: some ToolbarContent {
        if isShown && hasVerticalBar {
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItemGroup(placement: .topBarTrailing) {
                SectionButton(title: "New Chat", symbol: "bubble.left.and.bubble.right", isOpen: isChat) { router.goHome() }
                SectionButton(title: "Projects", symbol: "folder", isOpen: false) { router.sidePath = [.projects]; router.place = nil }
                SectionButton(title: "Schedules", symbol: "calendar", isOpen: router.place == .schedules) { router.place = .schedules }
            }
        }
    }

    private var isChat: Bool { if case .chat? = router.place { true } else { false } }
}

private struct SectionButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).symbolVariant(isOpen ? .fill : .none)
                .foregroundStyle(isOpen ? Theme.label : Theme.tertiaryLabel)
        }
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}
