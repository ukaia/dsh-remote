import CryptoKit
import Foundation

/// The key that proves this iPhone's identity to one Mac. It lives in the
/// Secure Enclave and cannot be copied off the device. Simulators without an
/// enclave use a software key.
enum DeviceKey: Sendable {
    case enclave(SecureEnclave.P256.Signing.PrivateKey)
    case software(P256.Signing.PrivateKey)

    static func generate() throws -> DeviceKey {
        #if !targetEnvironment(simulator)
        if SecureEnclave.isAvailable {
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &error
            ) else { throw BridgeError.failed("This device could not create a pairing key.") }
            return .enclave(try SecureEnclave.P256.Signing.PrivateKey(accessControl: access))
        }
        #endif
        return .software(P256.Signing.PrivateKey())
    }

    init(stored: Data) throws {
        guard let kind = stored.first else { throw BridgeError.failed("The saved pairing key is damaged.") }
        let body = Data(stored.dropFirst())
        self = kind == 1
            ? .enclave(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: body))
            : .software(try P256.Signing.PrivateKey(rawRepresentation: body))
    }

    /// For the enclave this is an opaque handle only this device can use.
    var stored: Data {
        switch self {
        case .enclave(let key): Data([1]) + key.dataRepresentation
        case .software(let key): Data([2]) + key.rawRepresentation
        }
    }

    var publicKey: Data {
        switch self {
        case .enclave(let key): key.publicKey.derRepresentation
        case .software(let key): key.publicKey.derRepresentation
        }
    }

    func signature(for text: String) throws -> Data {
        let data = Data(text.utf8)
        return switch self {
        case .enclave(let key): try key.signature(for: data).rawRepresentation
        case .software(let key): try key.signature(for: data).rawRepresentation
        }
    }
}
