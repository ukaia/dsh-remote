import CryptoKit
import Foundation
import Security
import UserNotifications

/// One key per paired Mac, shared by the app and its notification extension.
/// The Mac encrypts each alert with it, so nothing in between can read one.
enum PushKeys {
    /// The Keychain group both can open. Empty in unsigned builds, which get no alerts anyway.
    private static var group: String? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String, !prefix.isEmpty,
              let app = Bundle.main.object(forInfoDictionaryKey: "AppGroupBase") as? String else { return nil }
        return prefix + app + ".push"
    }

    private static func query(_ host: String) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "dsh-remote.push", kSecAttrAccount: host]
        if let group { query[kSecAttrAccessGroup] = group }
        return query
    }

    static func load(_ host: String) -> Data? {
        var request = query(host)
        request[kSecReturnData] = true
        var result: CFTypeRef?
        return SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    static func key(for host: String) -> Data? {
        if let key = load(host) { return key }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let attributes: [CFString: Any] = [kSecValueData: key, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        return SecItemAdd(query(host).merging(attributes) { $1 } as CFDictionary, nil) == errSecSuccess ? key : nil
    }

    static func remove(_ host: String) {
        SecItemDelete(query(host) as CFDictionary)
    }
}

/// What a Mac puts inside an alert.
struct PushAlert: Decodable {
    var title: String
    var body: String
    var chat: String
    var host: String
    var kind: String?
    var request: String?

    /// Only a complete approval alert may offer an action.
    var approvalID: String? {
        guard kind == "approval", let request, !request.isEmpty else { return nil }
        return request
    }

    enum CodingKeys: String, CodingKey {
        case title = "t", body = "b", chat = "c", host = "h", kind = "k", request = "r"
    }

    /// Opens an alert with whichever paired Mac's key fits it.
    static func open(_ sealed: String) -> PushAlert? {
        guard let data = Data(base64Encoded: sealed), let box = try? AES.GCM.SealedBox(combined: data) else { return nil }
        let request: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "dsh-remote.push",
            kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return nil }
        for host in items.compactMap({ $0[kSecAttrAccount as String] as? String }) {
            guard let key = PushKeys.load(host), let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key)),
                  let alert = try? JSONDecoder().decode(PushAlert.self, from: plain), alert.host == host else { continue }
            return alert
        }
        return nil
    }
}

/// Native actions and their existing DSH approval outcomes.
enum PushApproval {
    static let category = "dsh-remote.approval"
    static let allowAction = "dsh-remote.allow-once"
    static let denyAction = "dsh-remote.deny"
    static let userInfoKey = "approval"
    static let failureKey = "approvalFailure"

    static func definition() -> UNNotificationCategory {
        UNNotificationCategory(identifier: category, actions: [
            // Watch Double Tap invokes the first nondestructive action: fail closed.
            UNNotificationAction(identifier: denyAction, title: String(localized: "Deny"), options: [.authenticationRequired]),
            UNNotificationAction(identifier: allowAction, title: String(localized: "Allow Once"), options: [.authenticationRequired]),
        ], intentIdentifiers: [])
    }

    static func outcome(allows: Bool) -> String { allows ? "allowed-once" : "rejected" }

    static func outcome(for action: String) -> String? {
        switch action {
        case allowAction: outcome(allows: true)
        case denyAction: outcome(allows: false)
        default: nil
        }
    }
}
