import SwiftUI

struct PluginBundle: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var title: String
    var detail: String
    var version: String
    var isEnabled: Bool
    var isInstalled: Bool
    var isRemovable: Bool
    var isLocked: Bool
    var isMissing: Bool

    /// These run DSH without its window or connections, so turning one on stops DSH for this app.
    var stopsDSH: Bool { !isEnabled && ["@deepseek-ai/dsh-acp-app", "@deepseek-ai/dsh-headless"].contains(name) }
}

struct PluginsView: View {
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()
    @State private var revision = 0
    @State private var isInstalling = false
    @State private var notice: String?
    @State private var disconnecting: PluginBundle?
    @State private var rail: CGFloat = 0
    private static let bridge = "dsh-remote-bridge"

    private struct Key: Equatable { var local: Int; var remote: Int; var connection: ObjectIdentifier? }

    var body: some View {
        LoadingView(id: Key(local: revision, remote: session.pluginRevision, connection: session.connection.map(ObjectIdentifier.init))) { try await load() } content: { bundles in
            List {
                let added = bundles.filter { $0.isInstalled && !$0.isLocked }
                let included = bundles.filter { !$0.isInstalled && !$0.isLocked && !$0.isMissing }
                let system = bundles.filter { $0.isLocked && $0.isEnabled }
                if !added.isEmpty { Section("Installed") { ForEach(added) { row($0) } } }
                Section("Included with DSH") { ForEach(included) { row($0) } }
                if !system.isEmpty { Section { ForEach(system) { row($0) } } header: { Text("Part of DSH") } footer: { Text("DSH needs these, so they can't be turned off.") } }
                Section {
                    NavigationLink("Individual Plug-in Modules") { ModulesView() }
                } footer: { Text("Single modules inside each plug-in, for troubleshooting.") }
            }
            .listCanvas()
        }
        .railAction("Install Plug-in", systemImage: "plus", isDisabled: !session.isOnline, rail: $rail) { isInstalling = true }
        .toolbar {
            if rail == 0 {
                ToolbarItem(placement: .topBarTrailing) { Button("Install Plug-in", systemImage: "plus") { isInstalling = true }.disabled(!session.isOnline) }
            }
        }
        .sheet(isPresented: $isInstalling) { InstallPluginView { notice = $0; revision += 1 } }
        .alert("Plug-in changed", isPresented: Binding { notice != nil } set: { if !$0 { notice = nil } }) { Button("OK") {} } message: { Text(notice ?? "") }
        .confirmationDialog("Turn off the iPhone Remote plug-in?", isPresented: Binding { disconnecting != nil } set: { if !$0 { disconnecting = nil } }, titleVisibility: .visible, presenting: disconnecting) { bundle in
            Button("Turn Off and Disconnect", role: .destructive) { set(bundle, enabled: false) }
        } message: { _ in Text("This device loses its connection. You can only turn it on again on your Mac.") }
        .errorAlert(runner)
    }

    private func row(_ bundle: PluginBundle) -> some View {
        PluginRow(bundle: bundle, isBusy: runner.isBusy) { enabled in
            if !enabled, bundle.name == Self.bridge { disconnecting = bundle } else { set(bundle, enabled: enabled) }
        }
        .swipeActions {
            if bundle.isRemovable, bundle.name != Self.bridge {
                Button("Remove", systemImage: "trash", role: .destructive) { change { try await session.call("pluginManager/removeBundle", ["name": JSON(bundle.name)], timeout: .seconds(300)) } }
                Button("Update", systemImage: "arrow.down.circle") { update(bundle) }.tint(.blue)
            }
        }
    }

    private func set(_ bundle: PluginBundle, enabled: Bool) {
        change { try await session.call("pluginManager/setBundleEnabled", ["name": JSON(bundle.name), "enabled": JSON(booleanLiteral: enabled)], timeout: .seconds(120)) }
    }

    private func update(_ bundle: PluginBundle) {
        runner.run {
            let list = try await session.call("pluginManager/listVersions", ["name": JSON(bundle.name), "options": [:]], timeout: .seconds(60))
            guard list.status.string == "listed" else { throw BridgeError.failed(list.reason.string ?? "This plug-in can't be updated from here.") }
            guard let newest = list.versions.array.first(where: { $0.version.string != bundle.version })?.version.string else { notice = String(localized: "\(bundle.title) is up to date."); return }
            let result = try await session.call("pluginManager/updateBundle", ["name": JSON(bundle.name), "version": JSON(newest), "options": [:]], timeout: .seconds(600))
            notice = try PluginChange.describe(result)
            revision += 1
        }
    }

    private func change(_ action: @escaping @MainActor () async throws -> JSON) {
        runner.run {
            defer { revision += 1 }
            notice = try PluginChange.describe(try await action(), quiet: true)
        }
    }

    private func load() async throws -> [PluginBundle] {
        try await session.call("pluginManager/listBundles", ["options": [:]]).array.compactMap { item in
            guard let name = item.name.string else { return nil }
            return PluginBundle(
                name: name, title: item.meta.title.localized ?? name, detail: item.meta.description.localized ?? item.description.localized ?? "",
                version: item.version.string ?? "", isEnabled: item.enabled.bool ?? false,
                isInstalled: item.availability.string == "profile", isRemovable: item.removable.bool ?? false,
                isLocked: item.readOnlyReason.string != nil, isMissing: item.availability.string == "missing"
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

enum PluginChange {
    /// Turns DSH's change report into a sentence, or an error when nothing changed.
    static func describe(_ result: JSON, quiet: Bool = false) throws -> String? {
        switch result.application.string {
        case "failed": throw BridgeError.failed(result.error.diagnostic.string ?? result.error.message.string ?? "DSH could not make this change.")
        case "cancelled": throw BridgeError.failed("The change was cancelled.")
        case "overridden": throw BridgeError.failed("Another setting on your Mac overrides this change.")
        case "restart-required": return String(localized: "Restart DSH on your Mac to finish.")
        default:
            let builds = result.pendingBuilds.array.compactMap(\.string)
            if !builds.isEmpty { return String(localized: "Installed, but these packages want to run build scripts. Approve them on your Mac: \(builds.joined(separator: ", "))") }
            return quiet ? nil : String(localized: "Done. The change is active now.")
        }
    }
}

private struct PluginRow: View {
    let bundle: PluginBundle
    let isBusy: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding { bundle.isEnabled } set: { set($0) }) {
            VStack(alignment: .leading, spacing: 2) {
                Text(bundle.title)
                if !bundle.detail.isEmpty { Text(bundle.detail).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                if !bundle.version.isEmpty, bundle.isInstalled { Text(bundle.version).font(.caption).foregroundStyle(.tertiary) }
                if bundle.stopsDSH { Text("Turning this on would stop DSH, so it can't be done here.").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .disabled(bundle.isLocked || bundle.stopsDSH || isBusy)
    }
}

private struct InstallPluginView: View {
    let finished: (String?) -> Void
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var spec = ""
    @State private var found: JSON?
    @State private var runner = ActionRunner()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Package name, Git URL, or path on your Mac", text: $spec, axis: .vertical)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().onChange(of: spec) { found = nil }
                } footer: { Text("Plug-ins run on your Mac with full access to your account. Install only ones you trust.") }
                if let found {
                    Section("Found") {
                        LabeledContent("Name", value: found.name.string ?? spec)
                        if let version = found.version.string { LabeledContent("Version", value: version) }
                        if let detail = found.description.string { Text(detail).foregroundStyle(.secondary) }
                        if let host = found.host.string { LabeledContent("From", value: host) }
                    }
                }
                Section {
                    Button { found == nil ? check() : install() } label: {
                        HStack {
                            Text(found == nil ? "Check" : "Install")
                            Spacer()
                            if runner.isBusy { ProgressView() }
                        }
                    }
                    .disabled(spec.allSatisfy(\.isWhitespace) || runner.isBusy)
                }
            }
            .listCanvas()
            .navigationTitle("Install Plug-in").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
            .errorAlert(runner)
        }
        .interactiveDismissDisabled(runner.isBusy)
    }

    private var trimmed: JSON { JSON(spec.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private func check() {
        runner.run {
            let result = try await session.call("pluginManager/inspect", ["spec": trimmed, "options": [:]], timeout: .seconds(90))
            guard result.status.string == "accepted" else { throw BridgeError.failed(result.reason.string ?? "DSH can't install this.") }
            found = result
        }
    }

    private func install() {
        runner.run {
            let result = try await session.call("pluginManager/installBundle", [
                "spec": trimmed, "options": ["enabled": true, "requestId": JSON(UUID().uuidString.lowercased())],
            ], timeout: .seconds(600))
            let message = try PluginChange.describe(result)
            dismiss()
            finished(message)
        }
    }
}

private struct ModulesView: View {
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()
    @State private var revision = 0
    @State private var query = ""

    private struct Module: Identifiable, Hashable {
        var id: String
        var title: String
        var package: String
        var isEnabled: Bool
        var isLocked: Bool
        var problem: String?
    }

    /// DSH allows turning these off, but then this app can't reach DSH to turn them on again.
    private static let connecting: Set<String> = ["@deepseek-ai/dsh-typert-loader", "@deepseek-ai/dsh-web-app/startup", "dsh-remote-bridge"]

    var body: some View {
        LoadingView(id: revision) { try await load() } content: { modules in
            List(modules.filter { query.isEmpty || $0.title.localizedStandardContains(query) || $0.package.localizedStandardContains(query) }) { module in
                Toggle(isOn: Binding { module.isEnabled } set: { set(module, $0) }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(module.title)
                        Text(module.package).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if let problem = module.problem { Text(problem).font(.footnote).foregroundStyle(Theme.danger) }
                        if module.isLocked { Text("DSH or this app needs it, so it can't be turned off here.").font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                .disabled(module.isLocked || runner.isBusy)
            }
            .listCanvas()
        }
        .searchable(text: $query)
        .navigationTitle("Modules").navigationBarTitleDisplayMode(.inline)
        .errorAlert(runner)
    }

    private func load() async throws -> [Module] {
        try await session.call("pluginManager/listPlugins").array.compactMap { item in
            guard let id = item.entryId.string ?? item.patchId.string else { return nil }
            let package = item.moduleName.string ?? ""
            return Module(id: id, title: item.meta.title.localized ?? id, package: package, isEnabled: item.enabled.bool ?? false,
                          isLocked: item.readOnlyReason.string != nil || Self.connecting.contains(package), problem: item.diagnostic.string)
        }
    }

    private func set(_ module: Module, _ enabled: Bool) {
        runner.run {
            defer { revision += 1 }
            _ = try PluginChange.describe(try await session.call("pluginManager/setPluginEnabled", ["id": JSON(module.id), "enabled": JSON(booleanLiteral: enabled)]), quiet: true)
        }
    }
}
