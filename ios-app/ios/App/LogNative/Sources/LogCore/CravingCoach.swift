import Foundation

/// What a strong pull or craving likely comes from right now, read from the log, and one small
/// thing to try, always ending with a glass of water. The phone shows it as a notification when one is logged (CravingNudge).
public enum CravingCoach {

    public struct Tip: Hashable, Sendable {
        public var title: String
        public var body: String
        /// The reasons found, most likely first (for tests and the in-app text).
        public var reasons: [String]
        /// True when the log says you're genuinely short on food today: the nudge is to eat, not wait.
        public var eatInstead: Bool
    }

    /// Only strong pulls (2) and cravings (3) get a tip; a passing thought (1) doesn't.
    public static func tip(_ d: Dashboard?, strength: Int, now: Date = Date()) -> Tip? {
        guard strength >= 2 else { return nil }
        let kind = strength >= 3 ? "Craving" : "Strong pull"
        let title = "\(kind) at \(LogTime.time(now))"
        guard let d else {
            return Tip(title: title, body: "Drink a glass of water and wait 10 minutes. Cravings usually pass in 10 to 20.",
                       reasons: [], eatInstead: false)
        }
        let today = LogTime.today(now)
        var reasons: [String] = []
        var eat = false

        // Food so far today.
        let totals = Analytics.totals(on: today, d)
        let cal = totals?.calories ?? 0
        let targets = Analytics.targets(d)
        let hour = LogTime.hour(now)
        let calTarget = targets.calories ?? 2000
        // Only when something is logged today: an empty log is more likely unlogged than unfed.
        if totals != nil, hour >= 13, cal < calTarget * (hour >= 18 ? 0.6 : 0.35) {
            reasons.append("You've had \(Fmt0.num(cal)) kcal today, so this may be real hunger.")
            eat = true
        }
        let lastMeal = d.meals.compactMap { LogTime.parse($0.eatenAt) }.filter { $0 <= now }.max()
        // A meal 5 to 20 hours ago; older than that, the log is probably just behind.
        if let lastMeal, (5 * 3600...20 * 3600).contains(now.timeIntervalSince(lastMeal)) {
            reasons.append("It's been \(Int(now.timeIntervalSince(lastMeal) / 3600)) hours since you last ate.")
            eat = true
        }
        if let p = targets.protein, let got = totals?.proteinG, hour >= 15, got < p * 0.4 {
            reasons.append("Protein is at \(Fmt0.num(got)) g of \(Fmt0.num(p)) g, and protein keeps you full.")
        }

        // The drug wearing off.
        let level = Analytics.Trends.LevelModel(d)
        if let share = level.share(at: now), share < 0.45,
           let last = d.doses.filter(\.counts).compactMap(\.takenDate).filter({ $0 <= now }).max() {
            let day = Int(now.timeIntervalSince(last) / 86400) + 1
            reasons.append("Your drug level is about \(Int((share * 100).rounded()))% of peak on day \(day) after your shot, when appetite tends to come back.")
        }

        // Short sleep.
        let night = Analytics.nightKey(d, view: today, now: now)
        if let h = Analytics.sleepHours(d, on: night), h < 6 {
            reasons.append("You slept \(Fmt0.num1(h)) hours, and short sleep raises hunger.")
        }

        // Water, when Apple Health has it.
        if hour >= 12, let oz = Analytics.metric(d, "water_oz").first(where: { $0.key == today })?.value, oz < 32 {
            reasons.append("You've had \(Fmt0.num(oz)) oz of water today.")
        }

        // Up to two reasons, each its own sentence, then what to do.
        let lead = reasons.isEmpty
            ? "Nothing in your log points to real hunger, so this is probably a passing urge. "
            : reasons.prefix(2).joined(separator: " ") + " "
        // Every tip ends with water, whatever else it suggests.
        let nudge = eat
            ? "Have a protein-forward snack or meal rather than grazing, and drink a glass of water with it."
            : "Drink a glass of water, wait 10 minutes, and see if it passes."
        return Tip(title: title, body: lead + nudge, reasons: reasons, eatInstead: eat)
    }
}

/// Plain number text without pulling in the UI formatters.
enum Fmt0 {
    static func num(_ v: Double) -> String { String(Int(v.rounded())) }
    static func num1(_ v: Double) -> String { String(format: "%.1f", v) }
}
