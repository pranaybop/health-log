// Ported from openNutrition by Duarte Santos (https://github.com/DuarteSantos8/openNutrition):
// e1rm, liftTrends and strengthVerdict in src/lib/training.ts.
// openNutrition, Copyright (C) 2026 Duarte Santos, is licensed under the GNU AGPL v3.0 or later.
// This file is a work based on it and is under the same licence.

import Foundation

/// Strength next to the diet: each lift's best estimate in the last 14 days against the three weeks
/// before that. Only lifts trained in both windows count; the three trained most often come first.
/// Lifts are Hevy exercises, in lb; warmup sets are left out.
public struct StrengthOnCut: Hashable, Sendable {
    public enum Verdict: String, Hashable, Sendable { case climbing, holding, slipping }

    public struct LiftChange: Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String
        /// Best estimated one-rep max, lb, to 0.1.
        public var before: Double
        public var recent: Double
        /// Change in percent, one decimal.
        public var pct: Double
    }

    /// Up to 3 lifts, the ones trained most often.
    public var lifts: [LiftChange]
    /// Trend weight change over the same 5 weeks (fraction), when there are weigh-ins.
    public var weightChange: Double?

    /// The lifts' average change, percent.
    public var pct: Double { lifts.isEmpty ? 0 : lifts.map(\.pct).reduce(0, +) / Double(lifts.count) }
    public var verdict: Verdict { Self.verdict(lifts) ?? .holding }

    /// strengthVerdict: an average of 3% or more either way is a change; nil without lifts.
    public static func verdict(_ lifts: [LiftChange]) -> Verdict? {
        guard !lifts.isEmpty else { return nil }
        let avg = lifts.map(\.pct).reduce(0, +) / Double(lifts.count)
        if avg <= -3 { return .slipping }
        if avg >= 3 { return .climbing }
        return .holding
    }

    static let lbPerKg = 2.2046226218

    /// Epley, as openGym's default; refuses to guess above 12 reps (openGym's REP_CAP).
    public static func oneRepMax(weightLb: Double, reps: Int) -> Double? {
        guard weightLb > 0, weightLb.isFinite, reps >= 1, reps <= 12 else { return nil }
        return reps == 1 ? weightLb : weightLb * (1 + Double(reps) / 30)
    }

    /// One Hevy session as liftTrends sees it: its day and each exercise's best estimate.
    struct Session {
        var day: String
        var lifts: [(id: String, title: String, e1rm: Double)]
    }

    static func sessions(_ workouts: [HevyWorkout]) -> [Session] {
        workouts.compactMap { w in
            guard let start = w.start else { return nil }
            var order: [String] = []
            var best: [String: (title: String, e1rm: Double)] = [:]
            for exercise in w.exercises {
                for set in exercise.sets where set.type != "warmup" {
                    guard let kg = set.weightKg, let reps = set.reps,
                          let e = oneRepMax(weightLb: kg * lbPerKg, reps: reps) else { continue }
                    let id = exercise.exerciseTemplateId
                    if best[id] == nil { order.append(id) }
                    best[id] = (best[id]?.title ?? exercise.title, max(best[id]?.e1rm ?? 0, e))
                }
            }
            return Session(day: LogTime.dayKey(start), lifts: order.compactMap { id in best[id].map { (id, $0.title, $0.e1rm) } })
        }
    }

    /// liftTrends: the last 14 calendar days (today included) against the 21 before them.
    static func liftTrends(_ sessions: [Session], today: String) -> [LiftChange] {
        let nowFrom = LogTime.shift(today, -13)
        let beforeFrom = LogTime.shift(today, -34)
        var order: [String] = []
        var by: [String: (title: String, before: Double, now: Double, n: Int)] = [:]
        for s in sessions where s.day >= beforeFrom && s.day <= today {
            for l in s.lifts {
                var cur = by[l.id] ?? (l.title, 0, 0, 0)
                if by[l.id] == nil { order.append(l.id) }
                if s.day >= nowFrom { cur.now = max(cur.now, l.e1rm) } else { cur.before = max(cur.before, l.e1rm) }
                cur.n += 1
                by[l.id] = cur
            }
        }
        let both = order.enumerated().compactMap { i, id in
            by[id].flatMap { $0.before > 0 && $0.now > 0 ? (i: i, id: id, v: $0) : nil }
        }
        // A stable sort by how often each lift was trained, first seen first on a tie.
        let top = both.sorted { $0.v.n != $1.v.n ? $0.v.n > $1.v.n : $0.i < $1.i }.prefix(3)
        return top.map { t in
            LiftChange(id: t.id, title: t.v.title, before: jsRound(t.v.before * 10) / 10, recent: jsRound(t.v.now * 10) / 10,
                       pct: jsRound((t.v.now - t.v.before) / t.v.before * 1000) / 10)
        }
    }

    /// JavaScript's Math.round: halves go up, also below zero (-38.5 -> -38).
    static func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

    /// nil without at least one lift trained in both windows.
    public static func make(_ workouts: [HevyWorkout], weights: [WeightPoint], now: Date = Date()) -> StrengthOnCut? {
        let today = LogTime.today(now)
        let lifts = liftTrends(sessions(workouts), today: today)
        guard !lifts.isEmpty else { return nil }
        let from = LogTime.startOfDay(LogTime.shift(today, -34))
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
