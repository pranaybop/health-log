import Foundation

// MARK: - Food

extension Analytics.Trends {
    public struct FoodSeries: Hashable, Sendable {
        public var title: String
        public var unit: String
        public var days: [Column]
        public var average: Double
        public var target: Double?
        public var readoutSub: String
    }

    public struct FoodTrends: Hashable, Sendable {
        /// Logged days in the last 30, oldest first.
        public var logged: [String]
        public var rows: [String: DailyTotal]
        public var calories: FoodSeries?
        public var protein: FoodSeries?
        public var fiber: FoodSeries?
        public var intake: [String: FiberIntake]
    }

    public static func foodTrends(_ d: Dashboard, now: Date, calorieTarget: Double?, proteinTarget: Double?) -> FoodTrends {
        var byDay: [String: DailyTotal] = [:]
        for r in d.dailyTotals { byDay[r.date] = r }
        let end = LogTime.foodDayKey(now)
        let keys = (0..<30).map { LogTime.shift(end, $0 - 29) }
        let intake = FiberIntake.byDay(meals: d.meals, totals: byDay, keys: Set(keys))
        for (key, fiber) in intake {
            if byDay[key] == nil { byDay[key] = Analytics.totals(on: key, d) }
            // Keep partial sums for the table, out of averages and target counts.
            byDay[key]?.fiberG = fiber.completeGrams
        }
        let logged = keys.filter { byDay[$0] != nil }
        func series(_ field: KeyPath<DailyTotal, Double?>, minimum: Bool, target: Double?, unit: String, title: String) -> FoodSeries {
            let days = keys.map { k in Column(key: k, value: byDay[k]?[keyPath: field]) }
            let vals = days.compactMap { $0.value }
            let avg = Analytics.mean(vals) ?? 0
            let daysLabel = vals.count == 1 ? "logged day" : "logged days"
            var sub = "\(vals.count) \(daysLabel)"
            if let target {
                let hit = vals.filter { minimum ? $0 >= target : $0 <= target }.count
                sub = "\(hit) of \(vals.count) \(daysLabel) \(minimum ? "at or above" : "at or under") target"
            }
            return FoodSeries(title: title, unit: unit, days: days, average: avg, target: target, readoutSub: sub)
        }
        let enough = logged.count >= 3
        let hasFiber = intake.values.contains { $0.completeGrams != nil }
        return FoodTrends(
            logged: logged, rows: byDay,
            calories: enough ? series(\.calories, minimum: false, target: calorieTarget, unit: "kcal", title: "Calories") : nil,
            protein: enough ? series(\.proteinG, minimum: true, target: proteinTarget, unit: "g", title: "Protein") : nil,
            fiber: hasFiber ? series(\.fiberG, minimum: true, target: GoalCoach.Habits.fiberGoal, unit: "g", title: "Fiber") : nil,
            intake: intake
        )
    }

    public struct Maintenance: Hashable, Sendable {
        public var start: String
        public var end: String
        public var burn: [Point]
        public var watch: Double?
        public var logged: [Point]
        public var intake: Double?
        public var rate: Double?
        public var fromLogs: Double?
        public var weighIns: Int
        public var best: Double? { fromLogs ?? watch }
    }

    /// A maintenance worked out from logs outside this range (water swings, a gap in logging) is
    /// not believable, so the Apple Watch burn is used instead.
    public static let plausibleMaintenance: ClosedRange<Double> = 1000...6000

    /// Apple Watch total burned on full days in [from, to], skipping days under 70% of the median.
    public static func completeBurnDays(_ d: Dashboard, from: String, to: String, now: Date) -> [Point] {
        let today = LogTime.today(now)
        let pts = metricPoints(d, "total_kcal").filter { $0.key >= from && $0.key <= to && $0.key < today }
        guard let med = Analytics.median(pts.map(\.value)) else { return [] }
        return pts.filter { $0.value >= 0.7 * med }
    }

    /// maintenanceEstimate: the last 4 full weeks of burn, intake and weight trend.
    public static func maintenance(_ d: Dashboard, now: Date) -> Maintenance {
        let end = LogTime.shift(LogTime.today(now), -1)
        let start = LogTime.shift(end, -27)
        let days = 28.0
        let burn = completeBurnDays(d, from: start, to: end, now: now)
        let watch = burn.count >= 7 ? Analytics.median(burn.map(\.value)) : nil
        let logged = d.dailyTotals
            .filter { $0.date >= start && $0.date <= end && ($0.calories ?? 0) >= 800 }
            .map { Point(key: $0.date, value: $0.calories ?? 0) }
            .sorted { $0.key < $1.key }
        let intake = Analytics.mean(logged.map(\.value))
        let sm = Analytics.smoothWeights(d)
        let endAt = LogTime.noon(end).addingTimeInterval(12 * 3600)
        let endTrend = Analytics.trend(at: endAt, in: sm)
        // Anchor the start on a recent weigh-in; after a gap, on the first weigh-in in the window,
        // and divide by the days that really covers (not 28), so a resumed log can't inflate it.
        let anchor = Analytics.windowAnchor(sm, cutoff: LogTime.noon(start), end: endAt, days: days)
        let weighIns = sm.filter { $0.day >= start && $0.day <= end }.count
        var change: Double?
        var span = days
        if let a = anchor, let b = endTrend, weighIns >= 6, a.days >= 14 {
            change = b - a.trend
            span = a.days
        }
        let rate = change.map { $0 / span * 7 }
        var fromLogs: Double?
        if logged.count >= 14, let c = change, let i = intake {
            let est = i - c * kcalPerLb / span
            if plausibleMaintenance.contains(est) { fromLogs = est }
        }
        return Maintenance(start: start, end: end, burn: burn, watch: watch, logged: logged, intake: intake,
                           rate: rate, fromLogs: fromLogs, weighIns: weighIns)
    }

    public struct ProteinCard: Hashable, Sendable {
        public var tiles: [Tile]
    }

    public static func proteinCard(_ d: Dashboard, now: Date, target: Double?) -> ProteinCard? {
        let today = LogTime.today(now)
        let rows = d.dailyTotals.filter { $0.date >= LogTime.shift(today, -29) && $0.proteinG != nil }
        guard !rows.isEmpty else { return nil }
        let vals = rows.compactMap { $0.proteinG }
        let avg = Analytics.mean(vals) ?? 0
        let last7 = rows.filter { $0.date >= LogTime.shift(today, -6) }.compactMap { $0.proteinG }
        let avg7 = Analytics.mean(last7)
        let hits = target.map { t in vals.filter { $0 >= t }.count }
        let tiles = [
            Tile("Days at target", hits.map { "\($0) of \(rows.count)" } ?? "—", target.map { "\(num($0)) g or more, last 30 days" } ?? "Set a target on Today"),
            Tile("Average", "\(num(avg)) g", "\(rows.count) logged day\(s(rows.count))"),
            Tile("Last 7 days", avg7.map { "\(num($0)) g" } ?? "—", "average a logged day"),
            Tile("Short by", target.map { "\(num(max(0, $0 - avg))) g" } ?? "—", "average gap to target"),
        ]
        return ProteinCard(tiles: tiles)
    }

    public struct ThoughtsCard: Hashable, Sendable {
        public var days: [Column]
        public var perDay: Double
        public var total: Int
        public var firstKey: String
        public var peakLabel: String
        public var strong: Int
        public var count: Int
    }

    public static func thoughtsCard(_ d: Dashboard, now: Date) -> ThoughtsCard? {
        var all: [(at: Date, strength: Double?)] = []
        for t in d.foodThoughts { if let at = t.thoughtDate { all.append((at: at, strength: t.strength)) } }
        guard let first = all.first else { return nil }
        let firstKey = LogTime.dayKey(first.at)
        let keys = LogTime.lastDays(30, now: now).filter { $0 >= firstKey }
        var counts: [String: Double] = [:]
        var hours = [Int](repeating: 0, count: 24)
        for t in all {
            counts[LogTime.dayKey(t.at), default: 0] += 1
            hours[LogTime.hour(t.at)] += 1
        }
        let days = keys.map { Column(key: $0, value: counts[$0] ?? 0) }
        let total = Int(days.reduce(0.0) { $0 + ($1.value ?? 0) })
        let peak = hours.firstIndex(of: hours.max() ?? 0) ?? 0
        let peakLabel = peak == 0 ? "12 AM" : peak < 12 ? "\(peak) AM" : peak == 12 ? "12 PM" : "\(peak - 12) PM"
        let strong = all.filter { ($0.strength ?? 0) >= 2 }.count
        return ThoughtsCard(days: days, perDay: Double(total) / Double(max(1, keys.count)), total: total, firstKey: firstKey,
                            peakLabel: peakLabel, strong: strong, count: all.count)
    }
}

