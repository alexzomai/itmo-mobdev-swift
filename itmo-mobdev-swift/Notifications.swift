import Foundation
import UserNotifications

enum Notifications {
    static func post(user: String, channel: String, count: Int) {
        let content = UNMutableNotificationContent()
        content.title = channel
        content.body = String(localized: "newCount \(count)")
        #if !targetEnvironment(simulator)
        content.sound = .default
        #endif
        content.userInfo = ["user": user, "channel": channel]
        let id = user + "." + cacheKey(channel)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    static func clear(user: String) {
        let center = UNUserNotificationCenter.current()
        Task {
            let pending = await center.pendingNotificationRequests().map(\.identifier)
            let delivered = await center.deliveredNotifications().map(\.request.identifier)
            center.removePendingNotificationRequests(withIdentifiers: pending.filter { $0.hasPrefix(user + ".") })
            center.removeDeliveredNotifications(withIdentifiers: delivered.filter { $0.hasPrefix(user + ".") })
        }
    }
}

extension ChatModel {
    func toggleAlerts() async {
        guard let storage else { return }
        if storage.mailbox.alerts {
            storage.mailbox.alerts = false
        } else {
            let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            guard self.storage === storage else { return }
            storage.mailbox.alerts = allowed == true
            permissionDenied = allowed != true
        }
        save()
    }
}
