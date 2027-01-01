import SwiftUI

/// What can be done with a project, from its page and from its settings.
struct ProjectMenu: View {
    let project: Project
    @Environment(MacSession.self) private var session
    @Environment(Router.self) private var router
    @State private var runner = ActionRunner()
    @State private var isRemoving = false
    @State private var isArchiving = false

    var body: some View {
        Menu("More", systemImage: "ellipsis") {
            Section(session.shortPath(project.path)) {
                Button("Project Settings", systemImage: "gearshape") { router.settingsProject = project.id }
                Button("Copy Path", systemImage: "square.on.square") { UIPasteboard.general.string = project.path }
            }
            Button("Archive All Chats", systemImage: "archivebox") { isArchiving = true }.disabled(session.chatsByProject[project.id] == nil)
            Button("Remove Project", systemImage: "minus.circle", role: .destructive) { isRemoving = true }
        }
        .confirmationDialog("Archive every chat in \(project.title)?", isPresented: $isArchiving, titleVisibility: .visible) {
            Button("Archive All Chats") { runner.run { try await session.call("workspace/archiveAllSessions", ["request": ["workspaceId": JSON(project.id)]]) } }
        } message: { Text("You can restore them one at a time from Archived Chats.") }
        .confirmationDialog("Remove \(project.title) from DSH?", isPresented: $isRemoving, titleVisibility: .visible) {
            Button("Remove Project", role: .destructive) {
                runner.run {
                    try await session.removeProject(project.id)
                    router.sidePath.removeAll { $0 == .project(project.id) }
                }
            }
        } message: { Text("The folder and its files stay on your computer.") }
        .errorAlert(runner)
    }
}

/// A project's folder, beside the list.
struct ProjectFiles: View {
    let projectID: String
    @Environment(MacSession.self) private var session

    var body: some View {
        NavigationStack {
            // DSH reads a folder through one of the chats in it.
            if let project = session.projects.first(where: { $0.id == projectID }), let chat = session.chatsByProject[projectID]?.first {
                FileListView(scopeID: chat.id, path: project.path, title: project.title).listButton()
            } else {
                ContentUnavailableView("No files to show", systemImage: "folder").emptyCanvas().listButton()
            }
        }
    }
}

/// Browses folders on the Mac.
struct FolderPicker: View {
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var stack: [String] = []

    var body: some View {
        NavigationStack(path: $stack) {
            FolderLevel(path: nil, choose: { choose($0); dismiss() }, go: { stack.append($0) })
                .navigationDestination(for: String.self) { path in
                    FolderLevel(path: path, choose: { choose($0); dismiss() }, go: { stack.append($0) })
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
        }
    }
}

private struct FolderLevel: View {
    let path: String?
    let choose: (String) -> Void
    let go: (String) -> Void
    @Environment(MacSession.self) private var session
    @State private var revision = 0
    @State private var isNaming = false
    @State private var name = ""
    @State private var isGoing = false
    @State private var destination = ""
    @State private var runner = ActionRunner()

    private struct Folder: Identifiable, Hashable { var id: String; var name: String }
    private struct Listing { var path: String; var name: String; var parent: String?; var folders: [Folder] }

    var body: some View {
        LoadingView(id: revision) { try await load() } content: { listing in
            List {
                if let parent = listing.parent, parent != listing.path, parent != listing.path + "/", parent != listing.path + "\\" {
                    NavigationLink(value: parent) { Label("Enclosing Folder", systemImage: "arrow.up") }
                }
                ForEach(listing.folders) { folder in
                    NavigationLink(value: folder.id) { Label(folder.name, systemImage: "folder") }
                }
            }
            .listCanvas()
            .overlay { if listing.folders.isEmpty && listing.parent == nil { ContentUnavailableView("No folders inside", systemImage: "folder") } }
            .safeAreaInset(edge: .bottom) {
                Button { choose(listing.path) } label: { Text("Use “\(listing.name)”").lineLimit(1).frame(maxWidth: .infinity) }
                    .buttonStyle(.dshProminent).controlSize(.large).padding()
            }
            .navigationTitle(listing.name)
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
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Go to Folder", systemImage: "arrow.right.square") { destination = path ?? ""; isGoing = true }
                Button("New Folder", systemImage: "folder.badge.plus") { name = ""; isNaming = true }
            }
        }
        .alert("Go to Folder", isPresented: $isGoing) {
            TextField("Path", text: $destination)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Go") {
                let next = destination.trimmingCharacters(in: .whitespaces)
                guard !next.isEmpty else { return }
                go(next)
            }
        }
        .errorAlert(runner)
    }

    private func load() async throws -> Listing {
        let result = try await session.call("bridge/directories", JSON(compact: ["path": path.map { JSON($0) }]))
        let path = result.path.string ?? session.home
        let provided = result.name.string ?? ""
        let name = provided.isEmpty || (provided == "/" && RemotePath.style(of: path, platform: session.platform) == .windows)
            ? RemotePath.lastComponent(of: path, platform: session.platform)
            : provided
        let parent = result.parent.string.flatMap { $0.isEmpty ? nil : $0 }
        return Listing(path: path, name: name, parent: parent, folders: result.entries.array.compactMap { entry in
            entry.path.string.map { Folder(id: $0, name: entry.name.string ?? $0) }
        })
    }
}
