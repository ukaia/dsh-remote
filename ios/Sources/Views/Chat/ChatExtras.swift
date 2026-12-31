import SwiftUI

struct ChatDetailsView: View {
    let chat: ChatModel
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()
    @State private var objective = ""
    @State private var isEditingGoal = false

    var body: some View {
        List {
            if let summary = chat.summary {
                Section("Goal") {
                    if let goal = summary.goal {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(goal.objective)
                            Text(goal.blockedReason ?? goal.phase.localizedCapitalized).font(.footnote).foregroundStyle(.secondary)
                        }
                        if goal.phase == "active" { command("Pause Goal", "pause", "/goal pause") }
                        if goal.phase == "paused" || goal.phase == "blocked" { command("Resume Goal", "play", "/goal resume") }
                        Button("Edit Goal", systemImage: "pencil") { objective = goal.objective; isEditingGoal = true }
                        command("Clear Goal", "xmark", "/goal clear")
                    } else {
                        Button("Set a Goal", systemImage: "target") { objective = ""; isEditingGoal = true }
                    }
                }
                if !summary.todos.isEmpty {
                    Section("To-dos") {
                        ForEach(summary.todos) { todo in
                            Label {
                                Text(todo.text).foregroundStyle(todo.status == "completed" ? .secondary : .primary)
                            } icon: {
                                Image(systemName: todo.status == "completed" ? "checkmark.circle.fill" : todo.status == "in_progress" ? "circle.dotted" : "circle")
                            }
                        }
                    }
                }
                Section("Chat") {
                    if let model = chat.model { LabeledContent("Model", value: session.modelName(model)) }
                    LabeledContent("Folder") { Text(session.shortPath(summary.directory)).multilineTextAlignment(.trailing).textSelection(.enabled) }
                    if let use = summary.contextUse {
                        LabeledContent("Context used") { Text(use, format: .percent.precision(.fractionLength(0))) }
                    }
                    LabeledContent("Tokens") { Text(summary.tokensUsed, format: .number.notation(.compactName)) }
                    Toggle("Plan mode", isOn: Binding { summary.isPlanning } set: { on in runner.run { try await chat.run(command: on ? "/plan" : "/plan off") } })
                }
            }
        }
        .listCanvas()
        .navigationTitle("Details").navigationBarTitleDisplayMode(.inline)
        .alert("Goal", isPresented: $isEditingGoal) {
            TextField("What should be achieved?", text: $objective)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let edits = chat.summary?.goal != nil
                runner.run { try await chat.run(command: (edits ? "/goal edit " : "/goal ") + objective) }
            }
            .disabled(objective.isEmpty)
        }
        .errorAlert(runner)
    }

    private func command(_ title: LocalizedStringKey, _ symbol: String, _ line: String) -> some View {
        Button(title, systemImage: symbol) { runner.run { try await chat.run(command: line) } }
    }
}

struct SubagentsView: View {
    let chatID: String
    @Environment(MacSession.self) private var session

    var body: some View {
        let agents = session.subagents(of: chatID)
        List(agents) { agent in
            NavigationLink { ChatScreen(session: session, route: .chat(agent.id)) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(agent.displayTitle).lineLimit(2)
                        if !agent.preview.isEmpty { Text(agent.preview).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer()
                    if agent.isRunning { ProgressView().controlSize(.small) }
                }
            }
        }
        .listCanvas()
        .overlay { if agents.isEmpty { ContentUnavailableView("No subagents", systemImage: "person.2", description: Text("When DSH splits work between agents, their chats appear here.")) } }
        .navigationTitle("Subagents").navigationBarTitleDisplayMode(.inline)
    }
}

struct JobsView: View {
    let chatID: String
    @Environment(MacSession.self) private var session
    @State private var jobs: [Job]?
    @State private var runner = ActionRunner()

    struct Job: Identifiable, Hashable {
        var id: String
        var label: String
        var status: String
        var startedAt: Date?

        init?(_ job: JSON) {
            guard let id = job.id.string else { return nil }
            self.id = id
            label = job.description.string ?? job.label.string ?? id
            status = job.status.string ?? ""
            startedAt = job.startedAt.date
        }
    }

    var body: some View {
        List(jobs ?? []) { job in
            NavigationLink { JobOutputView(chatID: chatID, job: job) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.label).lineLimit(2)
                    HStack {
                        Text(job.status.localizedCapitalized)
                        if let date = job.startedAt { Text(date, format: .relative(presentation: .named)) }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .swipeActions {
                if job.status == "running" { Button("Stop", systemImage: "stop", role: .destructive) { runner.run { try await session.call("job/kill", ["request": ["sessionId": JSON(chatID), "jobId": JSON(job.id)]]) } } }
            }
        }
        .listCanvas()
        .overlay {
            if jobs == nil { ProgressView() } else if jobs?.isEmpty == true { ContentUnavailableView("No background tasks", systemImage: "gearshape.2", description: Text("Commands and subagents that run in the background appear here.")) }
        }
        .navigationTitle("Background Tasks").navigationBarTitleDisplayMode(.inline)
        .errorAlert(runner)
        .task {
            do {
                guard let stream = try await session.connection?.open("job/list", ["request": ["sessionId": JSON(chatID)]]) else { return }
                for try await frame in stream.items where frame.type.string == "rows" {
                    jobs = frame.jobs.array.compactMap(Job.init)
                }
            } catch is CancellationError {} catch { runner.error = error.localizedDescription; jobs = jobs ?? [] }
        }
    }
}

private struct JobOutputView: View {
    let chatID: String
    let job: JobsView.Job
    @Environment(MacSession.self) private var session
    @State private var output = ""

    var body: some View {
        ScrollView {
            Text(output.isEmpty ? String(localized: "No output yet") : output).font(.footnote.monospaced()).textSelection(.enabled)
                .padding().frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .navigationTitle(job.label).navigationBarTitleDisplayMode(.inline)
        .task {
            guard let stream = try? await session.connection?.open("job/follow", ["request": ["sessionId": JSON(chatID), "jobId": JSON(job.id)]]) else { return }
            do {
                for try await frame in stream.items where frame.type.string == "output" {
                    output = String((output + frame.chunks.array.compactMap(\.text.string).joined()).suffix(60_000))
                }
            } catch {}
        }
    }
}

struct FileListView: View {
    let scopeID: String
    let path: String
    let title: String
    @Environment(MacSession.self) private var session
    @State private var query = ""
    @State private var matches: [Entry]?

    struct Entry: Identifiable, Hashable {
        var id: String { path }
        var name: String
        var path: String
        var isDirectory: Bool
        var size: Int?
    }

    var body: some View {
        LoadingView(id: path) { try await load() } content: { entries in
            List(matches ?? entries) { entry in
                NavigationLink {
                    if entry.isDirectory { FileListView(scopeID: scopeID, path: entry.path, title: entry.name) } else { FilePreview(scopeID: scopeID, entry: entry) }
                } label: {
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                if matches != nil { Text(relative(entry.path)).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                            }
                        } icon: { Image(systemName: entry.isDirectory ? "folder" : "doc") }
                        Spacer()
                        if let size = entry.size { Text(Int64(size), format: .byteCount(style: .file)).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }
            .listCanvas()
            .overlay {
                if matches?.isEmpty == true { ContentUnavailableView.search(text: query) } else if entries.isEmpty { ContentUnavailableView("Empty folder", systemImage: "folder") }
            }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search in \(title)")
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .task(id: query) { await search() }
    }

    private func relative(_ full: String) -> String { full.hasPrefix(path + "/") ? String(full.dropFirst(path.count + 1)) : full }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { matches = nil; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let request: JSON = ["query": JSON(text), "excludedPaths": ["node_modules"], "includeHidden": false, "respectGitignore": true]
        guard let found = try? await session.call("workspaceFiles/search", ["workspaceFileScopeId": JSON(scopeID), "location": ["path": JSON(path)], "request": request]), !Task.isCancelled else { return }
        matches = found.matches.array.compactMap { item in
            guard let relative = item.path.string else { return nil }
            return Entry(name: (relative as NSString).lastPathComponent, path: (path as NSString).appendingPathComponent(relative), isDirectory: item.type.string == "directory")
        }
    }

    private func load() async throws -> [Entry] {
        let list = try await session.call("workspaceFiles/list", ["workspaceFileScopeId": JSON(scopeID), "location": ["path": JSON(path)]])
        return list.entries.array.compactMap { item in
            guard let name = item.name.string else { return nil }
            return Entry(name: name, path: (path as NSString).appendingPathComponent(name), isDirectory: item.type.string == "directory", size: item.size.int)
        }
        .sorted { $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private struct FilePreview: View {
    let scopeID: String
    let entry: FileListView.Entry
    @Environment(MacSession.self) private var session

    private enum Preview { case text(String, isWhole: Bool), markdown([MarkdownBlock]), image(UIImage) }

    var body: some View {
        LoadingView(id: entry.path) { try await load() } content: { preview in
            Group { switch preview {
            case .text(let text, let isWhole):
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading) {
                        Text(text).font(.footnote.monospaced()).textSelection(.enabled).fixedSize()
                        if !isWhole { Text("Only the beginning of this file is shown.").font(.footnote).foregroundStyle(.secondary) }
                    }
                    .padding()
                }
                .toolbar { ToolbarItem { ShareLink(item: text) } }
            case .markdown(let blocks): ScrollView { MarkdownView(blocks: blocks).padding().frame(maxWidth: .infinity, alignment: .leading) }
            case .image(let image): ScrollView { Image(uiImage: image).resizable().scaledToFit().padding() }
            } }
            .background(Theme.base, ignoresSafeAreaEdges: .all)
        }
        .navigationTitle(entry.name).navigationBarTitleDisplayMode(.inline)
    }

    private func load() async throws -> Preview {
        let location: JSON = ["workspaceFileScopeId": JSON(scopeID), "location": ["path": JSON(entry.path)]]
        let type = (entry.name as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff"].contains(type) {
            guard (entry.size ?? 0) < 20_000_000 else { throw BridgeError.failed("This image is too large to show here.") }
            let result = try await session.call("workspaceFiles/readBytes", .object(location.object.merging(["options": [:]]) { $1 }))
            guard let data = result.data.string.flatMap({ Data(base64Encoded: $0) }), let image = UIImage(data: data) else { throw BridgeError.failed("This image can't be shown.") }
            return .image(image)
        }
        let result = try await session.call("workspaceFiles/read", .object(location.object.merging(["range": [:]]) { $1 }))
        let text = result.text.string ?? ""
        if type == "md" || type == "markdown" { return .markdown(Markdown.parse(text)) }
        return .text(String(text.prefix(200_000)), isWhole: result.eof.bool != false && text.count <= 200_000)
    }
}
