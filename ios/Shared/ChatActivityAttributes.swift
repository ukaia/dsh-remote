import ActivityKit
import CryptoKit
import Foundation

/// Only identifiers are static. Everything visible in the activity travels encrypted in ContentState.
struct ChatActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var sealed: String
    }

    var host: String
    var chat: String
    /// Made for this activity alone. The attributes stay on the device, while the Keychain could not
    /// be read from a Live Activity on a real phone. Activities of older versions have none.
    var key: Data?

    var deepLink: URL? { ChatActivityLink(host: host, chat: chat)?.url }
}

enum ChatActivityStatus: String, Codable, Hashable, Sendable {
    case working, waiting, finished, failed
}

/// The plug-in and both iOS targets share this exact JSON shape and AES-GCM representation.
struct ChatActivityPayload: Codable, Hashable, Sendable {
    var title: String
    var status: ChatActivityStatus
    /// Whole Unix seconds avoid a platform-specific Date coding strategy in the push payload.
    var startedAt: Int
    var chat: String
    var host: String

    enum CodingKeys: String, CodingKey {
        case title = "t", status = "s", startedAt = "b", chat = "c", host = "h"
    }

    var startDate: Date { Date(timeIntervalSince1970: TimeInterval(startedAt)) }

    init(title: String, status: ChatActivityStatus, startedAt: Int, chat: String, host: String) {
        self.title = String(title.prefix(120))
        self.status = status
        self.startedAt = startedAt
        self.chat = chat
        self.host = host
    }

    func sealed(with key: Data) -> ChatActivityAttributes.ContentState? {
        guard let plain = try? JSONEncoder().encode(self),
              let box = try? AES.GCM.seal(plain, using: SymmetricKey(data: key)),
              let combined = box.combined else { return nil }
        return ChatActivityAttributes.ContentState(sealed: combined.base64EncodedString())
    }

    static func open(_ state: ChatActivityAttributes.ContentState, host: String, chat: String, key: Data) -> ChatActivityPayload? {
        guard let data = Data(base64Encoded: state.sealed), let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key)),
              let payload = try? JSONDecoder().decode(ChatActivityPayload.self, from: plain),
              payload.host == host, payload.chat == chat else { return nil }
        return payload
    }

    static func open(_ state: ChatActivityAttributes.ContentState, attributes: ChatActivityAttributes) -> ChatActivityPayload? {
        guard let key = attributes.key else { return nil }
        return open(state, host: attributes.host, chat: attributes.chat, key: key)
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
