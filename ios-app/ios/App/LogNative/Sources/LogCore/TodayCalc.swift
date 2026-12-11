import Foundation


public struct WeightPace: Hashable, Sendable {
    /// lb per week (negative = losing).
    public var weekly: Double
    /// The fitted line's value at the last weigh-in.
    public var fittedNow: Double
    /// Days with a weigh-in in the window.
    public var count: Int
}

public struct WeightJourney: Hashable, Sendable {
    public var current: WeightPoint
    public var startLb: Double
    public var goalLb: Double?
    /// The first weigh-in on or after the tirzepatide start, else the first weigh-in.
    /// Trends reads it for "change since tirzepatide" in the prescriber report.
    public var sinceTirz: WeightPoint
    /// current - start (negative = down).
    public var changeStart: Double { current.lb - startLb }
}

public struct StallResult: Hashable, Sendable {
    public var stalled: Bool
    public var ready: Bool
    public var weekly: Double?
    public var change: Double?
    public var fromLb: Double?
    public var toLb: Double?
    /// Day keys of the 3-week window, and weigh-in days in the last 40 and 21.
    /// Trends writes its stall sentence from these instead of fitting the line again.
    public var fromDay: String?
    public var toDay: String?
    public var weighIns40: Int = 0
    public var weighIns21: Int = 0
}

/// One night's sleep stages in minutes (log.health_metrics sleep_*_min).
public struct SleepStages: Hashable, Sendable {
    public var core: Double?
    public var deep: Double?
    public var rem: Double?
    public var awake: Double?
    public var total: Double { (core ?? 0) + (deep ?? 0) + (rem ?? 0) + (awake ?? 0) }
}

public struct SignalSpec: Hashable, Sendable {
    public var id: String
    public var label: String
    /// From log.daily_health (else log.health_metrics).
    public var daily: Bool
    /// Off when it goes up (else when it goes down).
    public var up: Bool
    public var unit: String
    public var digits: Int
    var fixedFloor: Double
    /// The smallest change that counts as off: 4 bpm, 20% of HRV, 1.5 breaths a minute, 0.9 °F.
    public func floor(median: Double) -> Double { id == "hrv_ms" ? 0.2 * median : fixedFloor }
}

public struct SignalCheck: Hashable, Sendable {
    public var spec: SignalSpec
    public var value: Double
    public var median: Double
    public var diff: Double
    public var off: Bool
}

public struct ProteinStreak: Hashable, Sendable {
    public var target: Double
    public var streak: Int
    public var remaining: Double
    public var hitToday: Bool
    public var todayProtein: Double?
}

extension Analytics {

    // MARK: Weight

    /// The latest weigh-in each day, oldest first.
    public static func dailyWeight(_ points: [WeightPoint]) -> [WeightPoint] {
        var byDay: [String: WeightPoint] = [:]
        for p in points { byDay[p.day] = p }
        return byDay.values.sorted { $0.at < $1.at }
    }

    /// Least-squares line through (x, y) points.
    public static func linearFit(_ points: [(x: Double, y: Double)]) -> (slope: Double, intercept: Double)? {
        guard points.count >= 2 else { return nil }
        let n = Double(points.count)
        let mx = points.reduce(0.0) { $0 + $1.x } / n
        let my = points.reduce(0.0) { $0 + $1.y } / n
        var num = 0.0
        var den = 0.0
        for p in points {
            num += (p.x - mx) * (p.y - my)
            den += (p.x - mx) * (p.x - mx)
        }
        guard den != 0 else { return nil }
        let slope = num / den
        return (slope, my - slope * mx)
    }

    /// Straight-line pace through the last `days` days of weigh-ins, one per day. Needs 4 days
    /// spanning a week.
    public static func recentPace(_ points: [WeightPoint], days: Double = 28) -> WeightPace? {
        guard let last = points.last else { return nil }
        let from = last.at.addingTimeInterval(-days * 86400)
        let daily = dailyWeight(points.filter { $0.at >= from })
        guard daily.count >= 4, let first = daily.first, let end = daily.last else { return nil }
        let span = end.at.timeIntervalSince(first.at) / 86400
        guard span >= 7 else { return nil }
        let xy: [(x: Double, y: Double)] = daily.map { (x: $0.at.timeIntervalSince(first.at) / 86400, y: $0.lb) }
        guard let fit = linearFit(xy) else { return nil }
        return WeightPace(weekly: fit.slope * 7, fittedNow: fit.intercept + fit.slope * span, count: daily.count)
    }

    /// Start (profile, else the first weigh-in), goal (profile) and the latest weigh-in.
    public static func journey(_ d: Dashboard, points: [WeightPoint]? = nil) -> WeightJourney? {
        let pts = points ?? smoothWeights(d)
        guard let current = pts.last, let first = pts.first else { return nil }
        let start = d.profile?.startWeightLb ?? first.lb
        let since = pts.first { $0.at >= LogTime.tirzStart } ?? first
        return WeightJourney(current: current, startLb: start, goalLb: d.profile?.goalWeightLb, sinceTirz: since)
    }

    /// Loss as a share of body weight per week, from the 4-week fit. Fast is over 1% a week.
    public static func lossRate(_ points: [WeightPoint]) -> (weekly: Double, pct: Double, fast: Bool)? {
        guard let cur = points.last, let rp = recentPace(points) else { return nil }
        let pct = (-rp.weekly / cur.lb) * 100
        return (rp.weekly, pct, pct > 1)
    }

    /// Flat for 3 weeks: under 0.4 lb a week and under 2 lb overall, from at least 4 weigh-in days
    /// in the last 21 (and 6 in the last 40).
    public static func stallCheck(_ points: [WeightPoint], now: Date = Date()) -> StallResult {
        let daily = dailyWeight(points.filter { $0.at >= now.addingTimeInterval(-40 * 86400) })
        let win = daily.filter { $0.at >= now.addingTimeInterval(-21 * 86400) }
        guard daily.count >= 6, win.count >= 4, let a = win.first, let b = win.last else {
            return StallResult(stalled: false, ready: false, weighIns40: daily.count, weighIns21: win.count)
        }
        let xy: [(x: Double, y: Double)] = win.map { (x: $0.at.timeIntervalSince(a.at) / 86400, y: $0.lb) }
        let change = b.lb - a.lb
        let weekly = linearFit(xy).map { $0.slope * 7 } ?? change / 3
        return StallResult(stalled: abs(weekly) < 0.4 && abs(change) < 2, ready: true, weekly: weekly, change: change,
                           fromLb: a.lb, toLb: b.lb, fromDay: a.day, toDay: b.day, weighIns40: daily.count, weighIns21: win.count)
    }

    // MARK: Days

    /// The first day anything was logged: the earliest of the first weigh-in, meal, Apple Health
    /// day and check-in.
    public static func earliestDay(_ d: Dashboard, now: Date = Date()) -> String {
        var keys: [String] = []
        if let t = d.weights.first?.measuredDate { keys.append(LogTime.dayKey(t)) }
        if let t = d.meals.first?.eatenDate { keys.append(LogTime.foodDayKey(t)) }
        if let h = d.dailyHealth.first, !h.day.isEmpty { keys.append(h.day) }
        if let c = d.checkins.first, !c.day.isEmpty { keys.append(c.day) }
        return keys.sorted().first ?? LogTime.today(now)
    }

    /// Days with a weigh-in, a meal or a check-in.
    public static func loggedDays(_ d: Dashboard) -> Set<String> {
        var set = Set<String>()
        for w in d.weights { if let t = w.measuredDate { set.insert(LogTime.dayKey(t)) } }
        for m in d.meals { if let t = m.eatenDate { set.insert(LogTime.foodDayKey(t)) } }
        for c in d.checkins where !c.day.isEmpty { set.insert(c.day) }
        return set
    }

    // MARK: Sleep

    /// A log.health_metrics value on a day.
    public static func metricValue(_ d: Dashboard, _ id: String, on key: String) -> Double? {
        d.healthMetrics[id]?.first { $0.day == key && $0.value.isFinite }?.value
    }

    /// Hours asleep that night: Apple Health's sleep hours, else time in bed, else the stages added up.
    public static func sleepHours(_ d: Dashboard, on key: String) -> Double? {
        if let h = d.dailyHealth.first(where: { $0.day == key }), let s = h.sleepHours { return s }
        if let inBed = metricValue(d, "sleep_in_bed_h", on: key) { return inBed }
        let parts = ["sleep_core_min", "sleep_deep_min", "sleep_rem_min"].map { metricValue(d, $0, on: key) }
        if parts.contains(where: { $0 != nil }) { return parts.reduce(0.0) { $0 + ($1 ?? 0) } / 60 }
        if let whoopSleep = metricValue(d, "whoop_sleep_hours", on: key) { return whoopSleep }
        return nil
    }

    public static func sleepStages(_ d: Dashboard, on key: String) -> SleepStages? {
        let s = SleepStages(core: metricValue(d, "sleep_core_min", on: key), deep: metricValue(d, "sleep_deep_min", on: key),
                            rem: metricValue(d, "sleep_rem_min", on: key), awake: metricValue(d, "sleep_awake_min", on: key))
        if s.core == nil && s.deep == nil && s.rem == nil && s.awake == nil { return nil }
        return s
    }

    /// The night to show: the day being viewed, or for today the latest of today and yesterday
    /// that has sleep.
    public static func nightKey(_ d: Dashboard, view: String, now: Date = Date()) -> String {
        let today = LogTime.today(now)
        if view != today { return view }
        if sleepHours(d, on: today) != nil || sleepStages(d, on: today) != nil { return today }
        let y = LogTime.shift(today, -1)
        if sleepHours(d, on: y) != nil || sleepStages(d, on: y) != nil { return y }
        return today
    }

    // MARK: Off your normal

    public static let normalSignals: [SignalSpec] = [
        SignalSpec(id: "resting_hr", label: "Resting heart rate", daily: true, up: true, unit: "bpm", digits: 0, fixedFloor: 4),
        SignalSpec(id: "hrv_ms", label: "HRV", daily: true, up: false, unit: "ms", digits: 0, fixedFloor: 0),
        SignalSpec(id: "respiratory_rate", label: "Breathing rate", daily: false, up: true, unit: "/min", digits: 1, fixedFloor: 1.5),
        SignalSpec(id: "wrist_temp_f", label: "Wrist temperature", daily: false, up: true, unit: "°F", digits: 1, fixedFloor: 0.9),
    ]

    /// Each signal on `key` against the 30 days before it (at least 7 of them): the median, and a
    /// spread from the median absolute deviation. Off means past max(2 × spread, the floor).
    /// Apple Health and WHOOP are separate sensors (SDNN vs RMSSD, wrist vs skin temperature,
    /// resting vs minimum heart rate), so each is checked against its own normal; Apple Health first.
    public static func offNormal(_ d: Dashboard, on key: String) -> [SignalCheck] {
        normalSignals.compactMap { spec in
            guard let hit = signalOff(sources: signalSources(spec, d), on: key, spec) else { return nil }
            return SignalCheck(spec: spec, value: hit.value, median: hit.median, diff: hit.diff, off: hit.off)
        }
    }

    /// One series per sensor for a signal, Apple Health first, then WHOOP. Never mixed in one series.
    static func signalSources(_ spec: SignalSpec, _ d: Dashboard) -> [[String: Double]] {
        var apple: [String: Double] = [:]
        var whoop: [String: Double] = [:]
        if spec.daily {
            let field: KeyPath<DailyHealth, Double?> = spec.id == "resting_hr" ? \.restingHr : \.hrvMs
            for r in d.dailyHealth { if let v = r[keyPath: field] { apple[r.day] = v } }
            let whoopId = spec.id == "hrv_ms" ? "whoop_hrv_rmssd_ms" : "whoop_min_hr_bpm"
            for p in metric(d, whoopId) { whoop[p.key] = p.value }
        } else {
            for p in metric(d, spec.id) { apple[p.key] = p.value }
            if spec.id == "wrist_temp_f" {
                for p in metric(d, "whoop_skin_temp_c") { whoop[p.key] = p.value * 9.0 / 5.0 + 32.0 }
            } else if spec.id == "respiratory_rate" {
                for p in metric(d, "whoop_resp_rate") { whoop[p.key] = p.value }
            }
        }
        return [apple, whoop].filter { !$0.isEmpty }
    }

    /// The first sensor that has `key` and enough of its own history to judge it.
    static func signalOff(sources: [[String: Double]], on key: String, _ spec: SignalSpec) -> (value: Double, median: Double, diff: Double, off: Bool)? {
        for values in sources {
            if let hit = signalOff(values, on: key, spec) { return hit }
        }
        return nil
    }

    static func signalOff(_ values: [String: Double], on key: String, _ spec: SignalSpec) -> (value: Double, median: Double, diff: Double, off: Bool)? {
        guard let v = values[key] else { return nil }
        var base: [Double] = []
        var day = LogTime.shift(key, -30)
        while day < key {
            if let x = values[day] { base.append(x) }
            day = LogTime.shift(day, 1)
        }
        guard base.count >= 7, let med = median(base), let mad = median(base.map { abs($0 - med) }) else { return nil }
        let margin = max(2 * 1.4826 * mad, spec.floor(median: med))
        let diff = v - med
        return (v, med, diff, spec.up ? diff >= margin : -diff >= margin)
    }

    // MARK: Protein

    /// Protein left today and the days in a row at the target (today counts once it's hit).
    public static func proteinStreak(_ d: Dashboard, target: Double, now: Date = Date()) -> ProteinStreak {
        let today = LogTime.foodDayKey(now)
        let todayPro = totals(on: today, d)?.proteinG
        let hit = todayPro.map { $0 >= target } ?? false
        var streak = 0
        var k = hit ? today : LogTime.shift(today, -1)
        for _ in 0..<400 {
            guard let p = totals(on: k, d)?.proteinG, p >= target else { break }
            streak += 1
            k = LogTime.shift(k, -1)
        }
        return ProteinStreak(target: target, streak: streak, remaining: max(0, target - (todayPro ?? 0)), hitToday: hit, todayProtein: todayPro)
    }
}
