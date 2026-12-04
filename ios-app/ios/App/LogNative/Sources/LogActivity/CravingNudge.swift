import Foundation
import UserNotifications
import LogCore

public enum NotificationAuth {
    public static func authorize() async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .notDetermined: return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default: return false
        }
    }
}

/// CravingCoach's tip when a strong pull or craving is logged. Off under Log › Reminders › Craving tips.
public enum CravingNudge {
    public static let enabledKey = "log.cravingTips"

    public static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    public static func post(strength: Int, dashboard: Dashboard?, now: Date = Date()) async {
        guard enabled, let tip = CravingCoach.tip(dashboard, strength: strength, now: now) else { return }
        guard await NotificationAuth.authorize() else { return }
        let c = UNMutableNotificationContent()
        c.title = tip.title
        c.body = tip.body
        c.sound = .default
        c.threadIdentifier = "log.craving"
        let req = UNNotificationRequest(identifier: "log.craving.\(Int(now.timeIntervalSince1970))", content: c,
                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        try? await UNUserNotificationCenter.current().add(req)
    }
}
