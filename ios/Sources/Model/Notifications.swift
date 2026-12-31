import Observation
import UIKit
import UserNotifications

/// Alerts from paired Macs: what this device wants to hear about, and telling each Mac where to send it.
@MainActor @Observable
final class Notifications {
    static let shared = Notifications()

    /// Empty in builds that have no relay, which hides notifications altogether.
    private let relay = Bundle.main.object(forInfoDictionaryKey: "PushRelayURL") as? String ?? ""
    var isAvailable: Bool { relay.hasPrefix("https://") }

    var isOn = UserDefaults.standard.bool(forKey: "notify")
    var wantsInput = UserDefaults.standard.object(forKey: "notifyInput") as? Bool ?? true
    var wantsSchedules = UserDefaults.standard.object(forKey: "notifySchedules") as? Bool ?? true
    var wantsFinished = UserDefaults.standard.bool(forKey: "notifyFinished")
    /// Why the last attempt to turn alerts on did not work.
    private(set) var problem: String?

    @ObservationIgnored private var token: String?
    @ObservationIgnored private var address: String?
    /// Sends the current choice to every Mac that is connected.
    @ObservationIgnored var publish: () -> Void = {}

    /// Called at launch: a token can change, so it is asked for every time.
    func start() {
        if isOn, isAvailable { UIApplication.shared.registerForRemoteNotifications() }
    }

    func turn(on: Bool) async {
        problem = nil
        if on {
            let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            guard allowed else {
                problem = String(localized: "Allow notifications for DSH Remote in the Settings app, then try again.")
                return
            }
        }
        isOn = on
        save()
        if on { UIApplication.shared.registerForRemoteNotifications() }
        publish()
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(isOn, forKey: "notify")
        defaults.set(wantsInput, forKey: "notifyInput")
        defaults.set(wantsSchedules, forKey: "notifySchedules")
        defaults.set(wantsFinished, forKey: "notifyFinished")
    }

    func changed() {
        save()
        publish()
    }

    func failed(_ error: any Error) {
        problem = String(localized: "This device could not register for notifications: \(error.localizedDescription)")
    }

    func received(_ device: Data) {
        let next = device.map { String(format: "%02x", $0) }.joined()
        if next != token { (token, address) = (next, nil) }
        publish()
    }

    /// The arguments of `bridge/push` for one Mac, or nil when there is nothing to say yet.
    func request(for host: String, muted: [String]) async -> JSON? {
        guard isAvailable else { return nil }
        guard isOn else { return [:] }
        guard let address = await registeredAddress(), let key = PushKeys.key(for: host) else { return nil }
        return [
            "relay": JSON(relay), "address": JSON(address), "key": JSON(key.base64EncodedString()), "muted": .array(muted.map { JSON($0) }),
            "events": ["input": JSON(booleanLiteral: wantsInput), "finished": JSON(booleanLiteral: wantsFinished), "schedule": JSON(booleanLiteral: wantsSchedules)],
        ]
    }

    private func registeredAddress() async -> String? {
        if let address { return address }
        guard let token, let url = URL(string: relay)?.appending(path: "v1/register") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        request.httpBody = try? JSONEncoder().encode(["token": token, "environment": environment])
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let found = try? JSONDecoder().decode([String: String].self, from: data)["address"] else {
            problem = String(localized: "The notification service could not be reached. It will be tried again.")
            return nil
        }
        problem = nil
        address = found
        return found
    }
}

/// Receives the device token and taps on alerts.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var model: AppModel?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Notifications.shared.start()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        Notifications.shared.received(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        Notifications.shared.failed(error)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        let (host, chat) = (info["host"] as? String, info["chat"] as? String)
        // Not for the chat that is already on screen.
        let isOnScreen = await MainActor.run { model?.isShowing(chat: chat, on: host) == true }
        return isOnScreen ? [] : [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let host = info["host"] as? String, let chat = info["chat"] as? String else { return }
        await MainActor.run { model?.show(chat: chat, on: host) }
    }
}
