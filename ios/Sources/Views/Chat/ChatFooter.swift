import PhotosUI
import SwiftUI
import UIKit

/// Everything above the keyboard: requests, queued messages, and the composer.
struct ChatFooter: View {
    let chat: ChatModel
    let runner: ActionRunner
    @Environment(MacSession.self) private var session
    /// Here and not in the queue, which goes away when its last message starts.
    @State private var editing: QueuedPrompt?

    var body: some View {
        VStack(spacing: 10) {
            if let id = chat.chatID, let request = session.requests(for: id).first {
                RequestCard(request: request, chat: chat).id(request.id)
            }
            if let queue = chat.summary?.queue, !queue.isEmpty { QueueView(queue: queue, chat: chat, runner: runner) { editing = $0 } }
            if chat.draft.hasPrefix("/") { CommandSuggestions(chat: chat) }
            Composer(chat: chat, runner: runner)
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
        .frame(maxWidth: 804).frame(maxWidth: .infinity)
        .contentColors()
        .sheet(item: $editing) { prompt in
            QueuedMessageEditor(prompt: prompt) { text in runner.run { try await chat.edit(prompt, to: text) } }
        }
    }
}

/// A sheet and not an alert, whose text field joins the lines of a message into one.
private struct QueuedMessageEditor: View {
    let prompt: QueuedPrompt
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var isFocused: Bool

    init(prompt: QueuedPrompt, save: @escaping (String) -> Void) {
        self.prompt = prompt
        self.save = save
        _text = State(initialValue: prompt.text)
    }

    var body: some View {
        NavigationStack {
            TextEditor(text: $text).focused($isFocused)
                .scrollContentBackground(.hidden).padding(.horizontal, 12)
                .background(Theme.canvas, ignoresSafeAreaEdges: .all)
                .navigationTitle("Edit Message").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", systemImage: "checkmark") { save(text); dismiss() }.disabled(text.allSatisfy(\.isWhitespace) || text == prompt.text)
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(text != prompt.text)
        .onAppear { isFocused = true }
    }
}

private struct Composer: View {
    @Bindable var chat: ChatModel
    let runner: ActionRunner
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @FocusState private var isFocused: Bool
    @State private var photos: [PhotosPickerItem] = []
    @State private var isPickingPhotos = false
    @State private var isChoosingModel = false

    /// One slim row at rest. The model and permission rows open with the keyboard, and when the last turn failed and may need another model.
    private var isOpen: Bool {
        if isFocused || !chat.draft.isEmpty || !chat.attachments.isEmpty { return true }
        if !chat.isRunning, case .notice(.error, _, _)? = chat.items.last?.content { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !chat.attachments.isEmpty { AttachmentStrip(chat: chat).padding(6) }
            HStack(spacing: 8) {
                if !isOpen { addMenu }
                TextField("Message", text: $chat.draft, prompt: Text(chat.isRunning ? "Add to the queue…" : "Ask DSH…"), axis: .vertical)
                    .lineLimit(1...8).focused($isFocused).padding(.horizontal, isOpen ? 8 : 4).padding(.top, isOpen ? 6 : 0)
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        send()
                        return .handled
                    }
                if !isOpen { SendButton(chat: chat, runner: runner, send: send) }
            }
            if isOpen {
                HStack(spacing: 4) {
                    addMenu
                    Button { isChoosingModel = true } label: {
                        Text(modelTitle).lineLimit(1).padding(.horizontal, 10).frame(height: 36).contentShape(.capsule)
                    }
                    .accessibilityLabel("Model: \(modelTitle)")
                    PermissionMenu(chat: chat, runner: runner)
                    Spacer(minLength: 0)
                    SendButton(chat: chat, runner: runner, send: send)
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .padding(8)
        .contentShape(.rect).onTapGesture { isFocused = true }
        .floatingCard(cornerRadius: 26)
        .animation(.snappy(duration: 0.2), value: isOpen)
        .photosPicker(isPresented: $isPickingPhotos, selection: $photos, maxSelectionCount: 6, matching: .images)
        .onChange(of: photos) { _, picked in
            guard !picked.isEmpty else { return }
            photos = []
            runner.run {
                for item in picked { if let data = try await item.loadTransferable(type: Data.self) { try await add(data) } }
            }
        }
        .sheet(isPresented: $isChoosingModel) { ModelPicker(chat: chat, runner: runner) }
        .disabled(!session.isOnline)
        .onAppear { if chat.chatID == nil, !router.isHome { isFocused = true } }
    }

    private var addMenu: some View {
        Menu {
            Button("Photos", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
            Button("Paste Image", systemImage: "doc.on.clipboard") { pasteImage() }
            Button("Commands", systemImage: "slash.circle") { chat.draft = "/"; isFocused = true }
            if let id = chat.chatID { SkillMenu(chatID: id, chat: chat) }
        } label: {
            Label("Add", systemImage: "plus").labelStyle(.iconOnly).font(.body).foregroundStyle(Theme.label).frame(width: 36, height: 36).background(Theme.inset, in: .circle)
        }
        .menuIconColors()
    }

    private var modelTitle: String {
        guard let model = chat.model else { return String(localized: "Choose model") }
        guard let effort = model.effort else { return session.modelName(model) }
        return "\(session.modelName(model)) · \(effort.localizedCapitalized)"
    }

    private func send() {
        isFocused = false
        runner.run { try await chat.send() }
    }

    private func pasteImage() {
        guard let data = UIPasteboard.general.image?.pngData() else {
            runner.error = String(localized: "There is no image on the clipboard.")
            return
        }
        runner.run { try await add(data) }
    }

    private func add(_ data: Data) async throws {
        guard let small = await ImageShrinker.shrink(data) else { throw BridgeError.failed("That image could not be read.") }
        chat.attachments.append(PromptAttachment(name: "photo-\(chat.attachments.count + 1).jpg", mediaType: "image/jpeg", data: small))
    }
}

enum ImageShrinker {
    /// Photos go over the network and into the model; 2048 px keeps text legible.
    @concurrent static func shrink(_ data: Data) async -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2048,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image).jpegData(compressionQuality: 0.85)
    }
}

private struct SendButton: View {
    let chat: ChatModel
    let runner: ActionRunner
    let send: () -> Void

    var body: some View {
        if chat.isRunning, isEmpty {
            Button { runner.run { try await chat.stop() } } label: { icon("stop.fill", label: "Stop") }
        } else if chat.isRunning {
            Menu {
                Button("Send Now, Into This Turn", systemImage: "arrow.turn.down.right") { runner.run { try await chat.send(steer: true) } }
                Button("Queue for Next Turn", systemImage: "text.append", action: send)
                Button("Stop DSH", systemImage: "stop", role: .destructive) { runner.run { try await chat.stop() } }
            } label: { icon("arrow.up", label: "Send") } primaryAction: { send() }
                .menuIconColors()
        } else {
            Button(action: send) { icon("arrow.up", label: "Send") }.disabled(isEmpty || chat.isSending).opacity(isEmpty ? 0.3 : 1)
        }
    }

    private var isEmpty: Bool { chat.attachments.isEmpty && chat.draft.allSatisfy(\.isWhitespace) }

    private func icon(_ name: String, label: LocalizedStringKey) -> some View {
        Image(systemName: name).font(.body.bold()).foregroundStyle(Theme.onFill).frame(width: 36, height: 36).background(Theme.label, in: .circle).accessibilityLabel(label)
    }
}

private struct PermissionMenu: View {
    let chat: ChatModel
    let runner: ActionRunner
    @Environment(MacSession.self) private var session

    var body: some View {
        if let current = chat.permission {
            Menu {
                Picker("Permissions", selection: Binding { current } set: { value in runner.run { try await chat.choose(permission: value) } }) {
                    ForEach(session.permissionOptions) { Text($0.name).tag($0.id) }
                }
            } label: {
                label(session.permissionOptions.first { $0.id == current }?.name ?? current,
                      systemImage: current == "danger-full-access" ? "exclamationmark.shield" : "checkmark.shield")
            }
            .foregroundStyle(current == "danger-full-access" ? AnyShapeStyle(Theme.warning) : AnyShapeStyle(.secondary))
        } else if session.permissionOptions.isEmpty {
            switch session.permissionCatalogState {
            case .loading:
                label(String(localized: "Loading permissions…"), systemImage: "checkmark.shield")
                    .foregroundStyle(.secondary)
            case .failed:
                Menu {
                    Button("Try Again", systemImage: "arrow.clockwise") { session.retryPermissions() }
                } label: {
                    label(String(localized: "Permissions unavailable"), systemImage: "exclamationmark.shield")
                }
                .foregroundStyle(Theme.warning)
            case .loaded:
                EmptyView()
            }
        }
    }

    private func label(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.titleAndIcon).lineLimit(1).padding(.horizontal, 8).frame(height: 36).contentShape(.capsule)
    }
}

private struct AttachmentStrip: View {
    let chat: ChatModel

    var body: some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(chat.attachments) { item in
                    if let image = UIImage(data: item.data) {
                        Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 64).clipShape(.rect(cornerRadius: Theme.Radius.medium))
                            .overlay(alignment: .topTrailing) {
                                Button("Remove", systemImage: "xmark.circle.fill") { chat.attachments.removeAll { $0.id == item.id } }
                                    .labelStyle(.iconOnly).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6)).padding(3)
                            }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

private struct SkillMenu: View {
    let chatID: String
    let chat: ChatModel
    @Environment(MacSession.self) private var session
    @State private var skills: [String] = []

    var body: some View {
        Menu("Skills", systemImage: "wand.and.stars") {
            ForEach(skills, id: \.self) { name in Button(name) { chat.draft = "Use the \(name) skill. " + chat.draft } }
        }
        .task {
            let list = try? await session.call("skills/list", ["request": ["sessionId": JSON(chatID)]])
            skills = list?.skills.array.compactMap(\.name.string) ?? []
        }
    }
}

private struct CommandSuggestions: View {
    let chat: ChatModel

    var body: some View {
        if !matches.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(matches) { command in
                        Button { chat.draft = "/\(command.name) " } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("/\(command.name)").font(.subheadline.weight(.semibold).monospaced())
                                Text(command.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
            .floatingCard(cornerRadius: Theme.Radius.extraLarge)
        }
    }

    private var matches: [SlashCommand] {
        let word = chat.draft.dropFirst()
        guard !word.contains(" ") else { return [] }
        return chat.commands.filter { word.isEmpty || $0.name.hasPrefix(word.lowercased()) }
    }
}

private struct QueueView: View {
    let queue: [QueuedPrompt]
    let chat: ChatModel
    let runner: ActionRunner
    let edit: (QueuedPrompt) -> Void
    /// Three and a half rows, so it shows that there is more to scroll to.
    @ScaledMetric(relativeTo: .subheadline) private var scrollHeight = 140

    var body: some View {
        VStack(spacing: 0) {
            if queue.count > 3 { ScrollView { rows }.frame(height: scrollHeight) } else { rows }
            if isWaiting {
                Divider().padding(.horizontal, 14)
                Button { runner.run { try await chat.sendQueue() } } label: {
                    Label(queue.count == 1 ? "Send Queued Message" : "Send Queued Messages", systemImage: "arrow.up")
                        .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).padding(.horizontal, 14)
            }
        }
        .padding(.vertical, 4).floatingCard(cornerRadius: Theme.Radius.extraLarge)
    }

    /// Nothing runs that would get to these messages. One just sent is in the queue for a moment too.
    private var isWaiting: Bool { !chat.isRunning && !chat.isSending && chat.outgoing.isEmpty }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(queue) { prompt in
                HStack {
                    Image(systemName: prompt.isSteering ? "arrow.turn.down.right" : "text.append").foregroundStyle(.secondary)
                    Text(prompt.label).lineLimit(1)
                    if prompt.attachmentCount > 0, !prompt.text.isEmpty {
                        Image(systemName: "paperclip").foregroundStyle(.secondary).accessibilityLabel(prompt.attachmentLabel)
                    }
                    Spacer()
                    Menu { actions(prompt) } label: {
                        Label("Queued Message", systemImage: "ellipsis").foregroundStyle(Theme.label)
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }
                    .menuIconColors()
                }
                .font(.subheadline).padding(.horizontal, 14).padding(.vertical, 4).contentShape(.rect)
                .contextMenu { Group { actions(prompt) }.menuIconColors() } preview: { QueuedMessagePreview(prompt: prompt) }
            }
        }
    }

    @ViewBuilder private func actions(_ prompt: QueuedPrompt) -> some View {
        if !prompt.isSteering, chat.isRunning { Button("Send Now", systemImage: "arrow.turn.down.right") { update(prompt, ["kind": "steer"]) } }
        if prompt.isTextOnly { Button("Edit", systemImage: "pencil") { edit(prompt) } }
        Button("Remove", systemImage: "trash", role: .destructive) { update(prompt, ["kind": "remove"]) }
    }

    private func update(_ prompt: QueuedPrompt, _ action: JSON) { runner.run { try await chat.updateQueue(prompt, action: action) } }
}

/// A queued message in full, which its row cuts to one line.
private struct QueuedMessagePreview: View {
    let prompt: QueuedPrompt

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !prompt.text.isEmpty { Text(prompt.text).foregroundStyle(Theme.label) }
            if prompt.attachmentCount > 0 { Label(prompt.attachmentLabel, systemImage: "paperclip").font(.footnote).foregroundStyle(Theme.secondaryLabel) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 300, alignment: .leading).background(Theme.raised)
    }
}

private struct ModelPicker: View {
    let chat: ChatModel
    let runner: ActionRunner
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                if let current, !current.efforts.isEmpty {
                    Section("Reasoning effort") {
                        Picker("Effort", selection: Binding { chat.model?.effort ?? current.defaultEffort ?? "" } set: { setEffort($0) }) {
                            ForEach(current.efforts) { Text($0.name).tag($0.id) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                ForEach(session.modelGroups) { group in
                    let models = group.models.filter { query.isEmpty || $0.name.localizedStandardContains(query) || $0.id.localizedStandardContains(query) }
                    if !models.isEmpty {
                        Section(group.name) {
                            ForEach(models) { model in
                                Button { choose(ModelChoice(provider: group.id, model: model.id)) } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(model.name).foregroundStyle(.primary)
                                            if let detail = model.detail { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                                        }
                                        Spacer()
                                        if chat.model?.provider == group.id, chat.model?.model == model.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                    }
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .listCanvas()
            .overlay {
                if session.modelGroups.isEmpty {
                    switch session.modelCatalogState {
                    case .loading: ProgressView()
                    case .failed:
                        ContentUnavailableView {
                            Label("Couldn't load models", systemImage: "exclamationmark.triangle")
                        } actions: {
                            Button("Try Again") { session.retryModels() }
                        }
                    case .loaded: ContentUnavailableView("No models", systemImage: "cpu", description: Text("Add a provider key in Settings."))
                    }
                }
            }
            .searchable(text: $query, prompt: "Search models")
            .navigationTitle("Model").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private var current: ModelGroup.Model? {
        session.modelGroups.first { $0.id == chat.model?.provider }?.models.first { $0.id == chat.model?.model }
    }

    private func choose(_ model: ModelChoice) { runner.run { try await chat.choose(model: model) } }

    private func setEffort(_ effort: String) {
        guard var model = chat.model else { return }
        model.effort = effort
        choose(model)
    }
}
