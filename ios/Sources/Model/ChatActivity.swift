import Foundation
import Observation

/// One entry on the task board that agents share when DSH's agent teamwork is on.
struct TeamTask: Identifiable, Hashable, Sendable {
    enum Status: String, CaseIterable, Sendable { case inProgress = "in_progress", pending, completed }
    var id: String
    var subject: String
    var detail: String
    var status: Status
    var ownerID: String?
    var ownerName: String?
    var isBlocked: Bool

    init?(_ item: JSON) {
        guard let id = item.id.string, let status = Status(rawValue: item.status.string ?? "") else { return nil }
        self.id = id
        self.status = status
        subject = item.subject.string ?? id
        detail = item.description.string ?? ""
        ownerID = item.ownerId.string
        ownerName = item.ownerName.string
        isBlocked = status == .pending && item.ready.bool == false && !item.blockedBy.array.isEmpty
    }
}

struct BackgroundTask: Identifiable, Hashable, Sendable {
    var id: String
    var label: String
    var status: String
    var startedAt: Date?

    init?(_ job: JSON) {
        guard let id = job.id.string else { return nil }
        self.id = id
        label = job.description.string ?? job.label.string ?? id
        status = job.status.string ?? ""
        startedAt = job.startedAt.date
    }

    var isRunning: Bool { status == "running" }
    var hasFailed: Bool { status == "failed" || status == "error" }
}

/// What works alongside a chat: the shared task board and background tasks. Followed live while a panel shows it.
@MainActor @Observable
final class ChatActivity {
    /// Nil while unknown, and when DSH has no agent teamwork.
    private(set) var isTeamworkOn: Bool?
    private(set) var tasks: [TeamTask] = []
    private(set) var background: [BackgroundTask] = []

    @ObservationIgnored private var following: [Task<Void, Never>] = []

    func follow(chatID: String?, in session: MacSession) {
        for task in following { task.cancel() }
        following = []
        guard let chatID, let connection = session.connection else { return }
        let request: JSON = ["request": ["sessionId": JSON(chatID)]]
        following = [
            Task { [weak self, weak session] in
                guard let stream = try? await connection.open("session/observeProjections", request) else { return }
                do {
                    for try await frame in stream.items {
                        if frame.type.string == "projection" {
                            for change in frame.changes.array {
                                switch change.key.string {
                                case "agentTeam": self?.receive(team: change.val)
                                case "subagentCatalog": session?.name(subagents: change.val)
                                default: break
                                }
                            }
                        } else if let now = try? await connection.call("session/projections", request) {
                            self?.receive(team: now["values"].agentTeam)
                            session?.name(subagents: now["values"].subagentCatalog)
                        }
                    }
                } catch {}
            },
            Task { [weak self] in
                guard let stream = try? await connection.open("job/list", request) else { return }
                do {
                    for try await frame in stream.items where frame.type.string == "rows" { self?.background = frame.jobs.array.compactMap(BackgroundTask.init) }
                } catch {}
            },
        ]
    }

    private func receive(team: JSON) {
        isTeamworkOn = team.enabled.bool
        tasks = team.tasks.array.compactMap(TeamTask.init)
    }

    isolated deinit { for task in following { task.cancel() } }
}
