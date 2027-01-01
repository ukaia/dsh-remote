import Foundation
import Testing
@testable import DSHRemote

@Suite("Provider account")
struct ProviderAccountTests {
    private let enUS = Locale(identifier: "en_US")

    private func account(_ text: String) -> ProviderAccount? {
        JSON(text: text).flatMap(ProviderAccount.init)
    }

    private func decimal(_ text: String) -> Decimal {
        Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))!
    }

    // MARK: - Balances

    @Test func readsCurrentOllamaCredits() throws {
        let account = try #require(account(Self.currentOllama))
        #expect(account.provider == "ollama-cloud")
        #expect(account.name == "Ollama Cloud")
        #expect(account.status == .ready)
        #expect(account.checkedAt == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(account.capabilities == .init(tokenUsage: true, balance: true, history: true))
        #expect(account.usageURL == URL(string: "https://ollama.com/account/usage"))
        #expect(account.topUpURL == URL(string: "https://ollama.com/account/billing"))
        #expect(account.problem == nil)

        let entries = try #require(account.balance?.entries)
        #expect(entries.map(\.id) == ["included", "purchased"])
        #expect(entries.map(\.label) == ["Included credits", "Purchased credits"])
        #expect(entries.map(\.currency) == ["USD", "USD"])
        #expect(entries[0].amount == decimal("72.5"))
        #expect(entries[0].allowance == decimal("100"))
        #expect(entries[0].from == Date(timeIntervalSince1970: 1_789_464_600))
        #expect(entries[0].until == Date(timeIntervalSince1970: 1_792_056_600))
        #expect(entries[1].amount == decimal("25"))
        #expect(entries[1].allowance == nil)
        #expect(entries[1].from == nil)
        #expect(entries[1].until == nil)
        #expect(account.balance?.limits.isEmpty == true)
    }

    /// Legacy Ollama accounts have no entry list, only limits and an optional
    /// purchased-credits entry, and reuse the same wire fields.
    @Test func readsLegacyOllamaLimits() throws {
        let account = try #require(account(Self.legacyOllama))
        #expect(account.status == .ready)
        #expect(account.capabilities == .init(tokenUsage: false, balance: true, history: false))
        let balance = try #require(account.balance)
        #expect(balance.entries.map(\.id) == ["purchased"])
        #expect(balance.entries[0].label == "Purchased credits")
        #expect(balance.entries[0].amount == decimal("25"))
        #expect(balance.entries[0].allowance == nil)
        #expect(balance.limits.map(\.id) == ["session", "weekly"])
        #expect(balance.limits.map(\.label) == ["Session", "Weekly"])
        #expect(balance.limits.map(\.remainingPercent) == [75, 40])
        #expect(balance.limits[0].resetsAt == Date(timeIntervalSince1970: 1_790_838_000))
        #expect(balance.limits[1].resetsAt == Date(timeIntervalSince1970: 1_791_158_400))
        #expect(account.usage == nil)
    }

    @Test func readsDeepSeekWalletsInTheirOwnCurrencies() throws {
        let account = try #require(account(Self.deepSeek))
        #expect(account.provider == "deepseek")
        #expect(account.name == "DeepSeek")
        let entries = try #require(account.balance?.entries)
        #expect(entries.map(\.id) == ["recharge", "bonus"])
        #expect(entries.map(\.label) == ["Balance", "Bonus"])
        #expect(entries.map(\.amount) == [decimal("12.34"), decimal("1.00")])
        #expect(entries.map(\.currency) == ["USD", "CNY"])
        #expect(entries.allSatisfy { $0.allowance == nil && $0.from == nil && $0.until == nil })
        #expect(account.balance?.limits.isEmpty == true)
        #expect(account.usage == nil)
    }

    /// A DeepSeek account with no wallets reports an empty list; it is not a
    /// missing balance and must not become a made-up zero.
    @Test func readsAnEmptyWalletListWithoutInventingABalance() throws {
        let account = try #require(account(Self.emptyWallets))
        #expect(account.status == .ready)
        let balance = try #require(account.balance)
        #expect(balance.entries.isEmpty)
        #expect(balance.limits.isEmpty)
        #expect(account.usage == nil)
    }

    @Test func remainingAllowanceUsesTheTightestLimitOrIncludedCredits() throws {
        #expect(try #require(account(Self.currentOllama)).remainingAllowancePercent == 72.5)
        #expect(try #require(account(Self.legacyOllama)).remainingAllowancePercent == 40)

        let combined = try #require(account(#"{"provider":"p","status":"ready","balance":{"entries":[{"amount":"75","currency":"USD","allowance":"100"}],"limits":[{"remainingPercent":80},{"remainingPercent":35}]}}"#))
        #expect(combined.remainingAllowancePercent == 35)
    }

    @Test func remainingAllowanceStaysUnknownWithoutUsableLimits() throws {
        #expect(try #require(account(Self.deepSeek)).remainingAllowancePercent == nil)
        #expect(try #require(account(Self.emptyWallets)).remainingAllowancePercent == nil)

        let zero = try #require(account(#"{"provider":"p","status":"ready","balance":{"entries":[{"amount":"0","currency":"USD","allowance":"0"}]}}"#))
        #expect(zero.remainingAllowancePercent == nil)
    }

    // MARK: - Usage

    @Test func readsUsageAndModelBreakdown() throws {
        let account = try #require(account(Self.currentOllama))
        let usage = try #require(account.usage)
        #expect(usage.range == .week)
        #expect(usage.from == Date(timeIntervalSince1970: 1_789_464_600))
        #expect(usage.until == Date(timeIntervalSince1970: 1_792_056_600))
        #expect(usage.requestCount == 42)
        #expect(usage.cost == ProviderAccount.Money(amount: decimal("0.0132"), currency: "USD"))
        #expect(usage.inputTokens == 12_000)
        #expect(usage.cachedInputTokens == 3_000)
        #expect(usage.outputTokens == 2_500)
        // Cached input is already part of input, so only output is added.
        #expect(usage.totalTokens == 14_500)
        #expect(usage.models.map(\.name) == ["glm-5.3-flash", "qwen3-coder"])

        let model = try #require(usage.models.first)
        #expect(model.requestCount == 30)
        #expect(model.cost?.amount == decimal("0.01"))
        #expect(model.cost?.currency == "USD")
        #expect(model.cost?.formatted(locale: enUS) == "$0.01")
        #expect(model.inputTokens == 9_000)
        #expect(model.cachedInputTokens == 2_000)
        #expect(model.outputTokens == 1_500)
    }

    @Test func totalTokensNeedsBothInputAndOutput() throws {
        let partial = try #require(account(#"{"provider":"p","name":"P","status":"ready","checkedAt":1,"capabilities":{"tokenUsage":true},"usage":{"range":"24h","requestCount":1,"inputTokens":100,"cachedInputTokens":80}}"#))
        #expect(partial.usage?.totalTokens == nil)
        #expect(partial.usage?.inputTokens == 100)
        #expect(partial.usage?.cachedInputTokens == 80)

        let complete = try #require(account(#"{"provider":"p","name":"P","status":"ready","checkedAt":1,"capabilities":{"tokenUsage":true},"usage":{"range":"30d","requestCount":2,"inputTokens":100,"cachedInputTokens":80,"outputTokens":20}}"#))
        #expect(complete.usage?.totalTokens == 120)
        #expect(complete.usage?.range == .month)
    }

    @Test func skipsMalformedModelsAndKeepsUsableUsage() throws {
        let account = try #require(account(Self.partial))
        let usage = try #require(account.usage)
        #expect(usage.range == .day)
        #expect(usage.requestCount == 3)
        #expect(usage.cost == nil)
        #expect(usage.inputTokens == nil)
        #expect(usage.outputTokens == 5)
        #expect(usage.totalTokens == nil)
        #expect(usage.models.map(\.name) == ["a", "b"])
        #expect(usage.models[0].requestCount == 2)
        #expect(usage.models[0].cost == nil)
        #expect(usage.models[1].requestCount == 1)
        #expect(usage.models[1].cost == nil)
    }

    @Test func unknownRangeIsKeptAsUnknown() throws {
        let account = try #require(account(#"{"provider":"p","status":"ready","capabilities":{"history":true},"usage":{"range":"1y","requestCount":0}}"#))
        #expect(account.usage?.range == nil)
        #expect(account.usage?.requestCount == 0)
        #expect(account.usage?.totalTokens == nil)
    }

    // MARK: - Status and missing fields

    @Test func requiresProviderAndAKnownStatus() {
        #expect(account("{}") == nil)
        #expect(account(#"{"provider":"p","name":"P","checkedAt":1,"capabilities":{}}"#) == nil)
        #expect(account(#"{"name":"P","status":"ready","checkedAt":1}"#) == nil)
        #expect(account(#"{"provider":"","status":"ready","checkedAt":1}"#) == nil)
        #expect(account(#"{"provider":"p","status":"maybe","checkedAt":1}"#) == nil)
    }

    @Test func missingOptionalFieldsDoNotInventValues() throws {
        let account = try #require(account(#"{"provider":"p","status":"ready"}"#))
        #expect(account.name == "p")
        #expect(account.checkedAt == nil)
        #expect(account.capabilities == .init(tokenUsage: false, balance: false, history: false))
        #expect(account.problem == nil)
        #expect(account.usageURL == nil)
        #expect(account.topUpURL == nil)
        #expect(account.balance == nil)
        #expect(account.usage == nil)
    }

    @Test func trimsTextAndFallsBackToTheProviderIdForAnEmptyName() throws {
        let account = try #require(account(#"{"provider":"p","name":"   ","status":"ready","problem":"  The provider timed out.  ","checkedAt":"2026-09-15T09:30:00Z"}"#))
        #expect(account.name == "p")
        #expect(account.problem == "The provider timed out.")
        #expect(account.checkedAt == Date(timeIntervalSince1970: 1_789_464_600))
    }

    @Test func skipsMalformedBalanceRowsAndKeepsValidOnes() throws {
        let account = try #require(account(Self.partial))
        let balance = try #require(account.balance)
        #expect(balance.entries.map(\.id) == ["good", "entry-1", "empty-id"])
        #expect(balance.entries[0].amount == decimal("5.00"))
        #expect(balance.entries[1].label == "No id")
        #expect(balance.entries[1].amount == decimal("2"))
        // A bad optional allowance is ignored, not used as a number.
        #expect(balance.entries[2].label == "empty-id")
        #expect(balance.entries[2].allowance == nil)
        #expect(balance.limits.map(\.id) == ["weekly", "limit-1"])
        #expect(balance.limits[0].remainingPercent == 40)
        #expect(balance.limits[1].label == "No id")
        #expect(balance.limits[1].remainingPercent == 55)
        #expect(balance.limits[1].resetsAt == nil)
    }

    @Test func unsupportedIsExplicitAndConcise() throws {
        let account = try #require(account(Self.unsupported))
        #expect(account.status == .unsupported)
        #expect(account.capabilities == .init(tokenUsage: false, balance: false, history: false))
        #expect(account.balance == nil)
        #expect(account.usage == nil)
        #expect(account.usageURL == nil)
        #expect(account.topUpURL == nil)
        #expect(account.problem == "Only Ollama Cloud and DeepSeek accounts are supported.")
        #expect(account.checkedAt == Date(timeIntervalSince1970: 1_790_000_000))
    }

    @MainActor @Test func anOlderPlugInGetsAnUpdateInstructionNotALoadError() {
        let account = ProviderAccount.unsupported(provider: "ollama", name: "Ollama", problem: ProviderAccountView.updatePlugInProblem)
        #expect(account.status == .unsupported)
        #expect(account.checkedAt == nil)
        #expect(account.capabilities == .init())
        #expect(account.problem?.contains("Update the DSH Remote plug-in") == true)
        #expect(account.balance == nil)
        #expect(account.usage == nil)
    }

    @Test func unavailableCarriesTheProblemAndSafeLinks() throws {
        let account = try #require(account(Self.unavailable))
        #expect(account.status == .unavailable)
        #expect(account.capabilities == .init(tokenUsage: true, balance: true, history: true))
        #expect(account.problem == "The provider did not answer.")
        #expect(account.balance == nil)
        #expect(account.usage == nil)
        #expect(account.usageURL == URL(string: "https://ollama.com/account/usage"))
        #expect(account.topUpURL == nil)
    }

    @Test func keepsOnlySafeHTTPSLinks() throws {
        let unsafe = try #require(account(#"{"provider":"p","status":"ready","usageUrl":"http://example.com/usage","topUpUrl":"https://user:pass@example.com/topup"}"#))
        #expect(unsafe.usageURL == nil)
        #expect(unsafe.topUpURL == nil)

        let noHost = try #require(account(#"{"provider":"p","status":"ready","usageUrl":"https:///usage","topUpUrl":"not a url"}"#))
        #expect(noHost.usageURL == nil)
        #expect(noHost.topUpURL == nil)

        let safe = try #require(account(#"{"provider":"p","status":"ready","usageUrl":" https://example.com/usage ","topUpUrl":"https://example.com/topup"}"#))
        #expect(safe.usageURL?.absoluteString == "https://example.com/usage")
        #expect(safe.topUpURL?.absoluteString == "https://example.com/topup")
    }

    @Test func accountsAreEqualByValue() throws {
        let first = try #require(account(Self.currentOllama))
        let second = try #require(account(Self.currentOllama))
        #expect(first == second)
        #expect(Set([first, second]).count == 1)
    }

    // MARK: - Formatting

    @Test func formatsDecimalAmountsInTheirCurrency() {
        #expect(ProviderAccount.format(decimal("12.34"), currency: "USD", locale: enUS) == "$12.34")
        #expect(ProviderAccount.format(decimal("72.5"), currency: "USD", locale: enUS) == "$72.50")
        #expect(ProviderAccount.format(decimal("25"), currency: "USD", locale: enUS) == "$25.00")
        #expect(ProviderAccount.format(decimal("1.00"), currency: "CNY", locale: enUS) == "CN¥1.00")
        #expect(ProviderAccount.format(decimal("0"), currency: "USD", locale: enUS) == "$0.00")
        #expect(ProviderAccount.format(decimal("-3.5"), currency: "USD", locale: enUS) == "-$3.50")
        #expect(ProviderAccount.format(decimal("1234567.891"), currency: "USD", locale: enUS) == "$1,234,567.89")
    }

    @Test func moneyFormatsWithItsOwnCurrency() {
        let cost = ProviderAccount.Money(amount: decimal("0.0132"), currency: "USD")
        #expect(cost.formatted(locale: enUS) == "$0.01")
        #expect(ProviderAccount.Money(amount: decimal("1.00"), currency: "CNY").formatted(locale: enUS) == "CN¥1.00")
        #expect(ProviderAccount.Money(amount: decimal("12.34"), currency: "USD").formatted(locale: enUS) == "$12.34")
    }

    @Test func formatsRemainingPercentWithinBounds() {
        #expect(ProviderAccount.formatRemaining(75, locale: enUS) == "75%")
        #expect(ProviderAccount.formatRemaining(40, locale: enUS) == "40%")
        #expect(ProviderAccount.formatRemaining(33.5, locale: enUS) == "33.5%")
        #expect(ProviderAccount.formatRemaining(120, locale: enUS) == "100%")
        #expect(ProviderAccount.formatRemaining(-5, locale: enUS) == "0%")
    }

    // MARK: - Fixtures

    private static let currentOllama = """
    {
      "provider": "ollama-cloud",
      "name": "Ollama Cloud",
      "status": "ready",
      "checkedAt": 1767225600000,
      "capabilities": { "tokenUsage": true, "balance": true, "history": true },
      "usageUrl": "https://ollama.com/account/usage",
      "topUpUrl": "https://ollama.com/account/billing",
      "balance": {
        "entries": [
          {
            "id": "included", "label": "Included credits", "amount": "72.5", "currency": "USD",
            "allowance": "100", "from": "2026-09-15T09:30:00Z", "until": "2026-10-15T09:30:00Z"
          },
          { "id": "purchased", "label": "Purchased credits", "amount": "25", "currency": "USD" }
        ]
      },
      "usage": {
        "range": "7d",
        "from": "2026-09-15T09:30:00Z",
        "until": "2026-10-15T09:30:00Z",
        "requestCount": 42,
        "cost": { "amount": "0.0132", "currency": "USD" },
        "inputTokens": 12000,
        "cachedInputTokens": 3000,
        "outputTokens": 2500,
        "models": [
          {
            "name": "glm-5.3-flash", "requestCount": 30,
            "cost": { "amount": "0.0100", "currency": "USD" },
            "inputTokens": 9000, "cachedInputTokens": 2000, "outputTokens": 1500
          },
          {
            "name": "qwen3-coder", "requestCount": 12,
            "cost": { "amount": "0.0032", "currency": "USD" },
            "inputTokens": 3000, "cachedInputTokens": 1000, "outputTokens": 1000
          }
        ]
      }
    }
    """

    private static let legacyOllama = """
    {
      "provider": "ollama-cloud",
      "name": "Ollama Cloud",
      "status": "ready",
      "checkedAt": 1790000000000,
      "capabilities": { "tokenUsage": false, "balance": true, "history": false },
      "balance": {
        "limits": [
          { "id": "session", "label": "Session", "remainingPercent": 75, "resetsAt": "2026-10-01T07:00:00Z" },
          { "id": "weekly", "label": "Weekly", "remainingPercent": 40, "resetsAt": "2026-10-05T00:00:00Z" }
        ],
        "entries": [
          { "id": "purchased", "label": "Purchased credits", "amount": "25", "currency": "USD" }
        ]
      }
    }
    """

    private static let deepSeek = """
    {
      "provider": "deepseek",
      "name": "DeepSeek",
      "status": "ready",
      "checkedAt": 1790000000000,
      "capabilities": { "tokenUsage": false, "balance": true, "history": false },
      "balance": {
        "entries": [
          { "id": "recharge", "label": "Balance", "amount": "12.34", "currency": "USD" },
          { "id": "bonus", "label": "Bonus", "amount": "1.00", "currency": "CNY" }
        ]
      }
    }
    """

    private static let emptyWallets = """
    {
      "provider": "deepseek",
      "name": "DeepSeek",
      "status": "ready",
      "checkedAt": 1790000000000,
      "capabilities": { "tokenUsage": false, "balance": true, "history": false },
      "balance": { "entries": [] }
    }
    """

    private static let unsupported = """
    {
      "provider": "openai",
      "name": "OpenAI",
      "status": "unsupported",
      "checkedAt": 1790000000000,
      "capabilities": { "tokenUsage": false, "balance": false, "history": false },
      "problem": "Only Ollama Cloud and DeepSeek accounts are supported."
    }
    """

    private static let unavailable = """
    {
      "provider": "ollama-cloud",
      "name": "Ollama Cloud",
      "status": "unavailable",
      "checkedAt": 1790000000000,
      "capabilities": { "tokenUsage": true, "balance": true, "history": true },
      "problem": "The provider did not answer.",
      "usageUrl": "https://ollama.com/account/usage"
    }
    """

    private static let partial = """
    {
      "provider": "ollama-cloud",
      "name": "Ollama Cloud",
      "status": "ready",
      "checkedAt": 1790000000000,
      "capabilities": { "tokenUsage": true, "balance": true, "history": true },
      "balance": {
        "entries": [
          { "id": "good", "label": "Good", "amount": "5.00", "currency": "USD" },
          { "label": "No id", "amount": "2", "currency": "USD" },
          { "id": "bad-amount", "label": "Bad amount", "amount": "not money", "currency": "USD" },
          { "id": "missing-currency", "label": "No currency", "amount": "3" },
          { "id": "empty-id", "label": "", "amount": "4", "currency": "USD", "allowance": "oops" }
        ],
        "limits": [
          { "id": "weekly", "label": "Weekly", "remainingPercent": 40, "resetsAt": "2026-10-05T00:00:00Z" },
          { "label": "No id", "remainingPercent": 55 },
          { "id": "bad", "label": "Bad", "remainingPercent": "high" }
        ]
      },
      "usage": {
        "range": "24h",
        "requestCount": 3,
        "cost": { "amount": "not money", "currency": "USD" },
        "outputTokens": 5,
        "models": [
          { "name": "a", "requestCount": 2, "cost": { "amount": "oops", "currency": "USD" } },
          { "name": "", "requestCount": 1 },
          { "name": "b", "requestCount": 1, "cost": { "amount": "0.5" } }
        ]
      }
    }
    """
}
