@preconcurrency import ActivityKit
import CryptoKit
import Foundation

@MainActor
enum ChatActivityRequestResolver {
    /// The oldest request of the chat or its helpers, which is also the one the plug-in shows.
    static func request(on chatID: String, requests: [PendingRequest], chats: [String: ChatSummary]) -> PendingRequest? {
        requests.first { request in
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

    struct Tile {
        var id: String
        var isLive: Bool
        /// Nil when the tile cannot be read.
        var startedAt: Int?
    }

    /// There is one tile at a time: a running turn before a finished one, then the newest.
    static func tileToKeep(_ tiles: [Tile]) -> String? {
        tiles.filter { $0.startedAt != nil }
            .max { ($0.isLive ? 1 : 0, $0.startedAt ?? 0) < ($1.isLive ? 1 : 0, $1.startedAt ?? 0) }?.id
    }
}

/// Shows one tile for the chat that works, moves it on when that chat is over, and keeps a tile that survived
/// an app launch in sync. The plug-in does the same while the app is closed, but only the app can start a tile.
@MainActor
final class LiveActivities {
    static let shared = LiveActivities()

    private struct Observation {
        /// Pairing again makes a new session for the same computer, which the old observers would never reach.
        var session: ObjectIdentifier
        var token: Task<Void, Never>
        var state: Task<Void, Never>
    }

    /// The chat a tile shows, and how many turns it had completed when the shown one started.
    private struct Turn {
        var chat: String
        var completed: Int
    }

    /// What the computer was told about a tile. Anything new is sent again.
    private struct Registration: Equatable {
        var chat: String
        var token: String
        var tint: Int?
        var tints: [String: Int]
    }

    private var isActive = false
    /// The computers that were asked for running chats since the app was last opened.
    private var looked: Set<String> = []
    private var observations: [String: Observation] = [:]
    private var operations: [String: Task<Void, Never>] = [:]
    private var registrations: [String: Registration] = [:]
    private var turns: [String: Turn] = [:]
    /// Activities whose end was asked for but which ActivityKit may still report as active.
    private var ending: Set<String> = []
    /// Activities on their way to another chat, which still have the content of the one before.
    private var moving: Set<String> = []
    /// Answers given on a tile, by request, so a refresh in between does not bring the buttons back.
    private var answers: [String: ChatActivityAnswer] = [:]

    func setActive(_ active: Bool, sessions: [MacSession]) {
        isActive = active
        guard active else { return }
        // Re-register an unchanged token to replay current state and recover from a relay address change.
        registrations.removeAll()
        // In the app the request can be seen and answered again.
        answers = answers.filter { $0.value == .sending }
        // Also clears what an older version left behind: several tiles, or ones that cannot be read.
        endAll(except: ChatActivityLifecycle.tileToKeep(Activity<ChatActivityAttributes>.activities.map {
            .init(id: $0.id, isLive: acceptsUpdates($0), startedAt: payload(of: $0)?.startedAt)
        }))
        for session in sessions { reconcile(session) }
    }

    /// The app was closed, and not just covered by Notification Center, where a tile can be swiped away.
    func leave() { looked.removeAll() }

    /// Once each time the app is opened: shows what already works, so a tile swiped away in the meantime comes back.
    /// Needs the computer's current chats.
    func lookForWork(in session: MacSession) {
        guard isActive, session.isOnline, session.listReceived, looked.insert(session.id).inserted,
              !Activity<ChatActivityAttributes>.activities.contains(where: acceptsUpdates),
              let chat = workingChat(in: session) else { return }
        start(chat, in: session)
    }

    /// The one to show: a chat that waits for an answer, or else the newest. The plug-in chooses the same way.
    private func workingChat(in session: MacSession, except over: String? = nil) -> ChatSummary? {
        session.chats.values
            .filter { $0.isRunning && !$0.isSubagent && $0.id != over && !session.archivedIDs.contains($0.id) }
            .max { (isWaiting($0, in: session) ? 1 : 0, $0.updatedAt) < (isWaiting($1, in: session) ? 1 : 0, $1.updatedAt) }
    }

    /// Reconnects observers and tokens without recreating an activity a person dismissed.
    func reconcile(_ session: MacSession) {
        for activity in Activity<ChatActivityAttributes>.activities where activity.attributes.host == session.id && acceptsUpdates(activity) {
            let id = chatID(of: activity)
            let chat = session.chats[id]
            if ChatActivityLifecycle.isOrphan(chatExists: chat != nil, listReceived: session.listReceived) {
                remove(chat: id, in: session)
                continue
            }
            observe(activity, in: session)
            if let chat { update(chat, in: session) }
        }
    }

    func update(_ chat: ChatSummary, in session: MacSession, begin: Bool = false) {
        let existing = Activity<ChatActivityAttributes>.activities.first {
            $0.attributes.host == session.id && !moving.contains($0.id) && chatID(of: $0) == chat.id && acceptsUpdates($0)
        }
        if let existing, turns[existing.id]?.chat != chat.id {
            turns[existing.id] = Turn(chat: chat.id, completed: chat.isRunning ? chat.completedTurn : max(0, chat.completedTurn - 1))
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
        } else if begin, !isTileWaiting {
            start(chat, in: session)
        }
    }

    /// A chat that starts to work does not take the tile from one whose question is still open.
    private var isTileWaiting: Bool {
        Activity<ChatActivityAttributes>.activities.contains { acceptsUpdates($0) && payload(of: $0)?.status == .waiting }
    }

    private func acceptsUpdates(_ activity: Activity<ChatActivityAttributes>) -> Bool {
        ChatActivityLifecycle.acceptsUpdates(activity.activityState, isEnding: ending.contains(activity.id))
    }

    private func payload(of activity: Activity<ChatActivityAttributes>) -> ChatActivityPayload? {
        ChatActivityPayload.open(activity.content.state, attributes: activity.attributes)
    }

    private func chatID(of activity: Activity<ChatActivityAttributes>) -> String {
        payload(of: activity)?.chat ?? activity.attributes.chat
    }

    /// After something beside the chats changed: what they wait for, or their projects.
    func refresh(in session: MacSession) {
        for activity in Activity<ChatActivityAttributes>.activities where activity.attributes.host == session.id {
            guard let chat = session.chats[chatID(of: activity)] else { continue }
            update(chat, in: session)
        }
    }

    /// The observer of each one tells its computer to stop sending updates.
    private func endAll(except kept: String?) {
        for activity in Activity<ChatActivityAttributes>.activities where activity.id != kept {
            if acceptsUpdates(activity) { ending.insert(activity.id) }
            enqueue(activity) { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Claims a request for one answer. A second tap, or the other button, does nothing.
    func beginAnswer(_ approval: String, on host: String) async -> Bool {
        guard answers[approval] == nil else { return false }
        await show(.sending, for: approval, on: host)
        return true
    }

    func finishAnswer(_ approval: String, on host: String, sent: Bool) async {
        await show(sent ? nil : .failed, for: approval, on: host)
    }

    /// Returns once the tile has changed, since the app can be suspended right after a button's work.
    private func show(_ answer: ChatActivityAnswer?, for approval: String, on host: String) async {
        answers[approval] = answer
        for activity in Activity<ChatActivityAttributes>.activities where activity.attributes.host == host && acceptsUpdates(activity) {
            enqueue(activity) {
                // Read here: an earlier update may have moved the tile on to another request.
                guard let key = activity.attributes.key,
                      let payload = self.payload(of: activity),
                      let next = payload.answering(approval, with: answer), let state = next.sealed(with: key) else { return }
                await activity.update(ActivityContent(state: state, staleDate: nil, relevanceScore: self.relevance(of: next.status)))
            }
            await operations[activity.id]?.value
        }
    }

    func endAll(on host: String) async {
        for activity in Activity<ChatActivityAttributes>.activities where activity.attributes.host == host {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    func remove(chat: String, in session: MacSession) {
        for activity in Activity<ChatActivityAttributes>.activities where activity.attributes.host == session.id && chatID(of: activity) == chat {
            ending.insert(activity.id)
            enqueue(activity) {
                await activity.end(nil, dismissalPolicy: .immediate)
                await self.unregister(activity, chat: chat, in: session)
            }
        }
    }

    private func start(_ chat: ChatSummary, in session: MacSession) {
        guard isActive, Notifications.shared.isAvailable, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let startedAt = Int(Date.now.timeIntervalSince1970)
        let payload = payload(for: chat, in: session, startedAt: startedAt)
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        guard let state = payload.sealed(with: key) else { return }
        do {
            let activity = try Activity<ChatActivityAttributes>.request(
                attributes: ChatActivityAttributes(host: session.id, chat: chat.id, key: key),
                content: ActivityContent(state: state, staleDate: nil, relevanceScore: relevance(of: payload.status)),
                pushType: .token
            )
            turns[activity.id] = Turn(chat: chat.id, completed: chat.completedTurn)
            observe(activity, in: session)
            endAll(except: activity.id)
        } catch {
            // ActivityKit denies unsupported devices and a person's Live Activity setting here.
        }
    }

    private func synchronize(_ activity: Activity<ChatActivityAttributes>, with chat: ChatSummary, in session: MacSession) {
        observe(activity, in: session)
        guard let old = payload(of: activity) else {
            ending.insert(activity.id)
            enqueue(activity) { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        let fresh = payload(for: chat, in: session, startedAt: old.startedAt)
        // No requests are known yet, which does not mean that this one was answered.
        let next = session.hasCurrentRequests ? fresh : fresh.stillWaiting(as: old, answer: old.approval.flatMap { answers[$0] })
        if old != next, let key = activity.attributes.key, let state = next.sealed(with: key) {
            enqueue(activity) {
                await activity.update(ActivityContent(state: state, staleDate: nil, relevanceScore: self.relevance(of: next.status)))
            }
        }
        if let token = activity.pushToken {
            enqueue(activity) { await self.register(activity, token: token, in: session) }
        }
    }

    private func finish(_ activity: Activity<ChatActivityAttributes>, with chat: ChatSummary, in session: MacSession) {
        guard let startedAtTurn = turns[activity.id]?.completed,
              ChatActivityCompletion.isFinal(completedTurn: chat.completedTurn, startedAtTurn: startedAtTurn, failed: chat.hasFailed) else { return }
        guard let old = payload(of: activity),
              let key = activity.attributes.key else {
            ending.insert(activity.id)
            enqueue(activity) { await activity.end(nil, dismissalPolicy: .immediate) }
            return
        }
        if let next = workingChat(in: session, except: chat.id) {
            move(activity, from: chat.id, to: next, in: session)
            return
        }
        let next = ChatActivityPayload(
            title: chat.displayTitle, status: chat.hasFailed ? .failed : .finished,
            startedAt: old.startedAt, chat: chat.id, host: session.id,
            seconds: max(0, Int(Date.now.timeIntervalSince1970) - old.startedAt), tint: tint(of: chat.id, in: session)
        )
        guard let state = next.sealed(with: key) else { return }
        ending.insert(activity.id)
        enqueue(activity) {
            await activity.end(
                ActivityContent(state: state, staleDate: nil, relevanceScore: self.relevance(of: next.status)),
                dismissalPolicy: .after(Date.now.addingTimeInterval(300))
            )
            await self.unregister(activity, chat: chat.id, in: session)
        }
    }

    /// An activity cannot be started in the background, but one that runs can show another chat.
    private func move(_ activity: Activity<ChatActivityAttributes>, from over: String, to chat: ChatSummary, in session: MacSession) {
        // When its turn began is only known to the computer, which corrects this.
        let next = payload(for: chat, in: session, startedAt: Int(Date.now.timeIntervalSince1970))
        guard let key = activity.attributes.key, let state = next.sealed(with: key) else { return }
        moving.insert(activity.id)
        turns[activity.id] = Turn(chat: chat.id, completed: chat.completedTurn)
        enqueue(activity) {
            await activity.update(ActivityContent(state: state, staleDate: nil, relevanceScore: self.relevance(of: next.status)))
            await self.unregister(activity, chat: over, in: session)
            self.moving.remove(activity.id)
            // Registers the tile for its new chat, and catches up with what happened to that one meanwhile.
            self.update(chat, in: session)
        }
    }

    private func isWaiting(_ chat: ChatSummary, in session: MacSession) -> Bool {
        chat.isAskingQuestion || ChatActivityRequestResolver.request(on: chat.id, requests: session.requests, chats: session.chats) != nil
    }

    private func tint(of chat: String, in session: MacSession) -> Int? {
        session.project(containing: chat).map { ProjectLook.load($0.id).tint }
    }

    private func payload(for chat: ChatSummary, in session: MacSession, startedAt: Int) -> ChatActivityPayload {
        let request = ChatActivityRequestResolver.request(on: chat.id, requests: session.requests, chats: session.chats)
        var payload = ChatActivityPayload(
            title: chat.displayTitle, status: isWaiting(chat, in: session) ? .waiting : .working,
            startedAt: startedAt, chat: chat.id, host: session.id, tint: tint(of: chat.id, in: session)
        )
        if let request, case .approval(let tool, _) = request.kind {
            payload.tool = tool
            payload.what = request.what
            payload.why = request.why
            payload.approval = request.notificationID
            payload.answer = request.notificationID.flatMap { answers[$0] }
        }
        return payload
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
            registrations[activity.id] = nil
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
                registrations[activity.id] = nil
                turns[activity.id] = nil
                ending.remove(activity.id)
                moving.remove(activity.id)
                let chat = chatID(of: activity)
                if let session { self.enqueue(activity) { await self.unregister(activity, chat: chat, in: session) } }
                operations[activity.id] = nil
            }
        }
        observations[activity.id] = Observation(session: ObjectIdentifier(session), token: token, state: state)
    }

    private func register(_ activity: Activity<ChatActivityAttributes>, token: Data, in session: MacSession) async {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        guard session.connection != nil, activity.activityState == .active || activity.activityState == .stale,
              let payload = payload(of: activity), let key = activity.attributes.key else { return }
        let tints = Dictionary(session.projects.map { ($0.path, ProjectLook.load($0.id).tint) }) { first, _ in first }
        let next = Registration(chat: payload.chat, token: hex, tint: payload.tint, tints: tints)
        guard registrations[activity.id] != next,
              let request = await Notifications.shared.activityRequest(for: payload, key: key, token: hex, id: activity.id, tints: tints) else { return }
        if (try? await session.call("bridge/activity", request, timeout: .seconds(15))) != nil {
            registrations[activity.id] = next
        }
    }

    /// The activity's own id is enough to find it, also when the computer moved it to another chat.
    private func unregister(_ activity: Activity<ChatActivityAttributes>, chat: String, in session: MacSession) async {
        registrations[activity.id] = nil
        _ = try? await session.call("bridge/activity", ["chat": JSON(chat), "activity": JSON(activity.id)], timeout: .seconds(10))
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
