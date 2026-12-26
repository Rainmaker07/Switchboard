import SwiftUI
import BackgroundTasks
import UserNotifications

@main
struct SwitchboardApp: App {
    @State private var store: HomeStore
    @State private var sensors: SensorStore
    private let notifications: NotificationHandler

    init() {
        let store = HomeStore.make(), sensors = SensorStore.make()
        sensors.home = store
        _store = State(initialValue: store)
        _sensors = State(initialValue: sensors)
        notifications = NotificationHandler(store: store)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(sensors)
                .preferredColorScheme(.dark)
        }
        .backgroundTask(.appRefresh(AlertCheck.id)) { await AlertCheck.run(sensors) }
    }
}

/// Looks at the thermometers now and then while the app is closed, if any alert is set.
@MainActor
enum AlertCheck {
    nonisolated static let id = "app.switchboards.Switchboard.alerts"

    /// iOS decides when it really happens, depending on battery and how often the app is used.
    static func schedule(_ sensors: SensorStore) {
        guard sensors.connected, !sensors.alerts.isEmpty else { return }
        let request = BGAppRefreshTaskRequest(identifier: id)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func run(_ sensors: SensorStore) async {
        schedule(sensors)
        await sensors.refresh()
    }
}

/// Shows notifications while the app is open, and handles "Switch off now".
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let store: HomeStore

    init(store: HomeStore) {
        self.store = store
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let off = UNNotificationAction(identifier: Notifications.offAction, title: "Switch off now")
        center.setNotificationCategories([UNNotificationCategory(identifier: Notifications.timerCategory, actions: [off], intentIdentifiers: [])])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let items = response.notification.request.content.userInfo["items"] as? [String] ?? []
        let isOff = response.actionIdentifier == Notifications.offAction
        Task { @MainActor in
            if isOff { await self.store.finishTimer(items) }
            done()
        }
    }
}
