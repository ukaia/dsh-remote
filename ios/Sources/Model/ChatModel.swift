import Foundation
import Observation
import UIKit

struct PromptAttachment: Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var mediaType: String
    var data: Data
}

struct UnsentMessage {
    var text: String
    var attachments: [PromptAttachment]
}

struct SlashCommand: Identifiable, Hashable, Sendable {
    var id: String { name }
    var name: String
    var detail: String
    var hint: String?
}

/// One open chat. A new chat has no DSH session until its first message.
@MainActor @Observable
final class ChatModel: Identifiable {
    let id = UUID()
    let session: MacSession
    private(set) var chatID: String?
    /// Where a new chat will start. Nil for none.
    var projectID: String? {
        didSet {
            guard projectID != oldValue, chatID == nil else { return }
            session.drafts[Self.draftKey(nil, oldValue)] = nil
            keepDraft()
        }
    }

    private(set) var items: [ChatItem] = []
    private(set) var live: [ChatItem] = []
    private(set) var hasMore = false
    private(set) var isLoadingOlder = false
    private(set) var hasLoaded = false
    private(set) var loadError: String?
    /// Messages sent from here that DSH has not recorded yet.
    private(set) var outgoing: [ChatItem] = []
    private(set) var commands: [SlashCommand] = []
    private(set) var isSending = false

    /// The row that says DSH works, shown until there is something to read.
    static let workingRow = "working"
    /// The last row of the transcript, which the screen keeps in view.
    var newestRow: String? {
        if isRunning, live.isEmpty { return Self.workingRow }
        return live.last?.id ?? outgoing.last?.id ?? items.last?.id
    }

    /// Choices made before the chat exists.
    var draftModel: ModelChoice?
    var draftPermission: String?
    var draftPreset: String?

    /// Kept with the Mac, so an unsent message survives leaving the chat.
    var draft: String { didSet { keepDraft() } }
    var attachments: [PromptAttachment] { didSet { keepDraft() } }

    @ObservationIgnored private let builder = TranscriptBuilder()
    @ObservationIgnored private var publishing: Task<Void, Never>?
    private struct FollowKey: Equatable { var chatID: String?; var connection: ObjectIdentifier? }
    @ObservationIgnored private var followed: FollowKey?
    @ObservationIgnored private var following: Task<Void, Never>?

    init(session: MacSession, chatID: String?, projectID: String? = nil) {
        self.session = session
        self.chatID = chatID
        self.projectID = projectID
        hasLoaded = chatID == nil
        let kept = session.drafts[Self.draftKey(chatID, projectID)]
        draft = kept?.text ?? ""
        attachments = kept?.attachments ?? []
    }

    private static func draftKey(_ chatID: String?, _ projectID: String?) -> String { chatID ?? "new in \(projectID ?? "no project")" }

    private func keepDraft() {
        session.drafts[Self.draftKey(chatID, projectID)] = draft.isEmpty && attachments.isEmpty ? nil : UnsentMessage(text: draft, attachments: attachments)
    }

    /// A message the outline asked the transcript to show.
    var outlineTarget: String?
    /// An image opened from the transcript. Kept here and not in its row, which a lazy
    /// stack can drop, or a finished turn replace, while the image is on screen.
    var openedImage: URL?
    /// The ones to swipe through from there.
    private(set) var openedImages: [URL] = []
    /// The originals of the images loaded so far, by computer, chat and image, so opening a chat again does not load them again.
    private static var imageFiles: [[String]: URL] = [:]
    private static let pictures: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 100_000_000
        return cache
    }()
    #if DEBUG
    /// For tests and previews, which have no computer to ask.
    @ObservationIgnored var sampleImage: ((ChatImage) async throws -> Data)?
    #endif
    var summary: ChatSummary? { chatID.flatMap { session.chats[$0] } }
    var isRunning: Bool { summary?.isRunning ?? false }
    var model: ModelChoice? { summary?.model ?? draftModel ?? projectDefaults?.model ?? session.defaultModel }
    var permission: String? { summary?.permission ?? draftPermission ?? projectDefaults?.permission ?? session.defaultPermission }
    /// What this device starts new chats of the project with.
    private var projectDefaults: ProjectDefaults? { chatID == nil ? projectID.map(ProjectDefaults.load) : nil }
    var directory: String? { summary?.directory ?? session.projects.first { $0.id == projectID }?.path }

    // MARK: Reading

    /// Follows the chat over this connection for as long as the model lives. The model
    /// owns this and not the screen: SwiftUI can skip a screen's `task` when a split
    /// view shows a second chat, and that chat would stay silent.
    func follow(_ connection: BridgeConnection?) {
        let key = FollowKey(chatID: chatID, connection: connection.map(ObjectIdentifier.init))
        guard key != followed else { return }
        followed = key
        following?.cancel()
        guard let chatID, let connection else { return }
        Task { await loadCommands() }
        let address = address(of: chatID)
        following = Task { [weak self, builder] in
            do {
                let stream = try await connection.open("session/follow", ["request": [
                    "address": address,
                    "maxMessages": 200, "turnWindow": ["minMessages": 50, "minTurns": 2],
                    "assistantStream": true, "activate": true,
                ]])
                self?.loadError = nil
                for try await frame in stream.items {
                    let isUrgent = await builder.ingest(frame)
                    if isUrgent { await self?.publish() } else { self?.publishSoon() }
                }
            } catch is CancellationError {} catch {
                if !Task.isCancelled, let self, connection === session.connection { loadError = error.localizedDescription }
            }
        }
    }

    /// DSH reads a subagent's chat only by way of the chat that started it.
    private func address(of chatID: String) -> JSON {
        guard let summary = session.chats[chatID], summary.isSubagent, let parent = summary.parentID else { return ["kind": "session", "sessionId": JSON(chatID)] }
        return ["kind": "subagent", "parentSessionId": JSON(parent), "childSessionId": JSON(chatID), "mode": "unknown"]
    }

    deinit { following?.cancel() }

    func loadCommands() async {
        guard let chatID, let list = try? await session.call("commands/list", ["agentId": JSON(chatID)]) else { return }
        commands = list.array.compactMap { item in
            guard let name = item.name.string, name != "export" else { return nil }
            return SlashCommand(name: name, detail: item.description.localized ?? "", hint: item.input.hint.string)
        }
    }

    func loadOlder() async {
        guard let chatID, hasMore, !isLoadingOlder, let before = await builder.oldestSeq else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        guard let page = try? await session.call("session/events", ["request": [
            "address": address(of: chatID), "beforeSeq": JSON(before),
            "maxMessages": 200, "turnWindow": ["minMessages": 50, "minTurns": 2],
        ]]) else { return }
        await builder.prepend(page)
        await publish()
    }

    /// Text arrives many times a second; the screen updates at most every 50 ms.
    private func publishSoon() {
        guard publishing == nil else { return }
        publishing = Task {
            try? await Task.sleep(for: .milliseconds(50))
            publishing = nil
            await publish()
        }
    }

    private func publish() async {
        let snapshot = await builder.snapshot
        if items != snapshot.items { items = snapshot.items }
        if live != snapshot.live { live = snapshot.live }
        if hasMore != snapshot.hasMore { hasMore = snapshot.hasMore }
        if !hasLoaded { hasLoaded = true }
        if !outgoing.isEmpty { settleOutgoing() }
    }

    /// Drops local echoes once DSH shows the same message itself.
    private func settleOutgoing() {
        let recent = items.suffix(30)
        outgoing.removeAll { echo in
            guard case .prompt(let text, _, _) = echo.content, let sent = echo.date else { return true }
            return recent.contains {
                if case .prompt(text, _, _) = $0.content, let date = $0.date { date > sent.addingTimeInterval(-120) } else { false }
            }
        }
    }

    // MARK: Writing

    private var lastSent: (String, [PromptAttachment])?

    /// Sends the draft. While a turn runs, `steer` puts it into that turn;
    /// otherwise it waits for the next one.
    func send(steer: Bool = false) async throws {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = attachments
        guard !text.isEmpty || !files.isEmpty, !isSending else { return }
        draft = ""
        attachments = []
        do { try await deliver(text, files, steer: steer) } catch {
            // Give the message back so nothing typed is lost.
            if draft.isEmpty { draft = text }
            if attachments.isEmpty { attachments = files }
            throw error
        }
    }

    private func deliver(_ text: String, _ files: [PromptAttachment], steer: Bool = false) async throws {
        isSending = true
        defer { isSending = false }

        let wasRunning = isRunning
        lastSent = (text, files)
        var echo: ChatItem?
        if !wasRunning, !text.hasPrefix("/") {
            let item = ChatItem(id: "out.\(UUID())", date: .now, content: .prompt(text: text, images: [], files: files.map(\.name)))
            outgoing.append(item)
            echo = item
        }
        do {
            let chatID = try await ensureChat()
            if text.hasPrefix("/"), files.isEmpty, let word = text.dropFirst().split(separator: " ").first, commands.contains(where: { $0.name == word }) {
                try await session.call("commands/execute", ["agentId": JSON(chatID), "line": JSON(text), "submittedAttachments": []])
                return
            }
            var content: [JSON] = text.isEmpty ? [] : [["type": "text", "text": JSON(text)]]
            content += files.map { ["type": "image", "mediaType": JSON($0.mediaType), "data": JSON($0.data.base64EncodedString()), "name": JSON($0.name)] }
            if summary?.isSubagent == true {
                try await session.call("subagents/prompt", ["request": [
                    "requestId": JSON(UUID().uuidString.lowercased()), "childSessionId": JSON(chatID),
                    "delivery": steer && wasRunning ? "steer" : "queue", "content": .array(content),
                    "clientTimeZone": JSON(TimeZone.current.identifier),
                ]], timeout: .seconds(120))
                return
            }
            try await session.call("session/prompt", ["request": [
                "requestId": JSON(UUID().uuidString.lowercased()), "sessionId": JSON(chatID),
                "mode": steer && wasRunning ? "steer" : "queue", "content": .array(content),
                "clientTimeZone": JSON(TimeZone.current.identifier),
            ]], timeout: .seconds(120))
        } catch {
            if let echo { outgoing.removeAll { $0.id == echo.id } }
            throw error
        }
    }

    private func ensureChat() async throws -> String {
        if let chatID { return chatID }
        let target: [String: JSON?] = [
            "workspaceId": projectID.map { JSON($0) }, "cwd": projectID == nil ? JSON(session.home) : nil,
            "agentPreset": draftPreset.map { JSON($0) },
        ]
        // Read before the chat exists, after which they no longer apply.
        let permission = draftPermission ?? projectDefaults?.permission
        let model = draftModel ?? projectDefaults?.model
        let created = try await session.call("session/create", ["request": JSON(compact: target)])
        guard let id = created.sessionId.string else { throw BridgeError.failed("DSH did not return the new chat.") }
        if let permission { try await session.call("permissionPresets/set", ["request": ["sessionId": JSON(id), "preset": JSON(permission)]]) }
        if let model { try await select(model, chatID: id) }
        chatID = id
        return id
    }

    func stop() async throws {
        guard let chatID else { return }
        if summary?.isSubagent == true { try await session.call("subagents/interruptByUser", ["childSessionId": JSON(chatID)]); return }
        try await session.call("session/cancel", ["request": ["sessionId": JSON(chatID)]])
    }

    /// Tries again after a failed turn.
    func resume() async throws {
        guard let chatID, !isSending else { return }
        do {
            try await session.call("session/prompt", ["request": [
                "requestId": JSON(UUID().uuidString.lowercased()), "sessionId": JSON(chatID), "mode": "queue", "content": [],
            ]])
        } catch BridgeError.remote("session/agent-busy", _) where !isRunning {
            // The turn stopped before the model started, such as with a model DSH doesn't know,
            // so there is nothing to continue. Send the message itself again.
            guard let (text, files) = messageToRepeat else { throw BridgeError.failed(String(localized: "DSH can't continue this turn. Send your message again.")) }
            outgoing = []
            do { try await deliver(text, files) } catch {
                if draft.isEmpty, attachments.isEmpty { draft = text; attachments = files }
                throw error
            }
        }
    }

    /// The last message, when this app still has all of it.
    private var messageToRepeat: (String, [PromptAttachment])? {
        // DSH may not have recorded a message whose turn failed at once; its echo is then still here.
        if !outgoing.isEmpty { return lastSent }
        for item in items.reversed() {
            guard case .prompt(let text, let images, let files) = item.content else { continue }
            if let lastSent, lastSent.0 == text { return lastSent }
            return images.isEmpty && files.isEmpty && !text.isEmpty ? (text, []) : nil
        }
        return nil
    }

    func run(command: String) async throws {
        guard let chatID else { return }
        try await session.call("commands/execute", ["agentId": JSON(chatID), "line": JSON(command), "submittedAttachments": []])
    }

    func choose(model: ModelChoice) async throws {
        guard let chatID else { draftModel = model; return }
        try await select(model, chatID: chatID)
    }

    private func select(_ model: ModelChoice, chatID: String) async throws {
        let isSubagent = session.chats[chatID]?.isSubagent == true
        try await session.call(isSubagent ? "subagents/selectModelByUser" : "session/selectModel", ["request": JSON(compact: [
            isSubagent ? "childSessionId" : "sessionId": JSON(chatID), "provider": JSON(model.provider), "model": JSON(model.model),
            "reasoningEffort": model.effort.map { JSON($0) },
        ])])
    }

    func choose(permission: String) async throws {
        guard let chatID else { draftPermission = permission; return }
        try await session.call("permissionPresets/set", ["request": ["sessionId": JSON(chatID), "preset": JSON(permission)]])
    }

    func updateQueue(_ prompt: QueuedPrompt, action: JSON) async throws {
        guard let chatID else { return }
        try await session.call("session/updateQueue", ["request": ["sessionId": JSON(chatID), "itemId": JSON(prompt.id), "action": action]])
    }

    /// A message can start while it is being edited. The new words then go to the message box.
    func edit(_ prompt: QueuedPrompt, to text: String) async throws {
        do { try await updateQueue(prompt, action: ["kind": "edit", "content": [["type": "text", "text": JSON(text)]]]) } catch {
            draft = draft.isEmpty ? text : draft + "\n" + text
            if case BridgeError.remote("session/queue-item-not-found", _) = error {
                throw BridgeError.failed(String(localized: "DSH had already started on this message. Your edit is in the message box."))
            }
            throw error
        }
    }

    /// DSH keeps queued messages when a turn is stopped or fails, and waits to be told to go on.
    func sendQueue() async throws {
        guard let chatID else { return }
        try await session.call("session/resumeQueue", ["request": ["sessionId": JSON(chatID)]])
    }

    // MARK: Images

    private func key(_ image: ChatImage) -> [String] { [session.id, chatID ?? "", image.id] }

    /// The image to draw in the chat. Its original is kept to be opened.
    func picture(_ image: ChatImage) async throws -> UIImage {
        let file: URL
        if let known = Self.imageFiles[key(image)] { file = known } else { file = try await ImageFile.write(data(of: image), name: image.name) }
        if let cached = Self.pictures.object(forKey: file as NSURL) { return cached }
        guard let picture = await ImageFile.picture(at: file) else {
            Self.imageFiles[key(image)] = nil
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            throw BridgeError.failed("This image can't be shown.")
        }
        Self.imageFiles[key(image)] = file
        Self.pictures.setObject(picture, forKey: file as NSURL, cost: picture.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
        return picture
    }

    /// Opens an image, with the others of this chat that were loaded beside it.
    func open(_ image: ChatImage) {
        guard let file = Self.imageFiles[key(image)] else { return }
        // The same image can be in a chat twice, but is one stop on the way through.
        var seen = Set<URL>()
        let files = (items + live + outgoing).flatMap(\.images).compactMap { Self.imageFiles[key($0)] }.filter { seen.insert($0).inserted }
        openedImages = files.contains(file) ? files : [file]
        openedImage = file
    }

    private func data(of image: ChatImage) async throws -> Data {
        #if DEBUG
        if let sampleImage { return try await sampleImage(image) }
        #endif
        guard let chatID else { throw BridgeError.closed }
        let result: JSON
        switch image.source {
        case .attachment(let reference):
            result = try await session.call("session/attachment", ["request": ["sessionId": JSON(chatID), "attachment": reference]])
        case .file(let path):
            let location: JSON = ["path": JSON(RemotePath.absolute(path, in: directory ?? "", home: session.home, platform: session.platform))]
            let found = try await session.call("workspaceFiles/stat", ["workspaceFileScopeId": JSON(chatID), "location": location])
            // The same limit as in the file browser.
            guard (found.bytes.int ?? 0) < 20_000_000 else { throw BridgeError.failed("This image is too large to show here.") }
            result = try await session.call("workspaceFiles/readBytes", ["workspaceFileScopeId": JSON(chatID), "location": location, "options": [:]])
        }
        guard let data = result.data.string.flatMap({ Data(base64Encoded: $0) }) else { throw BridgeError.failed("The image could not be read.") }
        return data
    }
}

#if DEBUG
extension ChatModel {
    /// For previews: one `session/follow` frame, without a connection.
    func loadPreview(_ frame: JSON) async {
        _ = await builder.ingest(frame)
        await publish()
    }
}
#endif
