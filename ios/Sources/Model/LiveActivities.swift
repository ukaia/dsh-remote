@preconcurrency import ActivityKit
import Foundation

@MainActor
enum ChatActivityRequestResolver {
    static func isWaiting(on chatID: String, requests: [PendingRequest], chats: [String: ChatSummary]) -> Bool {
        requests.contains { request in
            var id: String? = request.chatID
            var visited = Set<String>()
            while let current = id, visited.insert(current).inserted {
                if current == chatID { return true }
                id = chats[current]?.parentID
            }
            return false
        }
    }
}

enum ChatActivityCompletion {
    static func isFinal(completedTurn: Int, startedAtTurn: Int, failed: Bool) -> Bool {
        failed || completedTurn > startedAtTurn
    }
}

enum ChatActivityLifecycle {
    /// A finished tile stays on the Lock Screen for a while but ignores updates, so the next turn needs its own.
    static func acceptsUpdates(_ state: ActivityState, isEnding: Bool) -> Bool {
        !isEnding && (state == .active || state == .stale)
    }

    /// Before the chats arrive, a missing one only means it isn't known yet.
    static func isOrphan(chatExists: Bool, listReceived: Bool) -> Bool {
        listReceived && !chatExists
    }
}

/// Starts activities for new foreground turns and keeps activities that survived an app launch in sync.
@MainActor
final class LiveActivities {
    static let shared = LiveActivities()

    private struct Observation {
        /// Pairing again makes a new session for the same computer, which the old observers would never reach.
        var session: ObjectIdentifier
        var token: Task<Void, Never>
        var state: Task<Void, Never>
    }

    private var isActive = false
    private var observations: [String: Observation] = [:]
    private var operations: [String: Task<Void, Never>] = [:]
    private var registeredTokens: [String: String] = [:]
    private var turns: [String: Int] = [:]
    /// Activities whose end was asked for but which ActivityKit may still report as active.
    private var ending: Set<String> = []

    func setActive(_ active: Bool, sessions: [MacSession]) {
        isActive = active
        guard active else { return }
        // Re-register an unchanged token to replay current state and recover from a relay address change.
        registeredTokens.removeAll()
        for session in sessions { reconcile(session) }
    }

    /// Reconnects observers and tokens without recreating an activity a person dismissed.
    func reconcile(_ session: MacSession) {
        for activity in Activity<ChatActivityAttributes>.activities where activity.attributes.host == session.id && acceptsUpdates(activity) {
            let chat = session.chats[activity.attributes.chat]
            if ChatActivityLifecycle.isOrphan(chatExists: chat != nil, listReceived: session.listReceived) {
                remove(chat: activity.attributes.chat, in: session)
                continue
            }
            observe(activity, in: session)
            if let chat { update(chat, in: session) }
        }
    }

    func update(_ chat: ChatSummary, in session: MacSession, begin: Bool = false) {
        let existing = Activity<ChatActivityAttributes>.activities.first {
            $0.attributes.host == session.id && $0.attributes.chat == chat.id && acceptsUpdates($0)
        }
        if let existing, turns[existing.id] == nil {
            turns[existing.id] = chat.isRunning ? chat.completedTurn : max(0, chat.completedTurn - 1)
        }
        guard !chat.isSubagent else {
            if existing != nil { remove(chat: chat.id, in: session) }
            return
        }
        guard chat.isRunning else {
            if let existing { finish(existing, with: chat, in: session) }
            return
        }
        if let existing {
            synchronize(existing, with: chat, in: session)
        } else if begin {
            start(chat, in: session)
        }
    }

    private func acceptsUpdates(_ activity: Activity<ChatActivityAttributes>) -> Bool {
        ChatActivityLifecycle.acceptsUpdates(activity.activityState, isEnding: ending.contains(activity.id))
    }

    func requestsChanged(in session: MacSession) {
        for activity in Activity<ChatActivityAttributes>.activities where activity.attributes.host == session.id {
            guard let chat = session.chats[activity.attributes.chat] else { continue }
            update(chat, in: session)
        }
    }

    func endAll(on host: String) async {
        for activity in Activity<ChatActivityAttributes>.activities where activity.attributes.host == host {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    func remove(chat: String, in session: MacSession) {
        for activity in Activity<ChatActivityAttributes>.activities where activity.attributes.host == session.id && activity.attributes.chat == chat {
            ending.insert(activity.id)
            enqueue(activity) {
                await activity.end(nil, dismissalPolicy: .immediate)
                await self.unregister(activity, in: session)
            }
        }
    }

    private func start(_ chat: ChatSummary, in session: MacSession) {
        guard isActive, Notifications.shared.isAvailable, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let startedAt = Int(Date.now.timeIntervalSince1970)
        let payload = payload(for: chat, in: session, startedAt: startedAt)
        guard let key = PushKeys.key(for: session.id), let state = payload.sealed(with: key) else { return }
        do {
            let activity = try Activity<ChatActivityAttributes>.request(
                attributes: ChatActivityAttributes(host: session.id, chat: chat.id),
                content: ActivityContent(state: state, staleDate: nil, relevanceScore: relevance(of: payload.status)),
                pushType: .token
            )
            turns[activity.id] = chat.completedTurn
            observe(activity, in: session)
            // The tile of the turn before would stay beside this one.
            for old in Activity<ChatActivityAttributes>.activities
                where old.attributes.host == session.id && old.attributes.chat == chat.id && old.id != activity.id {
                enqueue(old) { await old.end(nil, dismissalPolicy: .immediate) }
            }
        } catch {
            // ActivityKit denies unsupported devices and a person's Live Activity setting here.
        }
    }

    private func synchronize(_ activity: Activity<ChatActivityAttributes>, with chat: ChatSummary, in session: MacSession) {
        observe(activity, in: session)
        guard let old = ChatActivityPayload.open(activity.content.state, attributes: activity.attributes) else {
            ending.insert(activity.id)
            enqueue(activity) { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        let next = payload(for: chat, in: session, startedAt: old.startedAt)
        if old != next, let key = PushKeys.key(for: session.id), let state = next.sealed(with: key) {
            enqueue(activity) {
                await activity.update(ActivityContent(state: state, staleDate: nil, relevanceScore: self.relevance(of: next.status)))
            }
        }
        if let token = activity.pushToken {
            enqueue(activity) { await self.register(activity, token: token, in: session) }
        }
    }

    private func finish(_ activity: Activity<ChatActivityAttributes>, with chat: ChatSummary, in session: MacSession) {
        guard let startedAtTurn = turns[activity.id],
              ChatActivityCompletion.isFinal(completedTurn: chat.completedTurn, startedAtTurn: startedAtTurn, failed: chat.hasFailed) else { return }
        guard let old = ChatActivityPayload.open(activity.content.state, attributes: activity.attributes),
              let key = PushKeys.key(for: session.id) else {
            ending.insert(activity.id)
            enqueue(activity) { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        let next = ChatActivityPayload(
            title: chat.displayTitle, status: chat.hasFailed ? .failed : .finished,
            startedAt: old.startedAt, chat: chat.id, host: session.id
        )
        guard let state = next.sealed(with: key) else { return }
        ending.insert(activity.id)
        enqueue(activity) {
            await activity.end(
                ActivityContent(state: state, staleDate: nil, relevanceScore: self.relevance(of: next.status)),
                dismissalPolicy: .after(Date.now.addingTimeInterval(300))
            )
            await self.unregister(activity, in: session)
        }
    }

    private func payload(for chat: ChatSummary, in session: MacSession, startedAt: Int) -> ChatActivityPayload {
        let waiting = chat.isAskingQuestion || ChatActivityRequestResolver.isWaiting(on: chat.id, requests: session.requests, chats: session.chats)
        return ChatActivityPayload(
            title: chat.displayTitle, status: waiting ? .waiting : .working,
            startedAt: startedAt, chat: chat.id, host: session.id
        )
    }

    private func relevance(of status: ChatActivityStatus) -> Double {
        status == .waiting ? 100 : 50
    }

    private func observe(_ activity: Activity<ChatActivityAttributes>, in session: MacSession) {
        if let known = observations[activity.id] {
            guard known.session != ObjectIdentifier(session) else { return }
            known.token.cancel()
            known.state.cancel()
            // The new pairing has not been told where to send this activity's updates.
            registeredTokens[activity.id] = nil
        }
        let token = Task { [weak self, weak session] in
            for await value in activity.pushTokenUpdates {
                guard let self, let session else { return }
                self.enqueue(activity) { await self.register(activity, token: value, in: session) }
            }
        }
        let state = Task { [weak self, weak session] in
            for await value in activity.activityStateUpdates {
                guard let self else { return }
                guard value == .ended || value == .dismissed else { continue }
                observations[activity.id]?.token.cancel()
                observations[activity.id] = nil
                registeredTokens[activity.id] = nil
                turns[activity.id] = nil
                ending.remove(activity.id)
                if let session { self.enqueue(activity) { await self.unregister(activity, in: session) } }
                operations[activity.id] = nil
            }
        }
        observations[activity.id] = Observation(session: ObjectIdentifier(session), token: token, state: state)
    }

    private func register(_ activity: Activity<ChatActivityAttributes>, token: Data, in session: MacSession) async {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        guard activity.activityState == .active || activity.activityState == .stale,
              registeredTokens[activity.id] != hex,
              let payload = ChatActivityPayload.open(activity.content.state, attributes: activity.attributes),
              let request = await Notifications.shared.activityRequest(
                for: session.id, chat: activity.attributes.chat, token: hex, startedAt: payload.startedAt, id: activity.id
              ) else { return }
        if (try? await session.call("bridge/activity", request, timeout: .seconds(15))) != nil {
            registeredTokens[activity.id] = hex
        }
    }

    private func unregister(_ activity: Activity<ChatActivityAttributes>, in session: MacSession) async {
        registeredTokens[activity.id] = nil
        guard let payload = ChatActivityPayload.open(activity.content.state, attributes: activity.attributes) else { return }
        _ = try? await session.call("bridge/activity", [
            "chat": JSON(activity.attributes.chat), "startedAt": JSON(payload.startedAt), "activity": JSON(activity.id),
        ], timeout: .seconds(10))
    }

    /// Serializes local updates and token registration so a quick finish cannot race an earlier update.
    private func enqueue(_ activity: Activity<ChatActivityAttributes>, work: @escaping @MainActor () async -> Void) {
        let previous = operations[activity.id]
        operations[activity.id] = Task {
            await previous?.value
            await work()
        }
    }
}
