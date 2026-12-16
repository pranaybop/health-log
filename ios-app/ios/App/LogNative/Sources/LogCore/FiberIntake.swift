import Foundation

/// The SQL daily view coalesces an entirely missing nutrient to zero.
/// Item coverage lets us distinguish that case from a recorded 0 g.
public struct FiberIntake: Hashable, Sendable {
    public let grams: Double?
    public let isPartial: Bool
    public var completeGrams: Double? { isPartial ? nil : grams }

    public init(items: [Double?], totals: DailyTotal? = nil) {
        let sum = totals?.fiberG.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        // Health supplies its own optional total and may replace a smaller Log day.
        // A positive legacy total is usable even when no item detail was synced.
        if totals?.fromHealth == true || items.isEmpty {
            grams = totals?.fromHealth == true ? sum : sum.flatMap { $0 > 0 ? $0 : nil }
            isPartial = false
            return
        }
        let known = items.compactMap { $0 }.filter { $0.isFinite && $0 >= 0 }
        let expected = max(Double(items.count), totals?.mealCount ?? 0)
        if known.isEmpty {
            grams = sum.flatMap { $0 > 0 ? $0 : nil }
        } else {
            grams = known.reduce(0, +)
        }
        isPartial = grams != nil && Double(known.count) < expected
    }

    static func byDay(meals: [Meal], totals: [String: DailyTotal], keys: Set<String>) -> [String: FiberIntake] {
        var items = [String: [Double?]]()
        for meal in meals {
            guard let date = meal.eatenDate else { continue }
            let key = LogTime.foodDayKey(date)
            if keys.contains(key) { items[key, default: []].append(meal.fiberG) }
        }
        var result = [String: FiberIntake]()
        for key in keys where items[key] != nil || totals[key] != nil {
            result[key] = FiberIntake(items: items[key] ?? [], totals: totals[key])
        }
        return result
    }
}
