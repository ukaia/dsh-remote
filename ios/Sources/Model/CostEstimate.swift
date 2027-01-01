import Foundation

/// What use through DSH probably cost in US dollars, as the plug-in works it out from the
/// tokens DSH recorded and the price of each model. Unknown prices stay unknown, never zero.
struct CostEstimate: Hashable, Sendable {
    /// US dollars per million tokens.
    struct Price: Hashable, Sendable {
        var input: Double
        var output: Double
        var cacheRead: Double
        var cacheWrite: Double
        /// Long requests cost more than this.
        var hasTiers = false
    }

    enum Origin: String, Hashable, Sendable {
        /// From DSH's price list.
        case dsh
        /// Set by the person.
        case custom
        /// The provider reports its own cost.
        case account
        /// It runs on the computer or its network.
        case local
        case none
    }

    struct Model: Identifiable, Hashable, Sendable {
        var provider: String
        var model: String
        var origin: Origin
        /// Used through a subscription, so the amount is only what the same use would cost by the token.
        var isPlan: Bool
        var amount: Decimal?
        var price: Price?
        var requests: Int
        var inputTokens: Int
        var outputTokens: Int
        var cacheReadTokens: Int
        var cacheWriteTokens: Int

        var id: [String] { [provider, model] }
        var tokens: Int { inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens }
        /// Nobody bills this use by the token, so there is nothing to estimate.
        var isBilledElsewhere: Bool { origin == .account || origin == .local }
    }

    struct Total: Hashable, Sendable {
        var amount: Decimal?
        var requests: Int
        /// Requests the amount leaves out because their model has no known price.
        var unpriced: Int
        var models: [Model]
    }

    /// One chat's use and, apart from it, that of the subagents it started.
    struct Chat: Hashable, Sendable {
        var own: Total
        var subagents: Total?

        var models: [Model] { own.models + (subagents?.models ?? []) }
        var isWorthShowing: Bool { models.contains { !$0.isBilledElsewhere } }
        var unpriced: Int { own.unpriced + (subagents?.unpriced ?? 0) }

        init?(_ json: JSON) {
            guard let own = Total(json.chat) else { return nil }
            self.own = own
            subagents = Total(json.subagents)
        }
    }

    /// A provider's recent use, in the chats DSH still has.
    struct Provider: Hashable, Sendable {
        var today: Total
        var week: Total
        var month: Total

        /// Used, and only in ways nobody bills by the token.
        var isBilledElsewhere: Bool { !month.models.isEmpty && month.models.allSatisfy(\.isBilledElsewhere) }

        init?(_ json: JSON) {
            guard let today = Total(json.today), let week = Total(json.week), let month = Total(json.month) else { return nil }
            (self.today, self.week, self.month) = (today, week, month)
        }
    }

    /// "$12.34", and "Less than $0.01" for an amount that would round to nothing.
    static func format(_ amount: Decimal, locale: Locale = .autoupdatingCurrent) -> String {
        let cent = Decimal(sign: .plus, exponent: -2, significand: 1)
        if amount > 0, amount < cent { return String(localized: "Less than \(ProviderAccount.format(cent, currency: "USD", locale: locale))") }
        return ProviderAccount.format(amount, currency: "USD", locale: locale)
    }
}

extension CostEstimate.Price {
    init?(_ json: JSON) {
        guard let input = json.input.double, let output = json.output.double else { return nil }
        self.init(input: input, output: output, cacheRead: json.cacheRead.double ?? 0, cacheWrite: json.cacheWrite.double ?? 0, hasTiers: !json.tiers.array.isEmpty)
    }

    var json: JSON { ["input": .number(input), "output": .number(output), "cacheRead": .number(cacheRead), "cacheWrite": .number(cacheWrite)] }
}

extension CostEstimate.Model {
    init?(_ json: JSON) {
        guard let provider = json.provider.string, let model = json.model.string else { return nil }
        self.init(
            provider: provider, model: model,
            origin: json.origin.string.flatMap(CostEstimate.Origin.init) ?? .none, isPlan: json.plan.bool ?? false,
            amount: CostEstimate.amount(json.amount), price: CostEstimate.Price(json.price), requests: json.requests.int ?? 0,
            inputTokens: json.inputTokens.int ?? 0, outputTokens: json.outputTokens.int ?? 0,
            cacheReadTokens: json.cacheReadTokens.int ?? 0, cacheWriteTokens: json.cacheWriteTokens.int ?? 0
        )
    }
}

extension CostEstimate.Total {
    init?(_ json: JSON) {
        guard let requests = json.requests.int else { return nil }
        self.init(amount: CostEstimate.amount(json.amount), requests: requests, unpriced: json.unpriced.int ?? 0, models: json.models.array.compactMap(CostEstimate.Model.init))
    }
}

private extension CostEstimate {
    /// The wire always uses a dot, whatever the phone's own language does.
    static func amount(_ json: JSON) -> Decimal? { json.string.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) } }
}

extension MacSession {
    func costEstimate(ofChat id: String) async throws -> CostEstimate.Chat? {
        CostEstimate.Chat(try await call("bridge/costEstimate", ["chat": JSON(id)]))
    }

    /// Today starts when it does on this device: the computer can be in another time zone.
    func costEstimate(ofProvider id: String) async throws -> CostEstimate.Provider? {
        let today = Calendar.current.startOfDay(for: .now).timeIntervalSince1970 * 1000
        return CostEstimate.Provider(try await call("bridge/costEstimate", ["provider": JSON(id), "today": .number(today)]))
    }

    /// Sets the price of a model, or with nil goes back to DSH's.
    func setPrice(_ price: CostEstimate.Price?, provider: String, model: String) async throws {
        try await call("bridge/setPrice", ["provider": JSON(provider), "model": JSON(model), "price": price?.json ?? .null])
    }
}
