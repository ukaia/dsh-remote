import SwiftUI

/// An approval or a set of questions DSH is waiting on.
struct RequestCard: View {
    let request: PendingRequest
    let chat: ChatModel
    @State private var runner = ActionRunner()

    var body: some View {
        Group {
            switch request.kind {
            case .approval(let tool, let reason): ApprovalCard(request: request, tool: tool, reason: reason, command: command, runner: runner)
            case .questions(let questions): QuestionsCard(request: request, questions: questions, runner: runner)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .floatingCard(cornerRadius: Theme.Radius.extraLarge)
        .disabled(runner.isBusy)
        .errorAlert(runner)
        .sensoryFeedback(.warning, trigger: request.id)
    }

    /// What will run, found by the tool call that asked.
    private var command: String? {
        for item in (chat.items + chat.live).reversed() {
            if case .activity(let steps) = item.content, let step = steps.last(where: { $0.id == request.callID }) { return step.input }
        }
        return nil
    }
}

private struct ApprovalCard: View {
    let request: PendingRequest
    let tool: String
    let reason: String
    let command: String?
    let runner: ActionRunner
    @Environment(MacSession.self) private var session
    @Environment(\.requestHeight) private var limit

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label { Text("\(ToolNames.title(tool)) needs your OK") } icon: { Image(systemName: "exclamationmark.shield.fill").foregroundStyle(Theme.warning) }.font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // The command comes first: it is what gets approved, and has to be in view when space is tight.
                    if let command, !command.isEmpty {
                        Text(command).font(.footnote.monospaced()).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.inset, in: .rect(cornerRadius: Theme.Radius.medium))
                    }
                    Text(reason).font(.subheadline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: limit).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button { answer("rejected") } label: { Text("Deny").frame(maxWidth: .infinity) }.buttonStyle(.dsh)
                Button { answer("allowed-once") } label: { Text("Allow Once").frame(maxWidth: .infinity) }.buttonStyle(.dshProminent)
            }
            .controlSize(.large).minimumScaleFactor(0.6)
        }
    }

    private func answer(_ value: String) { runner.run { try await session.answer(request, with: JSON(value)) } }
}

private struct QuestionsCard: View {
    let request: PendingRequest
    let questions: [PendingRequest.Question]
    let runner: ActionRunner
    @Environment(MacSession.self) private var session
    @Environment(\.requestHeight) private var limit
    @State private var index = 0
    @State private var picked: [String: Set<String>] = [:]
    @State private var custom: [String: String] = [:]

    var body: some View {
        let question = questions[min(index, questions.count - 1)]
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label { Text(question.title ?? String(localized: "DSH has a question")) } icon: { Image(systemName: "questionmark.bubble.fill").foregroundStyle(.tint) }.font(.headline)
                Spacer()
                if questions.count > 1 { Text("\(index + 1) of \(questions.count)").font(.footnote).foregroundStyle(.secondary) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(question.text).fixedSize(horizontal: false, vertical: true)
                    if let detail = question.detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(question.options) { option in
                        OptionButton(option: option, isPicked: picked[question.id, default: []].contains(option.label)) { toggle(option.label, in: question) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: limit).fixedSize(horizontal: false, vertical: true)
            TextField("Your own answer", text: Binding { custom[question.id] ?? "" } set: { custom[question.id] = $0 }, axis: .vertical)
                .lineLimit(1...4).padding(12).background(Theme.inset, in: .rect(cornerRadius: Theme.Radius.medium))
            HStack {
                if index > 0 { Button("Back") { index -= 1 }.buttonStyle(.dsh) }
                Spacer()
                if index < questions.count - 1 {
                    Button("Next") { index += 1 }.buttonStyle(.dshProminent).disabled(!isAnswered(question))
                } else {
                    Button("Answer", action: submit).buttonStyle(.dshProminent).disabled(!questions.allSatisfy(isAnswered))
                }
            }
        }
    }

    private func toggle(_ label: String, in question: PendingRequest.Question) {
        var current = picked[question.id, default: []]
        if question.allowsSeveral { if current.remove(label) == nil { current.insert(label) } } else { current = current.contains(label) ? [] : [label] }
        picked[question.id] = current
    }

    private func isAnswered(_ question: PendingRequest.Question) -> Bool {
        !picked[question.id, default: []].isEmpty || !(custom[question.id] ?? "").allSatisfy(\.isWhitespace)
    }

    private func submit() {
        let answers = questions.map { question -> JSON in
            let labels = question.options.map(\.label).filter { picked[question.id, default: []].contains($0) }
            let text = (custom[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return JSON(compact: ["id": JSON(question.id), "selected": .array(labels.map { JSON($0) }), "custom": text.isEmpty ? nil : JSON(text)])
        }
        runner.run { try await session.answer(request, with: ["answers": .array(answers)]) }
    }
}

private struct OptionButton: View {
    let option: PendingRequest.Option
    let isPicked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle").foregroundStyle(isPicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).fontWeight(.medium)
                    if let detail = option.detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .padding(12).background(Theme.inset, in: .rect(cornerRadius: Theme.Radius.medium)).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
