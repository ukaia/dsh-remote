import SwiftUI
import UIKit

@MainActor @Observable
final class TerminalModel {
    /// Keystrokes for one attachment. DSH numbers them from 1 on each attach,
    /// so the count belongs to the attachment and never outlives it.
    @MainActor private final class Input {
        private var sequence = 0
        private let outbox: AsyncStream<JSON>.Continuation
        private let sender: Task<Void, Never>

        init(connection: BridgeConnection, stream: BridgeStream) {
            let (messages, outbox) = AsyncStream<JSON>.makeStream()
            self.outbox = outbox
            sender = Task { for await message in messages { await connection.send(message, to: stream) } }
        }

        func send(_ type: String, _ fields: [String: JSON]) {
            sequence += 1
            outbox.yield(.object(fields.merging(["type": JSON(type), "sequence": JSON(sequence)]) { $1 }))
        }

        func finish() { sender.cancel() }
    }

    private(set) var buffer = TerminalBuffer(columns: 80, rows: 24)
    private(set) var isRunning = false
    private(set) var error: String?
    private(set) var directory = ""
    private(set) var terminals: [Terminal] = []
    /// The shell on screen.
    private(set) var current: String?

    struct Terminal: Identifiable, Hashable { var id: String; var title: String }

    @ObservationIgnored private let session: MacSession
    @ObservationIgnored private let chatID: String
    @ObservationIgnored private var input: Input?
    /// The latest size of the view, which can change while a shell is starting.
    @ObservationIgnored private var size = (columns: 80, rows: 24)

    init(session: MacSession, chatID: String) {
        self.session = session
        self.chatID = chatID
    }

    /// Attaches to the chat's terminal, starting one when there is none.
    func run(columns: Int, rows: Int, wanted: String? = nil, startsNew: Bool = false) async {
        guard let connection = session.connection else { error = String(localized: "Your computer is not connected."); return }
        size = (columns, rows)
        do {
            error = nil
            let reply = try await session.call("terminal/list", ["sessionId": JSON(chatID)])
            let list = reply.array.isEmpty ? reply.terminals.array : reply.array
            let running = list.filter { $0.state.string == "running" && $0.origin.string != "agent" }
            var id = startsNew ? nil : running.first { $0.id.string == wanted }?.id.string ?? running.first?.id.string
            terminals = running.enumerated().compactMap { index, item in item.id.string.map { Terminal(id: $0, title: item.title.string ?? String(localized: "Terminal \(index + 1)")) } }
            if id == nil {
                let created = UUID().uuidString.lowercased()
                try await session.call("terminal/create", ["agentId": JSON(chatID), "request": ["id": JSON(created), "cols": JSON(columns), "rows": JSON(rows)]])
                id = created
                terminals.append(Terminal(id: created, title: String(localized: "Terminal \(terminals.count + 1)")))
            }
            guard let id else { return }
            try Task.checkCancellation()
            current = id
            buffer = TerminalBuffer(columns: columns, rows: rows)
            let stream = try await connection.open("terminal/attach", ["agentId": JSON(chatID), "id": JSON(id)])
            try Task.checkCancellation()
            let input = Input(connection: connection, stream: stream)
            self.input = input
            defer {
                input.finish()
                if self.input === input { self.input = nil; isRunning = false }
            }
            resize(columns: size.columns, rows: size.rows)
            for try await frame in stream.items {
                switch frame.type.string {
                case "snapshot":
                    buffer.reset()
                    buffer.write(frame.screen.string ?? "")
                    update(frame.info)
                case "output": buffer.write(frame.data.string ?? "")
                case "state": update(frame.info)
                default: break
                }
            }
        } catch is CancellationError {} catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func update(_ info: JSON) {
        isRunning = info.state.string == "running"
        directory = info.cwd.string ?? directory
    }

    /// Ends the shell on screen and everything running in it.
    func close() async throws {
        guard let current else { return }
        try await session.call("terminal/close", ["agentId": JSON(chatID), "id": JSON(current)])
    }

    func type(_ text: String) { input?.send("write", ["data": JSON(text)]) }

    func resize(columns: Int, rows: Int) {
        size = (columns, rows)
        guard let input else { return }
        buffer.resize(columns: columns, rows: rows)
        input.send("resize", ["cols": JSON(columns), "rows": JSON(rows)])
    }
}

struct TerminalScreen: View {
    let chatID: String
    @Environment(MacSession.self) private var session
    @State private var terminal: TerminalModel?
    @State private var line = ""
    @State private var size = CGSize.zero
    @State private var attempt = 0
    @State private var wanted: String?
    @State private var startsNew = false
    @State private var isClosing = false
    @State private var runner = ActionRunner()
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .caption) private var fontSize = 12
    @FocusState private var isFocused: Bool

    private var grid: (columns: Int, rows: Int) {
        let font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let width = ("M" as NSString).size(withAttributes: [.font: font]).width
        return (min(max(Int((size.width - 20) / width), 20), 400), min(max(Int((size.height - 16) / font.lineHeight), 6), 150))
    }

    private struct Key: Equatable { var attempt: Int; var isReady: Bool; var connection: ObjectIdentifier? }

    var body: some View {
        Group {
            if let error = terminal?.error {
                ContentUnavailableView {
                    Label("Terminal not available", systemImage: "terminal")
                } description: { Text(error) } actions: { Button("Try Again") { attempt += 1 } }
            } else {
                TerminalGrid(buffer: terminal?.buffer, fontSize: fontSize).onTapGesture { isFocused = true }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .environment(\.colorScheme, .dark)
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                TerminalKeys { terminal?.type($0) }
                HStack {
                    TextField("Command", text: $line)
                        .font(.body.monospaced()).focused($isFocused).submitLabel(.return)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit(send)
                    Button("Run", systemImage: "return", action: send).labelStyle(.iconOnly)
                }
                .padding(12).glassEffect(.regular, in: .capsule)
            }
            .padding(10).disabled(terminal?.isRunning != true)
        }
        .navigationTitle("Terminal").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Terminals", systemImage: "ellipsis") {
                    Picker("Terminals", selection: Binding { terminal?.current } set: { wanted = $0; attempt += 1 }) {
                        ForEach(terminal?.terminals ?? []) { Text($0.title).tag(Optional($0.id)) }
                    }
                    Button("New Terminal", systemImage: "plus") { startsNew = true; attempt += 1 }
                    Button("End Terminal", systemImage: "xmark", role: .destructive) { isClosing = true }.disabled(terminal?.isRunning != true)
                }
            }
        }
        .confirmationDialog("End this terminal?", isPresented: $isClosing, titleVisibility: .visible) {
            Button("End Terminal", role: .destructive) { runner.run { try await terminal?.close(); dismiss() } }
        } message: { Text("Anything running in it stops.") }
        .errorAlert(runner)
        .task(id: Key(attempt: attempt, isReady: size != .zero, connection: session.connection.map(ObjectIdentifier.init))) {
            guard size != .zero else { return }
            let model = terminal ?? TerminalModel(session: session, chatID: chatID)
            terminal = model
            let isNew = startsNew
            startsNew = false
            await model.run(columns: grid.columns, rows: grid.rows, wanted: wanted, startsNew: isNew)
        }
        .task(id: [grid.columns, grid.rows]) {
            // Wait for the keyboard or a fold to settle before telling the shell.
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { terminal?.resize(columns: grid.columns, rows: grid.rows) }
        }
    }

    private func send() {
        terminal?.type(line + "\r")
        line = ""
        isFocused = true
    }
}

private struct TerminalKeys: View {
    let type: (String) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack {
                key("⌃C", "\u{03}", "Control C")
                key("Tab", "\t", "Tab")
                key("Esc", "\u{1B}", "Escape")
                key("↑", "\u{1B}[A", "Up")
                key("↓", "\u{1B}[B", "Down")
                key("←", "\u{1B}[D", "Left")
                key("→", "\u{1B}[C", "Right")
                key("⌃D", "\u{04}", "Control D")
                key("⌃Z", "\u{1A}", "Control Z")
                key("⌃L", "\u{0C}", "Control L")
            }
        }
        .scrollIndicators(.hidden).buttonStyle(.bordered).buttonBorderShape(.capsule).font(.footnote.monospaced())
    }

    private func key(_ title: String, _ code: String, _ label: LocalizedStringKey) -> some View {
        Button { type(code) } label: { Text(title) }.accessibilityLabel(label)
    }
}

private struct TerminalGrid: View {
    let buffer: TerminalBuffer?
    let fontSize: CGFloat

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let buffer {
                    let cursorLine = buffer.lines.count - buffer.rows + buffer.cursor.row
                    ForEach(buffer.lines) { line in
                        TerminalLineView(cells: line.cells, cursor: line.id == buffer.lines[cursorLine].id ? buffer.cursor.column : nil)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .defaultScrollAnchor(.bottom)
        .font(.system(size: fontSize, design: .monospaced))
    }
}

private struct TerminalLineView: View, Equatable {
    let cells: [TerminalBuffer.Cell]
    let cursor: Int?

    var body: some View { Text(text).lineLimit(1).fixedSize() }

    private var text: AttributedString {
        var result = AttributedString()
        let last = max(cells.lastIndex { $0.character != " " || $0.isInverse } ?? 0, cursor ?? 0)
        var index = 0
        while index <= last {
            let cell = cells[index]
            let isCursor = index == cursor
            var run = String(cell.character)
            index += 1
            while !isCursor, index <= last, index != cursor, cells[index].color == cell.color, cells[index].isBold == cell.isBold, cells[index].isInverse == cell.isInverse {
                run.append(cells[index].character)
                index += 1
            }
            var piece = AttributedString(run)
            let color = Self.palette[Int(min(cell.color, 16))]
            let inverse = cell.isInverse != isCursor
            piece.foregroundColor = inverse ? .black : color
            if inverse { piece.backgroundColor = color }
            if cell.isBold { piece.inlinePresentationIntent = .stronglyEmphasized }
            result += piece
        }
        return result
    }

    private static let palette: [Color] = [
        .init(white: 0.92), .init(white: 0.35), .red, .green, .yellow, .blue, .purple, .cyan, .init(white: 0.8),
        .init(white: 0.5), .pink, .mint, .orange, .teal, .indigo, .cyan, .white,
    ]
}
