import Foundation
import os

public enum LogTime {
    private static let defaultZone = TimeZone(identifier: "America/Chicago")!
    private static let defaultTirzStart = Date(timeIntervalSince1970: 1793642400) // 2026-11-02T12:00:00-06:00
    private static let defaultSwitchStart: Date? = Date(timeIntervalSince1970: 1796580000) // 2026-12-06T12:00:00-06:00
    private static let defaultJourneyName = "Tirzepatide"
    private static let defaultSwitchName = "Retatrutide"

    private static let parseRegex: NSRegularExpression = {
        let pattern = #"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?\s*(Z|[+-]\d{2}(?::?\d{2})?)?$"#
        return try! NSRegularExpression(pattern: pattern)
    }()

    private struct State: @unchecked Sendable {
        var zone: TimeZone
        var calendar: Calendar
        var standardOffset: Int
        var fShort: DateFormatter
        var fWeekdayShort: DateFormatter
        var fLong: DateFormatter
        var fLongYear: DateFormatter
        var fTime: DateFormatter
        var fMonthYear: DateFormatter
        var fFullMonthYear: DateFormatter
        var fWeekday: DateFormatter
        var tirzStart: Date
        var switchStart: Date?
        var journeyName: String
        var switchName: String

        static func make(zone: TimeZone, tirzStart: Date = LogTime.defaultTirzStart,
                         switchStart: Date? = LogTime.defaultSwitchStart,
                         journeyName: String = LogTime.defaultJourneyName,
                         switchName: String = LogTime.defaultSwitchName) -> State {
            func fmt(_ format: String) -> DateFormatter {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US")
                f.timeZone = zone
                f.dateFormat = format
                return f
            }
            return State(
                zone: zone,
                calendar: LogTime.makeCalendar(zone),
                standardOffset: LogTime.computeStandardOffset(zone),
                fShort: fmt("MMM d"),
                fWeekdayShort: fmt("EEE, MMM d"),
                fLong: fmt("EEEE, MMMM d"),
                fLongYear: fmt("EEEE, MMMM d, yyyy"),
                fTime: fmt("h:mm a"),
                fMonthYear: fmt("MMM yyyy"),
                fFullMonthYear: fmt("MMMM yyyy"),
                fWeekday: fmt("EEEE"),
                tirzStart: tirzStart,
                switchStart: switchStart,
                journeyName: journeyName,
                switchName: switchName
            )
        }
    }

    private static let state = OSAllocatedUnfairLock<State>(initialState: State.make(zone: defaultZone))

    public static var zone: TimeZone { state.withLock { $0.zone } }
    public static var calendar: Calendar { state.withLock { $0.calendar } }

    /// Use the person's time zone for days, weeks and times. Thread-safe.
    public static func use(zone newZone: TimeZone) {
        state.withLock { s in
            guard newZone.identifier != s.zone.identifier else { return }
            s = State.make(zone: newZone, tirzStart: s.tirzStart, switchStart: s.switchStart,
                           journeyName: s.journeyName, switchName: s.switchName)
        }
    }

    /// Restore default time zone and plan dates (called on sign-out / lock).
    public static func resetDefaults() {
        state.withLock { s in
            s = State.make(zone: defaultZone)
        }
    }

    private static func makeCalendar(_ z: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = z
        c.firstWeekday = 2 // weeks start Monday
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }

    private static func computeStandardOffset(_ z: TimeZone) -> Int {
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(identifier: "UTC")!
        let jan = utcCal.date(from: DateComponents(year: year, month: 1, day: 15)) ?? Date()
        let jul = utcCal.date(from: DateComponents(year: year, month: 7, day: 15)) ?? Date()
        return min(z.secondsFromGMT(for: jan), z.secondsFromGMT(for: jul))
    }

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    // MARK: Day keys

    public static func dayKey(_ date: Date) -> String {
        let p = state.withLock { $0.calendar.dateComponents([.year, .month, .day], from: date) }
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }

    public static func dayKey(_ date: Date, in zone: TimeZone) -> String {
        let cal = makeCalendar(zone)
        let p = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }

    public static func today(_ now: Date = Date()) -> String { dayKey(now) }

    /// Noon standard time on the key's date in the person's zone (18:00 UTC for Central).
    public static func noon(_ key: String) -> Date {
        let off = state.withLock { $0.standardOffset }
        return utcNoon(key).addingTimeInterval(Double(-off))
    }

    /// 12:00 UTC on the key's date: an anchor for pure calendar math, whatever the zone.
    private static func utcNoon(_ key: String) -> Date {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return Date(timeIntervalSince1970: 0) }
        var dc = DateComponents()
        dc.year = parts[0]; dc.month = parts[1]; dc.day = parts[2]; dc.hour = 12
        return utc.date(from: dc) ?? Date(timeIntervalSince1970: 0)
    }

    /// Local midnight at the start of the key's day.
    public static func startOfDay(_ key: String) -> Date {
        let base = utcNoon(key)
        return state.withLock { s in
            let n = base.addingTimeInterval(Double(-s.standardOffset))
            return s.calendar.startOfDay(for: n)
        }
    }

    /// Midnight at the start of the key's day in a specific time zone.
    public static func startOfDay(_ key: String, in zone: TimeZone) -> Date {
        let cal = makeCalendar(zone)
        let off = computeStandardOffset(zone)
        return cal.startOfDay(for: utcNoon(key).addingTimeInterval(Double(-off)))
    }

    public static func shift(_ key: String, _ days: Int) -> String {
        let d = utc.date(byAdding: .day, value: days, to: utcNoon(key)) ?? utcNoon(key)
        let p = utc.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }

    /// Whole days from `b` to `a` (a - b).
    public static func dayDiff(_ a: String, _ b: String) -> Int {
        Int(((utcNoon(a).timeIntervalSince(utcNoon(b))) / 86400).rounded())
    }

    /// Monday of the key's week.
    public static func monday(_ key: String) -> String {
        let weekday = utc.component(.weekday, from: utcNoon(key)) // 1 = Sunday
        return shift(key, -((weekday + 5) % 7))
    }

    /// The last `n` day keys, oldest first, ending today.
    public static func lastDays(_ n: Int, now: Date = Date()) -> [String] {
        let t = today(now)
        return (0..<n).map { shift(t, -(n - 1 - $0)) }
    }

    // MARK: Parsing timestamps

    /// Exact days since 1970-01-01 (Howard Hinnant's proleptic Gregorian civil-date formula).
    private static func daysFromCivil(year y0: Int, month m: Int, day d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    /// Parses what the payload sends: "2026-11-24T17:29:17+00:00", "2026-11-25T08:01:39.736092+00:00",
    /// "2026-11-25 08:01:39.736092+00", "2026-11-23T18:36:41-06:00", "...Z", or a bare day key (noon).
    public static func parse(_ text: String?) -> Date? {
        guard let s = text?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.count == 10, s.dropFirst(4).first == "-" { return noon(s) }
        guard let m = parseRegex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        func group(_ i: Int) -> String? {
            let r = m.range(at: i)
            guard r.location != NSNotFound, let range = Range(r, in: s) else { return nil }
            return String(s[range])
        }
        var dc = DateComponents()
        dc.year = Int(group(1) ?? ""); dc.month = Int(group(2) ?? ""); dc.day = Int(group(3) ?? "")
        dc.hour = Int(group(4) ?? ""); dc.minute = Int(group(5) ?? ""); dc.second = Int(group(6) ?? "0") ?? 0
        guard var date = utc.date(from: dc) else { return nil }
        if let frac = group(7) {
            date += Double("0." + frac) ?? 0
        }
        if let off = group(8) {
            if off != "Z" {
                let sign: Double = off.hasPrefix("-") ? -1 : 1
                let digits = off.dropFirst().replacingOccurrences(of: ":", with: "")
                let hours = Double(digits.prefix(2)) ?? 0
                let minutes = Double(digits.dropFirst(2).prefix(2)) ?? 0
                date -= sign * (hours * 3600 + minutes * 60)
            }
        } else {
            let z = state.withLock { $0.zone }
            date -= Double(z.secondsFromGMT(for: date))
        }

        guard bytes[4] == 45, bytes[7] == 45, (bytes[10] == 84 || bytes[10] == 32), bytes[13] == 58,
              let year = digits(0, 4), let month = digits(5, 2), let day = digits(8, 2),
              let hour = digits(11, 2), let minute = digits(14, 2) else { return nil }

        var i = 16
        var second = 0
        var frac = 0.0
        if i < n && bytes[i] == 58 { // ':'
            i += 1
            guard let sec = digits(i, 2) else { return nil }
            second = sec
            i += 2
            if i < n && bytes[i] == 46 { // '.'
                i += 1
                let fStart = i
                var scale = 0.1
                while i < n && bytes[i] >= 48 && bytes[i] <= 57 {
                    frac += Double(bytes[i] - 48) * scale
                    scale *= 0.1
                    i += 1
                }
                guard i > fStart else { return nil }
            }
        }
        while i < n && (bytes[i] == 32 || bytes[i] == 9) { i += 1 }

        let base = Double(daysFromCivil(year: year, month: month, day: day)) * 86400.0
            + Double(hour * 3600 + minute * 60 + second)
            + frac
        var date = Date(timeIntervalSince1970: base)

        if i == n {
            date -= Double(zone.secondsFromGMT(for: date))
            return date
        }
        if bytes[i] == 90 { // 'Z'
            return i + 1 == n ? date : nil
        }
        if bytes[i] == 43 || bytes[i] == 45 { // '+' or '-'
            let sign: Double = bytes[i] == 45 ? -1 : 1
            i += 1
            guard let tzH = digits(i, 2) else { return nil }
            i += 2
            var tzM = 0
            if i < n {
                if bytes[i] == 58 { i += 1 }
                guard let m = digits(i, 2) else { return nil }
                tzM = m
                i += 2
            }
            guard i == n else { return nil }
            date -= sign * Double(tzH * 3600 + tzM * 60)
            return date
        }
        return nil
    }

    // MARK: Formatting

    /// "Nov 24"
    public static func shortDate(_ date: Date) -> String { state.withLock { $0.fShort.string(from: date) } }
    /// "Nov 24" for a day key.
    public static func shortDate(key: String) -> String {
        let base = utcNoon(key)
        return state.withLock { s in s.fShort.string(from: base.addingTimeInterval(Double(-s.standardOffset))) }
    }
    /// "Tue, Nov 24"
    public static func weekdayDate(_ date: Date) -> String { state.withLock { $0.fWeekdayShort.string(from: date) } }
    /// "Tuesday, November 24" (adds the year when it isn't this year)
    public static func longDate(_ date: Date, now: Date = Date()) -> String {
        state.withLock { s in
            s.calendar.component(.year, from: date) == s.calendar.component(.year, from: now)
                ? s.fLong.string(from: date)
                : s.fLongYear.string(from: date)
        }
    }
    /// "11:30 AM"
    public static func time(_ date: Date) -> String { state.withLock { $0.fTime.string(from: date) } }

    /// "11:30 AM CT". The short name is the person's zone, so a Pacific clock says PT, not CT.
    /// Short generic stays "CT" through daylight saving; the standard abbreviation would flip to CDT.
    public static func timeWithZone(_ date: Date) -> String {
        state.withLock { s in
            let clock = s.fTime.string(from: date)
            let abbr = s.zone.localizedName(for: .shortGeneric, locale: Locale(identifier: "en_US"))
                ?? s.zone.abbreviation(for: date)
                ?? ""
            guard !abbr.isEmpty else { return clock }
            return "\(clock) \(abbr)"
        }
    }

    /// "Central" from "Central Time", for the sentence "Times are …".
    public static var zoneName: String {
        let z = state.withLock { $0.zone }
        let name = z.localizedName(for: .generic, locale: Locale(identifier: "en_US")) ?? z.identifier
        if name.hasSuffix(" Time") { return String(name.dropLast(" Time".count)) }
        return name
    }

    /// "Nov 2026"
    public static func monthYear(_ date: Date) -> String { state.withLock { $0.fMonthYear.string(from: date) } }
    /// "November 2026" (thread-safe helper using the current time zone).
    public static func fullMonthYear(_ date: Date) -> String { state.withLock { $0.fFullMonthYear.string(from: date) } }
    /// "Tuesday"
    public static func weekday(_ date: Date) -> String { state.withLock { $0.fWeekday.string(from: date) } }

    public static func hour(_ date: Date) -> Int { state.withLock { $0.calendar.component(.hour, from: date) } }

    public static func daysUntil(_ date: Date, now: Date = Date()) -> Int {
        dayDiff(dayKey(date), dayKey(now))
    }

    // MARK: The person's plan dates

    /// When the GLP-1 journey started (the first shot). The defaults are the original log's; the
    /// store sets them from the profile settings (journey_start) or the first logged shot.
    public static var tirzStart: Date {
        get { state.withLock { $0.tirzStart } }
        set { state.withLock { $0.tirzStart = newValue } }
    }
    /// A planned switch to another GLP-1 (settings switch_on), or nil when there isn't one.
    public static var switchStart: Date? {
        get { state.withLock { $0.switchStart } }
        set { state.withLock { $0.switchStart = newValue } }
    }
    /// Names for the journey's markers ("Tirzepatide", "Retatrutide").
    public static var journeyName: String {
        get { state.withLock { $0.journeyName } }
        set { state.withLock { $0.journeyName = newValue } }
    }
    public static var switchName: String {
        get { state.withLock { $0.switchName } }
        set { state.withLock { $0.switchName = newValue } }
    }
    /// True when there's a planned switch.
    public static var hasSwitch: Bool { state.withLock { $0.switchStart != nil } }
}
