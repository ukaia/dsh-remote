import Foundation
import SwiftUI

// Layout only. A preview skips the encryption and the widget's sandbox, so it cannot show that a real tile works.
#if DEBUG
private extension ChatActivityPayload {
    static func preview(_ status: ChatActivityStatus, tool: String? = nil, answer: ChatActivityAnswer? = nil, tint: Int? = nil) -> ChatActivityPayload {
        ChatActivityPayload(
            title: "Write the release notes", status: status, startedAt: Int(Date.now.timeIntervalSince1970) - 65, chat: "preview", host: "preview",
            approval: tool == nil ? nil : "preview", tool: tool, what: tool == nil ? nil : tool == "bash" ? "rm -rf ../shared/fixtures && npm run fixtures" : "/Users/me/Garden Planner/Sources/Schedule.swift",
            why: tool == nil ? nil : "Full access: The test data is in a folder outside the project and has to be built again.", answer: answer, seconds: status == .finished || status == .failed ? 194 : nil, tint: tint
        )
    }
}

#Preview("Live Activity — Every state") {
    ScrollView {
        VStack(spacing: 12) {
            ForEach(Array([
                ChatActivityPayload.preview(.working), .preview(.working, tint: 1), .preview(.waiting, tool: "bash", tint: 2), .preview(.waiting, tool: "edit", tint: 7), .preview(.waiting, tool: "bash", answer: .sending, tint: 3),
                .preview(.waiting, tool: "bash", answer: .failed, tint: 4), .preview(.waiting, tint: 5), .preview(.finished, tint: 6), .preview(.failed, tint: 0),
            ].enumerated()), id: \.offset) { _, payload in
                ChatActivityTile(payload: payload).padding(14).background(Theme.base, in: .rect(cornerRadius: 24))
            }
        }
        .padding()
    }
    .background(Theme.canvas)
}
#endif
