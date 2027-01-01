import SwiftUI

/// The files a turn changed, under its answer.
struct ChangesCard: View {
    let changes: ChangeSet
    let chat: ChatModel
    @State private var isShowingAll = false

    var body: some View {
        Button { isShowingAll = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("^[\(changes.total) file](inflect: true) changed", systemImage: "plusminus").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    LineCounts(added: changes.added, deleted: changes.deleted)
                }
                ForEach(changes.files.prefix(3)) { file in
                    HStack {
                        Text(file.name).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        LineCounts(added: file.added, deleted: file.deleted)
                    }
                    .font(.footnote)
                }
                if changes.total > 3 { Text("Show all").font(.footnote).foregroundStyle(.secondary) }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .flatCard()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $isShowingAll) {
            NavigationStack {
                ChangedFilesView(changes: changes, chatID: chat.chatID ?? "")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { isShowingAll = false } } }
            }
        }
    }
}

struct LineCounts: View {
    let added: Int
    let deleted: Int

    var body: some View {
        HStack(spacing: 6) {
            if added > 0 { Text("+\(added)").foregroundStyle(Theme.added) }
            if deleted > 0 { Text("−\(deleted)").foregroundStyle(Theme.deleted) }
        }
        .font(.footnote.monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(added) lines added, \(deleted) removed")
    }
}

struct ChangedFilesView: View {
    let changes: ChangeSet
    let chatID: String
    @Environment(MacSession.self) private var session

    var body: some View {
        List {
            Section {
                ForEach(changes.files) { file in
                    NavigationLink { DiffView(file: file, seq: changes.seq, chatID: chatID) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(RemotePath.lastComponent(of: file.name, platform: session.platform))
                                if file.name.contains("/") || file.name.contains("\\") { Text(file.name).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                            }
                            Spacer(minLength: 8)
                            LineCounts(added: file.added, deleted: file.deleted)
                        }
                    }
                }
            } footer: {
                if changes.total > changes.files.count { Text("\(changes.total - changes.files.count) more files are not listed.") }
            }
        }
        .listCanvas()
        .navigationTitle("Changes").navigationBarTitleDisplayMode(.inline)
    }
}

private struct DiffView: View {
    let file: ChangeSet.File
    let seq: Int
    let chatID: String
    @Environment(MacSession.self) private var session

    private struct Line: Identifiable {
        enum Kind { case gap, same, added, deleted }
        var id: Int
        var kind: Kind
        var number: Int?
        var text: String
    }

    private enum Diff { case lines([Line]), message(LocalizedStringKey) }

    var body: some View {
        LoadingView(id: file.id) { try await load() } content: { diff in
            switch diff {
            case .message(let text): ContentUnavailableView(text, systemImage: "doc")
            case .lines(let lines):
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) { ForEach(lines) { row($0) } }.padding(.vertical, 8)
                }
                .textSelection(.enabled)
            }
        }
        .navigationTitle(RemotePath.lastComponent(of: file.name, platform: session.platform)).navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ line: Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(line.number.map(String.init) ?? "").foregroundStyle(.tertiary).frame(width: 38, alignment: .trailing)
            Text(line.kind == .added ? "+" : line.kind == .deleted ? "−" : " ").foregroundStyle(line.kind == .added ? Theme.added : Theme.deleted)
            Text(line.text).foregroundStyle(line.kind == .gap ? .secondary : .primary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.caption.monospaced())
        .padding(.horizontal, 10).padding(.vertical, 2)
        .background(line.kind == .added ? Theme.addedFill : line.kind == .deleted ? Theme.deletedFill : .clear)
        .accessibilityElement(children: .combine)
    }

    private func load() async throws -> Diff {
        let result = try await session.call("bridge/diff", ["session": JSON(chatID), "seq": JSON(seq), "index": JSON(file.id)])
        switch result.kind.string {
        case "binary": return .message("This is not a text file")
        case "oversized": return .message("This file is too large to compare")
        default: break
        }
        var lines: [Line] = []
        for hunk in result.hunks.array {
            if !lines.isEmpty { lines.append(Line(id: lines.count, kind: .gap, text: "⋯")) }
            var old = hunk.oldStart.int ?? 1
            var new = hunk.newStart.int ?? 1
            for text in hunk.lines.array.compactMap(\.string) {
                let body = String(text.dropFirst())
                switch text.first {
                case "+": lines.append(Line(id: lines.count, kind: .added, number: new, text: body)); new += 1
                case "-": lines.append(Line(id: lines.count, kind: .deleted, number: old, text: body)); old += 1
                default: lines.append(Line(id: lines.count, kind: .same, number: new, text: body)); old += 1; new += 1
                }
            }
        }
        return lines.isEmpty ? .message("No lines changed") : .lines(lines)
    }
}
