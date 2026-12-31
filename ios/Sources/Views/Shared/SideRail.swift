import SwiftUI

extension EnvironmentValues {
    /// Width of the strip beside the page that holds the clock on a closed iPhone Duo.
    /// Zero where there is no such strip.
    @Entry var sideRail: CGFloat = 0
}

extension View {
    /// Puts controls at the bottom of the side strip, clear of the page.
    func sideRail(@ViewBuilder controls: @escaping () -> some View) -> some View { modifier(SideRail(controls: controls)) }

    /// The way back to the list from a screen the app can open on.
    func listButton(isShown: Bool = true) -> some View { modifier(ListButton(isShown: isShown)) }
}

private struct SideRail<Controls: View>: ViewModifier {
    @ViewBuilder let controls: () -> Controls
    @Environment(\.sideRail) private var width

    func body(content: Content) -> some View {
        content.overlay {
            if width > 0 {
                GeometryReader { page in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        GlassEffectContainer(spacing: 10) { VStack(spacing: 10) { controls() } }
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

/// DSH's main sections, one above the other.
struct SectionBar: View {
    @Environment(Router.self) private var router

    var body: some View {
        VStack(spacing: 4) {
            item("New Chat", "bubble.left.and.bubble.right", isOpen: isChat) { router.goHome() }
            item("Projects", "folder", isOpen: router.place == .projects) { router.projectPath = []; router.place = .projects }
            item("Schedules", "calendar", isOpen: router.place == .schedules) { router.place = .schedules }
        }
        .padding(3)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var isChat: Bool { if case .chat? = router.place { true } else { false } }

    private func item(_ title: LocalizedStringKey, _ symbol: String, isOpen: Bool, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).symbolVariant(isOpen ? .fill : .none).font(.body.weight(.medium))
                .foregroundStyle(isOpen ? Theme.label : Theme.tertiaryLabel)
                .frame(width: 44, height: 50).background(isOpen ? Theme.selection : .clear, in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}
