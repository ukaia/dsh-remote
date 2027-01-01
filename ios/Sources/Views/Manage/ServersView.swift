import SwiftUI

struct ServersView: View {
    @Environment(MacSession.self) private var session
    @State private var servers: [Server]?
    @State private var runner = ActionRunner()
    @State private var isAdding = false
    @State private var removing: Server?
    @State private var rail: CGFloat = 0

    struct Server: Identifiable, Hashable {
        var id: String { name }
        var name: String
        var state: String
        var problem: String?
        /// Listed in DSH's own settings, so it can be changed here.
        var isConfigured: Bool
    }

    var body: some View {
        List(servers ?? []) { server in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                    Text(Self.stateName(server.state)).font(.footnote).foregroundStyle(Self.color(server.state))
                    if let problem = server.problem { Text(problem).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                }
                Spacer()
                if !server.isConfigured {
                    Text("Managed on your Mac").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Toggle("Enabled", isOn: Binding { server.state != "disabled" } set: { set(server, enabled: $0) }).labelsHidden()
                }
            }
            .swipeActions {
                if server.isConfigured { Button("Remove", systemImage: "trash") { removing = server }.tint(.red) }
                if server.state != "disabled" { Button("Restart", systemImage: "arrow.clockwise") { runner.run { try await session.call("mcpManager/restart", ["name": JSON(server.name)]) } }.tint(.blue) }
            }
        }
        .listCanvas()
        .overlay {
            if servers == nil { ProgressView() } else if servers?.isEmpty == true { ContentUnavailableView("No MCP servers", systemImage: SettingsPage.servers.symbol, description: Text("Servers give DSH extra tools.")) }
        }
        .railAction("Add Server", systemImage: "plus", isDisabled: !session.isOnline, rail: $rail) { isAdding = true }
        .toolbar {
            if rail == 0 {
                ToolbarItem(placement: .topBarTrailing) { Button("Add Server", systemImage: "plus") { isAdding = true }.disabled(!session.isOnline) }
            }
        }
        .sheet(isPresented: $isAdding) { AddServerView() }
        .confirmationDialog("Remove \(removing?.name ?? "")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { server in
            Button("Remove Server", role: .destructive) {
                runner.run { try await session.call("settings/mutate", ["ns": "mcp-manager", "ops": [["op": "unset", "path": ["servers", JSON(server.name)]]]]) }
            }
        }
        .errorAlert(runner)
        .task(id: session.connection.map(ObjectIdentifier.init)) {
            do {
                guard let stream = try await session.connection?.open("mcpManager/watch") else { return }
                for try await list in stream.items {
                    servers = list.array.compactMap { item in
                        item.name.string.map { Server(name: $0, state: item.status.state.string ?? "", problem: item.status.lastError.string ?? item.status.error.string, isConfigured: item.configured.bool ?? false) }
                    }
                }
            } catch is CancellationError {} catch { servers = servers ?? []; runner.error = error.localizedDescription }
        }
    }

    private func set(_ server: Server, enabled: Bool) {
        runner.run { try await session.call("settings/update", ["ns": "mcp-manager", "patch": ["servers": .object([server.name: ["enabled": JSON(booleanLiteral: enabled)]])]]) }
    }

    private static func stateName(_ state: String) -> String {
        switch state {
        case "ready", "connected", "open": String(localized: "Connected")
        case "disabled": String(localized: "Off")
        case "waiting-credentials": String(localized: "Needs a credential")
        case "waiting-authorization": String(localized: "Needs you to sign in on your Mac")
        case "": String(localized: "Unknown")
        default: state.replacing("-", with: " ").localizedCapitalized
        }
    }

    private static func color(_ state: String) -> Color {
        switch state {
        case "ready", "connected", "open": Theme.success
        case "failed", "closed", "waiting-credentials", "waiting-authorization": Theme.warning
        default: .secondary
        }
    }
}

private struct AddServerView: View {
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var runner = ActionRunner()
    @State private var name = ""
    @State private var isRemote = false
    @State private var command = ""
    @State private var url = ""

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Name", text: $name) } footer: { Text("Up to 32 letters, numbers, hyphens, and underscores.") }
                Section {
                    Picker("Type", selection: $isRemote) { Text("Runs on your Mac").tag(false); Text("Web address").tag(true) }
                    if isRemote {
                        TextField("https://", text: $url).keyboardType(.URL)
                    } else {
                        TextField("Command and arguments", text: $command, axis: .vertical).font(.body.monospaced())
                    }
                } footer: { Text(isRemote ? "Servers that need a sign-in finish it on your Mac." : "This command runs on your Mac with your account.") }
            }
            .listCanvas()
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle("Add MCP Server").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add", systemImage: "checkmark", action: add).disabled(!isComplete || runner.isBusy) }
            }
            .errorAlert(runner)
        }
    }

    private var isComplete: Bool {
        ServerName.isValid(name.trimmingCharacters(in: .whitespaces)) && (isRemote ? URL(string: url)?.scheme?.hasPrefix("http") == true : !command.allSatisfy(\.isWhitespace))
    }

    private func add() {
        runner.run {
            let words = CommandLineWords.split(command)
            let server: JSON = isRemote
                ? ["transport": "streamable-http", "url": JSON(url), "enabled": true]
                : ["transport": "stdio", "command": JSON(words[0]), "args": .array(words.dropFirst().map { JSON($0) }), "enabled": true]
            let key = name.trimmingCharacters(in: .whitespaces)
            let current = try await session.call("settings/describe").namespaces.array.first { $0.ns.string == "mcp-manager" }
            guard current?.value.servers[key].isNull != false else { throw BridgeError.failed("There is already a server with this name.") }
            try await session.call("settings/update", ["ns": "mcp-manager", "patch": ["servers": .object([key: server])]])
            dismiss()
        }
    }
}

/// The names DSH accepts for an MCP server.
enum ServerName {
    static func isValid(_ name: String) -> Bool { name.wholeMatch(of: /[A-Za-z0-9_-]{1,32}/) != nil }
}

/// Splits a command the way a shell does, honoring quotes.
enum CommandLineWords {
    static func split(_ text: String) -> [String] {
        var words: [String] = []
        var word = ""
        var quote: Character?
        var hasWord = false
        var isEscaped = false
        for character in text {
            if isEscaped { word.append(character); isEscaped = false; continue }
            if character == "\\", quote != "'" { isEscaped = true; hasWord = true; continue }
            if let open = quote { if character == open { quote = nil } else { word.append(character) }; continue }
            if character == "\"" || character == "'" { quote = character; hasWord = true; continue }
            if character.isWhitespace {
                if hasWord { words.append(word); word = ""; hasWord = false }
                continue
            }
            word.append(character)
            hasWord = true
        }
        if hasWord { words.append(word) }
        return words
    }
}
