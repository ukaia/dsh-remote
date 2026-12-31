import SwiftUI

extension EnvironmentValues {
    /// The list and a page show side by side. Inside a split view each column has a size
    /// class of its own, so this is read above it.
    @Entry var isSplit = false
}

/// A list beside what is chosen in it. On a narrow portrait screen iOS lays the
/// list over the page: there it shows while nothing is chosen, so an open iPhone Duo or an
/// iPad never starts on an empty page, and steps aside for a choice.
struct TwoColumns<Selection: Hashable, Sidebar: View, Detail: View>: View {
    let selection: Selection?
    /// A third column is open. The list steps aside for it where three do not fit.
    let needsRoom: Bool
    @ViewBuilder let sidebar: Sidebar
    @ViewBuilder let detail: Detail
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var coversPage = false
    @State private var fitsThree = false
    @State private var steppedAside = false
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) { sidebar } detail: { detail }
            .navigationSplitViewStyle(.balanced)
            .environment(\.isSplit, width == .regular)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                fitsThree = size.width >= 1000
                let covers = size.height > size.width && size.width < 800
                if covers != coversPage { coversPage = covers; settle() }
            }
            .onChange(of: selection) { if coversPage { settle() } }
            .onChange(of: needsRoom) {
                if needsRoom, !fitsThree, visibility != .detailOnly {
                    steppedAside = true
                    withAnimation { visibility = .detailOnly }
                } else if !needsRoom, steppedAside {
                    steppedAside = false
                    if !coversPage { withAnimation { visibility = .all } }
                }
            }
    }

    private func settle() { visibility = coversPage && selection != nil ? .detailOnly : .all }
}
