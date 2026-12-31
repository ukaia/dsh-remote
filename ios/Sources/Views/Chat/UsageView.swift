import SwiftUI

/// Pictures drawn for the toolbar. iOS moves only plain images into the bar beside the
/// screen on an iPhone Duo, so these are images rather than views.
enum ToolbarImage {
    /// How full the chat's context is.
    static func usage(_ use: Double?) -> Image {
        // Without a known limit there is nothing to fill, so no number is made up.
        guard let use else { return Image(systemName: "gauge.with.dots.needle.33percent") }
        return Image(size: CGSize(width: 28, height: 28)) { context in
            let circle = CGRect(x: 0, y: 0, width: 28, height: 28).insetBy(dx: 1.5, dy: 1.5)
            context.stroke(Path(ellipseIn: circle), with: .color(Theme.label.opacity(0.22)), lineWidth: 2.5)
            var arc = Path()
            arc.addArc(center: CGPoint(x: 14, y: 14), radius: 12.5, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * min(max(use, 0), 1)), clockwise: false)
            context.stroke(arc, with: .color(UsageView.color(use)), style: .init(lineWidth: 2.5, lineCap: .round))
            context.draw(Text(use * 100, format: .number.precision(.fractionLength(0))).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.label), at: CGPoint(x: 14, y: 14))
        }
        .renderingMode(.original)
    }

    /// A short thread of steps, one done and one to do, with a dot while something works.
    static func activity(isWorking: Bool) -> Image {
        let image = Image(size: CGSize(width: 27, height: 27)) { context in
            // Drawn on a 24 point grid, sized to sit level with the symbols beside it.
            context.scaleBy(x: 1.125, y: 1.125)
            let ink = GraphicsContext.Shading.color(Theme.label)
            let stroke = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            var marks = Path()
            marks.addLines([CGPoint(x: 3.5, y: 7), CGPoint(x: 6.5, y: 10), CGPoint(x: 11.5, y: 4)])
            marks.addEllipse(in: CGRect(x: 3.5, y: 14, width: 7, height: 7))
            marks.move(to: CGPoint(x: 14.5, y: 17.5))
            marks.addLine(to: CGPoint(x: 20.5, y: 17.5))
            context.stroke(marks, with: ink, style: stroke)
            if isWorking { context.fill(Path(ellipseIn: CGRect(x: 14, y: 2.5, width: 8.5, height: 8.5)), with: .color(Theme.link)) }
        }
        // As a template it follows the button's tint and dims with it; the dot needs its own color.
        return image.renderingMode(isWorking ? .original : .template)
    }
}

/// What DSH reports about a chat's use of its model.
struct UsageView: View {
    let chat: ChatModel
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    private static let assumedWindow = 1_000_000

    nonisolated static func color(_ use: Double) -> Color { use >= 0.9 ? Theme.danger : use >= 0.75 ? Theme.warning : Theme.link }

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
                    Section("This chat") {
                        LabeledContent("Tokens") { Text(summary.tokensUsed, format: .number.notation(.compactName)) }
                        if let model = chat.model { LabeledContent("Model", value: session.modelName(model)) }
                    }
                }
                AccountSection(isSummary: true)
            }
            .scrollContentBackground(.hidden).background(Theme.sidebar, ignoresSafeAreaEdges: .all)
            .navigationTitle("Usage").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .frame(minWidth: 340, minHeight: 360)
        .presentationDetents([.medium, .large])
    }
}
