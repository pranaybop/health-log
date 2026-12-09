import Foundation
import LogCore

/// Meals that food apps (MyFitnessPal) write to Apple Health, one row per meal, for the
/// health-meals Edge Function. MyFitnessPal writes each meal's energy, protein, carbs, fat and fiber
/// as separate samples tagged with the meal's name ("Breakfast"); food item names stay in the app.
public struct HealthFoodSample: Equatable, Sendable {
    public enum Kind: String, Sendable { case kcal, protein, carbs, fat, fiber }
    public var kind: Kind
    public var start: Date
    public var value: Double
    /// The meal name from the sample's metadata ("Breakfast"), if the app wrote one.
    public var meal: String?
    public var sourceName: String
    public var sourceBundle: String

    public init(kind: Kind, start: Date, value: Double, meal: String?, sourceName: String, sourceBundle: String) {
        self.kind = kind
        self.start = start
        self.value = value
        self.meal = meal
        self.sourceName = sourceName
        self.sourceBundle = sourceBundle
    }
}

public struct HealthMealRow: Equatable, Sendable {
    public var eatenAt: Date
    public var meal: String?
    public var sourceApp: String
    public var sourceBundle: String
    public var calories: Double
    public var proteinG: Double?
    public var carbsG: Double?
    public var fatG: Double?
    public var fiberG: Double?
}

public enum HealthMeals {
    /// One row per meal: samples with a meal name group by day, meal and app; samples without one
    /// group by their exact time and app. Meals with no calories are left out, and so is anything
    /// this app wrote itself.
    public static func group(_ samples: [HealthFoodSample], ownBundle: String? = Bundle.main.bundleIdentifier) -> [HealthMealRow] {
        struct Acc { var first: Date; var meal: String?; var app: String; var bundle: String; var v: [HealthFoodSample.Kind: Double] = [:] }
        var groups: [String: Acc] = [:]
        var order: [String] = []
        for s in samples where s.sourceBundle != ownBundle && s.value.isFinite && s.value >= 0 {
            let meal = s.meal?.trimmingCharacters(in: .whitespaces).nilIfEmpty
            let key = meal.map { "\(LogTime.dayKey(s.start))|\($0.lowercased())|\(s.sourceBundle)" }
                ?? "\(Int(s.start.timeIntervalSince1970))|\(s.sourceBundle)"
            if groups[key] == nil {
                groups[key] = Acc(first: s.start, meal: meal, app: s.sourceName, bundle: s.sourceBundle)
                order.append(key)
            }
            groups[key]!.first = min(groups[key]!.first, s.start)
            groups[key]!.v[s.kind, default: 0] += s.value
        }
        return order.compactMap { k in
            guard let g = groups[k], let kcal = g.v[.kcal], kcal > 0 else { return nil }
            func r(_ x: Double?) -> Double? { x.map { HealthAggregate.r1($0) } }
            return HealthMealRow(eatenAt: g.first, meal: g.meal, sourceApp: g.app, sourceBundle: g.bundle,
                                 calories: HealthAggregate.jsRound(kcal),
                                 proteinG: r(g.v[.protein]), carbsG: r(g.v[.carbs]), fatG: r(g.v[.fat]), fiberG: r(g.v[.fiber]))
        }
        .sorted { $0.eatenAt < $1.eatenAt }
    }

    /// The health-meals request body for one window of days.
    public static func payload(from: String, to: String, meals: [HealthMealRow]) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        return [
            "from": from, "to": to,
            "meals": meals.map { m -> [String: Any] in
                var o: [String: Any] = ["eaten_at": iso.string(from: m.eatenAt), "source_app": m.sourceApp,
                                        "source_bundle": m.sourceBundle,
                                        "calories": HealthPayload.number(m.calories)]
                if let x = m.meal { o["meal"] = x }
                if let x = m.proteinG { o["protein_g"] = HealthPayload.number(x) }
                if let x = m.carbsG { o["carbs_g"] = HealthPayload.number(x) }
                if let x = m.fatG { o["fat_g"] = HealthPayload.number(x) }
                if let x = m.fiberG { o["fiber_g"] = HealthPayload.number(x) }
                return o
            },
        ]
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
