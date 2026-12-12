// Ported from openNutrition by Duarte Santos (https://github.com/DuarteSantos8/openNutrition):
// proteinFeedings in src/lib/training.ts and the ProteinMeals card in src/app/(app)/page.tsx.
// openNutrition, Copyright (C) 2026 Duarte Santos, is licensed under the GNU AGPL v3.0 or later.
// This file is a work based on it and is under the same licence.

import Foundation

/// Protein meals: how many meals brought at least 0.4 g per kg (at least 20 g), out of four. Spreading
/// protein beats one big dinner for people who train (Schoenfeld & Aragon 2018). A nudge, not a rule.
/// Meals are grouped the same way as "By meal" in the calorie breakdown (breakfast, lunch, dinner,
/// snacks), so two lunch items add up to one lunch.
public struct ProteinMeals: Hashable, Sendable {
    public struct Part: Hashable, Sendable, Identifiable {
        public var id: String
        public var label: String
        public var protein: Double
        public var hit: Bool
    }

    /// What `proteinFeedings` returns: grams a meal needs, meals that reached it, and meals to aim for.
    public struct Feedings: Hashable, Sendable {
        public var per: Double
        public var count: Int
        public var goal: Int
    }

    /// Grams a meal needs to count.
    public var perMeal: Double
    public var parts: [Part]
    /// Meals worth aiming for: one per meal slot, at most four.
    public var goal: Int
    /// A strength workout on that day.
    public var lifted: Bool
    public var hits: Int { parts.filter(\.hit).count }
    /// The count shown next to the dots, never past the goal.
    public var shown: Int { min(hits, goal) }

    /// The app's meal slots: breakfast, lunch, dinner, snacks.
    public static let slots = CalorieBreakdown.order.count
    static let lbPerKg = 2.20462

    /// openNutrition's proteinFeedings: 0.4 g per kg a meal (at least 20 g); without a weight, a
    /// quarter of the day's protein target (at least 20 g); without either, 25 g.
    public static func feedings(_ mealProtein: [Double], weightKg: Double?, proteinTarget: Double? = nil, slots: Int = 4) -> Feedings {
        let per: Double
        if let kg = weightKg, kg > 0 {
            per = max(20, (kg * 0.4).rounded())
        } else if let target = proteinTarget, target > 0 {
            per = max(20, (target / 4).rounded())
        } else {
            per = 25
        }
        return Feedings(per: per, count: mealProtein.filter { $0 >= per }.count, goal: max(1, min(4, slots)))
    }

    /// nil when there are no meals, when no meal has protein logged, or with neither a weight nor a
    /// protein target (openNutrition shows nothing then either).
    public static func make(meals: [Meal], weightLb: Double?, proteinTarget: Double?, lifted: Bool = false) -> ProteinMeals? {
        let kg = weightLb.flatMap { $0 > 0 ? $0 / lbPerKg : nil }
        let target = proteinTarget.flatMap { $0 > 0 ? $0 : nil }
        guard !meals.isEmpty, kg != nil || target != nil,
              meals.contains(where: { ($0.proteinG ?? 0) > 0 }) else { return nil }
        var bySlot: [String: Double] = [:]
        for m in meals {
            bySlot[CalorieBreakdown.slot(m), default: 0] += m.proteinG ?? 0
        }
        let order = CalorieBreakdown.order
        let keys = bySlot.keys.sorted {
            let a = order.firstIndex(of: $0) ?? order.count, b = order.firstIndex(of: $1) ?? order.count
            return a == b ? $0 < $1 : a < b
        }
        let f = feedings(keys.map { bySlot[$0] ?? 0 }, weightKg: kg, proteinTarget: target, slots: slots)
        let parts = keys.map { s in
            Part(id: s, label: CalorieBreakdown.label(s), protein: bySlot[s] ?? 0, hit: (bySlot[s] ?? 0) >= f.per)
        }
        return ProteinMeals(perMeal: f.per, parts: parts, goal: f.goal, lifted: lifted)
    }

    /// True when a strength workout started on `day` (a yyyy-MM-dd key).
    public static func lifted(_ workouts: [Workout], on day: String) -> Bool {
        workouts.contains { w in
            guard GoalCoach.isStrength(w), let at = w.startedDate else { return false }
            return LogTime.dayKey(at) == day
        }
    }
}
