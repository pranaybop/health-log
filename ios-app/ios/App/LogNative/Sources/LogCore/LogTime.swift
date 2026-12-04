import Foundation

public enum LogTime {
    nonisolated(unsafe) public private(set) static var zone = TimeZone(identifier: "America/Chicago")!
    nonisolated(unsafe) public private(set) static var calendar: Calendar = makeCalendar(zone)
    /// The zone's standard-time offset (its smaller offset across the year), in seconds.
    nonisolated(unsafe) private static var standardOffset: Int = computeStandardOffset(zone)

    /// Use the person's time zone for days, weeks and times. Call on the main thread, before
    /// computing anything for the screen.
    public static func use(zone newZone: TimeZone) {
        guard newZone.identifier != zone.identifier else { return }
        zone = newZone
        calendar = makeCalendar(newZone)
        standardOffset = computeStandardOffset(newZone)
        rebuildFormatters()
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
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }

    public static func today(_ now: Date = Date()) -> String { dayKey(now) }

    /// Noon standard time on the key's date in the person's zone (18:00 UTC for Central).
    public static func noon(_ key: String) -> Date {
        utcNoon(key).addingTimeInterval(Double(-standardOffset))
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
        calendar.startOfDay(for: noon(key))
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
        guard let raw = text else { return nil }
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        let bytes = Array(s.utf8)
        let n = bytes.count
        if n == 10, bytes[4] == 45 { return noon(s) }
        guard n >= 16 else { return nil }

        @inline(__always)
        func digits(_ start: Int, _ len: Int) -> Int? {
            guard start + len <= n else { return nil }
            var acc = 0
            for idx in start..<(start + len) {
                let c = bytes[idx]
                guard c >= 48 && c <= 57 else { return nil }
                acc = acc * 10 + Int(c - 48)
            }
            return acc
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

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.timeZone = zone
        f.dateFormat = format
        return f
    }

    nonisolated(unsafe) private static var fShort = formatter("MMM d")
    nonisolated(unsafe) private static var fWeekdayShort = formatter("EEE, MMM d")
    nonisolated(unsafe) private static var fLong = formatter("EEEE, MMMM d")
    nonisolated(unsafe) private static var fLongYear = formatter("EEEE, MMMM d, yyyy")
    nonisolated(unsafe) private static var fTime = formatter("h:mm a")
    nonisolated(unsafe) private static var fMonthYear = formatter("MMM yyyy")
    nonisolated(unsafe) private static var fWeekday = formatter("EEEE")

    private static func rebuildFormatters() {
        fShort = formatter("MMM d")
        fWeekdayShort = formatter("EEE, MMM d")
        fLong = formatter("EEEE, MMMM d")
        fLongYear = formatter("EEEE, MMMM d, yyyy")
        fTime = formatter("h:mm a")
        fMonthYear = formatter("MMM yyyy")
        fWeekday = formatter("EEEE")
    }

    /// "Nov 24"
    public static func shortDate(_ date: Date) -> String { fShort.string(from: date) }
    /// "Nov 24" for a day key.
    public static func shortDate(key: String) -> String { fShort.string(from: noon(key)) }
    /// "Tue, Nov 24"
    public static func weekdayDate(_ date: Date) -> String { fWeekdayShort.string(from: date) }
    /// "Tuesday, November 24" (adds the year when it isn't this year)
    public static func longDate(_ date: Date, now: Date = Date()) -> String {
        calendar.component(.year, from: date) == calendar.component(.year, from: now) ? fLong.string(from: date) : fLongYear.string(from: date)
    }
    /// "11:30 AM"
    public static func time(_ date: Date) -> String { fTime.string(from: date) }

    /// "11:30 AM CT". The short name is the person's zone, so a Pacific clock says PT, not CT.
    /// Short generic stays "CT" through daylight saving; the standard abbreviation would flip to CDT.
    public static func timeWithZone(_ date: Date) -> String {
        let clock = time(date)
        let abbr = zone.localizedName(for: .shortGeneric, locale: Locale(identifier: "en_US"))
            ?? zone.abbreviation(for: date)
            ?? ""
        guard !abbr.isEmpty else { return clock }
        return "\(clock) \(abbr)"
    }

    /// "Central" from "Central Time", for the sentence "Times are …".
    public static var zoneName: String {
        let name = zone.localizedName(for: .generic, locale: Locale(identifier: "en_US")) ?? zone.identifier
        if name.hasSuffix(" Time") { return String(name.dropLast(" Time".count)) }
        return name
    }

    /// "Nov 2026"
    public static func monthYear(_ date: Date) -> String { fMonthYear.string(from: date) }
    /// "Tuesday"
    public static func weekday(_ date: Date) -> String { fWeekday.string(from: date) }

    public static func hour(_ date: Date) -> Int { calendar.component(.hour, from: date) }

    public static func daysUntil(_ date: Date, now: Date = Date()) -> Int {
        dayDiff(dayKey(date), dayKey(now))
    }

    // MARK: The person's plan dates

    /// When the GLP-1 journey started (the first shot). The defaults are the original log's; the
    /// store sets them from the profile settings (journey_start) or the first logged shot.
    nonisolated(unsafe) public static var tirzStart = parse("2026-11-02T12:00:00-06:00")!
    /// A planned switch to another GLP-1 (settings switch_on), or nil when there isn't one.
    nonisolated(unsafe) public static var switchStart: Date? = parse("2026-12-06T12:00:00-06:00")!
    /// Names for the journey's markers ("Tirzepatide", "Retatrutide").
    nonisolated(unsafe) public static var journeyName = "Tirzepatide"
    nonisolated(unsafe) public static var switchName = "Retatrutide"
    /// True when there's a planned switch.
    public static var hasSwitch: Bool { switchStart != nil }
}
