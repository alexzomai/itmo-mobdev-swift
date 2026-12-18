import SwiftUI
import Network
import UserNotifications

@main struct MyApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView(model: delegate.model)
        }
        .onChange(of: phase, initial: true) {
            delegate.model.setActive(phase == .active)
        }
    }
}

class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = ChatModel(account: Keychain.read())
    private let monitor = NWPathMonitor()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        model.notify = { Notifications.post(user: $0, channel: $1, count: $2) }
        model.removeAlerts = { Notifications.clear(user: $0) }
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.model.setOnline(online) }
        }
        monitor.start(queue: DispatchQueue(label: "chat.network"))
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        let silent = notification.request.content.sound == nil
        guard let user = info["user"] as? String, let channel = info["channel"] as? String else { return [] }
        return await MainActor.run {
            guard let account = model.account, user == cacheKey(account.name),
                  model.selected != channel, model.storage?.mailbox.alerts == true,
                  model.rooms[channel]?.saved.muted == false else { return [] }
            return silent ? [.banner, .list] : [.banner, .list, .sound]
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completion: @escaping @Sendable () -> Void) {
        let info = response.notification.request.content.userInfo
        let user = info["user"] as? String
        let channel = info["channel"] as? String
        Task { @MainActor in
            defer { completion() }
            guard let user, let channel else { return }
            model.destination = (user, channel)
            model.followNotification()
        }
    }
}
