import UserNotifications

enum NotificationDelivery {
    /// An old clear may remove its own delivery, never an alert that replaced it.
    static func identifiers(in requests: [UNNotificationRequest], deliveryID: String?, thread: String? = nil) -> [String] {
        requests.filter {
            (thread == nil || $0.content.threadIdentifier == thread)
                && $0.content.userInfo["delivery_id"] as? String == deliveryID
        }.map(\.identifier)
    }
}
