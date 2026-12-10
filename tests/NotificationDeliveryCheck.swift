import UserNotifications

@main struct NotificationDeliveryCheck {
    static func main() {
        func request(_ id: String, delivery: String?, thread: String = "location") -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            content.threadIdentifier = thread
            if let delivery { content.userInfo["delivery_id"] = delivery }
            return UNNotificationRequest(identifier: id, content: content, trigger: nil)
        }
        let alerts = [request("old", delivery: "old"), request("new", delivery: "new"),
                      request("legacy", delivery: nil), request("place", delivery: "old", thread: "place")]
        precondition(NotificationDelivery.identifiers(in: alerts, deliveryID: "old", thread: "location") == ["old"])
        precondition(NotificationDelivery.identifiers(in: alerts, deliveryID: "new") == ["new"])
        precondition(NotificationDelivery.identifiers(in: alerts, deliveryID: nil) == ["legacy"])
        precondition(NotificationDelivery.identifiers(in: alerts, deliveryID: "unknown").isEmpty)
        print("Notification delivery matching checks passed")
    }
}
