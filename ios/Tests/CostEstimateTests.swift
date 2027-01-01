import Foundation
import Testing
@testable import DSHRemote

@Suite("Cost estimate")
struct CostEstimateTests {
    private let enUS = Locale(identifier: "en_US")

    private func json(_ text: String) throws -> JSON { try #require(JSON(text: text)) }

    private func model(_ origin: String, amount: String? = nil, plan: Bool = false) -> String {
        """
        {"provider":"p","model":"m","origin":"\(origin)","plan":\(plan),\(amount.map { "\"amount\":\"\($0)\"," } ?? "")"requests":2,\
        "inputTokens":1,"outputTokens":2,"cacheReadTokens":3,"cacheWriteTokens":4,"price":{"input":2,"output":10,"cacheRead":0.1,"cacheWrite":2.5,"tiers":[{"above":5}]}}
        """
    }

    @Test func readsAChatAndItsSubagents() throws {
        let chat = try #require(CostEstimate.Chat(json("""
        {"currency":"USD","chat":{"amount":"39.818059","requests":114,"unpriced":1,"models":[\(model("dsh", amount: "39.818059"))]},\
        "subagents":{"requests":484,"unpriced":2,"models":[\(model("none"))]}}
        """)))
        #expect(chat.own.amount == Decimal(string: "39.818059"))
        #expect(chat.subagents?.amount == nil)
        #expect(chat.unpriced == 3)
        #expect(chat.isWorthShowing)
        let first = try #require(chat.models.first)
        #expect(first.tokens == 10)
        #expect(first.price == .init(input: 2, output: 10, cacheRead: 0.1, cacheWrite: 2.5, hasTiers: true))
    }

    @Test func showsNothingWhenNobodyBillsByTheToken() throws {
        let chat = try #require(CostEstimate.Chat(json(#"{"chat":{"requests":4,"unpriced":0,"models":[\#(model("account")),\#(model("local"))]}}"#)))
        #expect(!chat.isWorthShowing)
        #expect(chat.subagents == nil)
        #expect(CostEstimate.Chat(JSON.null) == nil)
    }

    @Test func aProviderNobodyUsedIsNotBilledElsewhere() throws {
        func provider(_ models: String) throws -> CostEstimate.Provider {
            try #require(CostEstimate.Provider(json(#"{"today":{"requests":0},"week":{"requests":0},"month":{"requests":2,"models":[\#(models)]}}"#)))
        }
        #expect(try !provider("").isBilledElsewhere)
        #expect(try provider(model("local")).isBilledElsewhere)
        #expect(try !provider(model("local") + "," + model("dsh")).isBilledElsewhere)
        #expect(CostEstimate.Provider(try json(#"{"today":{"requests":0}}"#)) == nil)
    }

    @Test func anUnknownOriginIsNoPrice() throws {
        #expect(CostEstimate.Model(try json(model("something new")))?.origin == CostEstimate.Origin.none)
    }

    @Test(arguments: [("57.73585", "$57.74"), ("0.01", "$0.01"), ("0.004", "Less than $0.01"), ("0", "$0.00")])
    func formats(amount: String, text: String) {
        #expect(CostEstimate.format(Decimal(string: amount)!, locale: enUS) == text)
    }

    @Test func sendsWhatThePlugInReads() {
        let price = CostEstimate.Price(input: 0.25, output: 1, cacheRead: 0, cacheWrite: 0)
        #expect(CostEstimate.Price(price.json) == price)
    }
}
