import SwiftUI

/// A list beside what is chosen in it. On a narrow portrait screen iOS lays the
/// list over the page: there it shows while nothing is chosen, so an open iPhone Duo or an
/// iPad never starts on an empty page, and steps aside for a choice.
struct TwoColumns<Selection: Hashable, Sidebar: View, Detail: View>: View {
    let selection: Selection?
    @ViewBuilder let sidebar: Sidebar
    @ViewBuilder let detail: Detail
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var coversPage = false

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) { sidebar } detail: { detail }
            .navigationSplitViewStyle(.balanced)
            .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width && $0.size.width < 800 } action: { coversPage = $0; settle() }
            .onChange(of: selection) { if coversPage { settle() } }
    }

    private func settle() { visibility = coversPage && selection != nil ? .detailOnly : .all }
}
