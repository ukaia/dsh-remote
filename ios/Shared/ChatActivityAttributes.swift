import ActivityKit
import CryptoKit
import Foundation

/// Only identifiers are static. Everything visible in the activity travels encrypted in ContentState.
struct ChatActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var sealed: String
    }

    var host: String
    /// The chat the activity started with. It can move on to another one, which only the payload names.
    var chat: String
    /// Made for this activity alone. The attributes stay on the device, while the Keychain could not
    /// be read from a Live Activity on a real phone. Activities of older versions have none.
    var key: Data?

    var deepLink: URL? { ChatActivityLink(host: host, chat: chat)?.url }
}

enum ChatActivityStatus: String, Codable, Hashable, Sendable {
    case working, waiting, finished, failed
}

/// What became of an answer given on the tile, until the computer confirms it.
enum ChatActivityAnswer: String, Codable, Hashable, Sendable {
    case sending, failed
}

/// The plug-in and both iOS targets share this exact JSON shape and AES-GCM representation.
struct ChatActivityPayload: Codable, Hashable, Sendable {
    var title: String
    var status: ChatActivityStatus
    /// Whole Unix seconds avoid a platform-specific Date coding strategy in the push payload.
    var startedAt: Int
    var chat: String
    var host: String
    /// The one request the tile's buttons answer. Questions, and older plug-ins, have none.
    var approval: String?
    var tool: String?
    /// What would run or change, and why, as the plug-in words it.
    var what: String?
    var why: String?
    /// Only ever set on this device.
    var answer: ChatActivityAnswer?
    /// How long a finished turn took.
    var seconds: Int?
    /// The color of the chat's project, as an index into `ProjectLook.tints`. Nil outside projects.
    var tint: Int?

    enum CodingKeys: String, CodingKey {
        case title = "t", status = "s", startedAt = "b", chat = "c", host = "h", approval = "r", tool = "n", what = "w", why = "y", answer = "a", seconds = "d", tint = "p"
    }

    /// Once answered, or when the answer could not be sent, the buttons are gone.
    var answerable: String? { status == .waiting && answer == nil ? approval : nil }

    var startDate: Date { Date(timeIntervalSince1970: TimeInterval(startedAt)) }

    init(title: String, status: ChatActivityStatus, startedAt: Int, chat: String, host: String,
         approval: String? = nil, tool: String? = nil, what: String? = nil, why: String? = nil, answer: ChatActivityAnswer? = nil, seconds: Int? = nil, tint: Int? = nil) {
        self.title = String(title.prefix(120))
        self.status = status
        self.startedAt = startedAt
        self.chat = chat
        self.host = host
        self.approval = approval
        self.tool = tool
        self.what = what
        self.why = why
        self.answer = answer
        self.seconds = seconds
        self.tint = tint
    }

    /// The tile after one of its buttons was used: sending, failed, or nil once the computer took the answer.
    /// Nil when it shows something else by now.
    func answering(_ request: String, with answer: ChatActivityAnswer?) -> ChatActivityPayload? {
        guard status == .waiting, approval == request else { return nil }
        var next = self
        next.answer = answer
        if answer == nil {
            next.status = .working
            next.approval = nil
            next.tool = nil
            next.what = nil
            next.why = nil
        }
        return next
    }

    /// The same with what the tile asked before, unless it asks something itself.
    func stillWaiting(as old: ChatActivityPayload, answer: ChatActivityAnswer?) -> ChatActivityPayload {
        guard old.status == .waiting, status == .working else { return self }
        var next = self
        next.status = .waiting
        (next.approval, next.tool, next.what, next.why) = (old.approval, old.tool, old.what, old.why)
        next.answer = answer
        return next
    }

    func sealed(with key: Data) -> ChatActivityAttributes.ContentState? {
        guard let plain = try? JSONEncoder().encode(self),
              let box = try? AES.GCM.seal(plain, using: SymmetricKey(data: key)),
              let combined = box.combined else { return nil }
        return ChatActivityAttributes.ContentState(sealed: combined.base64EncodedString())
    }

    var deepLink: URL? { ChatActivityLink(host: host, chat: chat)?.url }

    /// The key belongs to one activity, so whatever it opens was made for that one.
    static func open(_ state: ChatActivityAttributes.ContentState, host: String, key: Data) -> ChatActivityPayload? {
        guard let data = Data(base64Encoded: state.sealed), let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key)),
              let payload = try? JSONDecoder().decode(ChatActivityPayload.self, from: plain),
              payload.host == host else { return nil }
        return payload
    }

    static func open(_ state: ChatActivityAttributes.ContentState, attributes: ChatActivityAttributes) -> ChatActivityPayload? {
        guard let key = attributes.key else { return nil }
        return open(state, host: attributes.host, key: key)
    }
}

/// A Live Activity opens exactly the same chat as its notification counterpart.
struct ChatActivityLink: Hashable, Sendable {
    var host: String
    var chat: String

    init?(host: String, chat: String) {
        guard !host.isEmpty, host.count <= 200, !chat.isEmpty, chat.count <= 200 else { return nil }
        self.host = host
        self.chat = chat
    }

    init?(url: URL) {
        guard url.scheme == "dshremote", url.host() == "chat",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let fields = Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
        self.init(host: fields["host"] ?? "", chat: fields["chat"] ?? "")
    }

    var url: URL? {
        var components = URLComponents()
        components.scheme = "dshremote"
        components.host = "chat"
        components.queryItems = [URLQueryItem(name: "host", value: host), URLQueryItem(name: "chat", value: chat)]
        return components.url
    }
}
