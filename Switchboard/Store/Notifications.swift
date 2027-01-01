import Foundation
import UserNotifications

/// Reminders for timers and warnings from thermometers.
enum Notifications {
    static let timerCategory = "TIMER"
    static let offAction = "OFF"

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// False if there will be no reminder.
    static func schedule(_ timer: OffTimer) async -> Bool {
        guard await requestPermission() else { return false }
        let content = UNMutableNotificationContent()
        content.title = "Timer: \(timer.name)"
        content.body = "Time to switch it off. Hold this message and tap \"Switch off now\"."
        content.sound = .default
        content.categoryIdentifier = timerCategory
        content.userInfo = ["items": timer.needsPhone]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(timer.date.timeIntervalSinceNow, 1), repeats: false)
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: timer.id, content: content, trigger: trigger))
            return true
        } catch {
            return false
        }
    }

    static func cancel(_ id: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
    }

    static func warn(_ title: String, _ body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
