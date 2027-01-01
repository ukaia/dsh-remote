import SwiftUI

/// Adds a provider from DSH's catalog, or a custom one, to DSH's settings.
struct AddProviderView: View {
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            LoadingView(id: session.connection.map(ObjectIdentifier.init)) { try await session.loadProviders() } content: { directory in
                if directory.isWritable { list(directory) } else {
                    ContentUnavailableView("Can't add a provider", systemImage: "lock", description: Text("DSH's settings are read-only on this computer."))
                }
            }
            .navigationTitle("Add Provider").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } } }
        }
    }

    private func list(_ directory: ProviderDirectory) -> some View {
        let matches = directory.addable.filter { query.isEmpty || $0.name.localizedStandardContains(query) || $0.id.localizedStandardContains(query) }
        return List {
            if query.isEmpty, !directory.protocols.isEmpty {
                Section {
                    NavigationLink { CustomProviderForm(directory: directory) { dismiss() } } label: { Label("Custom Provider", systemImage: "network") }
                } footer: { Text("A gateway or your own server that works like OpenAI, Anthropic, or Gemini.") }
            }
            if !matches.isEmpty {
                Section("Providers DSH knows") {
                    ForEach(matches) { provider in
                        NavigationLink(provider.name) { CatalogProviderForm(provider: provider, directory: directory) { dismiss() } }
                    }
                }
            }
        }
        .listCanvas()
        .overlay { if matches.isEmpty, !query.isEmpty { ContentUnavailableView.search(text: query) } }
        .searchable(text: $query, prompt: "Search providers")
        .textInputAutocapitalization(.never).autocorrectionDisabled()
    }
}

private struct CatalogProviderForm: View {
    let provider: ModelProvider
    let directory: ProviderDirectory
    let finish: () -> Void
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()
    @State private var key = ""
    /// The provider is in DSH's settings and only its key is left to store.
    @State private var isAdded = false

    var body: some View {
        Form {
            if provider.usesAccount {
                Section { Text("After you add \(provider.name), sign in to it in DSH on your computer.") }
            } else {
                Section { KeyField(key: $key) } footer: { KeyFooter(key: key, isRequired: false) }
            }
        }
        .listCanvas()
        .navigationTitle(provider.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Add", systemImage: "checkmark", action: add).disabled(!(key.isEmpty || ModelProvider.isValidKey(key.trimmed)) || runner.isBusy)
            }
        }
        .errorAlert(runner)
    }

    private func add() {
        let key = key.trimmed
        runner.run {
            if !isAdded {
                // Without a key the settings name none, so DSH keeps the provider's own way to sign in.
                try await session.addProvider(provider.id, profile: key.isEmpty ? [:] : ["apiKeyEnv": JSON(provider.keyReference)], to: directory)
                isAdded = true
            }
            if !key.isEmpty { try await session.setKey(key, reference: provider.keyReference) }
            finish()
        }
    }
}

private struct CustomProviderForm: View {
    let directory: ProviderDirectory
    let finish: () -> Void
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()
    @State private var id = ""
    @State private var name = ""
    @State private var api: String
    @State private var address = ""
    @State private var key = ""
    @State private var models: [OfferedModel] = []
    @State private var modelID = ""
    /// The provider is in DSH's settings and only its key is left to store.
    @State private var isAdded = false

    init(directory: ProviderDirectory, finish: @escaping () -> Void) {
        self.directory = directory
        self.finish = finish
        _api = State(initialValue: directory.protocols.first ?? "")
    }

    var body: some View {
        Form {
            Group {
                Section {
                    TextField("ID", text: $id, prompt: Text(verbatim: "my-gateway"))
                    TextField("Name (optional)", text: $name).textInputAutocapitalization(.words)
                } footer: {
                    let rule = Text("The ID starts with a lowercase letter, then lowercase letters, numbers, and hyphens.")
                    if isTaken, !isAdded { Text("DSH already has a provider with this ID.").foregroundStyle(Theme.danger) }
                    else if id.isEmpty || ModelProvider.isValidID(id) { rule } else { rule.foregroundStyle(Theme.danger) }
                }
                Section {
                    Picker("API type", selection: $api) { ForEach(directory.protocols, id: \.self) { Text(Self.title($0)).tag($0) } }
                    TextField("Address", text: $address, prompt: Text(verbatim: Self.example(api))).keyboardType(.URL)
                }
            }
            .disabled(isAdded)
            Section { KeyField(key: $key) } footer: { KeyFooter(key: key, isRequired: needsKey) }
            Section {
                ForEach(models) { model in Text(model.name ?? model.id) }
                    .onDelete { models.remove(atOffsets: $0) }
                NavigationLink { OfferedModelsView(address: address.trimmed, api: api, key: key.trimmed, chosen: $models) } label: { Label("Find Models", systemImage: "magnifyingglass") }
                    .disabled(!ModelProvider.isValidAddress(address.trimmed) || !isKeyValid)
                HStack {
                    TextField("Model ID", text: $modelID).onSubmit(addModel)
                    Button("Add Model", systemImage: "plus.circle.fill", action: addModel).labelStyle(.iconOnly).buttonStyle(.borderless).disabled(modelID.trimmed.isEmpty)
                }
            } header: { Text("Models") } footer: { Text("Add at least one. Find Models asks the address above what it offers.") }
                .disabled(isAdded)
        }
        .listCanvas()
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .navigationTitle("Custom Provider").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Add", systemImage: "checkmark", action: add).disabled(!isComplete || runner.isBusy) }
        }
        .errorAlert(runner)
    }

    private var isTaken: Bool { directory.providers.contains { $0.id == id } }
    /// Gemini's API refuses every request without a key; the others may sit behind a server that needs none.
    private var needsKey: Bool { api == "google-generative-ai" }
    private var isKeyValid: Bool { key.isEmpty ? !needsKey : ModelProvider.isValidKey(key.trimmed) }
    private var isComplete: Bool { ModelProvider.isValidID(id) && !isTaken && ModelProvider.isValidAddress(address.trimmed) && isKeyValid && !models.isEmpty }

    private func addModel() {
        let model = OfferedModel(id: modelID.trimmed)
        guard !model.id.isEmpty else { return }
        if !models.contains(where: { $0.id == model.id }) { models.append(model) }
        modelID = ""
    }

    private func add() {
        let key = key.trimmed
        let reference = ModelProvider.keyReference(for: id)
        runner.run {
            if !isAdded {
                let profile = JSON(compact: [
                    "displayName": name.trimmed.isEmpty ? nil : JSON(name.trimmed), "apiKeyEnv": key.isEmpty ? nil : JSON(reference),
                    "api": JSON(api), "baseURL": JSON(address.trimmed), "models": .array(models.map(\.entry)),
                ])
                try await session.addProvider(id, profile: profile, to: directory)
                isAdded = true
            }
            if !key.isEmpty { try await session.setKey(key, reference: reference) }
            finish()
        }
    }

    private static func title(_ api: String) -> String {
        switch api {
        case "openai-completions": "OpenAI Chat Completions"
        case "openai-responses": "OpenAI Responses"
        case "anthropic-messages": "Anthropic Messages"
        case "google-generative-ai": "Gemini API"
        default: api
        }
    }

    /// Each API type adds its own part to the address, so they end differently.
    private static func example(_ api: String) -> String {
        switch api {
        case "anthropic-messages": "https://gateway.example"
        case "google-generative-ai": "https://gateway.example/v1beta"
        default: "https://gateway.example/v1"
        }
    }
}

/// What an address offers, to choose from.
private struct OfferedModelsView: View {
    let address: String
    let api: String
    let key: String
    @Binding var chosen: [OfferedModel]
    @Environment(MacSession.self) private var session
    @State private var query = ""

    var body: some View {
        LoadingView(id: address) { try await session.offeredModels(address: address, api: api, key: key) } content: { models in
            List(models.filter { query.isEmpty || $0.id.localizedStandardContains(query) || $0.name?.localizedStandardContains(query) == true }) { model in
                let isChosen = chosen.contains { $0.id == model.id }
                Button { if isChosen { chosen.removeAll { $0.id == model.id } } else { chosen.append(model) } } label: {
                    HStack {
                        Text(model.name ?? model.id).foregroundStyle(Theme.label)
                        Spacer()
                        if isChosen { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .contentShape(.rect)
                }
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
            .listCanvas()
            .overlay { if models.isEmpty { ContentUnavailableView("No models", systemImage: "cpu", description: Text("This address lists no models. Go back and enter a model ID.")) } }
        }
        .searchable(text: $query, prompt: "Search models")
        .navigationTitle("Find Models").navigationBarTitleDisplayMode(.inline)
    }
}

private struct KeyField: View {
    @Binding var key: String
    var body: some View { SecureField("API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled() }
}

private struct KeyFooter: View {
    let key: String
    let isRequired: Bool

    var body: some View {
        if !key.isEmpty, !ModelProvider.isValidKey(key.trimmed) {
            Text("This doesn't look like an API key. Paste only the key itself.").foregroundStyle(Theme.danger)
        } else if isRequired {
            Text("This API type needs a key. It is sent encrypted and stored by DSH on your computer.")
        } else {
            Text("Sent encrypted and stored by DSH on your computer. Leave it empty if this provider signs in another way.")
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
