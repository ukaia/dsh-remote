import CryptoKit
import Foundation
import Security

/// A Mac as iCloud Keychain carries it: enough to find and recognize it, and nothing that opens it.
struct BackedUpMac: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var port: UInt16
    var hosts: [String]
    var fingerprint: String
    var extraHost: String?

    init(_ mac: SavedMac) {
        (id, name, port, hosts, fingerprint, extraHost) = (mac.id, mac.name, mac.port, mac.hosts, mac.fingerprint, mac.extraHost)
    }

    var allHosts: [String] {
        guard let extraHost, !extraHost.isEmpty, !hosts.contains(extraHost) else { return hosts }
        return [extraHost] + hosts
    }
}

/// The optional list of paired Macs in iCloud Keychain. The list being on is itself
/// stored there, so turning it off on one device turns it off on all of them.
enum CloudBackup {
    private static let marker = "enabled"

    private static func query(_ account: String? = nil) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "dsh-remote.backup",
            kSecAttrSynchronizable: true,
        ]
        if let account { query[kSecAttrAccount] = account }
        return query
    }

    static var isOn: Bool { SecItemCopyMatching(query(marker) as CFDictionary, nil) == errSecSuccess }

    static func turnOn(_ macs: [SavedMac]) -> Bool {
        guard write(Data([1]), account: marker) else { return false }
        update(macs)
        return true
    }

    static func turnOff() {
        SecItemDelete(query() as CFDictionary)
    }

    /// Keeps the backup current with what this device knows. Does nothing while it is off.
    static func update(_ macs: [SavedMac]) {
        guard isOn else { return }
        for mac in macs {
            if let data = try? JSONEncoder().encode(BackedUpMac(mac)) { _ = write(data, account: mac.id) }
        }
    }

    static func remove(_ id: String) {
        SecItemDelete(query(id) as CFDictionary)
    }

    static func load() -> [BackedUpMac] {
        guard isOn else { return [] }
        var request = query()
        request[kSecMatchLimit] = kSecMatchLimitAll
        request[kSecReturnAttributes] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { item -> BackedUpMac? in
            guard let account = item[kSecAttrAccount as String] as? String, account != marker else { return nil }
            var one = query(account)
            one[kSecReturnData] = true
            var value: CFTypeRef?
            guard SecItemCopyMatching(one as CFDictionary, &value) == errSecSuccess, let data = value as? Data else { return nil }
            return try? JSONDecoder().decode(BackedUpMac.self, from: data)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func write(_ data: Data, account: String) -> Bool {
        let attributes: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock]
        let status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            return SecItemAdd(query(account).merging(attributes) { $1 } as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
}

/// The six digits both a new device and the one approving it show. Matches the plug-in.
func approvalCode(for publicKey: Data) -> String {
    let number = SHA256.hash(data: publicKey).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    let digits = String(number % 1_000_000)
    return String(repeating: "0", count: 6 - digits.count) + digits
}
