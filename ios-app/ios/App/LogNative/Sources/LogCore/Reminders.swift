import Foundation

// Local reminders: what to schedule, with no UserNotifications here so it can be tested.
// The phone turns these into notifications.

public struct ReminderSettings: Codable, Equatable, Sendable {
    public var shot: Bool
    public var checkin: Bool
    public var checkinHour: Int
    public var checkinMinute: Int
    public var weighIn: Bool
    public var weighHour: Int
    public var weighMinute: Int
    /// The dose plan's "Remind me" offer was dismissed.
    public var shotPromptDismissed: Bool

    public static let storageKey = "log.reminders"

    public init(shot: Bool = false,
                checkin: Bool = false, checkinHour: Int = 18, checkinMinute: Int = 0,
                weighIn: Bool = false, weighHour: Int = 8, weighMinute: Int = 0,
                shotPromptDismissed: Bool = false) {
        self.shot = shot
        self.checkin = checkin
        self.checkinHour = Self.hour(checkinHour, 18)
        self.checkinMinute = Self.minute(checkinMinute)
        self.weighIn = weighIn
        self.weighHour = Self.hour(weighHour, 8)
        self.weighMinute = Self.minute(weighMinute)
        self.shotPromptDismissed = shotPromptDismissed
    }

    public static func load(_ defaults: UserDefaults = .standard) -> ReminderSettings {
        guard let data = defaults.data(forKey: storageKey),
              let settings = try? JSONDecoder().decode(ReminderSettings.self, from: data) else { return ReminderSettings() }
        return settings
    }

    public func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    /// "9:00 AM"
    public static func clock(_ hour: Int, _ minute: Int) -> String {
        var parts = DateComponents()
        parts.hour = hour
        parts.minute = minute
        guard let date = LogTime.calendar.date(from: parts) else { return "" }
        return LogTime.time(date)
    }

    private static func hour(_ value: Int, _ fallback: Int) -> Int {
        (0...23).contains(value) ? value : fallback
    }
    private static func minute(_ value: Int) -> Int { (0...59).contains(value) ? value : 0 }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = ReminderSettings()
        shot = try c.decodeIfPresent(Bool.self, forKey: .shot) ?? base.shot
        checkin = try c.decodeIfPresent(Bool.self, forKey: .checkin) ?? base.checkin
        checkinHour = Self.hour(try c.decodeIfPresent(Int.self, forKey: .checkinHour) ?? base.checkinHour, base.checkinHour)
        checkinMinute = Self.minute(try c.decodeIfPresent(Int.self, forKey: .checkinMinute) ?? base.checkinMinute)
        weighIn = try c.decodeIfPresent(Bool.self, forKey: .weighIn) ?? base.weighIn
        weighHour = Self.hour(try c.decodeIfPresent(Int.self, forKey: .weighHour) ?? base.weighHour, base.weighHour)
        weighMinute = Self.minute(try c.decodeIfPresent(Int.self, forKey: .weighMinute) ?? base.weighMinute)
        shotPromptDismissed = try c.decodeIfPresent(Bool.self, forKey: .shotPromptDismissed) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case shot, checkin, checkinHour, checkinMinute
        case weighIn, weighHour, weighMinute, shotPromptDismissed
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shot, forKey: .shot)
        try c.encode(checkin, forKey: .checkin)
        try c.encode(checkinHour, forKey: .checkinHour)
        try c.encode(checkinMinute, forKey: .checkinMinute)
        try c.encode(weighIn, forKey: .weighIn)
        try c.encode(weighHour, forKey: .weighHour)
        try c.encode(weighMinute, forKey: .weighMinute)
        try c.encode(shotPromptDismissed, forKey: .shotPromptDismissed)
    }
}

public struct ReminderRequest: Equatable, Sendable {
    public var id: String
    public var title: String
    public var body: String
    /// "meds", "checkin", or "weigh": the screen a tap opens.
    public var route: String
    /// Nil repeats every day. A day key fires once, on that day.
    public var day: String?
    public var hour: Int
    public var minute: Int

    public init(id: String, title: String, body: String, route: String, day: String?, hour: Int, minute: Int) {
        self.id = id
        self.title = title
        self.body = body
        self.route = route
        self.day = day
        self.hour = hour
        self.minute = minute
    }
}

public enum ReminderPlanner {
    /// Check-in and weigh-in reminders are scheduled one day at a time this far ahead (refreshed
    /// whenever the app opens), so a day that's already done gets no reminder.
    public static let habitDays = 14

    public static func requests(_ d: Dashboard, settings: ReminderSettings, now: Date) -> [ReminderRequest] {
        var out: [ReminderRequest] = []
        if settings.checkin {
            let done = Set(d.checkins.map(\.day))
            out.append(contentsOf: daily(
                "log.checkin", title: "Check in", body: "How you ate, moved, felt and slept.", route: "checkin",
                hour: settings.checkinHour, minute: settings.checkinMinute, done: done, now: now))
        }
        if settings.weighIn {
            let done = Set(d.weights.compactMap { $0.measuredDate.map(LogTime.dayKey) })
            out.append(contentsOf: daily(
                "log.weigh", title: "Weigh in", body: "Log this morning's weight.", route: "weigh",
                hour: settings.weighHour, minute: settings.weighMinute, done: done, now: now))
        }
        if settings.shot { out.append(contentsOf: shots(d, now: now)) }
        return out
    }

    private static func daily(_ id: String, title: String, body: String, route: String,
                              hour: Int, minute: Int, done: Set<String>, now: Date) -> [ReminderRequest] {
        let today = LogTime.today(now)
        var out: [ReminderRequest] = []
        for i in 0..<habitDays {
            let day = LogTime.shift(today, i)
            guard !done.contains(day), let at = fireDate(day, hour, minute), at > now else { continue }
            out.append(ReminderRequest(id: "\(id).\(day)", title: title, body: body, route: route,
                                       day: day, hour: hour, minute: minute))
        }
        return out
    }

    public static func fireDate(_ day: String, _ hour: Int, _ minute: Int) -> Date? {
        var parts = LogTime.calendar.dateComponents([.year, .month, .day], from: LogTime.noon(day))
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        return LogTime.calendar.date(from: parts)
    }

    private static func shots(_ d: Dashboard, now: Date) -> [ReminderRequest] {
        // Leave space in the system notification queue for check-ins, weigh-ins and progress alerts.
        let horizon = LogTime.startOfDay(LogTime.shift(LogTime.today(now), habitDays))
        return Analytics.openPlan(d).compactMap { row in
            guard let at = row.slotStart, at > now, at < horizon, let compound = row.compound else { return nil }
            let clock = LogTime.calendar.dateComponents([.hour, .minute], from: at)
            return ReminderRequest(id: "log.shot.\(compound).\(row.plannedOn)", title: "Scheduled entry",
                                   body: "Review your \(compound) record.", route: "meds",
                                   day: LogTime.dayKey(at), hour: clock.hour ?? 0, minute: clock.minute ?? 0)
        }
    }
}
