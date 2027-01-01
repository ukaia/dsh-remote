import SwiftUI

extension EnvironmentValues {
    /// Width of the strip beside the page that holds the clock on a closed iPhone Duo.
    /// Zero where there is no such strip.
    @Entry var sideRail: CGFloat = 0
}

extension View {
    /// The way back to the list from a screen the app can open on.
    func listButton(isShown: Bool = true) -> some View { modifier(ListButton(isShown: isShown)) }

    /// A closed-Duo list rail with independent upper and bottom-anchored zones.
    func sideRail<Upper: View, Lower: View>(
        @ViewBuilder upper: @escaping () -> Upper,
        @ViewBuilder lower: @escaping () -> Lower
    ) -> some View { modifier(SideRail(upper: upper, lower: lower)) }
}

private struct SideRail<Upper: View, Lower: View>: ViewModifier {
    @ViewBuilder let upper: () -> Upper
    @ViewBuilder let lower: () -> Lower
    @Environment(\.sideRail) private var width

    func body(content: Content) -> some View {
        content.overlay {
            if width > 0 {
                GeometryReader { page in
                    VStack(spacing: 0) {
                        GlassEffectContainer(spacing: 10) { VStack(spacing: 10) { upper() } }
                            .padding(.top, page.safeAreaInsets.top)
                        Spacer(minLength: 0)
                        GlassEffectContainer(spacing: 10) { VStack(spacing: 10) { lower() } }
                    }
                    .foregroundStyle(Theme.label).dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .padding(.bottom, 8)
                    .frame(width: width, height: page.size.height)
                    .offset(x: page.size.width + page.safeAreaInsets.trailing - width)
                }
                .ignoresSafeArea(.keyboard)
            }
        }
    }
}

/// The closed-Duo list's upper status controls. Both use the same rail styling.
struct GlobalRailControls: View {
    var body: some View {
        NeedsAttentionButton()
        DefaultProviderUsageButton()
    }
}

struct SideRailButton: View {
    static let size: CGFloat = 50
    let title: LocalizedStringKey
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).font(.title3)
                .frame(width: SideRailButton.size, height: SideRailButton.size).contentShape(.circle)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
    }
}

private struct NeedsAttentionButton: View {
    @Environment(MacSession.self) private var session
    @State private var isShowingAttention = false

    var body: some View {
        Button { isShowingAttention = true } label: {
            Label("Needs Attention", systemImage: "bell").labelStyle(.iconOnly).font(.title3)
                .frame(width: SideRailButton.size, height: SideRailButton.size).contentShape(.circle)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
        .overlay(alignment: .topTrailing) {
            if !session.requests.isEmpty {
                Text(session.requests.count > 99 ? "99+" : "\(session.requests.count)")
                    .font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(Theme.onFill)
                    .padding(.horizontal, session.requests.count > 9 ? 4 : 0).frame(minWidth: 18, minHeight: 18)
                    .background(Theme.danger, in: .capsule).offset(x: 6, y: -6)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityValue(session.requests.isEmpty ? Text(verbatim: "") : Text("\(session.requests.count) waiting"))
        .sheet(isPresented: $isShowingAttention) { NeedsAttentionView() }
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
                .frame(width: SideRailButton.size, height: SideRailButton.size).contentShape(.circle)
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
        .disabled(provider == nil || !session.isOnline)
        .opacity(provider == nil || !session.isOnline ? 0.4 : 1)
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

/// Approvals and questions across all chats, opened from the bell.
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

private struct ListButton: ViewModifier {
    let isShown: Bool
    @Environment(\.isSplit) private var isSplit
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(isShown && !isSplit)
            .toolbar {
                if isShown, !isSplit {
                    ToolbarItem(placement: .topBarLeading) { Button("Chats", systemImage: "line.3.horizontal") { router.place = nil } }
                }
            }
    }
}

/// DSH's main sections in the same native toolbar flow as every other Duo control.
struct SectionToolbar: ToolbarContent {
    let isShown: Bool
    @Environment(Router.self) private var router
    @Environment(\.sideRail) private var sideRail

    var body: some ToolbarContent {
        if isShown && sideRail > 0 {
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
