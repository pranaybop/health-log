import Foundation

/// How many of a day's meals had enough protein to count. Muscle holds up better on a cut when
/// protein comes in 3 or 4 solid servings rather than one big dinner; about 0.4 g per kg of body
/// weight a meal is the usual mark. Meals are grouped the same way as "By meal" in the calorie
/// breakdown (breakfast, lunch, dinner, snacks), so two lunch items add up to one lunch.
public struct ProteinMeals: Hashable, Sendable {
    public struct Part: Hashable, Sendable, Identifiable {
        public var id: String
        public var label: String
        public var protein: Double
        public var hit: Bool
    }

    /// Grams a meal needs to count.
    public var perMeal: Double
    /// True when `perMeal` came from a logged weight (not the 30 g default).
    public var fromWeight: Bool
    public var parts: [Part]
    public var hits: Int { parts.filter(\.hit).count }

    /// Meals a day worth aiming for.
    public static let goal = 3
    static let gramsPerKg = 0.4
    static let lbPerKg = 2.20462

    /// 0.4 g per kg, rounded, kept between 20 and 50 g. 30 g without a weight.
    public static func perMeal(weightLb: Double?) -> Double {
        guard let lb = weightLb, lb > 0 else { return 30 }
        return min(50, max(20, (lb / lbPerKg * gramsPerKg).rounded()))
    }

    /// nil when no meal that day has protein logged.
    public static func make(meals: [Meal], weightLb: Double?) -> ProteinMeals? {
        guard meals.contains(where: { ($0.proteinG ?? 0) > 0 }) else { return nil }
        let target = perMeal(weightLb: weightLb)
        var bySlot: [String: Double] = [:]
        for m in meals {
            bySlot[CalorieBreakdown.slot(m), default: 0] += m.proteinG ?? 0
        }
        let order = CalorieBreakdown.order
        let slots = bySlot.keys.sorted {
            let a = order.firstIndex(of: $0) ?? order.count, b = order.firstIndex(of: $1) ?? order.count
            return a == b ? $0 < $1 : a < b
        }
        let parts = slots.map { s in
            Part(id: s, label: CalorieBreakdown.label(s), protein: bySlot[s] ?? 0, hit: (bySlot[s] ?? 0) >= target)
        }
        return ProteinMeals(perMeal: target, fromWeight: (weightLb ?? 0) > 0, parts: parts)
    }
}
