import Foundation
import UserNotifications
import LogCore

/// Posts CravingCoach's tip as a notification when a strong pull or craving is logged, from
/// Today, the hunger Live Activity, or Siri. Off with Log › Reminders › Craving tips; silent
/// when notifications aren't allowed (it never asks by itself).
public enum CravingNudge {
    public static let enabledKey = "log.cravingTips"

    public static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    public static func post(strength: Int, dashboard: Dashboard?, now: Date = Date()) async {
        guard enabled, let tip = CravingCoach.tip(dashboard, strength: strength, now: now) else { return }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        #if os(iOS)
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        #else
        guard status == .authorized || status == .provisional else { return }
        #endif
        let c = UNMutableNotificationContent()
        c.title = tip.title
        c.body = tip.body
        c.sound = .default
        c.threadIdentifier = "log.craving"
        let req = UNNotificationRequest(identifier: "log.craving.\(Int(now.timeIntervalSince1970))", content: c,
                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        try? await center.add(req)
    }
}
