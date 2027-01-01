import Testing
@testable import DSHRemote

@Suite("Chat token usage")
@MainActor
struct ChatTokenUsageTests {
    private static let zeroBuckets: JSON = [
        "uncachedInputTokens": 0, "outputTokens": 0, "cacheReadTokens": 0, "cacheWriteTokens": 0,
    ]

    @Test func bucketsAreReadAndSumToTokensUsed() {
        let chat = ChatSummary(id: "chat")
        chat.apply(key: "tokenUsage", value: [
            "uncachedInputTokens": 100, "outputTokens": 40, "cacheReadTokens": 30, "cacheWriteTokens": 10,
        ])
        #expect(chat.inputTokens == 100)
        #expect(chat.outputTokens == 40)
        #expect(chat.cacheReadTokens == 30)
        #expect(chat.cacheWriteTokens == 10)
        #expect(chat.tokensUsed == 180)
        // ProjectUsage sums `tokensUsed`, so it stays the same disjoint total.
        #expect(chat.tokensUsed == chat.inputTokens + chat.outputTokens + chat.cacheReadTokens + chat.cacheWriteTokens)
        #expect(chat.hasTokenUsage)
    }

    /// DSH sends the tokenUsage projection with zero buckets before any provider
    /// sample exists. That must read as unknown, not as a real zero.
    @Test func zeroBucketsWithoutASampleAreNotUsage() {
        let chat = ChatSummary(id: "chat")
        chat.apply(key: "tokenUsage", value: Self.zeroBuckets)
        #expect(chat.tokensUsed == 0)
        #expect(!chat.hasTokenUsage)
        #expect(chat.inputTokens == 0)
        #expect(chat.outputTokens == 0)
        #expect(chat.cacheReadTokens == 0)
        #expect(chat.cacheWriteTokens == 0)
    }

    @Test func nullProjectionIsNotUsage() {
        let chat = ChatSummary(id: "chat")
        chat.apply(key: "tokenUsage", value: .null)
        #expect(chat.tokensUsed == 0)
        #expect(!chat.hasTokenUsage)
    }

    @Test func oneNonZeroBucketIsUsage() {
        let chat = ChatSummary(id: "chat")
        chat.apply(key: "tokenUsage", value: ["outputTokens": 7])
        #expect(chat.tokensUsed == 7)
        #expect(chat.outputTokens == 7)
        #expect(chat.inputTokens == 0)
        #expect(chat.hasTokenUsage)
    }

    @Test func contextPressureReadingProvesAProviderSample() {
        let chat = ChatSummary(id: "chat")
        chat.apply(key: "tokenUsage", value: Self.zeroBuckets)
        chat.apply(key: "contextPressure", value: ["pressureTokens": 900, "projectedTokens": 1000, "contextWindow": 2000])
        #expect(chat.hasTokenUsage)
        // The existing context UI keeps using the projected reading.
        #expect(chat.contextTokens == 1000)
        #expect(chat.contextWindow == 2000)
        #expect(chat.contextUse == 0.5)
        // A sample proves usage was reported; it does not invent bucket values.
        #expect(chat.tokensUsed == 0)
    }

    @Test func pressureTokensAloneAreASample() {
        let chat = ChatSummary(id: "chat")
        chat.apply(key: "contextPressure", value: ["pressureTokens": 900, "contextWindow": 2000])
        #expect(chat.hasTokenUsage)
        #expect(chat.contextTokens == 900)
        #expect(chat.contextUse == 0.45)
    }

    /// A context window can come from the model list before the provider reports
    /// any usage, so a window alone is not evidence.
    @Test func contextWindowAloneIsNotUsage() {
        let chat = ChatSummary(id: "chat")
        chat.apply(key: "tokenUsage", value: Self.zeroBuckets)
        chat.apply(key: "contextPressure", value: ["contextWindow": 1_000_000])
        #expect(!chat.hasTokenUsage)
        #expect(chat.contextTokens == nil)
        #expect(chat.contextWindow == 1_000_000)
        #expect(chat.contextUse == nil)
        #expect(chat.tokensUsed == 0)
    }

    @Test func nonzeroBucketsDoNotNeedContextPressure() {
        let chat = ChatSummary(id: "chat")
        chat.apply(key: "tokenUsage", value: ["uncachedInputTokens": 5, "cacheWriteTokens": 2])
        #expect(chat.hasTokenUsage)
        #expect(chat.tokensUsed == 7)
        #expect(chat.contextTokens == nil)
        #expect(chat.contextUse == nil)
    }

    @Test func contextFallbackNoteInputsStayUnchanged() {
        let chat = ChatSummary(id: "chat")
        chat.apply(key: "contextPressure", value: ["projectedTokens": 750_000, "contextWindow": 1_000_000])
        #expect(chat.contextTokens == 750_000)
        #expect(chat.contextWindow == 1_000_000)
        #expect(chat.contextUse == 0.75)
    }
}
