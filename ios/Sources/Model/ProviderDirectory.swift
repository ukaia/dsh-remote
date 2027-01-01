import Foundation

/// A model provider DSH can use: one in its settings already, or one from its catalog that can be added.
struct ModelProvider: Identifiable, Hashable, Sendable {
    /// Where a provider's sign-in stands.
    enum Access: Hashable, Sendable {
        /// Signs in with an account on the computer, never with a key.
        case account
        case missing
        /// Stored by DSH itself, so it can be removed here.
        case stored
        /// From the computer's environment. It can be replaced here but not removed.
        case computer
    }

    var id: String
    var name: String
    var settingsNamespace: String
    var settingsPath: [String]
    /// In DSH's settings, as opposed to a catalog entry nobody has set up.
    var isConfigured: Bool
    /// The key this provider's settings name.
    var namedKey: String?
    /// Where DSH looks for a sign-in when the settings name no key.
    var nativeKeys: [String]
    var usesAccount: Bool
    var access = Access.missing
    /// Whether DSH accepts a key for this provider from here.
    var acceptsKey = false

    /// The name DSH's own Models page stores a key under when the settings name none.
    var keyReference: String { namedKey ?? Self.keyReference(for: id) }

    static func keyReference(for id: String) -> String {
        id.uppercased().replacing(/[^A-Z0-9]+/, with: "_") + "_API_KEY"
    }

    /// What DSH accepts as the id of a custom provider: a settings key that also names its API key.
    static func isValidID(_ id: String) -> Bool { id.wholeMatch(of: /[a-z][a-z0-9]*(?:-[a-z0-9]+)*/) != nil }

    /// A bare key, and not a pasted `NAME=value` line or a quoted one.
    static func isValidKey(_ key: String) -> Bool {
        key.wholeMatch(of: /[\x21-\x7E]+/) != nil && key.prefixMatch(of: /[A-Z][A-Z0-9_]*=[^=]/) == nil && key.prefixMatch(of: /["'`]/) == nil
    }

    static func isValidAddress(_ address: String) -> Bool {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https"].contains(scheme) && url.host()?.isEmpty == false
    }
}

/// The providers DSH knows, joined from its provider directory and its settings.
struct ProviderDirectory: Sendable {
    /// The settings that hold every provider a person adds.
    static let addedNamespace = "llm-pi-ai"

    var providers: [ModelProvider]
    /// The API types a custom provider can speak, read from DSH's own settings schema.
    var protocols: [String]
    var isWritable: Bool
    /// The state of the settings these were read from, so a change made elsewhere is not overwritten.
    var revision: Int?

    var configured: [ModelProvider] { providers.filter(\.isConfigured) }
    var addable: [ModelProvider] {
        providers.filter { !$0.isConfigured && $0.settingsNamespace == Self.addedNamespace }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The keys whose state decides what the configured providers show.
    var keyReferences: [String] {
        Set(configured.filter { !$0.usesAccount }.flatMap { [$0.keyReference] + ($0.namedKey == nil ? $0.nativeKeys : []) }).sorted()
    }

    init(directory: JSON, settings: JSON) {
        let namespaces = Dictionary(settings.namespaces.array.compactMap { item in item.ns.string.map { ($0, item) } }) { first, _ in first }
        isWritable = settings.writable.bool != false
        providers = directory.array.compactMap { item in
            guard let id = item.provider.string, let ns = item.settingsNs.string else { return nil }
            let path = item.settingsPath.array.compactMap(\.string)
            let profile = path.reduce(namespaces[ns]?["value"] ?? .null) { $0[$1] }
            let endpointKeys = Set(item.baseURLEnv.array.compactMap(\.string))
            let native = item.nativeAuth.env.array.compactMap(\.string)
            let named = profile.apiKeyEnv.string.flatMap { $0.isEmpty ? nil : $0 }
            return ModelProvider(
                id: id, name: item.displayName.localized ?? id, settingsNamespace: ns, settingsPath: path,
                // DSH's `declared` only tells custom providers from the catalog's. What sets a
                // provider up is its entry in the settings; one without a path owns all of them.
                isConfigured: namespaces[ns] != nil && (path.isEmpty || !profile.isNull),
                namedKey: named ?? (id == "deepseek-official" ? "DEEPSEEK_API_KEY" : nil),
                nativeKeys: native.filter { !endpointKeys.contains($0) },
                usesAccount: named == nil && (id == "deepseek-account" || (native.isEmpty && item.nativeAuth.oauth.bool == true))
            )
        }
        let added = namespaces[Self.addedNamespace]
        revision = added?.revision.int
        protocols = added.map { Self.protocols(in: $0.schema) } ?? []
    }

    /// Adds what `credentials/describe` says about `keyReferences`.
    mutating func apply(keys: JSON) {
        for index in providers.indices where providers[index].isConfigured {
            let provider = providers[index]
            guard !provider.usesAccount else { providers[index].access = .account; continue }
            let state = keys[provider.keyReference]
            let references = provider.namedKey.map { [$0] } ?? provider.nativeKeys
            providers[index].access = if state.configured.bool == true, state.source.string == "file", references.contains(provider.keyReference) {
                .stored
            } else if references.contains(where: { keys[$0].configured.bool == true }) { .computer } else { .missing }
            // A provider whose settings name no key yet also needs its settings changed.
            providers[index].acceptsKey = state.writable.bool == true && (provider.namedKey != nil || (isWritable && !provider.settingsPath.isEmpty))
        }
    }

    private static func protocols(in schema: JSON) -> [String] {
        func node(_ reference: JSON) -> JSON { reference.int.map { schema.refs[String($0)] } ?? .null }
        let profile = node(node(node(schema.uid).dict.providers).inner)
        return node(profile.dict.api).list.array.compactMap { node($0)["value"].string }
    }
}

/// A model an endpoint offers, or one typed in by its id.
struct OfferedModel: Identifiable, Hashable, Sendable {
    var id: String
    var name: String?
    /// The facts DSH keeps with the model, as the endpoint gave them.
    private var facts: [String: JSON] = [:]

    init(id: String) { self.id = id }

    init?(_ item: JSON) {
        guard let id = item.id.string, !id.isEmpty else { return nil }
        self.id = id
        name = item.name.string
        facts = ["name": item.name, "contextWindow": item.contextWindow, "maxTokens": item.maxTokens, "input": item.inputModalities].filter { !$0.value.isNull }
    }

    /// How DSH's settings list this model.
    var entry: JSON { .object(facts.merging(["id": JSON(id)]) { $1 }) }
}

extension MacSession {
    func loadProviders() async throws -> ProviderDirectory {
        async let listed = call("llm/listConfigurableProviders")
        async let settings = call("settings/describe")
        var directory = try await ProviderDirectory(directory: listed, settings: settings)
        // DSH describes at most 64 keys at a time.
        var rest = directory.keyReferences[...]
        var keys: [String: JSON] = [:]
        while !rest.isEmpty {
            let states = try await call("credentials/describe", ["refs": .array(rest.prefix(64).map { JSON($0) })])
            keys.merge(states.object) { $1 }
            rest = rest.dropFirst(64)
        }
        directory.apply(keys: .object(keys))
        return directory
    }

    /// Writes a new provider into DSH's settings. Its key is stored separately, by `setKey`.
    func addProvider(_ id: String, profile: JSON, to directory: ProviderDirectory) async throws {
        do {
            try await call("settings/mutate", JSON(compact: [
                "ns": JSON(ProviderDirectory.addedNamespace),
                "ops": [["op": "set", "path": ["providers", JSON(id)], "value": profile]],
                "expectedRevision": directory.revision.map { JSON($0) },
            ]))
        } catch BridgeError.remote("settings/conflict", _) {
            throw BridgeError.failed(String(localized: "DSH's settings changed on your computer in the meantime. Close this and add the provider again."))
        }
    }

    func setKey(_ key: String, reference: String) async throws {
        try await call("credentials/set", ["ref": JSON(reference), "value": JSON(key)])
    }

    /// Stores a key for a provider DSH has already, naming it in the provider's settings when they name none.
    func setKey(_ key: String, for provider: ModelProvider) async throws {
        if provider.namedKey == nil {
            let path = (provider.settingsPath + ["apiKeyEnv"]).map { JSON($0) }
            try await call("settings/mutate", ["ns": JSON(provider.settingsNamespace), "ops": [["op": "set", "path": .array(path), "value": JSON(provider.keyReference)]]])
        }
        try await setKey(key, reference: provider.keyReference)
    }

    func offeredModels(address: String, api: String, key: String) async throws -> [OfferedModel] {
        let request = JSON(compact: ["baseURL": JSON(address), "api": JSON(api), "apiKey": key.isEmpty ? nil : JSON(key)])
        return try await call("llm/discoverModels", ["settingsNs": JSON(ProviderDirectory.addedNamespace), "request": request]).array.compactMap(OfferedModel.init)
    }
}
