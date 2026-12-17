import Foundation
import UserNotifications

@Observable
final class NotificationService {
    var isAuthorized = false
    var scheduledTime: DateComponents = DateComponents(hour: 20, minute: 0)

    func requestAuthorization() async {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .badge, .sound]
            )
            await MainActor.run { isAuthorized = granted }
        } catch {
            await MainActor.run { isAuthorized = false }
        }
    }

    // Daily nudge at the user's chosen time. The body is generic on purpose:
    // the real numbers live in the receipt, which only the app can draw.
    func scheduleDailyReminder(hour: Int, minute: Int) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["daily-receipt"])

        let content = UNMutableNotificationContent()
        content.title = "Your daily receipt is ready"
        content.body = "See what your screen time cost you today."
        content.sound = .default

        let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: hour, minute: minute), repeats: true)
        center.add(UNNotificationRequest(identifier: "daily-receipt", content: content, trigger: trigger))
        scheduledTime = DateComponents(hour: hour, minute: minute)
    }

    // Sunday-morning weekly summary nudge.
    func scheduleWeeklyReminder() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["weekly-summary"])

        let content = UNMutableNotificationContent()
        content.title = "Your weekly receipt is ready"
        content.body = "Open Spent to see where your week went."
        content.sound = .default

        var components = DateComponents()
        components.weekday = 1 // Sunday
        components.hour = 8
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        center.add(UNNotificationRequest(identifier: "weekly-summary", content: content, trigger: trigger))
    }

    func cancelAll() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    // Send streak milestone notification
    func notifyStreakMilestone(_ days: Int) {
        let content = UNMutableNotificationContent()
        content.title = "Streak milestone!"
        content.body = "\(days) days in profit. Keep it up."
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(identifier: "streak-\(days)", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

}
