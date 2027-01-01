import AppIntents

/// Answers the approval a Live Activity shows. The system runs it in the app's process, not the widget's.
struct AnswerApprovalIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Answer Approval"
    /// It only makes sense on the tile that names the request, so Shortcuts and Siri do not list it.
    static let isDiscoverable = false
    /// Both answers need this phone unlocked, like the buttons on the notification.
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    @Parameter(title: "Computer") var host: String
    @Parameter(title: "Request") var approval: String
    @Parameter(title: "Allow") var allows: Bool
    @Dependency private var responder: ApprovalResponder

    init() {}

    init(host: String, approval: String, allows: Bool) {
        self.host = host
        self.approval = approval
        self.allows = allows
    }

    func perform() async throws -> some IntentResult {
        await responder.answer(approval, host, PushApproval.outcome(allows: allows))
        return .result()
    }
}

/// How the app answers. Registered when it launches, which can be for a button alone.
struct ApprovalResponder: Sendable {
    let answer: @MainActor @Sendable (_ approval: String, _ host: String, _ outcome: String) async -> Void
}
