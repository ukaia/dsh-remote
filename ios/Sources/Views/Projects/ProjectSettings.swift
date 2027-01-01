import SwiftUI

/// Everything that belongs to one project. What DSH only has for the whole Mac stays in Settings.
struct ProjectSettingsSheet: View {
    let projectID: String
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var tab = Tab.general

    private enum Tab: String, CaseIterable { case general, notifications, usage }

    var body: some View {
        NavigationStack {
            Group {
                if let project = session.projects.first(where: { $0.id == projectID }) {
                    List {
                        Section {
                            VStack(spacing: 14) {
                                ProjectBadge(projectID: project.id)
                                Text(project.title).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                                Picker("Section", selection: $tab) {
                                    Text("General").tag(Tab.general)
                                    if Notifications.shared.isAvailable { Text("Notifications").tag(Tab.notifications) }
                                    Text("Usage").tag(Tab.usage)
                                }
                                .pickerStyle(.segmented)
                            }
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                        }
                        switch tab {
                        case .general: ProjectGeneral(project: project)
                        case .notifications: ProjectAlerts(project: project)
                        case .usage: ProjectUsage(project: project)
                        }
                    }
                    .listCanvas()
                } else {
                    ContentUnavailableView("This project was removed", systemImage: "folder")
                }
            }
            .navigationTitle("Project").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationDetents([.large])
    }
}

private struct ProjectBadge: View {
    let projectID: String
    @ScaledMetric(relativeTo: .title) private var size = 76

    var body: some View {
        ProjectIcon(projectID: projectID).font(.largeTitle).frame(width: size, height: size).background(Theme.selection, in: .circle)
    }
}

private struct ProjectGeneral: View {
    let project: Project
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()
    @State private var name = ""
    @State private var defaults = ProjectDefaults()

    var body: some View {
        Group {
            Section {
                // On one row: a modifier on the whole group would be repeated on every section.
                LabeledContent("Name") { TextField("Name", text: $name).multilineTextAlignment(.trailing).onSubmit(rename) }
                    .onAppear { if name.isEmpty { name = project.title } }
                    .onDisappear(perform: rename)
                    .errorAlert(runner)
                NavigationLink { ProjectIconPicker(project: project) } label: {
                    LabeledContent("Icon") { ProjectIcon(projectID: project.id) }
                }
                LabeledContent("Folder") { Text(session.shortPath(project.path)).lineLimit(2).textSelection(.enabled) }
            }
            Section {
                NavigationLink { ProjectInstructions(project: project) } label: { Text("Instructions") }
            } footer: { Text("What DSH should always know when it works in this folder.") }
            Section {
                Picker("Model", selection: $defaults.model) {
                    Text("DSH's default").tag(ModelChoice?.none)
                    ForEach(session.modelGroups) { group in
                        ForEach(group.models) { model in Text(model.name).tag(ModelChoice?.some(ModelChoice(provider: group.id, model: model.id))) }
                    }
                }
                Picker("Permissions", selection: $defaults.permission) {
                    Text("DSH's default").tag(String?.none)
                    ForEach(session.defaultPermissionOptions) { Text($0.name).tag(String?.some($0.id)) }
                }
            } header: { Text("New chats") } footer: { Text("Applies to chats you start from this device.") }
        }
        .onAppear { defaults = .load(project.id) }
        .onChange(of: defaults) { defaults.save(project.id) }
    }

    private func rename() {
        let next = name.trimmingCharacters(in: .whitespaces)
        guard !next.isEmpty, next != project.title else { return }
        runner.run { try await session.renameProject(project.id, to: next) }
    }
}

/// The folder's AGENTS.md, which DSH reads at the start of a chat there.
private struct ProjectInstructions: View {
    let project: Project
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var runner = ActionRunner()
    @State private var text = ""
    @State private var file: String?
    @State private var problem: String?

    var body: some View {
        Group {
            if let file {
                Form {
                    Section {
                        TextEditor(text: $text).frame(minHeight: 260)
                    } footer: { Text("Saved as \(file) in the project's folder on your Mac.") }
                }
                .listCanvas()
            } else if let problem {
                ContentUnavailableView("Couldn't read the instructions", systemImage: "doc.text", description: Text(problem))
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Instructions").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", systemImage: "checkmark") {
                    runner.run {
                        try await session.call("bridge/saveInstructions", ["path": JSON(project.path), "text": JSON(text)])
                        dismiss()
                    }
                }
                .disabled(file == nil || runner.isBusy)
            }
        }
        .task {
            guard file == nil else { return }
            do {
                let found = try await session.call("bridge/instructions", ["path": JSON(project.path)])
                text = found.text.string ?? ""
                file = found.file.string ?? "AGENTS.md"
            } catch BridgeError.remote("bridge/unsupported", _) {
                problem = String(localized: "Update the DSH Remote plug-in on your Mac to edit instructions.")
            } catch {
                problem = error.localizedDescription
            }
        }
        .errorAlert(runner)
    }
}

private struct ProjectAlerts: View {
    let project: Project
    @State private var defaults = ProjectDefaults()
    private let notifications = Notifications.shared

    var body: some View {
        Section {
            Toggle("Notify me about this project", isOn: Binding { !defaults.isQuiet } set: { on in
                defaults.isQuiet = !on
                defaults.save(project.id)
                notifications.publish()
            })
            .disabled(!notifications.isOn)
        } footer: {
            Text(notifications.isOn ? "What to be told about is chosen in Settings, under Notifications." : "Turn notifications on in Settings first.")
        }
        .onAppear { defaults = .load(project.id) }
    }
}

private struct ProjectUsage: View {
    let project: Project
    @Environment(MacSession.self) private var session

    var body: some View {
        let chats = session.chatsByProject[project.id] ?? []
        let reported = chats.filter(\.hasTokenUsage)
        Section {
            LabeledContent("Chats") { Text(chats.count, format: .number) }
            LabeledContent("Working now") { Text(chats.count(where: \.isRunning), format: .number) }
            LabeledContent("Tokens") {
                if reported.isEmpty {
                    Text("Not reported yet").foregroundStyle(.secondary)
                } else {
                    Text(reported.reduce(0) { $0 + $1.tokensUsed }, format: .number.notation(.compactName))
                }
            }
            if let latest = chats.first { LabeledContent("Last active") { Text(latest.updatedAt, format: .relative(presentation: .named)) } }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Counted from the chats in this project that are not archived.")
                if !reported.isEmpty, reported.count < chats.count {
                    Text("Chats that haven't reported token usage yet aren't counted.")
                }
            }
        }
    }
}
