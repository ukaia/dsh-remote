import SwiftUI

struct ModelsView: View {
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()
    @State private var revision = 0
    @State private var editing: Provider?
    @State private var key = ""

    struct Provider: Identifiable, Hashable {
        var id: String
        var name: String
        /// Where DSH looks up this provider's API key.
        var reference: String?
        var hasKey: Bool
        /// Stored by DSH itself. A key from the Mac's environment can be replaced here but not removed.
        var isRemovable: Bool
        var isWritable: Bool
    }

    private struct Key: Equatable { var local: Int; var remote: Int; var connection: ObjectIdentifier? }

    var body: some View {
        List {
            Section {
                Picker("Default model", selection: Binding { session.defaultModel.map { ModelChoice(provider: $0.provider, model: $0.model) } } set: { setDefault($0) }) {
                    if session.defaultModel == nil { Text("None").tag(ModelChoice?.none) }
                    if let missing = session.unlistedDefaultModel {
                        Text("\(missing.model) (not listed)").tag(Optional(ModelChoice(provider: missing.provider, model: missing.model)))
                    }
                    ForEach(session.modelGroups) { group in
                        Section(group.name) { ForEach(group.models) { Text($0.name).tag(Optional(ModelChoice(provider: group.id, model: $0.id))) } }
                    }
                }
                .pickerStyle(.navigationLink)
                Picker("Default permissions", selection: Binding { session.defaultPermission ?? "" } set: { value in
                    guard session.defaultPermissionOptions.contains(where: { $0.id == value }) else { return }
                    runner.run { try await session.call("settings/update", ["ns": "permission", "patch": ["defaultPreset": JSON(value)]]) }
                }) {
                    if !session.defaultPermissionOptions.contains(where: { $0.id == session.defaultPermission }) {
                        if session.defaultPermissionOptions.isEmpty, session.defaultPermission == nil {
                            switch session.permissionCatalogState {
                            case .loading: Text("Loading permissions…").tag("")
                            case .failed: Text("Permissions unavailable").tag("")
                            case .loaded: Text("None").tag("")
                            }
                        } else {
                            Text(session.defaultPermission ?? "None").tag(session.defaultPermission ?? "")
                        }
                    }
                    ForEach(session.defaultPermissionOptions) { Text($0.name).tag($0.id) }
                }
                .disabled(session.defaultPermissionOptions.isEmpty)
                if session.permissionCatalogState == .failed, session.defaultPermissionOptions.isEmpty {
                    Button("Reload Permissions", systemImage: "arrow.clockwise") { session.retryPermissions() }
                        .disabled(!session.isOnline)
                }
            } header: { Text("New chats") } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let missing = session.unlistedDefaultModel {
                        Text("DSH's model list doesn't include the default model, \(missing.model). Choose another one if new chats don't start.")
                    }
                    Text("Full access lets DSH run commands without asking you first.")
                }
            }
            if session.isOnline {
                LoadingView(id: Key(local: revision, remote: session.settingsRevision, connection: session.connection.map(ObjectIdentifier.init)), isInList: true) { try await loadProviders() } content: { providers in
                    Section {
                        ForEach(providers) { provider in
                            Button { key = ""; editing = provider } label: {
                                LabeledContent {
                                    Text(provider.reference == nil ? "Account" : !provider.hasKey ? "No key" : provider.isRemovable ? "Key set" : "Key from your computer")
                                } label: { Text(provider.name).foregroundStyle(Theme.label) }
                            }
                            .disabled(provider.reference == nil || !provider.isWritable)
                            NavigationLink {
                                ProviderAccountView(provider: provider.id, name: provider.name)
                            } label: {
                                Label("Account & usage", systemImage: "creditcard")
                                    .font(.subheadline).foregroundStyle(Theme.secondaryLabel)
                            }
                            .accessibilityLabel("Account and usage for \(provider.name)")
                        }
                    } header: { Text("Providers") } footer: { Text("Keys are sent encrypted and stored by DSH on your computer. This app never keeps or shows them.") }
                }
            }
            if session.isOnline { AccountSection() }
            ForEach(session.modelGroups) { group in
                Section(group.name) { ForEach(group.models) { model in Text(model.name) } }
            }
        }
        .listCanvas()
        .alert("API key for \(editing?.name ?? "")", isPresented: Binding { editing != nil } set: { if !$0 { editing = nil } }, presenting: editing) { provider in
            SecureField("Key", text: $key)
            Button("Cancel", role: .cancel) { key = "" }
            Button("Save") { save(provider) }.disabled(key.isEmpty)
            if provider.isRemovable, let reference = provider.reference {
                Button("Remove Key", role: .destructive) {
                    runner.run { try await session.call("credentials/unset", ["ref": JSON(reference)]); revision += 1 }
                }
            }
        }
        .errorAlert(runner)
    }

    private func setDefault(_ model: ModelChoice?) {
        guard let model else { return }
        runner.run { try await session.call("settings/update", ["ns": "agent-default-model", "patch": ["provider": JSON(model.provider), "model": JSON(model.model)]]) }
    }

    private func save(_ provider: Provider) {
        guard let reference = provider.reference else { return }
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        key = ""
        runner.run {
            try await session.call("credentials/set", ["ref": JSON(reference), "value": JSON(value)])
            revision += 1
        }
    }

    private func loadProviders() async throws -> [Provider] {
        async let configurable = session.call("llm/listConfigurableProviders")
        async let settings = session.call("settings/describe")
        let namespaces = try await settings.namespaces.array
        let rows = try await configurable.array.filter { $0.declared.bool != false }.map { item -> (String, String, String?) in
            var value = namespaces.first { $0.ns == item.settingsNs }?["value"] ?? .null
            for part in item.settingsPath.array { value = value[part.string ?? ""] }
            let id = item.provider.string ?? ""
            let reference = value.apiKeyEnv.string ?? (id == "deepseek-official" ? "DEEPSEEK_API_KEY" : nil)
            return (id, item.displayName.localized ?? id, reference)
        }
        let states = try await session.call("credentials/describe", ["refs": .array(rows.compactMap { $0.2.map { JSON($0) } })])
        return rows.map { id, name, reference in
            let state = reference.map { states[$0] } ?? .null
            return Provider(id: id, name: name, reference: reference, hasKey: state.configured.bool ?? false, isRemovable: state.source.string == "file", isWritable: state.writable.bool ?? false)
        }
    }
}
