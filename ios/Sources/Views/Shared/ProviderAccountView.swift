import SwiftUI

/// A provider's balance and usage history, on its own screen.
///
/// The bridge is asked only for this provider, and only while the screen is on
/// screen. Account data is never stored; reopening the screen asks again.
struct ProviderAccountView: View {
    let provider: String
    let name: String
    @Environment(MacSession.self) private var session

    @State private var account: ProviderAccount?
    @State private var error: String?
    @State private var loading: Request?
    @State private var request = Request()
    /// Kept separate from `account` so the range picker stays put while a new
    /// range loads and disappears only when the provider loses history support.
    @State private var supportsHistory = false
    @State private var runner = ActionRunner()

    private struct Request: Equatable {
        var range: ProviderAccount.Range = .week
        var refresh = false
        var attempt = 0
    }

    static let updatePlugInProblem = String(localized: "Update the DSH Remote plug-in on your computer to see account usage and balances.")

    var body: some View {
        List {
            if supportsHistory { rangePicker }
            if let account {
                content(account)
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn't load account", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") {
                        request = Request(range: request.range, refresh: false, attempt: request.attempt + 1)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityLabel("Loading account")
            }
        }
        .listCanvas()
        .navigationTitle(account?.name ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    request = Request(range: request.range, refresh: true, attempt: request.attempt + 1)
                }
                .disabled(loading != nil)
                .accessibilityLabel("Refresh account")
            }
        }
        .task(id: request) { await load(request) }
        .errorAlert(runner)
    }

    // MARK: - Fetching

    private func load(_ request: Request) async {
        loading = request
        // A range change starts fresh so last range's numbers never sit under a
        // new selection. A refresh keeps the current readings visible until the
        // new ones arrive.
        if !request.refresh {
            account = nil
            error = nil
        } else if account == nil {
            // Retrying from the error screen: show the spinner, not the old error.
            error = nil
        }
        defer { if loading == request { loading = nil } }
        do {
            let arguments = JSON(compact: [
                "provider": JSON(provider),
                "range": JSON(request.range.rawValue),
                "refresh": request.refresh ? JSON(true) : nil,
            ])
            let reply = try await session.call("bridge/providerAccount", arguments)
            guard !Task.isCancelled else { return }
            guard let parsed = ProviderAccount(reply) else {
                throw BridgeError.failed("DSH sent an account reply this app can't read.")
            }
            account = parsed
            error = nil
            supportsHistory = parsed.status == .ready && parsed.capabilities.history
        } catch BridgeError.remote("bridge/unsupported", _) {
            account = .unsupported(provider: provider, name: name, problem: Self.updatePlugInProblem)
            error = nil
            supportsHistory = false
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if request.refresh, account != nil {
                // Keep what is already on screen and say why it didn't update.
                runner.error = error.localizedDescription
            } else {
                self.error = error.localizedDescription
                account = nil
            }
        }
    }

    // MARK: - Sections

    private var rangePicker: some View {
        Section {
            Picker("Time range", selection: Binding {
                request.range
            } set: { range in
                guard range != request.range else { return }
                // A range change is a fresh read, never a cache-bypassing
                // refresh, and it replaces the previous range's numbers.
                request = Request(range: range, refresh: false, attempt: request.attempt + 1)
            }) {
                ForEach(ProviderAccount.Range.allCases) { range in
                    // Short labels stay readable in a closed Duo or at large text
                    // sizes; VoiceOver gets the full period.
                    Text(verbatim: range.rawValue).tag(range).accessibilityLabel(Text(range.title))
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Time range")
            .disabled(loading != nil)
        }
    }

    @ViewBuilder private func content(_ account: ProviderAccount) -> some View {
        if account.status == .ready {
            if let problem = account.problem {
                Section {
                    Label {
                        Text(problem).font(.subheadline).foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                    }
                }
            }
            if account.capabilities.balance { balanceSection(account) }
            // Account usage history is only reported when the provider supports
            // it (Ollama Cloud). DeepSeek reports a balance only, even though
            // DSH can read token usage from its chats; don't call that "missing".
            if account.capabilities.history || account.usage != nil { usageSection(account) }
            if !account.capabilities.balance, !account.capabilities.history, account.usage == nil {
                Section {
                    Text("This provider doesn't report a balance or usage.").foregroundStyle(.secondary)
                }
            }
        } else {
            statusSection(account)
        }
        ProviderCostSection(provider: provider, refresh: request.attempt)
        footerSection(account)
    }

    private func statusSection(_ account: ProviderAccount) -> some View {
        let isUnsupported = account.status == .unsupported
        return Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isUnsupported ? "No balance from this provider" : "Account data is unavailable")
                        .font(.subheadline.weight(.semibold))
                    Text(account.problem ?? (isUnsupported
                        ? String(localized: "DSH has no balance or usage adapter for this provider.")
                        : String(localized: "The provider didn't answer. Refresh to try again.")))
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: isUnsupported ? "minus.circle" : "exclamationmark.triangle")
                    .foregroundStyle(isUnsupported ? Theme.secondaryLabel : Theme.warning)
            }
        }
    }

    @ViewBuilder private func balanceSection(_ account: ProviderAccount) -> some View {
        Section {
            if let balance = account.balance {
                if balance.entries.isEmpty, balance.limits.isEmpty {
                    // An explicit empty list (for example, a DeepSeek account
                    // with no wallets) is not the same as a failed balance.
                    Text("No balances reported.").foregroundStyle(.secondary)
                } else {
                    ForEach(balance.entries) { entry in
                        LabeledContent {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(ProviderAccount.format(entry.amount, currency: entry.currency))
                                    .monospacedDigit()
                                if let allowance = entry.allowance {
                                    Text("Allowance \(ProviderAccount.format(allowance, currency: entry.currency))")
                                        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.label)
                                if let period = period(from: entry.from, until: entry.until) {
                                    Text(period).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    ForEach(balance.limits) { limit in
                        VStack(alignment: .leading, spacing: 3) {
                            LabeledContent(limit.label) {
                                Text("\(ProviderAccount.formatRemaining(limit.remainingPercent)) remaining").monospacedDigit()
                            }
                            if let resetsAt = limit.resetsAt {
                                Text("Resets \(resetsAt, format: .dateTime.month(.abbreviated).day().hour().minute())")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } else {
                Text("Not reported.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Balance")
        }
    }

    @ViewBuilder private func usageSection(_ account: ProviderAccount) -> some View {
        Section {
            if let usage = account.usage {
                if account.capabilities.history {
                    LabeledContent("Requests") { Text(usage.requestCount, format: .number) }
                    if let cost = usage.cost {
                        LabeledContent("Cost") { Text(cost.formatted()).monospacedDigit() }
                    }
                }
                if account.capabilities.tokenUsage {
                    if let total = usage.totalTokens {
                        LabeledContent("Total tokens") { Text(total, format: .number.notation(.compactName)) }
                    }
                    if let input = usage.inputTokens {
                        LabeledContent("Input tokens") { Text(input, format: .number.notation(.compactName)) }
                    }
                    if let cached = usage.cachedInputTokens {
                        LabeledContent("Cached input") { Text(cached, format: .number.notation(.compactName)) }
                    }
                    if let output = usage.outputTokens {
                        LabeledContent("Output tokens") { Text(output, format: .number.notation(.compactName)) }
                    }
                    if usage.inputTokens == nil, usage.cachedInputTokens == nil, usage.outputTokens == nil {
                        LabeledContent("Tokens") { Text("Not reported").foregroundStyle(.secondary) }
                    }
                }
            } else {
                Text("Not reported for this range.").foregroundStyle(.secondary)
            }
        } header: {
            Text("Usage")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let usage = account.usage, let dates = period(from: usage.from, until: usage.until) {
                    Text(dates)
                }
                if account.capabilities.tokenUsage, account.usage?.cachedInputTokens != nil {
                    Text("Cached input is included in input tokens.")
                }
            }
        }
        if account.capabilities.history || account.capabilities.tokenUsage,
           let models = account.usage?.models, !models.isEmpty {
            Section("Models") {
                ForEach(models) { model in
                    modelRow(model, capabilities: account.capabilities)
                }
            }
        }
    }

    private func modelRow(_ model: ProviderAccount.Usage.Model, capabilities: ProviderAccount.Capabilities) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(model.name)
            if capabilities.history {
                Text(requestText(model))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if capabilities.tokenUsage, let tokens = tokenDetails(input: model.inputTokens, cached: model.cachedInputTokens, output: model.outputTokens) {
                Text(tokens).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func footerSection(_ account: ProviderAccount) -> some View {
        if account.usageURL != nil || account.topUpURL != nil || account.checkedAt != nil {
            Section {
                if let url = account.usageURL { Link("Usage", destination: url) }
                if let url = account.topUpURL { Link("Add Credit", destination: url) }
                if let checkedAt = account.checkedAt {
                    LabeledContent("Checked") { ShortTime(date: checkedAt) }
                }
            }
        }
    }

    // MARK: - Text

    private func tokenDetails(input: Int?, cached: Int?, output: Int?) -> String? {
        var parts: [String] = []
        if let input { parts.append("Input \(input.formatted(.number.notation(.compactName)))") }
        if let cached { parts.append("Cached \(cached.formatted(.number.notation(.compactName)))") }
        if let output { parts.append("Output \(output.formatted(.number.notation(.compactName)))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func requestText(_ model: ProviderAccount.Usage.Model) -> String {
        let requests = "\(model.requestCount.formatted(.number)) requests"
        guard let cost = model.cost else { return requests }
        return "\(requests) · \(cost.formatted())"
    }

    /// "Sep 15 – Oct 15, 2026", "From …" or "Until …"; nil when neither date is known.
    private func period(from: Date?, until: Date?) -> String? {
        let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        let dayYear = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        switch (from, until) {
        case let (from?, until?):
            let sameYear = Calendar.current.isDate(from, equalTo: until, toGranularity: .year)
            return "\((sameYear ? day : dayYear).format(from)) – \(dayYear.format(until))"
        case let (from?, nil):
            return "From \(dayYear.format(from))"
        case let (nil, until?):
            return "Until \(dayYear.format(until))"
        default:
            return nil
        }
    }
}

/// The current chat provider's account, summarised inside the Usage sheet.
///
/// Only this chat's provider is requested, and only when the section appears.
/// The detail screen does the full loading, range picking and refreshing.
struct ProviderAccountSection: View {
    let provider: String
    let name: String
    @Environment(MacSession.self) private var session
    @State private var account: ProviderAccount?
    @State private var error: String?

    var body: some View {
        Section {
            if let account {
                summary(account)
            } else if let error {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Couldn't load account data.").font(.footnote).foregroundStyle(.secondary)
                    Text(error).font(.footnote).foregroundStyle(Theme.tertiaryLabel).lineLimit(2)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Checking account…").foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
            NavigationLink {
                ProviderAccountView(provider: provider, name: account?.name ?? name)
            } label: {
                Label("Account details", systemImage: "creditcard")
            }
            .accessibilityLabel("Account details for \(account?.name ?? name)")
        } header: {
            Text("Provider account")
        } footer: {
            Text("For \(account?.name ?? name)")
        }
        .task(id: provider) { await load() }
    }

    private func load() async {
        do {
            let reply = try await session.call(
                "bridge/providerAccount",
                ["provider": JSON(provider), "range": JSON(ProviderAccount.Range.week.rawValue)]
            )
            guard !Task.isCancelled else { return }
            account = ProviderAccount(reply)
            error = account == nil ? String(localized: "DSH sent an account reply this app can't read.") : nil
        } catch BridgeError.remote("bridge/unsupported", _) {
            account = .unsupported(provider: provider, name: name, problem: ProviderAccountView.updatePlugInProblem)
            error = nil
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    @ViewBuilder private func summary(_ account: ProviderAccount) -> some View {
        switch account.status {
        case .unsupported:
            VStack(alignment: .leading, spacing: 2) {
                Text("No balance from this provider.").font(.footnote).foregroundStyle(.secondary)
                if let problem = account.problem {
                    Text(problem).font(.footnote).foregroundStyle(Theme.tertiaryLabel).lineLimit(2)
                }
            }
        case .unavailable:
            VStack(alignment: .leading, spacing: 2) {
                Text("Account data is unavailable right now.").font(.footnote).foregroundStyle(.secondary)
                if let problem = account.problem {
                    Text(problem).font(.footnote).foregroundStyle(Theme.tertiaryLabel).lineLimit(2)
                }
            }
        case .ready:
            readySummary(account)
        }
    }

    @ViewBuilder private func readySummary(_ account: ProviderAccount) -> some View {
        if let problem = account.problem {
            Text(problem).font(.footnote).foregroundStyle(Theme.tertiaryLabel).lineLimit(2)
        }
        if account.capabilities.balance {
            if let balance = account.balance {
                ForEach(balance.entries) { entry in
                    LabeledContent(entry.label) {
                        Text(ProviderAccount.format(entry.amount, currency: entry.currency)).monospacedDigit()
                    }
                }
                ForEach(balance.limits) { limit in
                    LabeledContent(limit.label) {
                        Text("\(ProviderAccount.formatRemaining(limit.remainingPercent)) remaining").monospacedDigit()
                    }
                }
                if balance.entries.isEmpty, balance.limits.isEmpty {
                    Text("No balances reported.").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("Balance not reported.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        // DeepSeek's capability list has tokenUsage without history, but the
        // bridge never sends account usage for it. Only call usage missing when
        // history was promised or some usage data actually arrived.
        if account.capabilities.history || account.usage != nil {
            if let usage = account.usage {
                if account.capabilities.history {
                    LabeledContent("Requests, 7 days") { Text(usage.requestCount, format: .number) }
                    if let cost = usage.cost {
                        LabeledContent("Cost, 7 days") { Text(cost.formatted()).monospacedDigit() }
                    }
                }
                if account.capabilities.tokenUsage {
                    if let total = usage.totalTokens {
                        LabeledContent("Tokens, 7 days") { Text(total, format: .number.notation(.compactName)) }
                    } else if !account.capabilities.history {
                        // Without request history, show whichever token counts exist.
                        if let input = usage.inputTokens {
                            LabeledContent("Input tokens, 7 days") { Text(input, format: .number.notation(.compactName)) }
                        }
                        if let output = usage.outputTokens {
                            LabeledContent("Output tokens, 7 days") { Text(output, format: .number.notation(.compactName)) }
                        }
                    }
                }
            } else {
                Text("Usage not reported for 7 days.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        if !account.capabilities.balance, !account.capabilities.history, account.usage == nil {
            Text("This provider doesn't report a balance or usage.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
