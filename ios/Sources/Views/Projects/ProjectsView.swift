import SwiftUI

struct ProjectsView: View {
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @State private var isAdding = false
    @State private var runner = ActionRunner()

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.projectPath) {
            List(session.projects) { project in
                NavigationLink(value: project.id) {
                    HStack(spacing: 14) {
                        ProjectIcon(projectID: project.id).frame(width: 24)
                        Text(project.title).lineLimit(1)
                        Spacer(minLength: 8)
                        if let latest = session.chatsByProject[project.id]?.first { ChatState(chat: latest) }
                    }
                }
            }
            .listCanvas()
            .overlay {
                if session.projects.isEmpty {
                    if session.isOnline, !session.hasLoadedProjects { ProgressView() } else if session.isOnline { ContentUnavailableView("No projects", systemImage: "folder", description: Text("Add a folder from your Mac to start working in it.")) } else { ConnectionNotice().padding() }
                }
            }
            .navigationTitle("Projects").navigationBarTitleDisplayMode(.inline)
            .listButton()
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Add Project", systemImage: "plus") { isAdding = true }.disabled(!session.isOnline) } }
            .navigationDestination(for: String.self) { id in
                ProjectPage(id: id)
            }
            .sheet(isPresented: $isAdding) {
                FolderPicker { path in runner.run { router.projectPath = [try await session.addProject(path: path)] } }
            }
        }
        .errorAlert(runner)
    }
}

/// A project's chats and files. In DSH a project is a folder on the Mac that holds separate chats.
struct ProjectPage: View {
    let id: String
    @Environment(MacSession.self) private var session

    var body: some View {
        if let project = session.projects.first(where: { $0.id == id }) {
            ProjectView(project: project)
        } else if session.hasLoadedProjects {
            ContentUnavailableView("This project was removed", systemImage: "folder").emptyCanvas()
        } else {
            ProgressView().emptyCanvas()
        }
    }
}

private struct ProjectView: View {
    let project: Project
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @State private var runner = ActionRunner()
    @State private var isRenaming = false
    @State private var isRemoving = false
    @State private var isArchiving = false
    @State private var isPickingIcon = false
    @State private var title = ""

    var body: some View {
        List {
            Section {
                Button { router.open(.new(in: project.id)) } label: { Label("New Chat", systemImage: "square.and.pencil").foregroundStyle(Theme.label) }
                if let chat = chats.first {
                    NavigationLink { FileListView(scopeID: chat.id, path: project.path, title: project.title) } label: { Label("Files", systemImage: "folder").foregroundStyle(Theme.label) }
                }
            }
            Section("Chats") {
                ForEach(chats) { chat in
                    Button { router.open(.chat(chat.id)) } label: {
                        HStack {
                            Text(chat.displayTitle).lineLimit(1).foregroundStyle(.primary)
                            Spacer()
                            ChatState(chat: chat)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                if chats.isEmpty { Text("No chats yet").foregroundStyle(.secondary) }
            }
        }
        .listCanvas()
        .navigationTitle(project.title).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .principal) { TitlePill(title: project.title, projectID: project.id) } }
        .sheet(isPresented: $isPickingIcon) { ProjectIconPicker(project: project) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Section(session.shortPath(project.path)) {
                        Button("Copy Path", systemImage: "square.on.square") { UIPasteboard.general.string = project.path }
                        Button("Rename", systemImage: "pencil") { title = project.title; isRenaming = true }
                        Button("Change Icon", systemImage: "paintpalette") { isPickingIcon = true }
                    }
                    Button("Archive All Chats", systemImage: "archivebox") { isArchiving = true }.disabled(chats.isEmpty)
                    Button("Remove Project", systemImage: "minus.circle", role: .destructive) { isRemoving = true }
                }
            }
        }
        .alert("Rename Project", isPresented: $isRenaming) {
            TextField("Name", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { runner.run { try await session.renameProject(project.id, to: title) } }.disabled(title.isEmpty)
        }
        .confirmationDialog("Archive every chat in \(project.title)?", isPresented: $isArchiving, titleVisibility: .visible) {
            Button("Archive All Chats") { runner.run { try await session.call("workspace/archiveAllSessions", ["request": ["workspaceId": JSON(project.id)]]) } }
        } message: { Text("You can restore them one at a time from Archived Chats.") }
        .confirmationDialog("Remove \(project.title) from DSH?", isPresented: $isRemoving, titleVisibility: .visible) {
            Button("Remove Project", role: .destructive) { runner.run { try await session.removeProject(project.id) } }
        } message: { Text("The folder and its files stay on your Mac.") }
        .errorAlert(runner)
    }

    private var chats: [ChatSummary] { session.chatsByProject[project.id] ?? [] }
}

/// Browses folders on the Mac.
struct FolderPicker: View {
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FolderLevel(path: nil) { choose($0); dismiss() }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
        }
    }
}

private struct FolderLevel: View {
    let path: String?
    let choose: (String) -> Void
    @Environment(MacSession.self) private var session
    @State private var revision = 0
    @State private var isNaming = false
    @State private var name = ""
    @State private var runner = ActionRunner()

    private struct Folder: Identifiable, Hashable { var id: String; var name: String }
    private struct Listing { var path: String; var name: String; var folders: [Folder] }

    var body: some View {
        LoadingView(id: revision) { try await load() } content: { listing in
            List(listing.folders) { folder in
                NavigationLink { FolderLevel(path: folder.id, choose: choose) } label: { Label(folder.name, systemImage: "folder") }
            }
            .listCanvas()
            .overlay { if listing.folders.isEmpty { ContentUnavailableView("No folders inside", systemImage: "folder") } }
            .safeAreaInset(edge: .bottom) {
                Button { choose(listing.path) } label: { Text("Use “\(listing.name)”").lineLimit(1).frame(maxWidth: .infinity) }
                    .buttonStyle(.dshProminent).controlSize(.large).padding()
            }
            .navigationTitle(listing.name)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("New Folder", systemImage: "folder.badge.plus") { name = ""; isNaming = true } } }
            .alert("New Folder", isPresented: $isNaming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    runner.run {
                        try await session.call("bridge/createDirectory", ["path": JSON(listing.path), "name": JSON(name)])
                        revision += 1
                    }
                }
                .disabled(name.isEmpty)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .errorAlert(runner)
    }

    private func load() async throws -> Listing {
        let result = try await session.call("bridge/directories", JSON(compact: ["path": path.map { JSON($0) }]))
        return Listing(path: result.path.string ?? "/", name: result.name.string ?? "Mac", folders: result.entries.array.compactMap { entry in
            entry.path.string.map { Folder(id: $0, name: entry.name.string ?? $0) }
        })
    }
}
