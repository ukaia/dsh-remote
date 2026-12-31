import Foundation
import Observation
import UIKit

enum DeviceIdentity {
    @MainActor static var name: String { UIDevice.current.name }
    @MainActor static var model: String { UIDevice.current.localizedModel }
}

/// Every paired Mac and the one on screen.
@MainActor @Observable
final class AppModel {
    private(set) var sessions: [MacSession] = []
    var selectedID: String? {
        didSet { UserDefaults.standard.set(selectedID, forKey: "selectedMac") }
    }
    /// A pairing link that is waiting for the person to confirm it.
    var pendingLink: PairingLink?
    var linkError: String?

    var selected: MacSession? { sessions.first { $0.id == selectedID } ?? sessions.first }

    init() {
        sessions = MacVault.load().map(makeSession)
        selectedID = UserDefaults.standard.string(forKey: "selectedMac") ?? sessions.first?.id
        for session in sessions { session.start() }
    }

    private func makeSession(_ mac: SavedMac) -> MacSession {
        MacSession(mac: mac) { [weak self] _ in self?.save() }
    }

    private func save() { MacVault.save(sessions.map(\.mac)) }

    func wake() {
        for session in sessions { Task { await session.wake() } }
    }

    func open(_ url: URL) {
        if let link = PairingLink(url: url) { pendingLink = link } else { linkError = "That is not a valid DSH pairing link. Make a new code on your Mac and try again." }
    }

    func pair(_ link: PairingLink, extraHost: String? = nil) async throws {
        let key = try DeviceKey.generate()
        var hosts = link.hosts
        if let extraHost, !extraHost.isEmpty { hosts.insert(extraHost, at: 0) }
        let target = BridgeTarget(hostID: link.hostID, hosts: hosts, port: link.port, fingerprint: link.fingerprint)
        let (connection, welcome) = try await BridgeConnection.dial(
            target, credential: .ticket(link.ticket, deviceName: DeviceIdentity.name, model: DeviceIdentity.model), key: key
        )
        let known = sessions.first { $0.id == link.hostID }?.mac
        // Pairing again replaces the old pairing on the Mac too, so no unused key stays valid there.
        if let known, known.deviceID != welcome.deviceID { _ = try? await connection.call("bridge/revoke", ["id": JSON(known.deviceID)], timeout: .seconds(5)) }
        await connection.close()
        let mac = SavedMac(
            id: link.hostID, name: known?.name ?? welcome.info.name.string ?? link.name,
            port: link.port, hosts: link.hosts, fingerprint: link.fingerprint, deviceID: welcome.deviceID,
            key: key.stored, extraHost: extraHost?.isEmpty == false ? extraHost : known?.extraHost
        )
        let session = makeSession(mac)
        if let index = sessions.firstIndex(where: { $0.id == mac.id }) {
            sessions[index].stop()
            sessions[index] = session
        } else {
            sessions.append(session)
        }
        selectedID = mac.id
        guard MacVault.save(sessions.map(\.mac)) else { throw BridgeError.failed("The pairing could not be saved in the Keychain.") }
        session.start()
    }

    /// Forgets a Mac here and, when it can be reached, removes this iPhone there.
    func forget(_ session: MacSession) async {
        _ = try? await session.call("bridge/revoke", ["id": JSON(session.mac.deviceID)], timeout: .seconds(4))
        session.stop()
        sessions.removeAll { $0.id == session.id }
        if selectedID == session.id { selectedID = sessions.first?.id }
        save()
    }
}
