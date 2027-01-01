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
        } message: { Text("The folder and its files stay on your Mac.") }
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
    @State private var rail: CGFloat = 0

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
        .railAction("New Folder", systemImage: "folder.badge.plus", rail: $rail) { name = ""; isNaming = true }
        .toolbar {
            if rail == 0 {
                ToolbarItem(placement: .topBarTrailing) { Button("New Folder", systemImage: "folder.badge.plus") { name = ""; isNaming = true } }
            }
        }
        .errorAlert(runner)
    }

    private func load() async throws -> Listing {
        let result = try await session.call("bridge/directories", JSON(compact: ["path": path.map { JSON($0) }]))
        return Listing(path: result.path.string ?? "/", name: result.name.string ?? "Mac", folders: result.entries.array.compactMap { entry in
            entry.path.string.map { Folder(id: $0, name: entry.name.string ?? $0) }
        })
    }
}
