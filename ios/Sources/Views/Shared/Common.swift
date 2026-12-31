import SwiftUI
import UIKit

/// Runs an action and shows what went wrong if it fails.
@MainActor @Observable
final class ActionRunner {
    var error: String?
    private(set) var isBusy = false

    func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task { await perform(action) }
    }

    @discardableResult
    func perform(_ action: @MainActor () async throws -> Void) async -> Bool {
        isBusy = true
        defer { isBusy = false }
        do {
            try await action()
            return true
        } catch is CancellationError {
            return false
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

extension View {
    func errorAlert(_ runner: ActionRunner) -> some View {
        alert("Something went wrong", isPresented: Binding { runner.error != nil } set: { if !$0 { runner.error = nil } }) {
            Button("OK") {}
        } message: {
            Text(runner.error ?? "")
        }
    }
}

struct StatusDot: View {
    let status: MacSession.Status

    var body: some View {
        Circle().fill(color).frame(width: 9, height: 9).accessibilityLabel(status.label)
    }

    private var color: Color {
        switch status {
        case .online: Theme.success
        case .connecting: Theme.warning
        case .offline, .unpaired: Theme.danger
        }
    }
}

extension MacSession.Status {
    var label: LocalizedStringResource {
        switch self {
        case .online: "Connected"
        case .connecting: "Connecting…"
        case .offline: "Not reachable"
        case .unpaired: "Not paired"
        }
    }
}

/// Explains a missing connection and offers the way out of it.
struct ConnectionNotice: View {
    @Environment(MacSession.self) private var session
    @Environment(AppModel.self) private var app
    @State private var isPairing = false

    var body: some View {
        switch session.status {
        case .online: EmptyView()
        case .connecting:
            HStack(spacing: 10) {
                ProgressView()
                Text("Connecting to \(session.name)…").foregroundStyle(.secondary)
            }
            .font(.subheadline)
        case .offline(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label("\(session.name) is not reachable", systemImage: "wifi.exclamationmark").font(.subheadline.weight(.semibold))
                Text(message).font(.footnote).foregroundStyle(.secondary)
                Button("Try Again") { session.reconnect() }.buttonStyle(.dsh).controlSize(.small)
            }
        case .unpaired(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label("Pair this device again", systemImage: "lock.trianglebadge.exclamationmark").font(.subheadline.weight(.semibold))
                Text(message).font(.footnote).foregroundStyle(.secondary)
                Button("Pair") { isPairing = true }.buttonStyle(.dsh).controlSize(.small)
            }
            .sheet(isPresented: $isPairing) { AddMacView() }
        }
    }
}

/// Switches between paired Macs.
struct MacMenu: View {
    @Environment(AppModel.self) private var app
    @Environment(MacSession.self) private var current
    @State private var isAdding = false

    var body: some View {
        Menu {
            Section("Macs") {
                ForEach(app.sessions) { session in
                    Button { app.selectedID = session.id } label: {
                        Label { Text(session.name) } icon: { Image(systemName: session.id == current.id ? "checkmark" : "desktopcomputer") }
                        Text(session.requests.isEmpty ? String(localized: session.status.label) : String(localized: "\(session.requests.count) waiting for you"))
                    }
                }
            }
            Button("Add a Mac", systemImage: "plus") { isAdding = true }
        } label: {
            Label {
                Text("Switch Mac")
            } icon: {
                if current.isOnline {
                    // The bar draws an image at its own size, whatever frame it has.
                    Image(decorative: "NarwhalBar")
                } else {
                    Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
                }
            }
        }
        .sheet(isPresented: $isAdding) { AddMacView() }
    }
}

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "square.on.square")
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

/// The narwhal from the app icon. It sits where DSH shows its whale (the welcome page, the top
/// of the sidebar, the new chat title, and the working line) and takes the text color as DSH's does.
/// Decoration only, so VoiceOver skips it.
struct Narwhal: View {
    @ScaledMetric private var width: CGFloat

    init(width: CGFloat, relativeTo style: Font.TextStyle = .body) {
        _width = ScaledMetric(wrappedValue: width, relativeTo: style)
    }

    var body: some View {
        Image(decorative: "Narwhal").resizable().scaledToFit().frame(width: width)
    }
}

/// A screen that loads something once, and again when `id` changes.
struct LoadingView<Value, ID: Equatable, Content: View>: View {
    let id: ID
    /// Part of a list, whose rows bring their own background.
    var isInList = false
    let load: @MainActor () async throws -> Value
    @ViewBuilder let content: (Value) -> Content
    @State private var value: Value?
    @State private var error: String?
    @State private var attempt = 0

    private struct Key: Equatable { let id: ID; let attempt: Int }

    var body: some View {
        Group {
            if let value {
                content(value)
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "exclamationmark.triangle")
                } description: { Text(error) } actions: {
                    Button("Try Again") { self.error = nil; attempt += 1 }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(isInList ? .clear : Theme.canvas, ignoresSafeAreaEdges: .all)
        .task(id: Key(id: id, attempt: attempt)) {
            do { value = try await load(); error = nil } catch is CancellationError {} catch {
                if !Task.isCancelled, value == nil { self.error = error.localizedDescription }
            }
        }
    }
}
