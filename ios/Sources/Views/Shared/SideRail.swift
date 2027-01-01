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

/// Reads the width of the side strip beside the page on a closed iPhone Duo, or zero.
/// Used by a page whose own action buttons sit in the strip, so they are there with the
/// page instead of being added to the toolbar a moment after it appears.
struct SideRailWidth: ViewModifier {
    @Binding var width: CGFloat

    func body(content: Content) -> some View {
        // Only the closed Duo cover has a strip this wide. The height is not checked:
        // the keyboard makes the page shorter than it is wide, and the strip stays.
        content.onGeometryChange(for: CGFloat.self) { page in
            page.safeAreaInsets.trailing > 50 && page.size.width <= 500 ? page.safeAreaInsets.trailing : 0
        } action: { width = $0 }
    }
}

extension View {
    func sideRailWidth(_ width: Binding<CGFloat>) -> some View { modifier(SideRailWidth(width: width)) }

    /// Puts a round trailing action in the side strip of a closed iPhone Duo, in the given
    /// slot (1 is the first button beside the clock, then 2, 3, 4 downwards). It is drawn
    /// with the page, so it is there from the start; the toolbar is only for screens without
    /// a side strip. `rail` holds this page's measured strip width.
    func railAction(_ title: LocalizedStringKey, systemImage: String, slot: Int = 2, isDisabled: Bool = false, rail: Binding<CGFloat>, action: @escaping () -> Void) -> some View {
        sideRailWidth(rail)
        .overlay {
            GeometryReader { page in
                if rail.wrappedValue > 0 {
                    // The closed Duo cover is 466 by 678 points. The strip's buttons sit at
                    // x 418, the first at y 198 and each later slot about 52 points lower.
                    let y: CGFloat = slot <= 1 ? 198 : 258 + CGFloat(slot - 2) * 52
                    RailActionButton(title: title, systemImage: systemImage, isDisabled: isDisabled, action: action)
                        .frame(width: 38, height: 38)
                        .position(x: 418 - page.frame(in: .global).minX, y: y - page.frame(in: .global).minY)
                }
            }
        }
    }
}

/// One round action in the side strip, beside the page instead of in its toolbar.
struct RailActionButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage).labelStyle(.iconOnly)
                .frame(width: 38, height: 38).contentShape(.circle)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.small)
        .disabled(isDisabled)
        .accessibilityLabel(Text(title))
    }
}

/// A round glass button with any picture, for the side strip.
struct RailGlassButton<Icon: View>: View {
    let title: LocalizedStringKey
    var isDisabled = false
    var value: Text?
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        Button(action: action) {
            icon().frame(width: 38, height: 38).contentShape(.circle)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle).controlSize(.small)
        .disabled(isDisabled)
        .accessibilityLabel(Text(title))
        .accessibilityValue(value ?? Text(verbatim: ""))
    }
}

extension View {
    /// Puts a stack of round actions in the side strip of a closed iPhone Duo, starting in
    /// the second slot beside the clock (the first is for the list button). Drawn with the
    /// page, so they are there from its first frame.
    func railStack<Content: View>(rail: Binding<CGFloat>, count: Int, @ViewBuilder content: @escaping () -> Content) -> some View {
        sideRailWidth(rail)
            .overlay {
                GeometryReader { page in
                    if rail.wrappedValue > 0, count > 0 {
                        // A glass button is 48 points tall; its visual sits 24 above the
                        // middle of the first slot, which is at y 258.
                        let height = CGFloat(count) * 48 + CGFloat(count - 1) * 4
                        VStack(spacing: 4) { content() }
                            .frame(width: 38)
                            .position(x: 418 - page.frame(in: .global).minX, y: 234 + height / 2 - page.frame(in: .global).minY)
                    }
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
            item("Projects", "folder", isOpen: false) { router.sidePath = [.projects]; router.place = nil }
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
