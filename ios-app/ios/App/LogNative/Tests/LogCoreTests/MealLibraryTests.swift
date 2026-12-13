import XCTest
@testable import LogCore

final class MealLibraryTests: XCTestCase {
    func testBatchDividesByYieldAndAdjustsServingsWithoutFillingMissingValues() throws {
        let soup = BookmarkedMeal(name: "Soup", ingredients: [
            MealItem(item: "Beans", calories: 800, proteinG: 40, carbsG: 128, fatG: 8, fiberG: 60),
            MealItem(item: "Stock", calories: 100, proteinG: 8, carbsG: 8, fatG: 2)
        ], batchServings: 4)
        XCTAssertEqual(soup.perServing(.calories), 225)
        XCTAssertEqual(soup.perServing(.protein), 12)
        XCTAssertNil(soup.perServing(.fiber))
        var item = try XCTUnwrap(soup.itemsForDraft(servings: 1.5).first)
        XCTAssertEqual(item.calories, 337.5)
        XCTAssertEqual(item.proteinG, 18)
        XCTAssertEqual(item.quantity, "1.5 serving")
        item.quantity = "2 serving"
        XCTAssertEqual(item.proteinG, 24)
        XCTAssertNil(item.fiberG)
        XCTAssertEqual(soup.ingredients.first?.calories, 800)
        XCTAssertEqual(soup.perServing(.calories), 225)
        XCTAssertTrue(soup.itemsForDraft(servings: 0).isEmpty)
        XCTAssertTrue(soup.itemsForDraft(servings: .infinity).isEmpty)
        XCTAssertTrue(soup.itemsForDraft(servings: 100).isEmpty)
    }

    func testSavedItemsHaveDistinctIdentitiesAndNeverOverwriteEdits() throws {
        let toast = BookmarkedMeal(name: "Toast", ingredients: [MealItem(item: "Bread", calories: 120)], mealType: "breakfast")
        var draft = MealDraft()
        draft.items = [MealItem(item: "")]
        XCTAssertTrue(draft.addFromLibrary(toast.itemsForDraft(), mealType: toast.mealType))
        XCTAssertEqual(draft.items.count, 1)
        XCTAssertEqual(draft.mealType, "breakfast")
        draft.items[0].calories = 75
        XCTAssertTrue(draft.addFromLibrary(toast.itemsForDraft(), mealType: "lunch"))
        XCTAssertEqual(draft.mealType, "breakfast")
        XCTAssertEqual(draft.items.map(\.calories), [75, 120])
        XCTAssertNotEqual(draft.items[0].id, draft.items[1].id)
        XCTAssertEqual(toast.ingredients[0].calories, 120)
        let prior = draft.items
        XCTAssertFalse(draft.addFromLibrary(Array(repeating: MealItem(item: "Pear"), count: 29), mealType: nil))
        XCTAssertEqual(draft.items, prior)
        draft.items = [MealItem(item: "", quantity: "6 g")]
        XCTAssertFalse(draft.hasEmptyStarter)
        XCTAssertTrue(draft.addFromLibrary(toast.itemsForDraft(), mealType: nil))
        XCTAssertEqual(draft.items.first?.quantity, "6 g")
    }

    func testInvalidRecipeCannotBeAdded() {
        var meal = BookmarkedMeal(name: "Pasta", ingredients: [MealItem(item: "Noodles")], batchServings: 0)
        XCTAssertFalse(meal.valid)
        XCTAssertNil(meal.perServing(.calories))
        XCTAssertTrue(meal.itemsForDraft().isEmpty)
        meal.batchServings = 4
        meal.ingredients[0].calories = .nan
        XCTAssertFalse(meal.valid)
        meal.ingredients[0].calories = 100
        meal.name = "   "
        XCTAssertFalse(meal.valid)
        meal.name = "Pasta"
        meal.ingredients = []
        XCTAssertFalse(meal.valid)
        meal.ingredients = Array(repeating: MealItem(item: "A"), count: 31)
        XCTAssertFalse(meal.valid)
    }

    func testYesterdayUsesFoodCutoffAndRecentKeepsLatestKnownAmount() throws {
        let originalZone = LogTime.zone, originalCutoff = LogTime.foodDayStartHour
        defer {
            LogTime.use(zone: originalZone)
            LogTime.use(foodDayStartHour: originalCutoff)
        }
        LogTime.use(zone: try XCTUnwrap(TimeZone(identifier: "America/Chicago")))
        LogTime.use(foodDayStartHour: 3)
        let json = #"""
        [
          {"item":"Bread","meal_type":"breakfast","eaten_at":"2026-03-07T08:00:00-06:00","quantity":"1 slice","calories":100},
          {"item":"Milk","meal_type":"snack","eaten_at":"2026-03-08T01:59:00-06:00","calories":44},
          {"item":"bread","meal_type":"breakfast","eaten_at":"2026-03-08T03:00:00-05:00","quantity":"2 slices","calories":200},
          {"item":"Future","eaten_at":"2026-03-08T17:00:00-05:00"},
          {"item":"Undated"}
        ]
        """#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let meals = try decoder.decode([Meal].self, from: Data(json.utf8))
        let history = MealHistory(meals: meals, now: try XCTUnwrap(LogTime.parse("2026-03-08T08:00:00-05:00")))
        XCTAssertEqual(history.yesterdayKey, "2026-03-07")
        XCTAssertEqual(history.yesterday.map(\.name), ["Breakfast", "Snack"])
        XCTAssertEqual(history.yesterday.first?.ingredients.first?.quantity, "1 slice")
        XCTAssertEqual(history.recent.map(\.item), ["bread", "Milk"])
        XCTAssertEqual(history.recent.first?.quantity, "2 slices")
        XCTAssertEqual(history.recent.first?.calories, 200)
    }

    @MainActor
    func testScopedLibraryRoundTripsScanAndOverridesAndRejectsMalformedFiles() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let store = MealLibrary(directory: temp)
        var scan = try XCTUnwrap(FoodBarcode.item(from: try XCTUnwrap(FoodBarcode.product(from: FoodBarcodeTests.nutella))))
        scan.edit(.protein, value: 7)
        var meal = BookmarkedMeal(name: "Snack", ingredients: [scan])
        try store.save(meal, scope: "demo")
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
        XCTAssertThrowsError(try store.save(meal, scope: "../invalid"))
        try store.save(meal, scope: a)
        XCTAssertTrue(try store.saved(scope: b).isEmpty)
        let fresh = MealLibrary(directory: temp)
        let restored = try XCTUnwrap(try fresh.saved(scope: a).first)
        var row = try XCTUnwrap(restored.itemsForDraft().first)
        row.quantity = "50 g"
        XCTAssertEqual(try XCTUnwrap(row.calories), 269.5, accuracy: 0.5)
        XCTAssertEqual(row.proteinG, 7)
        row.restoreLabel()
        XCTAssertEqual(row.proteinG, 3.2)
        meal.name = "New name"
        XCTAssertEqual(try fresh.save(meal, scope: a).map(\.name), ["New name"])
        XCTAssertEqual(restored.name, "Snack")
        XCTAssertTrue(try store.remove(id: meal.id, scope: a).isEmpty)
        XCTAssertEqual(try store.saved(scope: "demo").count, 1)
        let url = temp.appendingPathComponent("Meals-v1/\(a).json")
        let bad = Data("damaged".utf8)
        try bad.write(to: url)
        XCTAssertThrowsError(try store.save(meal, scope: a))
        XCTAssertEqual(try Data(contentsOf: url), bad)
    }
}
