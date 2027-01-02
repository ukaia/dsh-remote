import Foundation
import Observation

/// A device without a pairing code that is asking to be let in.
struct Joiner: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var code: String
}

struct Project: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var path: String
    var chatIDs: [String]

    /// One dragged row, the way DSH wants it: which project moves, and the one it goes before.
    /// Nil `before` is the end. Nothing for a drop that leaves the order as it was.
    struct Move: Equatable {
        var id: String
        var before: String?
        /// The order to go back to if the computer does not take the move.
        var previous: [String]

        init?(in order: [String], from offsets: IndexSet, to destination: Int) {
            guard offsets.count == 1, let source = offsets.first, order.indices.contains(source),
                  destination != source, destination != source + 1 else { return nil }
            id = order[source]
            before = order.indices.contains(destination) ? order[destination] : nil
            previous = order
        }
    }
}

/// Something DSH is waiting for the person to decide.
struct PendingRequest: Identifiable, Hashable, Sendable {
    struct Option: Hashable, Sendable, Identifiable {
        var label: String
        var detail: String?
        var id: String { label }
    }

    struct Question: Hashable, Sendable, Identifiable {
        var id: String
        var title: String?
        var text: String
        var detail: String?
        var options: [Option]
        var allowsSeveral: Bool
    }

    enum Kind: Hashable, Sendable {
        case approval(tool: String, reason: String)
        case questions([Question])
    }

    var id: String
    var chatID: String
    /// The tool call that asked, used to show its command.
    var callID: String?
    var kind: Kind
    /// Opaque identity shared only with this plug-in's encrypted approval alert.
    var notificationID: String? = nil
    /// What would run or change, and why, worded by the plug-in. Older ones send neither.
    var what: String? = nil
    var why: String? = nil
}

struct ModelGroup: Identifiable, Hashable, Sendable {
    struct Model: Identifiable, Hashable, Sendable {
        struct Effort: Identifiable, Hashable, Sendable {
            var id: String
            var name: String
        }
        var id: String
        var name: String
        var detail: String?
        var efforts: [Effort]
        var defaultEffort: String?
    }
    var id: String
    var name: String
    var models: [Model]
}

extension [ModelGroup] {
    func lists(_ choice: ModelChoice) -> Bool {
        contains { $0.id == choice.provider && $0.models.contains { $0.id == choice.model } }
    }
}

struct NamedOption: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
}

struct ChatSection: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case pinned, project(String), other, recent }
    var id: String
    var title: String
    var kind: Kind
    var chatIDs: [String]
}

/// A live link to one paired DSH. Reconnects on its own and keeps the chat
/// list, projects, and waiting requests current while the app is open.
@MainActor @Observable
final class MacSession: Identifiable {
    enum Status: Equatable {
        case connecting
        case online
        case offline(String)
        /// The Mac no longer accepts this iPhone; it has to be paired again.
        case unpaired(String)
    }

    enum CatalogState: Equatable {
        case loading, loaded, failed
    }

    nonisolated let id: String
    private(set) var mac: SavedMac
    private(set) var status = Status.connecting
    private(set) var connection: BridgeConnection?
    private(set) var version = ""
    private(set) var home = ""
    private(set) var platform = ""

    private(set) var chats: [String: ChatSummary] = [:]
    private(set) var hasLoadedChats = false
    private(set) var projects: [Project] = []
    private(set) var hasLoadedProjects = false
    private(set) var archivedIDs: Set<String> = []
    private(set) var pinnedIDs: [String] = []
    private(set) var requests: [PendingRequest] = []
    /// False while a new connection has not been sent the open requests yet, when none are known.
    @ObservationIgnored private(set) var hasCurrentRequests = false
    private(set) var joiners: [Joiner] = []

    private(set) var modelGroups: [ModelGroup] = []
    private(set) var modelCatalogState: CatalogState = .loading
    private(set) var defaultModel: ModelChoice?
    private(set) var permissionOptions: [NamedOption] = []
    private(set) var defaultPermission: String?
    private(set) var defaultPermissionOptions: [NamedOption] = []
    private(set) var permissionCatalogState: CatalogState = .loading
    private(set) var agentPresets: [NamedOption] = []
    private(set) var defaultPreset: String?
    /// Goes up when plug-ins change on the Mac, so open screens reload.
    private(set) var pluginRevision = 0
    private(set) var settingsRevision = 0

    private(set) var pinnedChats: [ChatSummary] = []
    private(set) var recentChats: [ChatSummary] = []
    private(set) var chatsByProject: [String: [ChatSummary]] = [:]
    private(set) var looseChats: [ChatSummary] = []

    @ObservationIgnored private var statuses: [String: JSON] = [:]
    @ObservationIgnored private var clientID = ""
    @ObservationIgnored var drafts: [String: UnsentMessage] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var arranging = false
    @ObservationIgnored private(set) var listReceived = false
    @ObservationIgnored private var permissionAttempt = 0
    @ObservationIgnored private var modelAttempt = 0
    @ObservationIgnored private let onChange: (SavedMac) -> Void
    /// Run each time the connection comes up.
    @ObservationIgnored var onOnline: (MacSession) -> Void = { _ in }

    init(mac: SavedMac, onChange: @escaping (SavedMac) -> Void) {
        id = mac.id
        self.mac = mac
        self.onChange = onChange
    }

    var name: String { mac.name }
    var isOnline: Bool { status == .online }
    var unreadCount: Int { recentChats.count { $0.isUnread } }

    // MARK: Connection

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in await self?.run() }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        permissionAttempt += 1
        modelAttempt += 1
        clientID = ""
        hasCurrentRequests = false
        requests.removeAll()
        joiners.removeAll()
        let open = connection
        connection = nil
        if let open { Task { await open.close() } }
    }

    func reconnect() {
        stop()
        status = .connecting
        start()
    }

    /// Called when the app comes to the front. A socket that died while the
    /// app was suspended is replaced at once.
    func wake() async {
        if case .unpaired = status { return }
        guard let connection, status == .online else { return reconnect() }
        if await !connection.isAlive(within: .seconds(2)), self.connection === connection { reconnect() }
    }

    func update(_ mac: SavedMac) {
        let moved = mac.allHosts != self.mac.allHosts || mac.port != self.mac.port || mac.deviceID != self.mac.deviceID
        self.mac = mac
        onChange(mac)
        if moved { reconnect() }
    }

    private func run() async {
        var delay = 0.5
        while !Task.isCancelled {
            do {
                let key = try DeviceKey(stored: mac.key)
                let target = BridgeTarget(hostID: mac.id, hosts: mac.allHosts, port: mac.port, fingerprint: mac.fingerprint)
                let (link, welcome) = try await BridgeConnection.dial(
                    target, credential: .device(mac.deviceID, deviceName: DeviceIdentity.name), key: key
                )
                if Task.isCancelled { return await link.close() }
                learn(welcome.info)
                connection = link
                status = .online
                delay = 0.5
                onOnline(self)
                await serve(link)
                if Task.isCancelled { return }
                connection = nil
                clientID = ""
                status = .connecting
            } catch let error as BridgeError {
                if Task.isCancelled { return }
                if case .denied(let code, let message) = error, code != "bridge/protocol" {
                    status = .unpaired(message)
                    return
                }
                status = .offline(error.localizedDescription)
            } catch {
                if Task.isCancelled { return }
                status = .offline(error.localizedDescription)
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 15)
        }
    }

    /// Macs change address; remember where this one says it is now.
    private func learn(_ info: JSON) {
        version = info.version.string ?? ""
        platform = info.platform.string ?? ""
        var next = mac
        let hosts = info.hosts.array.compactMap(\.string)
        if !hosts.isEmpty { next.hosts = hosts }
        if let port = info.port.int.flatMap(UInt16.init(exactly:)) { next.port = port }
        guard next != mac else { return }
        mac = next
        onChange(next)
    }

    private func serve(_ link: BridgeConnection) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await self.follow(link, "$events") { frame in
                    // Late frames from a stopped generation cannot repopulate pending requests.
                    guard self.connection === link else { return }
                    self.receive(event: frame)
                }
            }
            group.addTask { await self.follow(link, "workspace/follow") { self.receive(workspace: $0) } }
            group.addTask { await self.follow(link, "sessionStatus/follow") { self.receive(status: $0) } }
            group.addTask {
                // The list first, so live changes have rows to land on.
                if let list = try? await link.call("session/list", ["_request": [:]]) { await self.receive(list: list) }
                await self.follow(link, "session/control") { self.receive(control: $0) }
            }
            group.addTask { await self.loadCatalogs(link) }
            group.addTask { for await list in link.joiners { await self.receive(joiners: list) } }
            _ = await link.waitUntilClosed()
            group.cancelAll()
        }
        // A stopped connection must not erase requests replayed to its replacement.
        if connection === link {
            hasCurrentRequests = false
            requests.removeAll()
            joiners.removeAll()
        }
    }

    private func receive(joiners list: JSON) {
        joiners = list.array.compactMap { item in
            item.id.string.map { Joiner(id: $0, name: item.name.string ?? "iPhone", code: item.code.string ?? "") }
        }
    }

    func answer(_ joiner: Joiner, approve: Bool) async throws {
        joiners.removeAll { $0.id == joiner.id }
        try await call(approve ? "bridge/approve" : "bridge/deny", ["id": JSON(joiner.id)])
    }

    private func follow(_ link: BridgeConnection, _ endpoint: String, _ receive: @MainActor (JSON) -> Void) async {
        do {
            let stream = try await link.open(endpoint)
            for try await item in stream.items { receive(item) }
        } catch {}
    }

    func loadCatalogs(_ link: BridgeConnection) async {
        // Side by side, so one that keeps failing does not hold up the others.
        async let models: Void = loadModels(on: link)
        async let permissions: Void = loadPermissions(on: link)
        if let presets = try? await link.call("agentPresets/list") {
            agentPresets = presets.presets.array.compactMap { item in
                item.id.string.map { NamedOption(id: $0, name: item.name.localized ?? $0.localizedCapitalized) }
            }
            defaultPreset = presets.presets.array.first { $0.isDefault.bool == true }?.id.string
        }
        _ = await (models, permissions)
    }

    func retryModels() {
        guard let connection else { return }
        Task { await loadModels(on: connection) }
    }

    private func loadModels(on link: BridgeConnection) async {
        await loadModels(
            request: { try await link.call("models/catalog") },
            isCurrent: { [weak self] in self?.connection === link }
        )
    }

    func loadModels(
        request: @escaping () async throws -> JSON,
        isCurrent: @escaping () -> Bool = { true },
        retryDelay: Double = 1
    ) async {
        await keepLoading(\.modelCatalogState, attempts: \.modelAttempt, request: request, isCurrent: isCurrent, retryDelay: retryDelay) { receive(models: $0) }
    }

    func retryPermissions() {
        guard let connection else { return }
        Task { await loadPermissions(on: connection) }
    }

    private func loadPermissions(on link: BridgeConnection) async {
        await loadPermissions(
            request: { try await link.call("permissionPresets/catalog") },
            isCurrent: { [weak self] in self?.connection === link }
        )
    }

    func loadPermissions(
        request: @escaping () async throws -> JSON,
        isCurrent: @escaping () -> Bool = { true },
        retryDelay: Double = 1
    ) async {
        await keepLoading(\.permissionCatalogState, attempts: \.permissionAttempt, request: request, isCurrent: isCurrent, retryDelay: retryDelay) { permissions in
            let options = permissions.options.array.compactMap(Self.option)
            permissionOptions = options
            // Auto is valid for one chat, not as a future-chat default. Older
            // DSH replies without defaultOptions still get the same restriction.
            defaultPermissionOptions = permissions.defaultOptions.isNull
                ? options.filter { $0.id != "auto" }
                : permissions.defaultOptions.array.compactMap(Self.option)
            defaultPermission = permissions.defaultPreset.string
        }
    }

    /// A reconnect or explicit retry supersedes older attempts. A failed refresh
    /// leaves the last good choices in place; retries back off instead of hammering DSH.
    private func keepLoading(
        _ state: ReferenceWritableKeyPath<MacSession, CatalogState>,
        attempts: ReferenceWritableKeyPath<MacSession, Int>,
        request: () async throws -> JSON,
        isCurrent: () -> Bool,
        retryDelay: Double,
        receive: (JSON) -> Void
    ) async {
        self[keyPath: attempts] += 1
        let attempt = self[keyPath: attempts]
        self[keyPath: state] = .loading
        var delay = retryDelay
        while !Task.isCancelled, attempt == self[keyPath: attempts], isCurrent() {
            do {
                let reply = try await request()
                guard attempt == self[keyPath: attempts], !Task.isCancelled, isCurrent() else { return }
                receive(reply)
                self[keyPath: state] = .loaded
                return
            } catch {
                guard attempt == self[keyPath: attempts], !Task.isCancelled else { return }
                self[keyPath: state] = .failed
                guard isCurrent() else { return }
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 15)
        }
    }

    private static func option(_ item: JSON) -> NamedOption? {
        item.value.string.map { NamedOption(id: $0, name: permissionName($0, fallback: item.name.localized)) }
    }

    static func permissionName(_ id: String, fallback: String?) -> String {
        switch id {
        case "read-only": "Read only"
        case "workspace-write": "Edit project"
        case "danger-full-access": "Full access"
        default: fallback ?? id.replacing("-", with: " ").localizedCapitalized
        }
    }

    // MARK: Requests

    /// Runs one DSH request. Throws a readable error when the Mac is offline.
    @discardableResult
    func call(_ endpoint: String, _ arguments: JSON = [:], timeout: Duration = .seconds(60)) async throws -> JSON {
        guard let connection else { throw BridgeError.failed("\(name) is not connected.") }
        return try await connection.call(endpoint, arguments, timeout: timeout)
    }

    // MARK: Incoming

    private func receive(models: JSON) {
        modelGroups = models.groups.array.compactMap { group in
            guard let id = group.id.string else { return nil }
            return ModelGroup(id: id, name: group.name.localized ?? id, models: group.models.array.compactMap { model in
                guard let modelID = model.id.string else { return nil }
                return .init(
                    id: modelID, name: model.name.localized ?? modelID, detail: model.description.localized,
                    efforts: model.reasoning.efforts.array.compactMap { effort in
                        effort.id.string.map { .init(id: $0, name: effort.name.localized ?? $0.localizedCapitalized) }
                    },
                    defaultEffort: model.reasoning.defaultEffort.string
                )
            })
        }
        defaultModel = ModelChoice(models["default"])
    }

    private func receive(list: JSON) {
        var next: [String: ChatSummary] = [:]
        for item in list.items.array {
            guard let id = item.sessionId.string else { continue }
            let chat = chats[id] ?? ChatSummary(id: id)
            chat.apply(summary: item)
            if let status = statuses[id] { chat.apply(status: status) }
            next[id] = chat
        }
        chats = next
        listReceived = true
        arrange()
        LiveActivities.shared.reconcile(self)
        LiveActivities.shared.lookForWork(in: self)
    }

    private func receive(control frame: JSON) {
        switch frame.type.string {
        case "baseline":
            for (id, entry) in frame.value.projections.object {
                guard let chat = chats[id] else { continue }
                for (key, value) in entry["values"].object { chat.apply(key: key, value: value) }
            }
            arrange()
            LiveActivities.shared.reconcile(self)
        case "projection":
            guard let chat = frame.sessionId.string.flatMap({ chats[$0] }) else { return }
            let wasBlank = chat.isBlank
            for change in frame.changes.array { change.key.string.map { chat.apply(key: $0, value: change.val) } }
            if chat.isBlank != wasBlank { arrange() }
            LiveActivities.shared.update(chat, in: self)
        default: break
        }
    }

    private func receive(status frame: JSON) {
        let states = frame.type.string == "baseline" ? frame.items.array : [frame.state]
        for state in states {
            guard let id = state.sessionId.string else { continue }
            statuses[id] = state
            if let chat = chats[id] {
                chat.apply(status: state)
                LiveActivities.shared.update(chat, in: self)
            }
        }
    }

    private func receive(workspace frame: JSON) {
        switch frame.type.string {
        case "baseline", "replace":
            projects = frame.value.items.array.compactMap(project)
            hasLoadedProjects = true
            archivedIDs = Set(frame.value.archivedSessionIds.array.compactMap(\.string))
            pinnedIDs = frame.value.pinnedSessionIds.array.compactMap(\.string)
        case "upsert":
            guard let project = project(frame.workspace) else { return }
            if let index = projects.firstIndex(where: { $0.id == project.id }) { projects[index] = project } else { projects.insert(project, at: 0) }
        case "remove": projects.removeAll { $0.id == frame.workspaceId.string }
        case "order":
            sortProjects(as: frame.workspaceIds.array.compactMap(\.string))
        case "archived": archivedIDs = Set(frame.archivedSessionIds.array.compactMap(\.string))
        case "pinned": pinnedIDs = frame.pinnedSessionIds.array.compactMap(\.string)
        default: return
        }
        arrange()
        // A chat's project decides the color of its tile.
        LiveActivities.shared.refresh(in: self)
    }

    private func sortProjects(as ids: [String]) {
        let order = Dictionary(ids.enumerated().map { ($1, $0) }) { first, _ in first }
        projects.sort { order[$0.id, default: .max] < order[$1.id, default: .max] }
    }

    private func project(_ view: JSON) -> Project? {
        guard let id = view.workspaceId.string, let path = view.path.string else { return nil }
        let title = view.title.string ?? ""
        return Project(id: id, title: title.isEmpty ? RemotePath.lastComponent(of: path, platform: platform) : title, path: path,
                       chatIDs: view.sessionIds.array.compactMap(\.string))
    }

    private func receive(event frame: JSON) {
        switch frame.type.string {
        case "ready":
            clientID = frame.clientId.string ?? ""
            home = frame.host.home.string ?? ""
            settleRequests()
        case "waterfall":
            guard let request = Self.request(frame) else { return }
            requests.removeAll { $0.id == request.id }
            requests.append(request)
            LiveActivities.shared.refresh(in: self)
        case "cancel":
            requests.removeAll { $0.id == frame.eventId.string }
            LiveActivities.shared.refresh(in: self)
        case "emit": receive(notice: frame.event.string ?? "", frame.args.array)
        default: break
        }
    }

    /// DSH sends the open requests right behind `ready`, without saying which is the last.
    private func settleRequests() {
        hasCurrentRequests = false
        let client = clientID
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard client == clientID else { return }
            hasCurrentRequests = true
            LiveActivities.shared.refresh(in: self)
        }
    }

    private func receive(notice name: String, _ arguments: [JSON]) {
        let id = arguments.first?.string
        switch name {
        case "api-session/added":
            guard let summary = arguments.first, let id = summary.sessionId.string else { return }
            let chat = chats[id] ?? ChatSummary(id: id)
            chat.apply(summary: summary)
            chats[id] = chat
            arrange()
            LiveActivities.shared.update(chat, in: self, begin: chat.isRunning)
        case "api-session/removed":
            guard let id else { return }
            chats[id] = nil
            arrange()
            LiveActivities.shared.remove(chat: id, in: self)
        case "api-session/status":
            if let id, let running = arguments.last?.bool, let chat = chats[id] {
                let wasRunning = chat.isRunning
                chat.setRunning(running)
                LiveActivities.shared.update(chat, in: self, begin: running && !wasRunning)
            }
        case "api-session/activity":
            guard let id, let date = arguments.last?.date else { return }
            chats[id]?.setUpdated(date)
            arrange()
        // `adapters-updated` says a provider was added or removed, and `reference-updated` that a key was.
        case "llm/adapters-updated", "llm/models-updated", "credentials/reference-updated", "permission-presets/catalog-changed", "settings/document-updated":
            settingsRevision += 1
            if let connection { Task { await loadCatalogs(connection) } }
        default:
            if name.hasPrefix("plugin-manager/") { pluginRevision += 1 }
        }
    }

    static func request(_ frame: JSON) -> PendingRequest? {
        guard let id = frame.eventId.string, let chatID = frame.agentId.string else { return nil }
        let request = frame.request
        switch frame.event.string {
        case "approval/request":
            let reason = request.displayReason.localized ?? request.reason.string ?? "DSH needs your permission to continue."
            return PendingRequest(id: id, chatID: chatID, callID: request.callId.string,
                                  kind: .approval(tool: request.toolName.string ?? "tool", reason: reason),
                                  notificationID: request.dshRemoteApprovalId.string,
                                  what: request.dshRemoteApprovalWhat.string, why: request.dshRemoteApprovalWhy.string ?? reason)
        case "user-questions/request":
            let questions = request.questions.array.enumerated().map { index, question in
                PendingRequest.Question(
                    id: question.id.string ?? String(index), title: question.header.string, text: question.question.string ?? "",
                    detail: question.detail.string,
                    options: question.options.array.compactMap { option in option.label.string.map { .init(label: $0, detail: option.description.string) } },
                    allowsSeveral: question.multiSelect.bool ?? false
                )
            }
            return PendingRequest(id: id, chatID: chatID, callID: request.callId.string, kind: .questions(questions))
        default: return nil
        }
    }

    /// A notification answers its original approval, never whichever request arrived last.
    static func notificationRequest(_ id: String, in requests: [PendingRequest]) -> PendingRequest? {
        requests.first { request in
            guard request.notificationID == id else { return false }
            if case .approval = request.kind { return true }
            return false
        }
    }

    /// Several changes often arrive together; sort once for all of them.
    private func arrange() {
        guard !arranging else { return }
        arranging = true
        Task {
            arranging = false
            let visible = chats.values.filter { !$0.isBlank && !$0.isSubagent && !archivedIDs.contains($0.id) }.sorted { $0.updatedAt > $1.updatedAt }
            let pinned = pinnedIDs.compactMap { id in visible.first { $0.id == id } }
            var owner: [String: String] = [:]
            for project in projects { for id in project.chatIDs { owner[id] = project.id } }
            var grouped: [String: [ChatSummary]] = [:]
            var loose: [ChatSummary] = []
            for chat in visible {
                if let project = owner[chat.id] { grouped[project, default: []].append(chat) } else { loose.append(chat) }
            }
            if recentChats.map(\.id) != visible.map(\.id) { recentChats = visible }
            if pinnedChats.map(\.id) != pinned.map(\.id) { pinnedChats = pinned }
            if looseChats.map(\.id) != loose.map(\.id) { looseChats = loose }
            if chatsByProject.mapValues({ $0.map(\.id) }) != grouped.mapValues({ $0.map(\.id) }) { chatsByProject = grouped }
            if listReceived, !hasLoadedChats { hasLoadedChats = true }
        }
    }

    // MARK: Chats

    /// Chats that DSH's agents started to split up the work of this one.
    func name(subagents: JSON) {
        for agent in subagents.array {
            guard let chat = agent.id.string.flatMap({ chats[$0] }), let name = agent.label.string ?? agent.name.string, chat.agentName != name else { continue }
            chat.agentName = name
        }
    }

    func subagents(of chatID: String) -> [ChatSummary] {
        chats.values.filter { $0.isSubagent && $0.parentID == chatID }.sorted { $0.updatedAt > $1.updatedAt }
    }

    var archivedChats: [ChatSummary] {
        archivedIDs.compactMap { chats[$0] }.filter { !$0.isSubagent }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func project(containing chatID: String) -> Project? {
        if let project = projects.first(where: { $0.chatIDs.contains(chatID) }) { return project }
        // A subagent belongs where its main chat does.
        return chats[chatID]?.parentID.flatMap(project(containing:))
    }
    func requests(for chatID: String) -> [PendingRequest] { requests.filter { $0.chatID == chatID } }

    func answer(_ request: PendingRequest, with value: JSON, timeout: Duration = .seconds(60)) async throws {
        try await call("$events/result", ["clientId": JSON(clientID), "eventId": JSON(request.id), "outcome": ["kind": "result", "value": value]], timeout: timeout)
        requests.removeAll { $0.id == request.id }
        LiveActivities.shared.refresh(in: self)
    }

    /// A background action may arrive before a fresh event stream has replayed its pending request.
    func answerNotification(_ id: String, with outcome: String, timeout: Duration = .seconds(15)) async throws {
        reconnect()
        let deadline = ContinuousClock.now + timeout
        while !Task.isCancelled {
            if !clientID.isEmpty, let request = Self.notificationRequest(id, in: requests) {
                let remaining = min(max(deadline - ContinuousClock.now, .milliseconds(1)), .seconds(5))
                try await answer(request, with: JSON(outcome), timeout: remaining)
                return
            }
            guard ContinuousClock.now < deadline else {
                throw BridgeError.failed("The approval expired or the computer could not be reached.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw CancellationError()
    }

    func setPinned(_ pinned: Bool, chatID: String) async throws {
        try await call(pinned ? "workspace/pinSession" : "workspace/unpinSession", ["request": ["sessionId": JSON(chatID)]])
    }

    func archive(_ chatID: String) async throws {
        try await call("workspace/archiveSession", ["request": ["sessionId": JSON(chatID), "stopActivity": true]])
    }

    func unarchive(_ chatID: String) async throws {
        try await call("workspace/unarchiveSession", ["request": ["sessionId": JSON(chatID)]])
    }

    func rename(_ chatID: String, to title: String) async throws {
        try await call("session/rename", ["request": ["sessionId": JSON(chatID), "title": JSON(title)]])
    }

    /// A project's chats the way the main list has them: pinned ones first, in their own order.
    func chats(in projectID: String) -> (pinned: [ChatSummary], others: [ChatSummary]) {
        let chats = chatsByProject[projectID] ?? []
        return (pinnedChats.filter { pinned in chats.contains { $0.id == pinned.id } }, chats.filter { !pinnedIDs.contains($0.id) })
    }

    /// "Plan" becomes "Plan (1)", then "Plan (2)", as in DSH's own app.
    nonisolated static func copyTitle(of title: String, taken: Set<String>) -> String {
        var base = title + " ", number = 0, brackets: (Character, Character) = ("(", ")")
        for (open, close) in [("(", ")"), ("（", "）")] as [(Character, Character)] where title.last == close {
            guard let start = title.lastIndex(of: open), let last = Int(title[title.index(after: start)...].dropLast()), last >= 0, last < .max else { continue }
            (base, number, brackets) = (String(title[..<start]), last, (open, close))
        }
        var next: String
        repeat {
            number += 1
            next = "\(base)\(brackets.0)\(number)\(brackets.1)"
        } while taken.contains(next)
        return next
    }

    /// Copies a chat, up to one of its events or its last finished turn. DSH gives the copy the same title.
    func fork(_ chatID: String, at seq: Int? = nil) async throws -> String {
        let result = try await call("session/fork", ["request": JSON(compact: ["sessionId": JSON(chatID), "atSeq": seq.map { JSON($0) }])])
        guard let id = result.sessionId.string else { throw BridgeError.failed("DSH did not return the new chat.") }
        // The copy is there and usable, even if it keeps the old title.
        if let title = chats[chatID]?.title, !title.isEmpty { try? await rename(id, to: Self.copyTitle(of: title, taken: Set(chats.values.map(\.title)))) }
        return id
    }

    func markRead(_ chat: ChatSummary) {
        guard chat.isUnread else { return }
        chat.markReadLocally()
        let turn = chat.completedTurn
        Task { _ = try? await call("sessionStatus/mark", ["sessionId": JSON(chat.id), "action": ["type": "read", "throughTurn": JSON(turn)]]) }
    }

    func markUnread(_ chatID: String) async throws {
        try await call("sessionStatus/mark", ["sessionId": JSON(chatID), "action": ["type": "unread"]])
    }

    // MARK: Projects

    @discardableResult
    func addProject(path: String) async throws -> String {
        let result = try await call("workspace/create", ["request": ["path": JSON(path)]])
        guard let id = result.workspace.workspaceId.string else { throw BridgeError.failed("DSH did not return the project.") }
        return id
    }

    func renameProject(_ id: String, to title: String) async throws {
        try await call("workspace/rename", ["request": ["workspaceId": JSON(id), "title": JSON(title)]])
    }

    func removeProject(_ id: String) async throws {
        try await call("workspace/delete", ["request": ["workspaceId": JSON(id)]])
    }

    /// Shows a dropped row in its new place at once; `save` tells the computer.
    func moveProject(from offsets: IndexSet, to destination: Int) -> Project.Move? {
        guard let move = Project.Move(in: projects.map(\.id), from: offsets, to: destination) else { return nil }
        projects.move(fromOffsets: offsets, toOffset: destination)
        return move
    }

    /// Saves the order on the computer, where DSH shows it too.
    func save(_ move: Project.Move) async throws {
        do {
            try await call("workspace/insertBefore", ["request": JSON(compact: ["workspaceId": JSON(move.id), "beforeWorkspaceId": move.before.map { JSON($0) }])])
        } catch {
            sortProjects(as: move.previous)
            throw error
        }
    }

    /// `~/Developer/App` instead of the whole path.
    func shortPath(_ path: String) -> String {
        RemotePath.shortening(path, home: home, platform: platform)
    }

    /// The default model when DSH's model list lacks it, for example after a provider's models changed.
    var unlistedDefaultModel: ModelChoice? {
        defaultModel.flatMap { modelGroups.lists($0) ? nil : $0 }
    }

    func modelName(_ choice: ModelChoice) -> String {
        modelGroups.first { $0.id == choice.provider }?.models.first { $0.id == choice.model }?.name ?? choice.model
    }

    /// A provider's display name for account rows, falling back to its id when
    /// DSH's model list does not name it.
    func providerName(_ id: String) -> String {
        if let name = modelGroups.first(where: { $0.id == id })?.name { return name }
        switch id {
        case "deepseek", "deepseek-official", "deepseek-account": return "DeepSeek"
        default: return id
        }
    }
}

#if DEBUG
extension MacSession {
    /// For previews: the same frames DSH sends, without a connection. Anything that asks the computer still fails.
    func loadPreview(workspace: JSON, list: JSON, statuses: JSON, events: [JSON], status: Status) async {
        receive(workspace: workspace)
        receive(list: list)
        receive(status: statuses)
        for event in events { receive(event: event) }
        self.status = status
        while !hasLoadedChats { await Task.yield() }
    }
}
#endif
