import SwiftUI
import UIKit

struct ChatItemView: View {
    let item: ChatItem
    let chat: ChatModel
    let runner: ActionRunner
    var endsTurn = false

    var body: some View {
        switch item.content {
        case .prompt(let text, let images, let files): PromptBubble(text: text, images: images, files: files, chat: chat)
        case .answer(let blocks, let source): AnswerView(blocks: blocks, source: source, seq: item.seq, chat: chat, runner: runner, showsActions: endsTurn)
        case .activity(let steps): ActivityView(steps: steps, chat: chat)
        case .changes(let changes): ChangesCard(changes: changes, chat: chat)
        case .notice(let kind, let text, let details): NoticeView(kind: kind, text: text, details: details, chat: chat, runner: runner)
        }
    }
}

private struct PromptBubble: View {
    let text: String
    let images: [ChatImage]
    let files: [String]
    let chat: ChatModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(images) { RemoteImage(image: $0, chat: chat).frame(maxWidth: 240, maxHeight: 240) }
            ForEach(files, id: \.self) { Label($0, systemImage: "paperclip").font(.footnote).foregroundStyle(.secondary) }
            if !text.isEmpty {
                Text(text).lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Theme.bubble, in: .rect(cornerRadius: Theme.Radius.extraLarge))
                    .contextMenu { CopyButton(text: text).menuIconColors() }
            }
        }
        .padding(.leading, 40).frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct AnswerView: View {
    let blocks: [MarkdownBlock]
    let source: String
    let seq: Int?
    let chat: ChatModel
    let runner: ActionRunner
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router

    let showsActions: Bool
    @State private var isAskingToBranch = false
    @State private var isBranching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MarkdownView(blocks: blocks)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contextMenu { Group { CopyButton(text: source); ShareLink(item: source); branchButton(action: branch) }.menuIconColors() }
            if showsActions {
                HStack(spacing: 0) {
                    Group {
                        CopyButton(text: source)
                        ShareLink(item: source)
                        // Only a symbol here, and it leaves this chat, so it asks first.
                        branchButton { isAskingToBranch = true }
                            .confirmationDialog("Continue in a new chat?", isPresented: $isAskingToBranch, titleVisibility: .visible) {
                                Button("Continue in a New Chat", action: branch)
                            } message: { Text("The new chat starts as a copy of this one, up to this response. This chat stays as it is.") }
                    }
                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).font(.footnote).foregroundStyle(.secondary).padding(.leading, -14).padding(.vertical, -4)
            }
        }
    }

    @ViewBuilder private func branchButton(action: @escaping () -> Void) -> some View {
        if seq != nil, chat.chatID != nil {
            Button("Continue in a New Chat", systemImage: "arrow.triangle.branch", action: action).disabled(isBranching)
        }
    }

    private func branch() {
        guard let seq, let id = chat.chatID, !isBranching else { return }
        isBranching = true
        runner.run {
            defer { isBranching = false }
            router.open(.chat(try await session.fork(id, at: seq)))
        }
    }
}

struct MarkdownView: View {
    let blocks: [MarkdownBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(blocks) { MarkdownBlockView(content: $0.content) }
        }
    }
}

private struct MarkdownBlockView: View {
    let content: MarkdownBlock.Content

    var body: some View {
        switch content {
        case .paragraph(let text): Text(text).textSelection(.enabled).lineSpacing(5)
        case .heading(let level, let text):
            Text(text).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline).padding(.top, 8).accessibilityAddTraits(.isHeader)
        case .code(let language, let text): CodeBlock(language: language, text: text)
        case .list(let items):
            VStack(alignment: .leading, spacing: 10) {
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let checked = item.isChecked {
                            Image(systemName: checked ? "checkmark.square" : "square").foregroundStyle(.secondary).accessibilityLabel(checked ? "Done" : "Not done")
                        } else {
                            Text(item.marker).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Text(item.text).textSelection(.enabled).lineSpacing(5)
                    }
                    .padding(.leading, CGFloat(item.depth) * 16)
                }
            }
        case .quote(let text):
            Text(text).foregroundStyle(.secondary).padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(.quaternary).frame(width: 3) }
        case .table(let header, let rows): MarkdownTable(header: header, rows: rows)
        case .rule: Divider()
        }
    }
}

private struct MarkdownTable: View {
    let header: [AttributedString]
    let rows: [[AttributedString]]

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
                GridRow { ForEach(header.indices, id: \.self) { Text(header[$0]).font(.subheadline.weight(.medium)) } }
                ForEach(rows.indices, id: \.self) { row in
                    Divider()
                    GridRow { ForEach(rows[row].indices, id: \.self) { Text(rows[row][$0]).font(.subheadline).frame(maxWidth: 280, alignment: .leading) } }
                }
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
    }
}

struct CodeBlock: View {
    let language: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? String(localized: "Text") : language).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: text).labelStyle(.iconOnly).font(.caption).buttonStyle(.borderless)
            }
            .padding(.horizontal, 12).padding(.top, 8)
            ScrollView(.horizontal) {
                Text(text).font(.footnote.monospaced()).textSelection(.enabled).fixedSize(horizontal: true, vertical: true).padding(12)
            }
            .scrollIndicators(.hidden)
        }
        .background(Theme.code, in: .rect(cornerRadius: Theme.Radius.medium))
    }
}

/// Reasoning and tool calls between two answers, folded into one line.
private struct ActivityView: View {
    let steps: [ToolStep]
    let chat: ChatModel
    @State private var isExpanded = false
    @State private var selected: ToolStep.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if steps.count == 1, let step = steps.first {
                StepRow(step: step) { selected = step.id }
            } else {
                Button { withAnimation(.snappy) { isExpanded.toggle() } } label: {
                    HStack(spacing: 8) {
                        StepIcon(step: current)
                        Text(isRunning ? "\(current.title) · \(current.summary)" : heading).lineLimit(1)
                        Image(systemName: "chevron.right").font(.caption2.bold()).rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                    .font(.subheadline).foregroundStyle(.secondary).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(isExpanded ? "Hides the steps" : "Shows the steps")
                if isExpanded {
                    VStack(alignment: .leading, spacing: 10) { ForEach(steps) { step in StepRow(step: step) { selected = step.id } } }
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 1) }
                }
            }
            let images = steps.flatMap(\.images)
            if !images.isEmpty {
                ScrollView(.horizontal) { HStack { ForEach(images) { RemoteImage(image: $0, chat: chat).frame(height: 160) } } }.scrollIndicators(.hidden)
            }
        }
        .sheet(item: Binding { selected.flatMap { id in steps.first { $0.id == id } } } set: { selected = $0?.id }) { StepDetail(step: $0) }
    }

    private var isRunning: Bool { steps.contains { $0.state == .running } }
    private var current: ToolStep { steps.last { $0.state == .running } ?? steps[steps.count - 1] }

    private var heading: String {
        let failed = steps.count { $0.state == .failed }
        let base = String(localized: "\(steps.count) steps")
        return failed == 0 ? base : base + String(localized: ", \(failed) failed")
    }
}

private struct StepIcon: View {
    let step: ToolStep

    var body: some View {
        Group {
            switch step.state {
            case .running: ProgressView().controlSize(.mini)
            case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning)
            case .done: Image(systemName: step.symbol)
            }
        }
        .frame(minWidth: 18)
    }
}

private struct StepRow: View {
    let step: ToolStep
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                StepIcon(step: step)
                Text(step.title).fontWeight(.medium)
                Text(step.summary).lineLimit(1).truncationMode(.middle)
            }
            .font(.subheadline).foregroundStyle(.secondary).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct StepDetail: View {
    let step: ToolStep
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if step.kind == .thought {
                        Text(step.input).textSelection(.enabled)
                    } else {
                        if !step.input.isEmpty { StepText(title: "Input", text: step.input) }
                        if !step.output.isEmpty { StepText(title: "Output", text: step.output) }
                        if step.state == .running { Label("Still running", systemImage: "clock").foregroundStyle(.secondary) }
                    }
                }
                .padding().frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(step.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct StepText: View {
    let title: LocalizedStringKey
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                CopyButton(text: text).labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            Text(text).font(.footnote.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(Theme.code, in: .rect(cornerRadius: Theme.Radius.medium))
        }
    }
}

private struct NoticeView: View {
    let kind: ChatItem.Notice
    let text: String
    let details: String?
    let chat: ChatModel
    let runner: ActionRunner
    @State private var isShowingDetails = false

    var body: some View {
        switch kind {
        case .info: Text(text).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        case .error:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.danger).accessibilityLabel("Error")
                VStack(alignment: .leading, spacing: 12) {
                    Text(text).lineSpacing(3).textSelection(.enabled)
                    if isShowingDetails, let details { Text(details).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled) }
                    if !chat.isRunning || details != nil {
                        HStack(spacing: 16) {
                            if !chat.isRunning { Button("Try Again") { runner.run { try await chat.resume() } }.buttonStyle(.dsh).controlSize(.small) }
                            if details != nil {
                                Button(isShowingDetails ? "Hide Details" : "Details") { withAnimation(.snappy) { isShowingDetails.toggle() } }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).frame(minHeight: 34)
                            }
                        }
                    }
                }
            }
            .font(.subheadline)
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .flatCard(cornerRadius: Theme.Radius.large)
        }
    }
}

/// An image kept on the Mac, loaded when it scrolls into view. A tap opens it in Quick Look.
struct RemoteImage: View {
    let image: ChatImage
    let chat: ChatModel
    @State private var loaded: Loaded?
    @State private var failed = false
    private static let cache = NSCache<NSString, Loaded>()

    /// The picture to draw, and the original to open.
    private final class Loaded {
        let picture: UIImage
        let data: Data
        init(picture: UIImage, data: Data) { self.picture = picture; self.data = data }
    }

    var body: some View {
        Button { if let loaded { chat.openedImage = try? ImageFile.write(loaded.data, name: image.name) } } label: {
            RoundedRectangle(cornerRadius: Theme.Radius.medium).fill(Theme.inset)
                .aspectRatio(image.aspectRatio, contentMode: .fit)
                .overlay {
                    if let loaded { Image(uiImage: loaded.picture).resizable().scaledToFit() } else if failed { Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary) } else { ProgressView() }
                }
                .clipShape(.rect(cornerRadius: Theme.Radius.medium))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(loaded == nil)
        .accessibilityLabel(image.name ?? String(localized: "Image")).accessibilityHint("Opens the image full screen")
        .task(id: image.id) {
            if let cached = Self.cache.object(forKey: image.id as NSString) { loaded = cached; return }
            guard let data = try? await chat.image(image), let decoded = await UIImage(data: data)?.byPreparingForDisplay() else { failed = !Task.isCancelled; return }
            let result = Loaded(picture: decoded, data: data)
            Self.cache.setObject(result, forKey: image.id as NSString)
            loaded = result
        }
    }
}
