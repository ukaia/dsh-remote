import SwiftUI

/// Pictures drawn for the toolbar. iOS moves only plain images into the bar beside the
/// screen on an iPhone Duo, so these are images rather than views.
enum ToolbarImage {
    /// How full the chat's context is.
    static func usage(_ use: Double?) -> Image {
        // Without a known limit there is nothing to fill, so no number is made up.
        guard let use else { return Image(systemName: "gauge.with.dots.needle.33percent") }
        return ring(use, color: UsageView.color(use))
    }

    /// How much of the default provider's allowance remains, using the same ring
    /// as context pressure but a green-to-red scale rather than context blue.
    static func allowance(_ remainingPercent: Double?) -> Image {
        guard let remainingPercent else { return Image(systemName: "gauge.with.dots.needle.33percent") }
        let remaining = remainingPercent / 100
        return ring(remaining, color: UsageView.remainingColor(remaining))
    }

    private static func ring(_ value: Double, color: Color) -> Image {
        let value = min(max(value, 0), 1)
        return Image(size: CGSize(width: 28, height: 28)) { context in
            let circle = CGRect(x: 0, y: 0, width: 28, height: 28).insetBy(dx: 1.5, dy: 1.5)
            context.stroke(Path(ellipseIn: circle), with: .color(Theme.label.opacity(0.22)), lineWidth: 2.5)
            var arc = Path()
            arc.addArc(center: CGPoint(x: 14, y: 14), radius: 12.5, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * value), clockwise: false)
            context.stroke(arc, with: .color(color), style: .init(lineWidth: 2.5, lineCap: .round))
            context.draw(Text(value * 100, format: .number.precision(.fractionLength(0))).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.label), at: CGPoint(x: 14, y: 14))
        }
        .renderingMode(.original)
    }
}

/// What DSH reports about a chat's use of its model.
struct UsageView: View {
    let chat: ChatModel
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    /// Absent until it is known, and with a plug-in that cannot tell: the rest is still complete.
    @State private var cost: CostEstimate.Chat?
    @State private var priceRevision = 0

    /// A finished reply adds tokens, and so cost.
    private struct CostKey: Equatable { var chatID: String?; var tokens: Int?; var priceRevision: Int }

    private static let assumedWindow = 1_000_000

    nonisolated static func color(_ use: Double) -> Color { use >= 0.9 ? Theme.danger : use >= 0.75 ? Theme.warning : Theme.link }

    nonisolated static func remainingColor(_ remaining: Double) -> Color {
        remaining > 0.5 ? Theme.success : remaining > 0.25 ? Theme.warning : Theme.danger
    }

    var body: some View {
        NavigationStack {
            List {
                if let summary = chat.summary {
                    if let used = summary.contextTokens {
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                LabeledContent("Context") {
                                    if let window = summary.contextWindow { Text("\(used, format: .number.notation(.compactName)) of \(window, format: .number.notation(.compactName))") } else { Text("\(used, format: .number.notation(.compactName)) tokens") }
                                }
                                if let use = summary.contextUse {
                                    ProgressView(value: use).tint(Self.color(use)).accessibilityHidden(true)
                                    Text("\(use, format: .percent.precision(.fractionLength(0))) used").font(.footnote).foregroundStyle(.secondary)
                                    if use >= 0.75 { Text("This chat is getting long. DSH will shorten its history when it's full, or you can compact it now from the menu.").font(.footnote).foregroundStyle(.secondary) }
                                }
                            }
                            .padding(.vertical, 4)
                        } footer: {
                            if summary.contextWindow == nil {
                                Text("This provider doesn't say how much the model can hold.")
                            } else if summary.contextWindow == Self.assumedWindow, chat.model?.provider.contains("deepseek") != true {
                                // DSH's default for models that name no size, which it does not mark as a guess.
                                Text("DSH assumes 1M tokens for models that don't list their size. If this one holds less, set its context window in DSH.")
                            }
                        }
                    }
                    Section {
                        if summary.hasTokenUsage {
                            LabeledContent("Total tokens") { Text(summary.tokensUsed, format: .number.notation(.compactName)) }
                            LabeledContent("Input") { Text(summary.inputTokens, format: .number.notation(.compactName)) }
                            LabeledContent("Output") { Text(summary.outputTokens, format: .number.notation(.compactName)) }
                            LabeledContent("Cache read") { Text(summary.cacheReadTokens, format: .number.notation(.compactName)) }
                            LabeledContent("Cache write") { Text(summary.cacheWriteTokens, format: .number.notation(.compactName)) }
                        } else {
                            LabeledContent("Tokens") { Text("Not reported yet").foregroundStyle(.secondary) }
                        }
                        if let model = chat.model { LabeledContent("Model", value: session.modelName(model)) }
                    } header: {
                        Text("This chat")
                    } footer: {
                        if !summary.hasTokenUsage {
                            Text("Token usage appears once this provider reports it to DSH.")
                        }
                    }
                    if let cost, cost.isWorthShowing { ChatCostSection(estimate: cost) { priceRevision += 1 } }
                }
                if let model = chat.model {
                    ProviderAccountSection(provider: model.provider, name: session.providerName(model.provider))
                }
                // DeepSeek chats already have its balance in ProviderAccountSection.
                if chat.model?.provider.contains("deepseek") != true { AccountSection(isSummary: true) }
            }
            .scrollContentBackground(.hidden).background(Theme.sidebar, ignoresSafeAreaEdges: .all)
            .navigationTitle("Usage").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .task(id: CostKey(chatID: chat.chatID, tokens: chat.summary?.tokensUsed, priceRevision: priceRevision)) {
            if let id = chat.chatID, let found = try? await session.costEstimate(ofChat: id) { cost = found }
        }
        .frame(minWidth: 340, minHeight: 360)
        .presentationDetents([.medium, .large])
    }
}
