import Foundation

/// A provider's balance and usage history as the Mac's `bridge/providerAccount`
/// endpoint reports it. Only what the bridge sends is kept: a missing balance or
/// usage stays unknown instead of turning into zero.
struct ProviderAccount: Identifiable, Hashable, Sendable {
    enum Status: String, Hashable, Sendable {
        case ready, unsupported, unavailable
    }

    /// What the bridge can ask this provider for. Missing capabilities are false,
    /// so the app never shows a reading the provider is not known to support.
    struct Capabilities: Hashable, Sendable {
        var tokenUsage = false
        var balance = false
        var history = false
    }

    struct Money: Hashable, Sendable {
        var amount: Decimal
        var currency: String
    }

    struct BalanceEntry: Identifiable, Hashable, Sendable {
        var id: String
        var label: String
        var amount: Decimal
        var currency: String
        /// The amount this entry's allowance started with, when the provider says.
        var allowance: Decimal?
        var from: Date?
        var until: Date?
    }

    /// How much of an allowance is left. `remainingPercent` is 0...100.
    struct Limit: Identifiable, Hashable, Sendable {
        var id: String
        var label: String
        var remainingPercent: Double
        var resetsAt: Date?
    }

    /// Current providers send entries (with labels, allowances and validity) and
    /// limits; legacy Ollama accounts send only limits plus an optional purchased
    /// entry. Both use the same fields.
    struct Balance: Hashable, Sendable {
        var entries: [BalanceEntry]
        var limits: [Limit]
    }

    /// The period the bridge can report usage for.
    enum Range: String, CaseIterable, Identifiable, Hashable, Sendable {
        case day = "24h"
        case week = "7d"
        case month = "30d"

        var id: String { rawValue }

        var title: LocalizedStringResource {
            switch self {
            case .day: "24 hours"
            case .week: "7 days"
            case .month: "30 days"
            }
        }
    }

    struct Usage: Hashable, Sendable {
        struct Model: Identifiable, Hashable, Sendable {
            var name: String
            var requestCount: Int
            var cost: Money?
            var inputTokens: Int?
            var cachedInputTokens: Int?
            var outputTokens: Int?

            var id: String { name }
        }

        var range: ProviderAccount.Range?
        var from: Date?
        var until: Date?
        var requestCount: Int
        var cost: Money?
        var inputTokens: Int?
        var cachedInputTokens: Int?
        var outputTokens: Int?
        var models: [Model]

        /// `inputTokens` already includes cached input, so the total is input
        /// plus output. Nil when either side is missing, rather than guessing.
        var totalTokens: Int? {
            guard let input = inputTokens, let output = outputTokens else { return nil }
            return input + output
        }
    }

    var provider: String
    var name: String
    var status: Status
    /// When the bridge checked the provider. Milliseconds or ISO 8601, as DSH sends.
    var checkedAt: Date?
    var capabilities: Capabilities
    /// A short explanation from the bridge. It is shown as plain text, never as markup.
    var problem: String?
    /// Only HTTPS links are kept.
    var usageURL: URL?
    var topUpURL: URL?
    var balance: Balance?
    var usage: Usage?

    var id: String { provider }

    /// The tightest provider-reported limit or included-credit allowance. A
    /// provider with session and weekly limits is constrained by the lower one.
    var remainingAllowancePercent: Double? {
        guard let balance else { return nil }
        let limits = balance.limits.compactMap { limit -> Double? in
            guard limit.remainingPercent.isFinite else { return nil }
            return min(max(limit.remainingPercent, 0), 100)
        }
        let allowances = balance.entries.compactMap { entry -> Double? in
            guard let allowance = entry.allowance, allowance > 0 else { return nil }
            let percent = NSDecimalNumber(decimal: entry.amount).doubleValue / NSDecimalNumber(decimal: allowance).doubleValue * 100
            guard percent.isFinite else { return nil }
            return min(max(percent, 0), 100)
        }
        return (limits + allowances).min()
    }

    private init(provider: String, name: String, problem: String) {
        self.provider = provider
        self.name = name
        status = .unsupported
        checkedAt = nil
        capabilities = Capabilities()
        self.problem = problem
        usageURL = nil
        topUpURL = nil
        balance = nil
        usage = nil
    }

    /// An older plug-in does not know the provider-account endpoint. Present that
    /// as unsupported, with an update instruction, rather than a load failure.
    static func unsupported(provider: String, name: String, problem: String) -> ProviderAccount {
        ProviderAccount(provider: provider, name: name, problem: problem)
    }

    init?(_ json: JSON) {
        // Provider and status identify the reply; everything else can be absent.
        guard let provider = json.provider.string, !provider.isEmpty,
              let status = Status(rawValue: json.status.string ?? "") else { return nil }
        self.provider = provider
        name = Self.text(json.name) ?? provider
        self.status = status
        checkedAt = json.checkedAt.date
        capabilities = Capabilities(
            tokenUsage: json.capabilities.tokenUsage.bool ?? false,
            balance: json.capabilities.balance.bool ?? false,
            history: json.capabilities.history.bool ?? false
        )
        problem = Self.text(json.problem)
        usageURL = Self.httpsURL(json.usageUrl)
        topUpURL = Self.httpsURL(json.topUpUrl)
        balance = json.balance.object.isEmpty ? nil : Balance(json.balance)
        usage = json.usage.object.isEmpty ? nil : Usage(json.usage)
    }
}

// MARK: - Reading the reply

private extension ProviderAccount {
    /// Wire decimals always use a dot; the phone's locale must not change "12.34" to 12.
    static let posix = Locale(identifier: "en_US_POSIX")

    static func text(_ value: JSON) -> String? {
        guard let text = value.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    static func decimal(_ value: JSON) -> Decimal? {
        if let text = text(value) { return Decimal(string: text, locale: posix) }
        // The bridge sends decimal strings, but older replies may use JSON numbers.
        if let number = value.double { return Decimal(number) }
        return nil
    }

    static func httpsURL(_ value: JSON) -> URL? {
        guard let text = text(value), let url = URL(string: text), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

private extension ProviderAccount.BalanceEntry {
    init?(_ json: JSON, fallbackID: String) {
        guard let amount = ProviderAccount.decimal(json.amount), let currency = ProviderAccount.text(json.currency) else { return nil }
        let id = ProviderAccount.text(json.id) ?? fallbackID
        self.init(
            id: id,
            label: ProviderAccount.text(json.label) ?? id,
            amount: amount,
            currency: currency,
            allowance: ProviderAccount.decimal(json.allowance),
            from: json.from.date,
            until: json.until.date
        )
    }
}

private extension ProviderAccount.Limit {
    init?(_ json: JSON, fallbackID: String) {
        guard let remaining = json.remainingPercent.double else { return nil }
        let id = ProviderAccount.text(json.id) ?? fallbackID
        self.init(
            id: id,
            label: ProviderAccount.text(json.label) ?? id,
            remainingPercent: remaining,
            resetsAt: json.resetsAt.date
        )
    }
}

private extension ProviderAccount.Balance {
    init(_ json: JSON) {
        self.init(
            entries: json.entries.array.enumerated().compactMap { index, item in
                ProviderAccount.BalanceEntry(item, fallbackID: "entry-\(index)")
            },
            limits: json.limits.array.enumerated().compactMap { index, item in
                ProviderAccount.Limit(item, fallbackID: "limit-\(index)")
            }
        )
    }
}

private extension ProviderAccount.Money {
    init?(_ json: JSON) {
        guard let amount = ProviderAccount.decimal(json.amount), let currency = ProviderAccount.text(json.currency) else { return nil }
        self.init(amount: amount, currency: currency)
    }
}

private extension ProviderAccount.Usage.Model {
    init?(_ json: JSON) {
        guard let name = ProviderAccount.text(json.name) else { return nil }
        self.init(
            name: name,
            requestCount: json.requestCount.int ?? 0,
            cost: ProviderAccount.Money(json.cost),
            inputTokens: json.inputTokens.int,
            cachedInputTokens: json.cachedInputTokens.int,
            outputTokens: json.outputTokens.int
        )
    }
}

private extension ProviderAccount.Usage {
    init(_ json: JSON) {
        self.init(
            range: json.range.string.flatMap(ProviderAccount.Range.init(rawValue:)),
            from: json.from.date,
            until: json.until.date,
            requestCount: json.requestCount.int ?? 0,
            cost: ProviderAccount.Money(json.cost),
            inputTokens: json.inputTokens.int,
            cachedInputTokens: json.cachedInputTokens.int,
            outputTokens: json.outputTokens.int,
            models: json.models.array.compactMap(ProviderAccount.Usage.Model.init)
        )
    }
}

// MARK: - Formatting

extension ProviderAccount {
    /// Formats a decimal amount in its currency. Uses the phone's locale and
    /// currency conventions; the tests pass an explicit locale to stay deterministic.
    static func format(_ amount: Decimal, currency: String, locale: Locale = .autoupdatingCurrent) -> String {
        amount.formatted(.currency(code: currency).locale(locale))
    }

    /// "75%" or "33.5%" without trailing zeros, for an allowance's remaining share.
    static func formatRemaining(_ percent: Double, locale: Locale = .autoupdatingCurrent) -> String {
        let value = min(max(percent, 0), 100)
        return value.formatted(.number.precision(.fractionLength(0...1)).locale(locale)) + "%"
    }
}

extension ProviderAccount.Money {
    func formatted(locale: Locale = .autoupdatingCurrent) -> String {
        ProviderAccount.format(amount, currency: currency, locale: locale)
    }
}
