import Foundation
import Security

/// A paired DSH install.
struct SavedMac: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var port: UInt16
    var hosts: [String]
    var fingerprint: String
    var deviceID: String
    var key: Data
    /// An address the person typed, tried along with the ones DSH reports.
    var extraHost: String?

    var allHosts: [String] {
        guard let extraHost, !extraHost.isEmpty, !hosts.contains(extraHost) else { return hosts }
        return [extraHost] + hosts
    }
}

/// Paired Macs are kept in the Keychain, on this device only.
enum MacVault {
    private static var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "dsh-remote.macs",
            kSecAttrAccount: "paired",
        ]
    }

    static func load() -> [SavedMac] {
        var request = query
        request[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return [] }
        return (try? JSONDecoder().decode([SavedMac].self, from: data)) ?? []
    }

    @discardableResult
    static func save(_ macs: [SavedMac]) -> Bool {
        guard let data = try? JSONEncoder().encode(macs) else { return false }
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            return SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
}
