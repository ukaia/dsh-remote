import UserNotifications

/// Replaces the placeholder text of an alert with what the Mac actually said, on this device.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent,
              let sealed = content.userInfo["e"] as? String, let alert = PushAlert.open(sealed) else {
            return contentHandler(request.content)
        }
        content.title = alert.title
        content.body = alert.body
        content.threadIdentifier = alert.chat
        content.userInfo = ["host": alert.host, "chat": alert.chat]
        if let approval = alert.approvalID {
            content.categoryIdentifier = PushApproval.category
            content.userInfo[PushApproval.userInfoKey] = approval
        }
        contentHandler(content)
    }
}
