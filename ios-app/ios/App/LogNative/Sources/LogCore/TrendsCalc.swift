import Foundation
import os

/// Thread-safe decimal & signed number formatting shared across LogCore and LogUI.
public enum LogFormat {
    private static func makeFormatter(_ digits: Int) -> NumberFormatter {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.minimumFractionDigits = digits
        f.maximumFractionDigits = digits
        f.roundingMode = .halfUp
        return f
    }

    private static let cache = OSAllocatedUnfairLock(initialState: (0...3).map(makeFormatter))

    /// 2,200 · 257.2 · "—" for nil
    public static func num(_ v: Double?, _ digits: Int = 0) -> String {
        guard let v, v.isFinite else { return "—" }
        let idx = max(0, min(3, digits))
        return cache.withLock { $0[idx].string(from: NSNumber(value: v)) ?? "—" }
    }

    /// +1.2 · −0.4 (true minus sign) · 0.0
    public static func signed(_ v: Double?, _ digits: Int = 1) -> String {
        guard let v, v.isFinite else { return "—" }
        let s = num(abs(v), digits)
        if s == num(0, digits) { return s }
        return v > 0 ? "+\(s)" : "−\(s)"
    }
}

extension Analytics {
    public enum Trends {}
}

// MARK: - Shared types and text helpers

extension Analytics.Trends {
    public static let kcalPerLb = 3500.0

    public struct Point: Hashable, Sendable {
        public var at: Date
        public var value: Double
        public var key: String
        public init(at: Date, value: Double, key: String? = nil) {
            self.at = at
            self.value = value
            self.key = key ?? LogTime.dayKey(at)
        }
        public init(key: String, value: Double) {
            self.init(at: LogTime.noon(key), value: value, key: key)
        }
    }

    /// One column of a daily (or weekly) column chart. `value` nil means nothing logged.
    public struct Column: Hashable, Sendable, Identifiable {
        public var key: String
        public var value: Double?
        public var id: String { key }
        public init(key: String, value: Double?) {
            self.key = key
            self.value = value
        }
    }

    public struct Tile: Hashable, Sendable, Identifiable {
        public var label: String
        public var value: String
        public var detail: String?
        public var id: String { label }
        public init(_ label: String, _ value: String, _ detail: String?) {
            self.label = label
            self.value = value
            self.detail = detail
        }
    }

    public struct MeanN: Hashable, Sendable {
        public var mean: Double
        public var n: Int
    }

    public static func num(_ v: Double?, _ digits: Int = 0) -> String {
        LogFormat.num(v, digits)
    }

    /// signed: +1.2 · −0.4 (true minus) · 0.0
    public static func signed(_ v: Double?, _ digits: Int = 1) -> String {
        LogFormat.signed(v, digits)
    }

    /// "s" unless n is 1.
    public static func s(_ n: Int) -> String { n == 1 ? "" : "s" }

    public static func short(_ key: String?) -> String {
        guard let key, key.count >= 10 else { return "—" }
        return LogTime.shortDate(key: String(key.prefix(10)))
    }

    public static func capitalize(_ text: String) -> String {
        text.prefix(1).uppercased() + String(text.dropFirst())
    }

    public static func dateYear(_ date: Date, now: Date) -> String {
        let y = LogTime.calendar.component(.year, from: date)
        let base = LogTime.weekdayDate(date)
        return y == LogTime.calendar.component(.year, from: now) ? base : "\(base), \(y)"
    }

    /// dayTitle: Today, Yesterday, a weekday within the week, else the date.
    public static func dayTitle(_ key: String, now: Date) -> String {
        let off = LogTime.dayDiff(key, LogTime.today(now))
        if off == 0 { return "Today" }
        if off == -1 { return "Yesterday" }
        let d = LogTime.noon(key)
        if off > -7 { return LogTime.weekday(d) }
        return dateYear(d, now: now)
    }

    private static var dateTimeFormatter: DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.calendar = LogTime.calendar
        f.timeZone = LogTime.zone
        f.dateFormat = "EEE, MMM d, yyyy, h:mm a"
        return f
    }

    /// "Tue, Nov 24, 2026, 6:30 PM" plus the active zone's abbreviation.
    public static func dateTime(_ date: Date) -> String {
        dateTimeFormatter.string(from: date) + " " + (LogTime.zone.abbreviation(for: date) ?? LogTime.zone.identifier)
    }

    public static func dayRange(_ from: String, _ to: String) -> [String] {
        var out: [String] = []
        var k = from
        while k <= to && out.count < 5000 {
            out.append(k)
            k = LogTime.shift(k, 1)
        }
        return out
    }

    /// Trailing mean over `days` calendar days (inclusive), points sorted by key; keeps each time.
    public static func rolling(_ pts: [Point], days: Int = 7) -> [Point] {
        var out: [Point] = []
        var lo = 0
        var sum = 0.0
        for i in pts.indices {
            sum += pts[i].value
            while LogTime.dayDiff(pts[i].key, pts[lo].key) > days - 1 {
                sum -= pts[lo].value
                lo += 1
            }
            out.append(Point(at: pts[i].at, value: sum / Double(i - lo + 1), key: pts[i].key))
        }
        return out
    }

    /// A log.health_metrics series as day points.
    public static func metricPoints(_ d: Dashboard, _ id: String) -> [Point] {
        Analytics.metric(d, id).map { Point(key: $0.key, value: $0.value) }
    }

    public static func targets(_ d: Dashboard) -> (calories: Double?, protein: Double?) {
        Analytics.targets(d)
    }
}

