import Foundation

/// A saved meal reuses its rows. A recipe yields one adjustable row for the chosen
/// number of servings. Both are independent copies, never references to diary rows.
public struct BookmarkedMeal: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public var name: String
    public var ingredients: [MealItem]
    public var mealType: String?
    public var batchServings: Int?

    public init(id: UUID = UUID(), name: String, ingredients: [MealItem], mealType: String? = nil,
                batchServings: Int? = nil) {
        self.id = id
        self.name = name
        self.ingredients = ingredients
        self.mealType = mealType
        self.batchServings = batchServings
    }

    public static let types = ["breakfast", "lunch", "dinner", "snack"]

    public static func valid(_ item: MealItem) -> Bool {
        let name = item.item.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.utf16.count <= 200 && !item.invalidPortion && item.invalidField == nil
    }

    public var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf16.count <= 100
            && (1...30).contains(ingredients.count) && ingredients.allSatisfy(Self.valid)
            && (mealType.map { Self.types.contains($0) } ?? true)
            && (batchServings.map { (1...100).contains($0) } ?? true)
    }

    /// A missing ingredient value is unknown for the entire recipe, even if other
    /// ingredients have complete labels. Never replace it with zero.
    public func perServing(_ field: MealItem.Field) -> Double? {
        guard !ingredients.isEmpty, let total = MealItem.total(field, in: ingredients),
              (1...100).contains(batchServings ?? 1) else { return nil }
        return total / Double(batchServings ?? 1)
    }

    public func itemsForDraft(servings: Double = 1) -> [MealItem] {
        guard valid, servings.isFinite, servings > 0 else { return [] }
        if batchServings == nil {
            return servings == 1 ? ingredients.map { source in
                var copy = source
                copy.id = UUID()
                return copy
            } : []
        }
        var row = MealItem(item: name, quantity: "\(FoodBarcode.plain(servings)) serving")
        let values = FoodBarcode.Nutrients(energy: perServing(.calories), protein: perServing(.protein),
                                           carbohydrate: perServing(.carbs), fat: perServing(.fat),
                                           fibre: perServing(.fiber))
        row.label = FoodBarcode.Product(name: name, brand: nil, basisUnit: "serving", nutrients: values,
                                        energyDerived: false, serving: nil, qualityFlags: [])
        for field in MealItem.Field.allCases {
            row[keyPath: field.key] = perServing(field).map { $0 * servings }
        }
        return Self.valid(row) ? [row] : []
    }
}

public extension MealDraft {
    /// A blank starter row is only a placeholder until any of its fields are filled.
    var hasEmptyStarter: Bool {
        guard items.count == 1, let row = items.first else { return false }
        return row.item.isEmpty && row.quantity == nil && row.label == nil
            && MealItem.Field.allCases.allSatisfy { row[keyPath: $0.key] == nil }
    }

    @discardableResult
    mutating func addFromLibrary(_ rows: [MealItem], mealType type: String?) -> Bool {
        let kept = hasEmptyStarter ? [] : items
        guard !rows.isEmpty, kept.count + rows.count <= 30, rows.allSatisfy(BookmarkedMeal.valid) else { return false }
        items = kept + rows.map { row in var copy = row; copy.id = UUID(); return copy }
        if mealType == nil, let type, BookmarkedMeal.types.contains(type) { mealType = type }
        return true
    }
}

public struct MealHistory: Sendable {
    public let recent: [MealItem]
    public let yesterday: [BookmarkedMeal]
    public let yesterdayKey: String

    /// Read the account's existing diary. No second history file to go stale after
    /// a deletion, and no guesses about queued or rejected entries.
    public init(meals: [Meal], now: Date) {
        let key = LogTime.shift(LogTime.foodDayKey(now), -1)
        yesterdayKey = key
        var foods = [MealItem]()
        var seen = Set<String>()
        var groups = [String: [MealItem]]()
        let dated = meals.compactMap { row -> (Date, Meal)? in
            guard let date = row.eatenDate, date <= now else { return nil }
            return (date, row)
        }.sorted { $0.0 > $1.0 }
        for (date, meal) in dated {
            let name = (meal.item ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var row = MealItem(item: name, quantity: meal.quantity, calories: meal.calories, proteinG: meal.proteinG,
                               carbsG: meal.carbsG, fatG: meal.fatG, fiberG: meal.fiberG)
            for field in MealItem.Field.allCases {
                if let n = row[keyPath: field.key], !n.isFinite || n < 0 || n > field.limit {
                    row[keyPath: field.key] = nil
                }
            }
            guard BookmarkedMeal.valid(row) else { continue }
            if foods.count < 100, seen.insert(name.lowercased()).inserted { foods.append(row) }
            if LogTime.foodDayKey(date) == key {
                let type = meal.mealType?.lowercased() ?? ""
                groups[BookmarkedMeal.types.contains(type) ? type : "other", default: []].append(row)
            }
        }
        recent = foods
        yesterday = (BookmarkedMeal.types + ["other"]).compactMap { type in
            guard let rows = groups[type] else { return nil }
            return BookmarkedMeal(name: type.capitalized, ingredients: Array(rows.reversed()),
                                  mealType: type == "other" ? nil : type)
        }
    }
}

/// MealItem intentionally omits package labels and overrides from its wire format.
/// Keep their portion basis only in the local library so saved scans still scale.
private struct PortionSnapshot: Codable {
    let unit: String
    let values: MealItem
    let servingName: String?
    let servingSize: Double?
    let overrides: [String]

    init?(_ item: MealItem) {
        guard let product = item.label else { return nil }
        unit = product.basisUnit
        let n = product.nutrients
        values = MealItem(item: product.name, calories: n.energy, proteinG: n.protein, carbsG: n.carbohydrate,
                          fatG: n.fat, fiberG: n.fibre)
        servingName = product.serving?.label
        servingSize = product.serving?.quantity
        overrides = item.edited.map(\.rawValue)
    }

    func restore(_ row: inout MealItem) {
        let n = FoodBarcode.Nutrients(energy: values.calories, protein: values.proteinG, carbohydrate: values.carbsG,
                                      fat: values.fatG, fibre: values.fiberG)
        let serving = servingSize.map { FoodBarcode.Serving(label: servingName ?? "", quantity: $0, unit: unit) }
        row.label = FoodBarcode.Product(name: values.item, brand: nil, basisUnit: unit, nutrients: n,
                                        energyDerived: false, serving: serving, qualityFlags: [])
        for field in MealItem.Field.allCases where overrides.contains(field.rawValue) {
            let value = row[keyPath: field.key]
            row.edit(field, value: value)
        }
    }
}

@MainActor
public final class MealLibrary {
    public static let shared = MealLibrary()
    private let directory: URL?
    private var samples = [BookmarkedMeal]()

    private struct Record: Codable {
        var meal: BookmarkedMeal
        let portions: [PortionSnapshot?]
        init(_ meal: BookmarkedMeal) {
            self.meal = meal
            portions = meal.ingredients.map { PortionSnapshot($0) }
        }
        func restored() throws -> BookmarkedMeal {
            var copy = meal
            guard copy.ingredients.count == portions.count else { throw CocoaError(.fileReadCorruptFile) }
            for i in portions.indices { portions[i]?.restore(&copy.ingredients[i]) }
            guard copy.valid else { throw CocoaError(.fileReadCorruptFile) }
            return copy
        }
    }

    init(directory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first) {
        self.directory = directory
    }

    private func location(_ scope: String) throws -> URL {
        guard scope.utf8.count == 64, scope.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let directory else { throw LogError.unauthorized }
        return directory.appendingPathComponent("Meals-v1", isDirectory: true)
            .appendingPathComponent("\(scope).json")
    }

    public func saved(scope: String) throws -> [BookmarkedMeal] {
        if scope == "demo" { return samples }
        let url = try location(scope)
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        return try JSONDecoder().decode([Record].self, from: data).map { try $0.restored() }
    }

    @discardableResult
    public func save(_ meal: BookmarkedMeal, scope: String) throws -> [BookmarkedMeal] {
        guard meal.valid else { throw LogError.server("Check the name, ingredients and portions.") }
        var meals = try saved(scope: scope)
        meals.removeAll { $0.id == meal.id }
        meals.insert(meal, at: 0)
        return try write(meals, scope: scope)
    }

    @discardableResult
    public func remove(id: UUID, scope: String) throws -> [BookmarkedMeal] {
        try write(saved(scope: scope).filter { $0.id != id }, scope: scope)
    }

    private func write(_ meals: [BookmarkedMeal], scope: String) throws -> [BookmarkedMeal] {
        if scope == "demo" { samples = meals; return meals }
        let url = try location(scope)
        var folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try folder.setResourceValues(options)
        try JSONEncoder().encode(meals.map(Record.init)).write(to: url, options: [.atomic, .completeFileProtection])
        return meals
    }
}
