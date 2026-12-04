import Foundation

/// Time at the office, at home and at the gym, from the office-report Edge Function
/// (log.office_visits, log.home_visits, log.gym_visits, written by the Location agent on arrive
/// and leave). Read-only. Days and weeks are in America/Chicago. The office target is 6 hours for
/// each day there was a visit; home and the gym have no target.

public struct OfficeVisit: Codable, Hashable, Sendable, Identifiable {
    @FlexText public var id: String?
    public var arrivedAt: String?
    public var leftAt: String?
    @Flex public var minutes: Double?

    public var arrivedDate: Date? { LogTime.parse(arrivedAt) }
    public var leftDate: Date? { LogTime.parse(leftAt) }
    public var isOpen: Bool { leftAt == nil }
}

public struct OfficeReport: Codable, Hashable, Sendable {
    /// Office visits.
    public var visits: [OfficeVisit]
    /// Home visits (older servers didn't send them).
    public var homeVisits: [OfficeVisit]?
    public var home: [OfficeVisit] { homeVisits ?? [] }
    /// Gym visits (older servers didn't send them).
    public var gymVisits: [OfficeVisit]?
    public var gym: [OfficeVisit] { gymVisits ?? [] }

    public static func decode(_ data: Data) throws -> OfficeReport {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(OfficeReport.self, from: data)
    }
}

public enum OfficeCalc {
    public static let targetMinutes = 360.0
    public static let zone = TimeZone(identifier: "America/Chicago")!

    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.firstWeekday = 2 // Monday
        return c
    }

    /// "yyyy-MM-dd" in Chicago.
    public static func dayKey(_ date: Date) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }

    /// Minutes for one visit: the stored minutes once he has left, else arrival to leaving (or
    /// to now while he's still there).
    public static func minutes(_ v: OfficeVisit, now: Date) -> Double {
        if let m = v.minutes, !v.isOpen { return max(0, m) }
        guard let a = v.arrivedDate else { return 0 }
        return max(0, (v.leftDate ?? now).timeIntervalSince(a) / 60)
    }

    public struct Day: Hashable, Sendable, Identifiable {
        public var key: String
        public var minutes: Double
        public var visits: Int
        public var open: Bool
        public var id: String { key }
        public var metTarget: Bool { minutes >= targetMinutes }
        public var share: Double { min(1, minutes / targetMinutes) }
    }

    /// Days with time there, newest first. A visit that crosses midnight (a night at home) is
    /// split at each Central midnight, so every day gets only its own hours.
    public static func days(_ visits: [OfficeVisit], now: Date) -> [Day] {
        var map: [String: Day] = [:]
        let cal = calendar
        for v in visits {
            guard let a = v.arrivedDate else { continue }
            let total = minutes(v, now: now)
            let end = a.addingTimeInterval(total * 60)
            var start = a
            repeat {
                let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: start)) ?? end
                let pieceEnd = min(end, next)
                let m = pieceEnd.timeIntervalSince(start) / 60
                let k = dayKey(start)
                if m > 0 || start == a {
                    var d = map[k] ?? Day(key: k, minutes: 0, visits: 0, open: false)
                    d.minutes += max(0, m)
                    if start == a { d.visits += 1 }
                    d.open = d.open || (v.isOpen && pieceEnd >= end)
                    map[k] = d
                }
                start = pieceEnd
            } while start < end
        }
        return map.values.sorted { $0.key > $1.key }
    }

    public static func days(_ r: OfficeReport, now: Date) -> [Day] { days(r.visits, now: now) }

    public struct Week: Hashable, Sendable, Identifiable {
        /// Monday, "yyyy-MM-dd".
        public var monday: String
        public var days: [Day]
        public var id: String { monday }
        public var officeDays: Int { days.count }
        public var minutes: Double { days.reduce(0) { $0 + $1.minutes } }
        /// 6 hours for each office day that week.
        public var targetMinutes: Double { Double(officeDays) * OfficeCalc.targetMinutes }
        public var daysMet: Int { days.filter(\.metTarget).count }
    }

    public static func monday(of key: String) -> String {
        guard let date = calendar.date(from: DateComponents(timeZone: zone, year: Int(key.prefix(4)),
                                                            month: Int(key.dropFirst(5).prefix(2)),
                                                            day: Int(key.suffix(2)), hour: 12)),
              let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { return key }
        return dayKey(start.addingTimeInterval(12 * 3600))
    }

    /// The last `count` weeks, newest first, including weeks with no days there.
    public static func weeks(_ r: OfficeReport, now: Date, count: Int = 4) -> [Week] { weeks(r.visits, now: now, count: count) }

    public static func weeks(_ visits: [OfficeVisit], now: Date, count: Int = 4) -> [Week] {
        let all = days(visits, now: now)
        var mon = monday(of: dayKey(now))
        var out: [Week] = []
        for _ in 0..<count {
            out.append(Week(monday: mon, days: all.filter { monday(of: $0.key) == mon }.sorted { $0.key < $1.key }))
            mon = LogTime.shift(mon, -7)
        }
        return out
    }

    public static func today(_ r: OfficeReport, now: Date) -> Day? { today(r.visits, now: now) }

    public static func today(_ visits: [OfficeVisit], now: Date) -> Day? {
        days(visits, now: now).first { $0.key == dayKey(now) }
    }

    /// When the open visit started, if he's there now.
    public static func inSince(_ r: OfficeReport) -> Date? { inSince(r.visits) }

    public static func inSince(_ visits: [OfficeVisit]) -> Date? {
        visits.first(where: \.isOpen)?.arrivedDate
    }

    /// "5 h 24 m", "45 m".
    public static func hm(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m >= 60 ? "\(m / 60) h \(m % 60) m" : "\(m) m"
    }
}
