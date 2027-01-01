import Foundation
import SwiftUI

#if DEBUG
private extension ChatActivityPayload {
    static func preview(_ status: ChatActivityStatus) -> ChatActivityPayload {
        ChatActivityPayload(title: "Build the release notes", status: status, startedAt: Int(Date.now.timeIntervalSince1970) - 65, chat: "preview", host: "preview")
    }
}

#Preview("Live Activity — Working") {
    ChatActivityLockScreenView(payload: .preview(.working))
}

#Preview("Live Activity — Waiting") {
    ChatActivityLockScreenView(payload: .preview(.waiting))
}

#Preview("Live Activity — Expanded") {
    ChatActivityExpandedView(payload: .preview(.working))
        .padding()
        .background(Theme.canvas)
}
#endif
