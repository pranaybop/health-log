import Foundation

// MARK: - Weight

extension Analytics.Trends {
    public struct LineFit: Hashable, Sendable {
        public var slope: Double
        public var intercept: Double
    }

    public static func linearFit(_ pts: [(x: Double, y: Double)]) -> LineFit? {
        guard let fit = Analytics.linearFit(pts) else { return nil }
        return LineFit(slope: fit.slope, intercept: fit.intercept)
    }

    public struct Pace: Hashable, Sendable {
        public var weekly: Double
        public var n: Int
    }

    /// Straight-line pace through the last `days` days of weigh-ins (one a day).
    public static func recentPace(_ parsed: [WeightPoint], days: Double = 28) -> Pace? {
        guard let pace = Analytics.recentPace(parsed, days: days) else { return nil }
        return Pace(weekly: pace.weekly, n: pace.count)
    }

    public struct LossRate: Hashable, Sendable {
        public var weekly: Double
        public var pct: Double
        public var fast: Bool
    }

    /// Loss as a share of body weight a week, from the 4-week fit.
    public static func lossRate(_ parsed: [WeightPoint]) -> LossRate? {
        guard let rate = Analytics.lossRate(parsed) else { return nil }
        return LossRate(weekly: rate.weekly, pct: rate.pct, fast: rate.fast)
    }

    public struct Projection: Hashable, Sendable {
        public var fit: LineFit
        public var weekly: Double
        public var last: WeightPoint
        public var base: Date
        public func value(at t: Date) -> Double { fit.intercept + fit.slope * (t.timeIntervalSince(base) / 86400) }
    }

    /// Straight-line fit of daily weigh-ins since the first tirzepatide dose.
    public static func weightProjection(_ parsed: [WeightPoint]) -> Projection? {
        let daily = Analytics.dailyWeight(parsed.filter { $0.at >= LogTime.tirzStart })
        guard daily.count >= 4, let first = daily.first, let last = daily.last else { return nil }
        guard let fit = linearFit(daily.map { (x: $0.at.timeIntervalSince(first.at) / 86400, y: $0.lb) }) else { return nil }
        return Projection(fit: fit, weekly: fit.slope * 7, last: last, base: first.at)
    }

    public static func firstGlp1At(_ d: Dashboard) -> Date {
        let times = d.doses.filter { $0.skipped != true && Dose.isGLP1($0.compound) }
            .compactMap { $0.takenDate }.sorted()
        if let t = times.first { return t }
        if let p = Analytics.protocolRow(d, "tirzepatide"), let s = p.startedOn, s.count >= 10 { return LogTime.noon(String(s.prefix(10))) }
        return LogTime.tirzStart
    }

    public struct Stall: Hashable, Sendable {
        public var ready: Bool
        public var stalled: Bool
        public var summary: String
        public var changed: [String]
    }

    /// stallCheck: is the last 3 weeks of daily smoothed weigh-ins roughly flat, and what changed.
    public static func stallCheck(_ d: Dashboard, now: Date) -> Stall {
        let smoothed = Analytics.smoothWeights(d).map { WeightPoint(at: $0.at, lb: $0.trend, trend: $0.trend) }
        let r = Analytics.stallCheck(smoothed, now: now)
        if r.weighIns40 < 6 {
            let n = 6 - r.weighIns40
            return Stall(ready: false, stalled: false, summary: "Needs \(n) more weigh-in\(s(n)) in this window for a stall check.", changed: [])
        }
        guard r.ready, let from = r.fromDay, let to = r.toDay, let change = r.change, let weekly = r.weekly else {
            let n = 4 - r.weighIns21
            return Stall(ready: false, stalled: false, summary: "Needs \(n) more weigh-in\(s(n)) in the last 3 weeks.", changed: [])
        }
        let summary = r.stalled
            ? "Smoothed weight has been roughly flat for 3 weeks (\(num(r.fromLb, 1)) to \(num(r.toLb, 1)) lb)."
            : "No stall — weight moved \(num(change, 1)) lb over the last 3 weeks (\(num(weekly, 1)) lb/week)."
        return Stall(ready: true, stalled: r.stalled, summary: summary, changed: whatChanged(d, from: from, to: to))
    }

    static func whatChanged(_ d: Dashboard, from: String, to: String) -> [String] {
        var bits: [String] = []
        let doses = d.doses.filter { x in
            guard let t = x.takenDate else { return false }
            let k = LogTime.dayKey(t)
            return k >= from && k <= to
        }
        if !doses.isEmpty {
            let parts: [String] = doses.map { x in
                let amount = x.skipped == true ? "Skipped" : num(x.doseMg, 1) + " mg"
                let when = x.takenDate.map { LogTime.shortDate($0) } ?? ""
                return "\(amount) \(x.compound ?? "") on \(when)"
            }
            bits.append(parts.joined(separator: "; "))
        }
        let checkins = d.checkins.filter { $0.day >= from && $0.day <= to }
        let steps = checkins.compactMap { $0.steps }
        if let avg = Analytics.mean(steps) {
            bits.append("Average \(num(avg)) steps on \(steps.count) check-in days.")
        }
        let food = d.dailyTotals.filter { $0.date >= from && $0.date <= to && $0.calories != nil }
        if let avg = Analytics.mean(food.compactMap { $0.calories }) {
            bits.append("\(food.count) food day\(s(food.count)) logged, averaging \(num(avg)) calories.")
        }
        let feels = checkins.filter { !($0.doseFeel ?? "").isEmpty }
        if !feels.isEmpty { bits.append("Dose feel logged on \(feels.count) day\(s(feels.count)).") }
        return bits
    }

    public struct BodyComp: Hashable, Sendable {
        public var tiles: [Tile]
        public var lean: [Point]
        public var hasReadings: Bool
    }

    /// Body composition: BMI, body fat, lean mass and the share of loss that was lean.
    public static func bodyComp(_ d: Dashboard) -> BodyComp {
        var m: [(metric: String, at: Date, v: Double)] = []
        for r in d.measurements {
            if let at = r.measuredDate, let v = r.value { m.append((metric: r.metric ?? "", at: at, v: v)) }
        }
        let bf = m.filter { $0.metric == "body_fat_pct" }.sorted { $0.at < $1.at }
        let lean = m.filter { $0.metric == "lean_mass_lb" }.sorted { $0.at < $1.at }
        let parsed = Analytics.smoothWeights(d)
        var tiles: [Tile] = []
        if let cur = parsed.last, let h = d.profile?.heightIn, h > 0 {
            let bmi = 703 * cur.lb / (h * h)
            let feet = Int((h / 12).rounded(.down))
            let inches = Int(h.truncatingRemainder(dividingBy: 12).rounded())
            tiles.append(Tile("BMI", num(bmi, 1), "\(num(cur.lb, 1)) lb at \(feet)′\(inches)″"))
        }
        if let first = bf.first, let last = bf.last {
            let detail = bf.count > 1 ? "\(signed(last.v - first.v)) pts since \(LogTime.shortDate(first.at))" : LogTime.weekdayDate(first.at)
            tiles.append(Tile("Body fat", "\(num(last.v, 1))%", detail))
        }
        if let first = lean.first, let last = lean.last {
            let detail = lean.count > 1 ? "\(signed(last.v - first.v)) lb since \(LogTime.shortDate(first.at))" : LogTime.weekdayDate(first.at)
            tiles.append(Tile("Lean mass", "\(num(last.v, 1)) lb", detail))
        }
        if lean.count >= 2, let p0 = parsed.first, let l0 = lean.first, let l1 = lean.last {
            func nearest(_ t: Date) -> WeightPoint {
                parsed.reduce(p0) { best, w in abs(w.at.timeIntervalSince(t)) < abs(best.at.timeIntervalSince(t)) ? w : best }
            }
            let lost = nearest(l0.at).lb - nearest(l1.at).lb
            if lost > 2 {
                let share = max(0, min(1, (l0.v - l1.v) / lost))
                tiles.append(Tile("Loss that was lean", "\(Int((share * 100).rounded()))%", "lower is better"))
            }
        }
        return BodyComp(tiles: tiles, lean: lean.map { Point(at: $0.at, value: $0.v) }, hasReadings: !bf.isEmpty || !lean.isEmpty)
    }

    public struct Journey: Hashable, Sendable {
        public var current: WeightPoint
        public var startLb: Double
        public var goalLb: Double?
        public var changeStart: Double
        public var changeTirz: Double
    }

    public static func journey(_ d: Dashboard) -> Journey? {
        guard let j = Analytics.journey(d) else { return nil }
        return Journey(current: j.current, startLb: j.startLb, goalLb: j.goalLb,
                       changeStart: j.changeStart, changeTirz: j.current.lb - j.sinceTirz.lb)
    }

    /// Shared by the prescriber report and the Today card.
    public enum Verdict: Equatable, Sendable {
        case building, stalled, down, steady, up, working

        public var label: String {
            switch self {
            case .building: return "Building"
            case .stalled, .up: return "Worth watching"
            case .down, .working: return "Working"
            case .steady: return "Steady"
            }
        }
    }

    /// early, stalled, down 8 lb, flat, up — in that order.
    public static func verdict(_ d: Dashboard, now: Date) -> Verdict {
        guard let j = journey(d) else { return .building }
        let daysOn = now.timeIntervalSince(LogTime.tirzStart) / 86400
        if daysOn < 10 && j.changeStart > -2 { return .building }
        if stallCheck(d, now: now).stalled { return .stalled }
        if j.changeStart <= -8 { return .down }
        if abs(j.changeStart) < 2 { return .steady }
        if j.changeStart > 2 { return .up }
        return .working
    }

    public static func verdictLabel(_ d: Dashboard, now: Date) -> String {
        verdict(d, now: now).label
    }
}

// MARK: - Overlays under the weight chart

extension Analytics.Trends {
    /// Food thoughts a day, zero-filled from the first one through today.
    public static func thoughtsByDay(_ d: Dashboard, now: Date) -> [String: Double] {
        var out: [String: Double] = [:]
        var first: String?
        for t in d.foodThoughts {
            guard let at = t.thoughtDate else { continue }
            let k = LogTime.dayKey(at)
            out[k, default: 0] += 1
            if first == nil || k < first! { first = k }
        }
        if let first {
            for k in dayRange(first, LogTime.today(now)) where out[k] == nil { out[k] = 0 }
        }
        return out
    }

    public static func noiseByDay(_ d: Dashboard) -> [String: Double] {
        var out: [String: Double] = [:]
        for c in d.checkins { if let v = c.foodNoise { out[c.day] = v } }
        return out
    }

    /// overlayDaily: the daily values of a compare-with series.
    public static func overlayDaily(_ d: Dashboard, _ id: String, now: Date) -> [String: Double] {
        if id == "thoughts" { return thoughtsByDay(d, now: now) }
        if id == "noise" { return noiseByDay(d) }
        if id == "glp1" {
            guard let pts = Analytics.levelPoints(d, stepHours: 24, now: now) else { return [:] }
            var out: [String: Double] = [:]
            for s in pts.logged where s.t <= now && s.v > 0 {
                out[LogTime.dayKey(s.t)] = (s.v * 100).rounded() / 100
            }
            return out
        }
        var out: [String: Double] = [:]
        if id == "calories" {
            for r in d.dailyTotals { if let v = r.calories, v > 0 { out[r.date] = v } }
            return out
        }
        let field: KeyPath<DailyHealth, Double?>
        switch id {
        case "steps": field = \.steps
        case "sleep": field = \.sleepHours
        case "rhr": field = \.restingHr
        case "hrv": field = \.hrvMs
        default: return out
        }
        for r in d.dailyHealth { if let v = r[keyPath: field], v > 0 { out[r.day] = v } }
        return out
    }

    public struct OverlayPoint: Hashable, Sendable {
        public var at: Date
        public var value: Double
        public var key: String
        public var n: Int
        public var day: Double?
    }

    /// overlayPoints: a 7-day average per day, or weekly averages (Monday weeks, drawn mid-week).
    public static func overlayPoints(_ daily: [String: Double], weekly: Bool) -> [OverlayPoint] {
        let keys = daily.keys.sorted()
        if !weekly {
            return keys.map { k in
                var sum = 0.0
                var n = 0
                for i in 0..<7 { if let v = daily[LogTime.shift(k, -i)] { sum += v; n += 1 } }
                return OverlayPoint(at: LogTime.noon(k), value: sum / Double(max(1, n)), key: k, n: n, day: daily[k])
            }
        }
        var order: [String] = []
        var weeks: [String: (sum: Double, n: Int)] = [:]
        for k in keys {
            let m = LogTime.monday(k)
            if weeks[m] == nil { order.append(m); weeks[m] = (0, 0) }
            weeks[m]!.sum += daily[k] ?? 0
            weeks[m]!.n += 1
        }
        return order.map { m in
            let w = weeks[m]!
            return OverlayPoint(at: LogTime.noon(m).addingTimeInterval(3 * 86400), value: w.sum / Double(w.n), key: m, n: w.n, day: nil)
        }
    }
}

