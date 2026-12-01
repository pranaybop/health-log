import Foundation

/// Food against maintenance: where recent eating takes you, and a daily calorie target that
/// reaches the goal weight at a steady pace.
public struct CaloriePlan: Hashable, Sendable {
    /// Estimated maintenance (Trends.maintenance: food logs with the weight trend, else Apple Watch burn).
    public var maintenance: Double
    /// Average calories on the logged full days of the last `recentDays`, and how many days that was.
    public var intake: Double?
    public var intakeDays: Int
    /// lb a week that intake works out to against maintenance (negative = losing).
    public var intakeWeekly: Double?
    /// When the goal weight lands if you keep eating like that.
    public var intakeETA: Date?
    /// The suggested daily calories, the lb a week they work out to, and when the goal lands.
    public var suggested: Double
    public var suggestedWeekly: Double
    public var suggestedETA: Date?
    public var goalLb: Double
    public var atGoal: Bool

    public static let recentDays = 7
    public static let minDays = 4
    /// Analytics.lossRate calls over 1% of body weight a week fast, so the suggestion aims for
    /// 0.75%, at most 2 lb a week, and never below `floorKcal`.
    public static let pacePct = 0.0075
    public static let maxWeekly = 2.0
    public static let floorKcal = 1500.0

    public static func make(_ d: Dashboard, currentLb: Double, now: Date) -> CaloriePlan? {
        guard let goal = d.profile?.goalWeightLb,
              let maint = Analytics.Trends.maintenance(d, now: now).best, maint > 0 else { return nil }
        let perLb = Analytics.Trends.kcalPerLb
        let today = LogTime.today(now)
        let from = LogTime.shift(today, -recentDays)
        let days = d.dailyTotals.filter { $0.date >= from && $0.date < today && ($0.calories ?? 0) >= 800 }
        let intake = days.count >= minDays ? Analytics.mean(days.compactMap(\.calories)) : nil
        let toLose = currentLb - goal
        let atGoal = toLose <= 0

        func weekly(_ kcal: Double) -> Double { (kcal - maint) * 7 / perLb }
        func eta(_ w: Double) -> Date? {
            guard !atGoal, w < -0.1 else { return nil }
            return now.addingTimeInterval(toLose / -w * 7 * 86400)
        }

        let aim = atGoal ? 0 : -min(maxWeekly, currentLb * pacePct)
        let suggested = max(floorKcal, ((maint + aim * perLb / 7) / 50).rounded() * 50)
        let intakeWeekly = intake.map(weekly)
        return CaloriePlan(maintenance: maint, intake: intake, intakeDays: days.count,
                           intakeWeekly: intakeWeekly, intakeETA: intakeWeekly.flatMap(eta),
                           suggested: suggested, suggestedWeekly: weekly(suggested), suggestedETA: eta(weekly(suggested)),
                           goalLb: goal, atGoal: atGoal)
    }
}
