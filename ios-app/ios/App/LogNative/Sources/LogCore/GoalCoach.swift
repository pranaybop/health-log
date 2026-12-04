import Foundation

/// The goal-side helpers for Today: holding at goal, the weekly calorie check-in, a protein
/// target, this week's habits, and the look back after a GLP-1 switch. All read the dashboard
/// only; nothing here writes.
public enum GoalCoach {

    // MARK: Holding at goal

    public struct Maintenance: Hashable, Sendable {
        public var goalLb: Double
        public var trendLb: Double
        /// Stay within goal ± band.
        public var band: Double
        /// trend − goal (positive = above goal).
        public var offset: Double
        public var inBand: Bool { abs(offset) <= band }
    }

    public static let maintenanceBand = 3.0

    /// Shown once the smoothed trend has reached the goal at least once since the journey began
    /// (the first GLP-1 shot), for losing goals only. Older Apple Health weigh-ins don't count.
    public static func maintenance(_ d: Dashboard, points: [WeightPoint]) -> Maintenance? {
        let firstShot = d.doses.filter { $0.skipped != true && Dose.isGLP1($0.compound) }.compactMap(\.takenDate).min()
        let journey = firstShot.map { s in points.filter { $0.at >= s } } ?? points
        guard let goal = d.profile?.goalWeightLb, let start = d.profile?.startWeightLb ?? journey.first?.lb,
              goal < start, let last = points.last, let low = journey.map(\.trend).min(), low <= goal else { return nil }
        return Maintenance(goalLb: goal, trendLb: last.trend, band: maintenanceBand, offset: last.trend - goal)
    }

    // MARK: Protein

    /// 1.4 g per kg of goal weight (the middle of the 1.2-1.6 g/kg often given for keeping
    /// muscle while losing weight), rounded to 5 g.
    public static let proteinPerKg = 1.4

    public static func proteinTarget(goalLb: Double) -> Double {
        ((goalLb / 2.20462 * proteinPerKg) / 5).rounded() * 5
    }

    // MARK: Weekly calorie check-in

    public struct WeeklyCheckin: Hashable, Sendable {
        /// Monday of the week reviewed (the last full week).
        public var week: String
        public var intake: Double?
        public var loggedDays: Int
        /// Smoothed trend change over that week (lb, negative = down).
        public var scaleWeekly: Double?
        /// What the logged intake works out to against maintenance (lb a week).
        public var foodWeekly: Double?
        public var maintenance: Double
        /// The new suggested target, moved at most `maxStep` from the current target.
        public var target: Double
        public var currentTarget: Double?
        /// Scale and food disagree by `disagreeLb` a week or more.
        public var disagree: Bool
    }

    public static let maxStep = 150.0
    public static let disagreeLb = 0.75

    public static func weeklyCheckin(_ d: Dashboard, points: [WeightPoint], currentTarget: Double?, now: Date) -> WeeklyCheckin? {
        guard let last = points.last, let plan = CaloriePlan.make(d, currentLb: last.lb, now: now) else { return nil }
        let thisMonday = LogTime.monday(LogTime.today(now))
        let week = LogTime.shift(thisMonday, -7)
        let days = d.dailyTotals.filter { $0.date >= week && $0.date < thisMonday && ($0.calories ?? 0) >= 800 }
        let intake = days.count >= CaloriePlan.minDays ? Analytics.mean(days.compactMap(\.calories)) : nil
        let from = LogTime.noon(week).addingTimeInterval(-12 * 3600)
        let to = LogTime.noon(thisMonday).addingTimeInterval(-12 * 3600)
        var scale: Double?
        if let a = Analytics.trend(at: from, in: points), let b = Analytics.trend(at: to, in: points),
           points.contains(where: { $0.at >= from && $0.at < to }) {
            scale = b - a
        }
        let food = intake.map { ($0 - plan.maintenance) * 7 / Analytics.Trends.kcalPerLb }
        var target = plan.suggested
        if let cur = currentTarget { target = min(cur + maxStep, max(cur - maxStep, target)) }
        var disagree = false
        if let s = scale, let f = food { disagree = abs(s - f) >= disagreeLb }
        return WeeklyCheckin(week: week, intake: intake, loggedDays: days.count, scaleWeekly: scale, foodWeekly: food,
                             maintenance: plan.maintenance, target: target, currentTarget: currentTarget, disagree: disagree)
    }

    // MARK: This week's habits

    public struct Habits: Hashable, Sendable {
        public var strength: Int
        public static let strengthGoal = 3
        public var waterOz: Double?
        public var fiberG: Double?
        public static let fiberGoal = 30.0
    }

    public static func isStrength(_ w: Workout) -> Bool {
        let a = (w.activity ?? "").lowercased()
        return a.contains("strength") || a.contains("core training") || a.contains("functional")
    }

    public static func habits(_ d: Dashboard, now: Date) -> Habits {
        let today = LogTime.today(now)
        let monday = LogTime.monday(today)
        let strength = d.workouts.filter { w in
            guard isStrength(w), let at = w.startedDate else { return false }
            let k = LogTime.dayKey(at)
            return k >= monday && k <= today
        }.count
        let water = Analytics.metric(d, "water_oz").first { $0.key == today }?.value
        let fiber = Analytics.totals(on: today, d)?.fiberG
        return Habits(strength: strength, waterOz: water, fiberG: fiber)
    }

    // MARK: After a switch

    public struct SwitchReview: Hashable, Sendable {
        public var name: String
        public var switchedOn: Date
        public var daysSince: Int
        public var noiseBefore: Double?
        public var noiseAfter: Double?
        /// Side effects logged per week.
        public var effectsBefore: Double
        public var effectsAfter: Double
        /// Trend change per week.
        public var paceBefore: Double?
        public var paceAfter: Double?
    }

    /// From 14 to 56 days after the switch: the weeks since against the same span before (up to 4 weeks).
    public static func switchReview(_ d: Dashboard, points: [WeightPoint], now: Date) -> SwitchReview? {
        guard let at = Analytics.retaSwitchAt(d) else { return nil }
        let since = now.timeIntervalSince(at) / 86400
        guard since >= 14, since <= 56 else { return nil }
        let span = min(28, since)
        let before = at.addingTimeInterval(-span * 86400)
        let key = { (t: Date) in LogTime.dayKey(t) }
        func noise(_ a: Date, _ b: Date) -> Double? {
            Analytics.mean(d.checkins.filter { $0.day >= key(a) && $0.day < key(b) }.compactMap(\.foodNoise))
        }
        func effects(_ a: Date, _ b: Date) -> Double {
            Double(d.sideEffects.filter { ($0.recordedOn ?? "") >= key(a) && ($0.recordedOn ?? "") < key(b) }.count) / (span / 7)
        }
        func pace(_ a: Date, _ b: Date) -> Double? {
            guard let x = Analytics.trend(at: a, in: points), let y = Analytics.trend(at: b, in: points),
                  points.contains(where: { $0.at >= a && $0.at <= b }) else { return nil }
            return (y - x) / (b.timeIntervalSince(a) / 86400 / 7)
        }
        let end = at.addingTimeInterval(span * 86400)
        return SwitchReview(name: LogTime.switchName, switchedOn: at, daysSince: Int(since),
                            noiseBefore: noise(before, at), noiseAfter: noise(at, end),
                            effectsBefore: effects(before, at), effectsAfter: effects(at, end),
                            paceBefore: pace(before, at), paceAfter: pace(at, min(end, now)))
    }
}
