import SwiftUI

/// What a chat and its subagents probably cost, in the Usage sheet.
struct ChatCostSection: View {
    let estimate: CostEstimate.Chat
    /// A price was set, so the estimate is out of date.
    let changed: () -> Void

    var body: some View {
        Section {
            CostRow(title: "This chat", total: estimate.own)
            if let subagents = estimate.subagents, subagents.models.contains(where: { !$0.isBilledElsewhere }) {
                CostRow(title: "Subagents", total: subagents)
            }
            NavigationLink("Models and Prices") {
                List {
                    CostModelsSection(title: "This chat", models: estimate.own.models, changed: changed)
                    if let subagents = estimate.subagents { CostModelsSection(title: "Subagents", models: subagents.models, changed: changed) }
                }
                .listCanvas()
                .navigationTitle("Models and Prices").navigationBarTitleDisplayMode(.inline)
            }
        } header: {
            Text("Estimated cost")
        } footer: {
            CostFooter(unpriced: estimate.unpriced, leavesOutUse: estimate.models.contains(where: \.isBilledElsewhere))
        }
    }
}

/// What a provider's use through DSH probably cost lately, on its account screen.
struct ProviderCostSection: View {
    let provider: String
    let refresh: Int
    @Environment(MacSession.self) private var session
    @State private var estimate: CostEstimate.Provider?
    @State private var error: String?
    @State private var revision = 0

    private struct Key: Equatable { var refresh: Int; var revision: Int }

    var body: some View {
        Group {
            if let estimate, !estimate.isBilledElsewhere {
                Section {
                    CostRow(title: "Today", total: estimate.today)
                    CostRow(title: "Last 7 days", total: estimate.week)
                    CostRow(title: "Last 30 days", total: estimate.month)
                } header: {
                    Text("Estimated cost")
                } footer: {
                    CostFooter(unpriced: estimate.month.unpriced, leavesOutUse: false, isProvider: true)
                }
                if !estimate.month.models.isEmpty { CostModelsSection(title: "Models, last 30 days", models: estimate.month.models, changed: { revision += 1 }) }
            } else if let error {
                Section("Estimated cost") { Text(error).font(.footnote).foregroundStyle(.secondary) }
            } else if estimate == nil {
                Section("Estimated cost") {
                    HStack(spacing: 8) { ProgressView(); Text("Adding up your chats…").foregroundStyle(.secondary) }.accessibilityElement(children: .combine)
                }
            }
        }
        .task(id: Key(refresh: refresh, revision: revision)) { await load() }
    }

    private func load() async {
        do {
            estimate = try await session.costEstimate(ofProvider: provider)
            error = estimate == nil ? String(localized: "DSH sent a reply this app can't read.") : nil
        } catch is CancellationError {} catch BridgeError.remote("bridge/unsupported", _) {
            error = String(localized: "Update the DSH Remote plug-in on your computer to see estimated cost.")
        } catch {
            if !Task.isCancelled, estimate == nil { self.error = error.localizedDescription }
        }
    }
}

private struct CostRow: View {
    let title: LocalizedStringKey
    let total: CostEstimate.Total

    var body: some View {
        LabeledContent(title) {
            if let amount = total.amount {
                Text(CostEstimate.format(amount)).monospacedDigit()
            } else if total.unpriced > 0 {
                Text("Price unknown")
            } else if total.requests > 0 {
                Text("Covered by a plan")
            } else {
                Text("No use")
            }
        }
    }
}

private struct CostFooter: View {
    let unpriced: Int
    let leavesOutUse: Bool
    var isProvider = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Worked out from tokens and list prices, in US dollars. The real bill can differ.")
            if isProvider { Text("Only chats DSH still has are counted, not other apps that use your key.") }
            if unpriced > 0 { Text("^[\(unpriced) request](inflect: true) left out because the price isn't known. Choose the model to set it.") }
            if leavesOutUse { Text("Models that report their own cost or run on your network are left out.") }
        }
    }
}

/// Each model's share and price. Choosing one sets its price.
private struct CostModelsSection: View {
    let title: LocalizedStringKey
    let models: [CostEstimate.Model]
    let changed: () -> Void

    var body: some View {
        Section {
            ForEach(models) { model in
                if model.isBilledElsewhere { CostModelRow(model: model) } else { PricedModelRow(model: model, changed: changed) }
            }
        } header: { Text(title) }
    }
}

/// Presents its own editor: a sheet on a `Section` belongs to every row in it.
private struct PricedModelRow: View {
    let model: CostEstimate.Model
    let changed: () -> Void
    @State private var isEditing = false

    var body: some View {
        Button { isEditing = true } label: { CostModelRow(model: model).contentShape(.rect) }
            .buttonStyle(.plain).accessibilityHint("Sets this model's price")
            .sheet(isPresented: $isEditing) { PriceEditor(model: model, saved: changed) }
    }
}

private struct CostModelRow: View {
    let model: CostEstimate.Model
    @Environment(MacSession.self) private var session

    var body: some View {
        LabeledContent {
            switch model.origin {
            case .account: Text("Reports its own cost")
            case .local: Text("No cost per token")
            case .none: Text("Set Price").foregroundStyle(.tint)
            case .dsh, .custom: if let amount = model.amount { Text(CostEstimate.format(amount)).monospacedDigit() }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.modelName(ModelChoice(provider: model.provider, model: model.model)))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts = [String(AttributedString(localized: "^[\(model.requests) request](inflect: true)").characters), String(localized: "\(model.tokens.formatted(.number.notation(.compactName))) tokens")]
        if model.origin == .custom { parts.append(String(localized: "Your price")) }
        if model.isPlan, model.amount != nil { parts.append(String(localized: "Plan; API equivalent")) }
        return parts.joined(separator: " · ")
    }
}

private struct PriceEditor: View {
    let model: CostEstimate.Model
    let saved: () -> Void
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var runner = ActionRunner()
    @State private var input: Double?
    @State private var output: Double?
    @State private var cacheRead: Double?
    @State private var cacheWrite: Double?

    init(model: CostEstimate.Model, saved: @escaping () -> Void) {
        self.model = model
        self.saved = saved
        _input = State(initialValue: model.price?.input)
        _output = State(initialValue: model.price?.output)
        _cacheRead = State(initialValue: model.price?.cacheRead)
        _cacheWrite = State(initialValue: model.price?.cacheWrite)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RateField(title: "Input", rate: $input)
                    RateField(title: "Output", rate: $output)
                    RateField(title: "Cached input", rate: $cacheRead)
                    RateField(title: "Cache writing", rate: $cacheWrite)
                } header: {
                    Text("US dollars for 1M tokens")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your price is used for everything this model did, earlier and later.")
                        if model.price?.hasTiers == true { Text("DSH's own price also counts that long requests to this model cost more.") }
                    }
                }
                if model.origin == .custom {
                    Section { Button("Remove My Price", role: .destructive) { save(nil) }.disabled(runner.isBusy) }
                }
            }
            .listCanvas()
            .navigationTitle(session.modelName(ModelChoice(provider: model.provider, model: model.model))).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", systemImage: "checkmark") { save(price) }.disabled(price == nil || runner.isBusy) }
            }
            .errorAlert(runner)
        }
        // At medium height the button that removes a price is out of sight.
        .presentationDetents(model.origin == .custom ? [.large] : [.medium, .large])
    }

    /// Input and output are needed; most models without a cache price have no cache.
    private var price: CostEstimate.Price? {
        guard let input, let output, [input, output, cacheRead ?? 0, cacheWrite ?? 0].allSatisfy({ $0 >= 0 }) else { return nil }
        return .init(input: input, output: output, cacheRead: cacheRead ?? 0, cacheWrite: cacheWrite ?? 0)
    }

    private func save(_ price: CostEstimate.Price?) {
        runner.run {
            try await session.setPrice(price, provider: model.provider, model: model.model)
            saved()
            dismiss()
        }
    }
}

private struct RateField: View {
    let title: LocalizedStringKey
    @Binding var rate: Double?

    var body: some View {
        LabeledContent(title) {
            TextField(title, value: $rate, format: .number.precision(.fractionLength(0...4)), prompt: Text(verbatim: "0"))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
        }
    }
}
