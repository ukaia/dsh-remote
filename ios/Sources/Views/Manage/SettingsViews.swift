import SwiftUI

/// One group of DSH settings, described by the schema DSH sends.
struct SettingsGroup: Identifiable, Hashable {
    struct Field: Identifiable, Hashable {
        enum Kind: Hashable { case toggle, number(whole: Bool, range: ClosedRange<Double>), text, choice([JSON]), secret(isSet: Bool), other }
        var id: String
        var title: String
        var detail: String?
        var kind: Kind
        var value: JSON
        var isChanged: Bool

        /// Why this app only shows the field.
        var readOnlyReason: LocalizedStringResource? {
            switch kind {
            case .secret, .other: "Change this in DSH on your computer."
            default: nil
            }
        }

        static func range(_ low: Double?, _ high: Double?) -> ClosedRange<Double> {
            let low = low ?? -.infinity
            return low...max(low, high ?? .infinity)
        }

        /// The numbers DSH accepts. Limits near the largest integer only guard against overflow, so they are left out.
        var limits: LocalizedStringResource? {
            guard case .number(_, let range) = kind, range.lowerBound.isFinite else { return nil }
            let low = range.lowerBound.formatted()
            return range.upperBound < 1e9 ? "From \(low) to \(range.upperBound.formatted())" : "\(low) or more"
        }
    }

    var id: String
    var title: String
    var fields: [Field]
    var needsRestart: Bool
    /// Off when the profile on the Mac accepts no changes.
    var isWritable = true

    init?(_ item: JSON, isWritable: Bool = true) {
        guard let ns = item.ns.string, item.autoGenerate.bool == true else { return nil }
        id = ns
        self.isWritable = isWritable
        let refs = item.schema.refs
        func node(_ reference: JSON) -> JSON { reference.int.map { refs[String($0)] } ?? .null }
        let root = node(item.schema.uid)
        title = root.meta.title.localized ?? Self.words(ns.replacing("-", with: " "))
        needsRestart = item.applies.string.map { $0 != "live" } ?? false
        let secrets = Dictionary(item.secrets.array.compactMap { secret in secret.path.array.count == 1 ? secret.path.array[0].string.map { ($0, secret["set"].bool ?? false) } : nil }) { first, _ in first }
        fields = root.dict.object.map { name, reference in
            let schema = node(reference)
            let kind: Field.Kind = if let isSet = secrets[name] { .secret(isSet: isSet) } else {
                switch schema.type.string {
                case "boolean": .toggle
                case "number": .number(whole: schema.meta.step.double == 1, range: Field.range(schema.meta.min.double, schema.meta.max.double))
                case "string": .text
                case "union":
                    if case let choices = schema.list.array.map(node), choices.allSatisfy({ $0.type.string == "const" }) { .choice(choices.map { $0["value"] }) } else { .other }
                default: .other
                }
            }
            return Field(id: name, title: Self.title(name), detail: schema.meta.description.localized, kind: kind, value: item["value"][name], isChanged: !item.user[name].isNull)
        }
        .sorted { $0.title < $1.title }
        if fields.isEmpty { return nil }
    }

    mutating func show(_ value: JSON, for field: String) {
        guard let index = fields.firstIndex(where: { $0.id == field }) else { return }
        fields[index].value = value
    }

    /// `maxOutputBytes` becomes “Max output bytes”.
    static func title(_ name: String) -> String {
        var words = ""
        for character in name {
            if character.isUppercase, !words.isEmpty, words.last?.isUppercase == false { words.append(" ") }
            words.append(character)
        }
        return Self.words(words.lowercased().replacing("_", with: " "))
    }

    private static let acronyms: Set<String> = ["ui", "api", "url", "id", "mcp", "llm", "cpu", "http", "json", "cua"]

    private static func words(_ text: String) -> String {
        text.split(separator: " ").map { acronyms.contains(String($0)) ? $0.uppercased() : String($0) }.joined(separator: " ").capitalizedFirst
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

struct SettingsListView: View {
    @Environment(MacSession.self) private var session
    @State private var query = ""

    private struct Key: Equatable { var revision: Int; var connection: ObjectIdentifier? }

    var body: some View {
        LoadingView(id: Key(revision: session.settingsRevision, connection: session.connection.map(ObjectIdentifier.init))) {
            let settings = try await session.call("settings/describe")
            return settings.namespaces.array.filter { $0.ns.string != "mcp-manager" }.compactMap { SettingsGroup($0, isWritable: settings.writable.bool != false) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        } content: { groups in
            List(groups.filter { group in query.isEmpty || group.title.localizedStandardContains(query) || group.fields.contains { $0.title.localizedStandardContains(query) } }) { group in
                NavigationLink { SettingsGroupView(group: group) } label: { Text(group.title) }
            }
            .listCanvas()
        }
        .searchable(text: $query, prompt: "Search settings")
    }
}

private struct SettingsGroupView: View {
    @State var group: SettingsGroup
    /// What DSH last reported, to return to when it refuses a change.
    @State private var saved: SettingsGroup?
    @State private var pending = 0
    @Environment(MacSession.self) private var session
    @State private var runner = ActionRunner()

    var body: some View {
        List {
            Section {
                ForEach(group.fields) { field in
                    SettingsFieldView(field: field) { value in save(field, value) } reset: { reset(field) }
                }
                .disabled(!group.isWritable)
            } footer: { if !group.isWritable { Text("DSH's settings are read-only on this computer.") } else if group.needsRestart { Text("Restart DSH on your computer for changes to take effect.") } }
        }
        .listCanvas()
        .navigationTitle(group.title).navigationBarTitleDisplayMode(.inline)
        .errorAlert(runner)
    }

    private func save(_ field: SettingsGroup.Field, _ value: JSON) {
        mutate(["op": "set", "path": [JSON(field.id)], "value": value]) { group.show(value, for: field.id) }
    }

    private func reset(_ field: SettingsGroup.Field) { mutate(["op": "unset", "path": [JSON(field.id)]]) {} }

    /// Shows the change at once and sends it without waiting for earlier ones, which DSH applies in order.
    private func mutate(_ operation: JSON, preview: () -> Void) {
        if pending == 0 { saved = group }
        pending += 1
        preview()
        runner.run {
            defer {
                pending -= 1
                if pending == 0, let saved { group = saved }
            }
            let updated = try await session.call("settings/mutate", ["ns": JSON(group.id), "ops": [operation]])
            if let next = SettingsGroup(updated, isWritable: group.isWritable) { saved = next }
        }
    }
}

private struct SettingsFieldView: View {
    let field: SettingsGroup.Field
    let save: (JSON) -> Void
    let reset: () -> Void
    @State private var text = ""
    @State private var selection: TextSelection?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch field.kind {
            case .toggle: Toggle(field.title, isOn: Binding { field.value.bool ?? false } set: { save(.bool($0)) })
            case .choice(let choices):
                Picker(field.title, selection: Binding { field.value } set: { save($0) }) {
                    if !choices.contains(field.value) { Text("Default").tag(field.value) }
                    ForEach(choices, id: \.self) { Text(Self.plain($0)).tag($0) }
                }
            case .number: entry(width: 130).keyboardType(.numbersAndPunctuation)
            case .text: entry()
            case .secret(let isSet): LabeledContent(field.title, value: isSet ? String(localized: "Set") : String(localized: "Not set"))
            case .other:
                NavigationLink {
                    ScrollView { Text(field.value.prettyText).font(.footnote.monospaced()).textSelection(.enabled).padding().frame(maxWidth: .infinity, alignment: .leading) }
                        .navigationTitle(field.title)
                } label: { Text(field.title) }
            }
            if let limits = field.limits { Text(limits).font(.footnote).foregroundStyle(.secondary) }
            if let reason = field.readOnlyReason { Text(reason).font(.footnote).foregroundStyle(.secondary) }
            if let detail = field.detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
        }
        .swipeActions { if field.isChanged { Button("Reset", systemImage: "arrow.uturn.backward", action: reset).tint(.orange) } }
    }

    private func entry(width: CGFloat? = nil) -> some View {
        LabeledContent(field.title) {
            TextField("Default", text: $text, selection: $selection)
                .multilineTextAlignment(.trailing).focused($isFocused).frame(maxWidth: width)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .onChange(of: field.value, initial: true) { text = Self.plain(field.value) }
                .onChange(of: isFocused) { _, focused in 
                    // A short value is replaced more often than it is edited.
                    if focused { selection = text.isEmpty ? nil : TextSelection(range: text.startIndex..<text.endIndex) } else { commit() }
                }
                .onSubmit(commit)
        }
    }

    private func commit() {
        guard text != Self.plain(field.value) else { return }
        if text.isEmpty { return reset() }
        if case .number(let whole, let range) = field.kind {
            guard let number = Double(text), range.contains(number), !whole || number == number.rounded() else { text = Self.plain(field.value); return }
            save(.number(number))
        } else {
            save(JSON(text))
        }
    }

    private static func plain(_ value: JSON) -> String {
        switch value {
        case .string(let text): text
        case .null: ""
        default: String(decoding: value.encoded(), as: UTF8.self)
        }
    }
}
