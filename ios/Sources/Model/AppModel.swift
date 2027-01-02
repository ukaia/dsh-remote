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
    /// Macs that iCloud Keychain knows and this device is not paired with.
    private(set) var backedUp: [BackedUpMac] = []
    private(set) var isBackupOn = false
    var isOfferingBackup = false
    /// A chat to open, from a tap on a notification.
    var chatToShow: ChatToShow?
    /// The chat on screen, so its own alerts stay quiet.
    var visibleChat: String?

    struct ChatToShow: Equatable {
        var host: String
        var chat: String
    }

    func show(chat: String, on host: String) {
        guard sessions.contains(where: { $0.id == host }) else { return }
        selectedID = host
        chatToShow = ChatToShow(host: host, chat: chat)
    }

    func answerApproval(_ id: String, on host: String, outcome: String) async throws {
        guard let session = sessions.first(where: { $0.id == host }) else {
            throw BridgeError.failed("This computer is no longer paired with this device.")
        }
        try await session.answerNotification(id, with: outcome)
    }

    /// The tile itself says how it went, since its buttons work without notifications being on.
    func answerFromTile(_ id: String, on host: String, outcome: String) async {
        guard await LiveActivities.shared.beginAnswer(id, on: host) else { return }
        let sent = (try? await answerApproval(id, on: host, outcome: outcome)) != nil
        await LiveActivities.shared.finishAnswer(id, on: host, sent: sent)
    }

    func isShowing(chat: String?, on host: String?) -> Bool {
        chat != nil && chat == visibleChat && host == selected?.id
    }

    /// Tells a Mac where this device's alerts go. Plug-ins before 1.0.4 don't know the call.
    private func publishAlerts(to session: MacSession) {
        Task {
            let muted = session.projects.filter { ProjectDefaults.load($0.id).isQuiet }.map(\.path)
            guard session.isOnline, let request = await Notifications.shared.request(for: session.id, muted: muted) else { return }
            _ = try? await session.call("bridge/push", request, timeout: .seconds(15))
        }
    }

    var selected: MacSession? { sessions.first { $0.id == selectedID } ?? sessions.first }

    init() {
        sessions = MacVault.load().map(makeSession)
        selectedID = UserDefaults.standard.string(forKey: "selectedMac") ?? sessions.first?.id
        for session in sessions { session.start() }
        refreshBackup()
        Notifications.shared.publish = { [weak self] in
            guard let self else { return }
            for session in sessions { publishAlerts(to: session) }
        }
    }

    private func makeSession(_ mac: SavedMac) -> MacSession {
        let session = MacSession(mac: mac) { [weak self] _ in self?.save() }
        session.onOnline = { [weak self] in
            self?.publishAlerts(to: $0)
            LiveActivities.shared.reconcile($0)
        }
        return session
    }

    private func save() {
        MacVault.save(sessions.map(\.mac))
        CloudBackup.update(sessions.map(\.mac))
    }

    /// iCloud delivers changes in its own time, so this is read again whenever it may have changed.
    func refreshBackup() {
        isBackupOn = CloudBackup.isOn
        backedUp = CloudBackup.load().filter { saved in !sessions.contains { $0.id == saved.id } }
    }

    func setBackup(_ on: Bool) {
        if on { _ = CloudBackup.turnOn(sessions.map(\.mac)) } else { CloudBackup.turnOff() }
        refreshBackup()
    }

    func wake() {
        refreshBackup()
        for session in sessions {
            Task {
                await session.wake()
                // A connection that had to be replaced is offline here. It looks once its chats are there.
                LiveActivities.shared.lookForWork(in: session)
            }
        }
    }

    func open(_ url: URL) {
        if let target = ChatActivityLink(url: url) {
            show(chat: target.chat, on: target.host)
        } else if let link = PairingLink(url: url) {
            pendingLink = link
        } else {
            linkError = "That is not a valid DSH pairing link. Make a new code on your computer and try again."
        }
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
        try adopt(SavedMac(
            id: link.hostID, name: known?.name ?? welcome.info.name.string ?? link.name,
            port: link.port, hosts: link.hosts, fingerprint: link.fingerprint, deviceID: welcome.deviceID,
            key: key.stored, extraHost: extraHost?.isEmpty == false ? extraHost : known?.extraHost
        ))
    }

    /// Asks a Mac from the backup to let this device in, and waits for the answer.
    func join(_ saved: BackedUpMac, key: DeviceKey) async throws {
        let target = BridgeTarget(hostID: saved.id, hosts: saved.allHosts, port: saved.port, fingerprint: saved.fingerprint)
        do {
            let (connection, welcome) = try await BridgeConnection.dial(
                target, credential: .approval(deviceName: DeviceIdentity.name, model: DeviceIdentity.model), key: key
            )
            await connection.close()
            try adopt(SavedMac(
                id: saved.id, name: saved.name, port: saved.port, hosts: saved.hosts, fingerprint: saved.fingerprint,
                deviceID: welcome.deviceID, key: key.stored, extraHost: saved.extraHost
            ))
        } catch BridgeError.denied(let code, _) where code == "bridge/protocol" {
            throw BridgeError.failed("Update the DSH Remote plug-in on this computer, or scan a pairing code instead.")
        }
    }

    private func adopt(_ mac: SavedMac) throws {
        let isFirst = sessions.isEmpty
        let session = makeSession(mac)
        if let index = sessions.firstIndex(where: { $0.id == mac.id }) {
            sessions[index].stop()
            sessions[index] = session
        } else {
            sessions.append(session)
        }
        selectedID = mac.id
        guard MacVault.save(sessions.map(\.mac)) else { throw BridgeError.failed("The pairing could not be saved in the Keychain.") }
        CloudBackup.update(sessions.map(\.mac))
        session.start()
        refreshBackup()
        if isFirst, !isBackupOn { offerBackup() }
    }

    /// Once, after the first Mac and after the pairing screens have closed.
    private func offerBackup() {
        guard !UserDefaults.standard.bool(forKey: "backupOffered") else { return }
        UserDefaults.standard.set(true, forKey: "backupOffered")
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            isOfferingBackup = true
        }
    }

    /// Forgets a Mac here and, when it can be reached, removes this iPhone there.
    func forget(_ session: MacSession) async {
        _ = try? await session.call("bridge/revoke", ["id": JSON(session.mac.deviceID)], timeout: .seconds(4))
        await LiveActivities.shared.endAll(on: session.id)
        session.stop()
        sessions.removeAll { $0.id == session.id }
        if selectedID == session.id { selectedID = sessions.first?.id }
        CloudBackup.remove(session.id)
        PushKeys.remove(session.id)
        save()
        refreshBackup()
    }
}
