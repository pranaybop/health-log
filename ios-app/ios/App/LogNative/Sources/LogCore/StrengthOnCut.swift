import Foundation

/// Is strength holding while weight comes down? Compares each main lift's best estimated
/// one-rep max over the last 2 weeks with the 3 weeks before. Strength that holds on a cut
/// is the simplest sign muscle is being kept; a steady slide is the cue to look at protein
/// and training, not a reason to panic over one bad session.
public struct StrengthOnCut: Hashable, Sendable {
    public enum Verdict: String, Hashable, Sendable { case climbing, holding, slipping }

    public struct LiftChange: Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String
        /// Best estimated one-rep max, lb.
        public var before: Double
        public var recent: Double
        /// recent / before - 1.
        public var change: Double { before > 0 ? recent / before - 1 : 0 }
    }

    /// Up to 3 lifts, the ones trained most often.
    public var lifts: [LiftChange]
    /// Trend weight change over the same 5 weeks (fraction), when there are weigh-ins.
    public var weightChange: Double?

    public var change: Double { lifts.isEmpty ? 0 : lifts.map(\.change).reduce(0, +) / Double(lifts.count) }
    public var verdict: Verdict {
        if change <= Self.slipping { return .slipping }
        if change >= Self.climbing { return .climbing }
        return .holding
    }

    static let slipping = -0.03
    static let climbing = 0.02
    static let recentDays = 14
    static let windowDays = 35
    static let maxLifts = 3

    /// Epley: weight x (1 + reps / 30), for 1 to 12 reps (higher reps estimate poorly).
    public static func oneRepMax(weightLb: Double, reps: Int) -> Double? {
        guard weightLb > 0, weightLb.isFinite, (1...12).contains(reps) else { return nil }
        return reps == 1 ? weightLb : weightLb * (1 + Double(reps) / 30)
    }

    /// nil without at least one lift trained in both windows.
    public static func make(_ workouts: [HevyWorkout], weights: [WeightPoint], now: Date = Date()) -> StrengthOnCut? {
        let day: TimeInterval = 86_400
        let from = now.addingTimeInterval(-Double(windowDays) * day)
        let split = now.addingTimeInterval(-Double(recentDays) * day)

        var title: [String: String] = [:]
        var sessions: [String: Int] = [:]
        var before: [String: Double] = [:]
        var recent: [String: Double] = [:]
        for workout in workouts {
            guard let start = workout.start, start >= from, start <= now else { continue }
            var best: [String: Double] = [:]
            for exercise in workout.exercises {
                for set in exercise.sets where set.type != "warmup" {
                    guard let kg = set.weightKg, let reps = set.reps,
                          let e1rm = oneRepMax(weightLb: kg * 2.2046226218, reps: reps) else { continue }
                    best[exercise.exerciseTemplateId] = max(best[exercise.exerciseTemplateId] ?? 0, e1rm)
                    title[exercise.exerciseTemplateId] = title[exercise.exerciseTemplateId] ?? exercise.title
                }
            }
            for (id, value) in best {
                sessions[id, default: 0] += 1
                if start >= split {
                    recent[id] = max(recent[id] ?? 0, value)
                } else {
                    before[id] = max(before[id] ?? 0, value)
                }
            }
        }

        let both = sessions.keys.filter { recent[$0] != nil && before[$0] != nil }
        let top = both.sorted {
            let a = sessions[$0] ?? 0, b = sessions[$1] ?? 0
            if a != b { return a > b }
            let ta = title[$0] ?? $0, tb = title[$1] ?? $1
            return ta == tb ? $0 < $1 : ta.localizedStandardCompare(tb) == .orderedAscending
        }.prefix(maxLifts)
        guard !top.isEmpty else { return nil }
        let lifts = top.map { id in
            LiftChange(id: id, title: title[id] ?? id, before: before[id] ?? 0, recent: recent[id] ?? 0)
        }
        return StrengthOnCut(lifts: lifts, weightChange: weightChange(weights, from: from, now: now))
    }

    /// Trend weight now vs at the start of the window (the weigh-in in the week before it, or the
    /// first one inside it if that's at least 3 weeks back).
    static func weightChange(_ points: [WeightPoint], from: Date, now: Date) -> Double? {
        let upToNow = points.filter { $0.at <= now }.sorted { $0.at < $1.at }
        guard let last = upToNow.last, now.timeIntervalSince(last.at) <= 7 * 86_400 else { return nil }
        let start = upToNow.last { $0.at <= from && from.timeIntervalSince($0.at) <= 7 * 86_400 }
            ?? upToNow.first { $0.at > from && now.timeIntervalSince($0.at) >= 21 * 86_400 }
        guard let start, start.trend > 0, start.at < last.at else { return nil }
        return last.trend / start.trend - 1
    }
}
