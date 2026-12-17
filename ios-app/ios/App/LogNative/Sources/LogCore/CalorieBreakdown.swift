import Foundation

/// Where a day's calories came from: protein, carbs and fat by energy (4 / 4 / 9 kcal a gram),
/// anything logged without macros, and each meal's share. Also protein density (grams per
/// 100 kcal), the number that matters most when eating less on a GLP-1.
public struct CalorieBreakdown: Hashable, Sendable {
    public struct Macro: Hashable, Sendable, Identifiable {
        public var id: String
        public var label: String
        /// Grams eaten (nil for "Not broken down").
        public var grams: Double?
        public var kcal: Double
        /// Share of the day's calories, 0...1.
        public var share: Double
    }

    public struct MealPart: Hashable, Sendable, Identifiable {
        public var id: String
        public var label: String
        public var kcal: Double
        public var share: Double
        public var protein: Double
        public var count: Int
    }

    /// Calories logged (or what the macros add up to, if that's more).
    public var calories: Double
    public var macros: [Macro]
    public var meals: [MealPart]
    public var fiber: Double?
    /// Grams of protein per 100 kcal.
    public var proteinPer100: Double?
    /// Days averaged (1 for a single day).
    public var days: Int

    static let order = ["breakfast", "lunch", "dinner", "snack"]

    /// "breakfast" / "Lunch" / "snacks" -> a slot; no type -> by the hour it was eaten.
    public static func slot(_ meal: Meal) -> String {
        let t = (meal.mealType ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if t.hasPrefix("breakfast") { return "breakfast" }
        if t.hasPrefix("lunch") { return "lunch" }
        if t.hasPrefix("dinner") || t.hasPrefix("supper") { return "dinner" }
        if t.hasPrefix("snack") || t == "dessert" || t == "drink" { return "snack" }
        if !t.isEmpty { return t }
        guard let at = meal.eatenDate else { return "snack" }
        let h = LogTime.calendar.component(.hour, from: at)
        switch h {
        case 4..<11: return "breakfast"
        case 11..<15: return "lunch"
        case 17..<22: return "dinner"
        default: return "snack"
        }
    }

    static func label(_ slot: String) -> String {
        switch slot {
        case "breakfast": return "Breakfast"
        case "lunch": return "Lunch"
        case "dinner": return "Dinner"
        case "snack": return "Snacks"
        default: return slot.prefix(1).uppercased() + slot.dropFirst()
        }
    }

    public struct MealGroup: Identifiable, Sendable {
        public let id: String
        public let label: String
        public let foods: [Meal]

        /// A missing entry is different from an explicit zero.
        public func subtotal(_ field: KeyPath<Meal, Double?>) -> (value: Double?, partial: Bool) {
            let known = foods.compactMap { $0[keyPath: field] }
            return (known.isEmpty ? nil : known.reduce(0, +), !known.isEmpty && known.count < foods.count)
        }
    }

    public static func mealGroups(_ meals: [Meal]) -> [MealGroup] {
        let groups = Dictionary(grouping: meals, by: slot)
        return groups.map { MealGroup(id: $0.key, label: label($0.key), foods: $0.value) }.sorted { a, b in
            let ia = order.firstIndex(of: a.id) ?? order.count
            let ib = order.firstIndex(of: b.id) ?? order.count
            return ia == ib ? a.id < b.id : ia < ib
        }
    }

    /// Compare the portions actually eaten. Keep ties in diary order and unknowns last.
    public static func mostProtein(_ meals: [Meal]) -> [Meal] {
        meals.sorted { ($0.proteinG ?? -.infinity) > ($1.proteinG ?? -.infinity) }
    }

    /// One day: macros from the day's totals (or the meals, if there are no totals).
    public static func make(meals: [Meal], totals: DailyTotal?) -> CalorieBreakdown? {
        func sum(_ k: KeyPath<Meal, Double?>) -> Double? {
            let v = meals.compactMap { $0[keyPath: k] }
            return v.isEmpty ? nil : v.reduce(0, +)
        }
        let kcal = totals?.calories ?? sum(\.calories)
        let protein = totals?.proteinG ?? sum(\.proteinG)
        let carbs = totals?.carbsG ?? sum(\.carbsG)
        let fat = totals?.fatG ?? sum(\.fatG)
        let fiber = FiberIntake(items: meals.map(\.fiberG), totals: totals).grams
        return build(kcal: kcal, protein: protein, carbs: carbs, fat: fat, fiber: fiber, meals: meals, days: 1)
    }

    /// The average logged day over the last `days` days (days with nothing logged don't count).
    public static func average(_ d: Dashboard, days: Int = 30, now: Date = Date()) -> CalorieBreakdown? {
        let today = LogTime.foodDayKey(now)
        let from = LogTime.shift(today, -(days - 1))
        let totals = d.dailyTotals.filter { $0.date >= from && $0.date <= today && ($0.calories ?? 0) > 0 }
        guard !totals.isEmpty else { return nil }
        let keys = Set(totals.map(\.date))
        let meals = d.meals.filter { m in m.eatenDate.map { keys.contains(LogTime.foodDayKey($0)) } ?? false }
        let n = Double(totals.count)
        func avg(_ k: KeyPath<DailyTotal, Double?>) -> Double? {
            let v = totals.compactMap { $0[keyPath: k] }
            return v.isEmpty ? nil : v.reduce(0, +) / n
        }
        let rows = Dictionary(totals.map { ($0.date, $0) }, uniquingKeysWith: { _, last in last })
        let fiber = FiberIntake.byDay(meals: meals, totals: rows, keys: keys)
        return build(kcal: avg(\.calories), protein: avg(\.proteinG), carbs: avg(\.carbsG), fat: avg(\.fatG),
                     fiber: Analytics.mean(fiber.values.compactMap(\.completeGrams)), meals: meals, days: totals.count)
    }

    static func build(kcal: Double?, protein: Double?, carbs: Double?, fat: Double?, fiber: Double?,
                      meals: [Meal], days: Int) -> CalorieBreakdown? {
        let p = (protein ?? 0) * 4, c = (carbs ?? 0) * 4, f = (fat ?? 0) * 9
        let fromMacros = p + c + f
        let logged = kcal ?? 0
        let total = max(logged, fromMacros)
        guard total > 0 else { return nil }
        var macros = [
            Macro(id: "protein", label: "Protein", grams: protein, kcal: p, share: p / total),
            Macro(id: "carbs", label: "Carbs", grams: carbs, kcal: c, share: c / total),
            Macro(id: "fat", label: "Fat", grams: fat, kcal: f, share: f / total),
        ]
        // Calories logged without macros (a quick "300 kcal" entry, or estimates that don't add up).
        let rest = logged - fromMacros
        if rest > max(25, logged * 0.05) {
            macros.append(Macro(id: "other", label: "Not broken down", grams: nil, kcal: rest, share: rest / total))
        }

        let mealTotal = meals.reduce(0) { $0 + ($1.calories ?? 0) }
        let dayCount = Double(max(1, days))
        let parts = mealGroups(meals).map { group in
            let kcal = group.subtotal(\.calories).value ?? 0
            let protein = group.subtotal(\.proteinG).value ?? 0
            return MealPart(id: group.id, label: group.label, kcal: kcal / dayCount,
                            share: mealTotal > 0 ? kcal / mealTotal : 0,
                            protein: protein / dayCount, count: group.foods.count)
        }
        let density = (protein != nil && total > 0) ? (protein ?? 0) / total * 100 : nil
        return CalorieBreakdown(calories: total, macros: macros, meals: parts, fiber: fiber, proteinPer100: density, days: days)
    }

    /// Protein per 100 kcal the targets ask for (protein target ÷ calorie target × 100).
    public static func targetDensity(protein: Double?, calories: Double?) -> Double? {
        guard let protein, let calories, calories > 0 else { return nil }
        return protein / calories * 100
    }
}

public extension Meal {
    /// Grams of protein per 100 kcal, independent of the portion size.
    var proteinPer100: Double? {
        guard let proteinG, proteinG >= 0, let calories, calories > 0 else { return nil }
        let density = proteinG / calories * 100
        return density.isFinite ? density : nil
    }
}
