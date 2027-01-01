import SwiftUI

extension EnvironmentValues {
    /// The list and a page show side by side. Inside a split view each column has a size
    /// class of its own, so this is read above it.
    @Entry var isSplit = false
}

/// A list beside what is chosen in it. On a narrow portrait screen iOS lays the
/// list over the page: there it shows while nothing is chosen, and steps aside for a choice.
/// Where only one fits, the page shows while something is chosen.
struct TwoColumns<Selection: Hashable, Sidebar: View, Detail: View>: View {
    @Binding var selection: Selection?
    /// A third column is open. The list steps aside for it where three do not fit.
    @Binding var needsRoom: Bool
    /// How many pages are pushed on top of the choice, in the page's own stack.
    let depth: Int
    @ViewBuilder let sidebar: Sidebar
    @ViewBuilder let detail: Detail
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var column = NavigationSplitViewColumn.detail
    @State private var coversPage = false
    @State private var fitsThree = false
    @State private var steppedAside = false
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) { sidebar } detail: { detail }
            .navigationSplitViewStyle(.balanced)
            .environment(\.isSplit, width == .regular)
            .readsVerticalBar(isCompact: width == .compact)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                fitsThree = size.width >= 1000
                let covers = size.height > size.width && size.width < 800
                if covers != coversPage { coversPage = covers; settle() }
            }
            .onChange(of: selection, initial: true) {
                column = selection == nil ? .sidebar : .detail
                if coversPage { settle() }
            }
            // Going back to the list closes the page, so the same row opens it again.
            .onChange(of: Position(column: column, depth: depth)) { old, new in
                guard width == .compact, new.column == .sidebar, selection != nil else { return }
                // On one screen iOS reports any step back as a return to the list, even one
                // that only leaves a page pushed on top of the choice.
                if old.depth > 0 { column = .detail } else { selection = nil }
            }
            .onChange(of: needsRoom) {
                if needsRoom, !fitsThree, visibility != .detailOnly {
                    steppedAside = true
                    withAnimation { visibility = .detailOnly }
                } else if !needsRoom, steppedAside {
                    steppedAside = false
                    if !coversPage { withAnimation { visibility = .all } }
                }
            }
            // A native sidebar toggle can bring the list back without changing our state.
            // Do not squeeze the page between the list and an inspector that no longer fits.
            .onChange(of: visibility) {
                if needsRoom, !fitsThree, visibility != .detailOnly { needsRoom = false }
            }
    }

    private func settle() { visibility = coversPage && selection != nil ? .detailOnly : .all }
}

private struct Position: Equatable {
    var column: NavigationSplitViewColumn
    var depth: Int
}

private extension View {
    /// iOS has a vertical bar, and a way to ask about it, from 27.1 on.
    @ViewBuilder func readsVerticalBar(isCompact: Bool) -> some View {
        if #available(iOS 27.1, *) { modifier(VerticalBarReader(isCompact: isCompact)) } else { self }
    }
}

@available(iOS 27.1, *)
private struct VerticalBarReader: ViewModifier {
    let isCompact: Bool
    @Environment(\.toolbarVerticalEdge) private var edge

    func body(content: Content) -> some View { content.environment(\.hasVerticalBar, isCompact && edge != nil) }
}
