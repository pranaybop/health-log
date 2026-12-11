import Foundation

/// MacroFactor-inspired weekly calorie banking, pinned protein floor, and adaptive TDEE
/// weekly check-in tailored for GLP-1 appetite waves (low Days 1-3, rebound Days 4-6).
public enum AdaptiveCoach {
    public struct WeeklyBank: Hashable, Sendable {
        public var weekStart: String
        public var dailyTarget: Double
        public var weeklyBudget: Double
        public var eatenWeek: Double
        public var remainingWeek: Double
        /// Positive = banked ahead of pace; negative = above pace (adherence-neutral).
        public var bankedKcal: Double
        public var loggedDays: Int
        public var daysLeft: Int
        /// Calm, adherence-neutral daily kcal across the remaining days of the week.
        public var rebalancedDaily: Double
        public var proteinFloor: Double?
        public var todayProtein: Double
        public var proteinDaysHit: Int
        public var doseDay: Int?
        public var cycleNote: String
    }

    public enum Confidence: String, Hashable, Sendable {
        case learning
        case estimated
        case locked

        public var label: String {
            switch self {
            case .learning: return "Learning"
            case .estimated: return "Estimated"
            case .locked: return "High confidence"
            }
        }
    }

    public struct WeeklyCheckIn: Hashable, Sendable {
        public var estimatedTDEE: Double
        public var sourceLabel: String
        public var confidence: Confidence
        public var currentTarget: Double?
        public var recommendedTarget: Double
        public var deltaFromCurrent: Double?
        public var expectedWeeklyLb: Double
        public var observedWeeklyLb: Double?
        public var goalETA: Date?
        public var explanation: String
    }

    /// Adherence-neutral weekly calorie bank + pinned protein floor for the Mon-Sun week containing `dayKey`.
    public static func weeklyBank(_ d: Dashboard, on dayKey: String, calorieTarget: Double?, proteinFloor: Double?, now: Date = Date()) -> WeeklyBank? {
        guard let target = calorieTarget, target > 0 else { return nil }
        let monday = LogTime.monday(dayKey)
        let totalsByDay = Dictionary(d.dailyTotals.map { ($0.date, $0) }, uniquingKeysWith: { _, b in b })

        var pastEaten = 0.0
        var pastDays = 0
        var loggedDays = 0
        var proteinDaysHit = 0

        for offset in 0..<7 {
            let k = LogTime.shift(monday, offset)
            guard k <= dayKey else { continue }
            if let row = totalsByDay[k], let kcal = row.calories, kcal > 0 {
                loggedDays += 1
                if let pf = proteinFloor, pf > 0, (row.proteinG ?? 0) >= pf * 0.90 {
                    proteinDaysHit += 1
                }
                if k < dayKey {
                    pastEaten += kcal
                    pastDays += 1
                }
            } else if k < dayKey {
                // Past unlogged day: treat neutrally as target so missing logs don't fake a huge bank.
                pastEaten += target
                pastDays += 1
            }
        }

        let todayRow = totalsByDay[dayKey]
        let todayKcal = todayRow?.calories ?? 0
        let todayProtein = todayRow?.proteinG ?? 0
        let eatenWeek = pastEaten + todayKcal
        let dayIndex = max(0, min(6, LogTime.dayDiff(dayKey, monday))) // 0 = Mon .. 6 = Sun
        let daysRemaining = max(1, 7 - dayIndex) // includes today (Mon=7 .. Sun=1)
        let remainingWeek = max(0, target * 7 - eatenWeek)
        let remainingFromPast = max(0, target * 7 - pastEaten)
        let floor = min(CaloriePlan.floorKcal, target)
        let rebalanced = max(floor, ((remainingFromPast / Double(daysRemaining)) / 10).rounded() * 10)
        // Banked kcal uses completed past days only so an early breakfast never inflates the bank.
        let banked = (Double(pastDays) * target) - pastEaten
        let denomDays = daysRemaining

        // GLP-1 cycle context (Days 0..6 since last non-skipped shot)
        let shots = d.doses.filter(\.counts).sorted { ($0.takenDate ?? .distantPast) < ($1.takenDate ?? .distantPast) }
        var doseDay: Int?
        var lastShotKey: String?
        if let lastShotDate = shots.last?.takenDate {
            let shotKey = LogTime.dayKey(lastShotDate)
            let diff = LogTime.dayDiff(dayKey, shotKey)
            if diff >= 0 && diff <= 14 {
                doseDay = diff
                lastShotKey = shotKey
            }
        }

        let cycleNote: String
        if let dd = doseDay {
            if dd <= 3 {
                let pfText = proteinFloor.map { "protect your \(Int($0.rounded())) g protein floor" } ?? "prioritize lean protein"
                let reboundSpan: String
                if let shotKey = lastShotKey {
                    let shortDay = { (offset: Int) -> String in
                        String(LogTime.weekday(LogTime.noon(LogTime.shift(shotKey, offset))).prefix(3))
                    }
                    reboundSpan = "\(shortDay(4))–\(shortDay(6))"
                } else {
                    reboundSpan = "later in the week"
                }
                cycleNote = "GLP-1 Day \(dd) peak — bank any low-appetite room for \(reboundSpan) and \(pfText)."
            } else {
                if banked >= 150 {
                    cycleNote = "GLP-1 Day \(dd) rebound — you banked +\(Analytics.Trends.num(banked, 0)) kcal earlier this week."
                } else {
                    cycleNote = "GLP-1 Day \(dd) rebound — aim for ~\(Analytics.Trends.num(rebalanced, 0)) kcal/day to stay calmly on pace."
                }
            }
        } else if banked >= 150 {
            cycleNote = "Banked +\(Analytics.Trends.num(banked, 0)) kcal this week — ~\(Analytics.Trends.num(rebalanced, 0)) kcal/day keeps you on pace."
        } else if banked <= -150 {
            cycleNote = "+\(Analytics.Trends.num(abs(banked), 0)) kcal over pace — ~\(Analytics.Trends.num(rebalanced, 0)) kcal/day over the next \(denomDays)d rebalances cleanly."
        } else {
            cycleNote = "Right on weekly pace — ~\(Analytics.Trends.num(rebalanced, 0)) kcal/day remaining."
        }

        return WeeklyBank(
            weekStart: monday,
            dailyTarget: target,
            weeklyBudget: target * 7,
            eatenWeek: eatenWeek,
            remainingWeek: remainingWeek,
            bankedKcal: banked,
            loggedDays: loggedDays,
            daysLeft: denomDays,
            rebalancedDaily: rebalanced,
            proteinFloor: proteinFloor,
            todayProtein: todayProtein,
            proteinDaysHit: proteinDaysHit,
            doseDay: doseDay,
            cycleNote: cycleNote
        )
    }

    /// MacroFactor-style adaptive TDEE weekly check-in with smooth ±150 kcal/week clamping.
    public static func weeklyCheckIn(_ d: Dashboard, currentTarget: Double?, now: Date = Date()) -> WeeklyCheckIn? {
        let sm = Analytics.smoothWeights(d)
        guard let last = sm.last else { return nil }
        let maint = Analytics.Trends.maintenance(d, now: now)
        guard let tdee = maint.best, tdee > 0 else { return nil }
        guard let plan = CaloriePlan.make(d, currentLb: last.trend, now: now) else { return nil }

        let today = LogTime.today(now)
        let from28 = LogTime.shift(today, -28)
        let logged28 = d.dailyTotals.filter { $0.date >= from28 && $0.date < today && ($0.calories ?? 0) >= 800 }.count

        let confidence: Confidence
        if maint.fromLogs != nil && logged28 >= 14 {
            confidence = .locked
        } else if maint.fromLogs != nil || logged28 >= 7 || maint.watch != nil {
            confidence = .estimated
        } else {
            confidence = .learning
        }

        let sourceLabel = maint.fromLogs != nil
            ? "Food logs + trend weight (\(logged28)d logged)"
            : "Apple Watch burn (logs still building: \(logged28)/14d)"

        // Clamp weekly adjustment smoothly to ±150 kcal from current target (if one is set)
        let recommended: Double
        let delta: Double?
        if let cur = currentTarget, cur > 0 {
            let rawDelta = plan.suggested - cur
            let clamped = max(-150, min(150, (rawDelta / 25).rounded() * 25))
            recommended = max(CaloriePlan.floorKcal, cur + clamped)
            delta = recommended - cur
        } else {
            recommended = plan.suggested
            delta = nil
        }

        let observedWeekly = Analytics.Trends.recentPace(sm, days: 28)?.weekly
        let roundedTDEE = (tdee / 10).rounded() * 10

        let explanation: String
        if let dlt = delta, abs(dlt) >= 25 {
            let dir = Analytics.Trends.signed(dlt, 0)
            explanation = "Estimated burn is ~\(Analytics.Trends.num(roundedTDEE, 0)) kcal/day. A \(dir) kcal/day check-in nudge keeps you near \(String(format: "%.1f", abs(plan.suggestedWeekly))) lb/wk."
        } else {
            explanation = "Estimated burn is ~\(Analytics.Trends.num(roundedTDEE, 0)) kcal/day. Your current target already matches your pace — no change needed."
        }

        return WeeklyCheckIn(
            estimatedTDEE: roundedTDEE,
            sourceLabel: sourceLabel,
            confidence: confidence,
            currentTarget: currentTarget,
            recommendedTarget: recommended,
            deltaFromCurrent: delta,
            expectedWeeklyLb: plan.suggestedWeekly,
            observedWeeklyLb: observedWeekly,
            goalETA: plan.suggestedETA,
            explanation: explanation
        )
    }
}
