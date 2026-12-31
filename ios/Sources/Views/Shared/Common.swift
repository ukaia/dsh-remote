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
                Button("Pair Again") { isPairing = true }.buttonStyle(.dsh).controlSize(.small)
            }
            .sheet(isPresented: $isPairing) { AddMacView(again: session) }
        }
    }
}

/// How long ago, as short as it can be: "5m", "3h", "2d", then "Mar 24". The same everywhere.
struct ShortTime: View {
    let date: Date

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(Self.text(for: date, now: context.date)).font(.footnote).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
        }
        .accessibilityLabel(Text(date, format: .relative(presentation: .named)))
    }

    static func text(for date: Date, now: Date = .now) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        let unit: Duration.UnitsFormatStyle.Unit
        switch seconds {
        case ..<60: return String(localized: "now")
        case ..<3600: unit = .minutes
        case ..<86_400: unit = .hours
        case ..<604_800: unit = .days
        default:
            let isThisYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
            return date.formatted(isThisYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).year())
        }
        return Duration.seconds(seconds).formatted(.units(allowed: [unit], width: .narrow, maximumUnitCount: 1, fractionalPart: .hide(rounded: .down)))
    }
}

/// How a piece of work stands. DSH reports no percentage, so the ring shows a state.
struct StateRing: View {
    enum State { case waiting, working, blocked, done, failed }
    let state: State
    @ScaledMetric(relativeTo: .body) private var size = 16
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch state {
            case .waiting: Circle().strokeBorder(.tertiary, lineWidth: 1.75)
            case .working:
                if reduceMotion { arc } else {
                    arc.phaseAnimator([0.0, 360.0]) { ring, angle in ring.rotationEffect(.degrees(angle)) } animation: { $0 == 0 ? nil : .linear(duration: 1.1) }
                }
            case .blocked: symbol("minus.circle").foregroundStyle(.secondary)
            case .done: symbol("checkmark.circle").foregroundStyle(.secondary)
            case .failed: symbol("exclamationmark.circle").foregroundStyle(Theme.danger)
            }
        }
        .frame(width: size, height: size)
    }

    private var arc: some View { Circle().inset(by: 1).trim(from: 0, to: 0.78).stroke(Theme.secondaryLabel, style: .init(lineWidth: 1.75, lineCap: .round)) }
    private func symbol(_ name: String) -> some View { Image(systemName: name).resizable().scaledToFit() }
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
