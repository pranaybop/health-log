import XCTest
@testable import LogCore
@testable import LogUI

final class ProteinMealsTests: XCTestCase {
    func meals(_ json: String) throws -> [Meal] {
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode([Meal].self, from: Data(json.utf8))
    }

    func testPerMealIsPointFourGramsPerKgWithinBounds() {
        XCTAssertEqual(ProteinMeals.perMeal(weightLb: 200), 36, "200 lb = 90.7 kg x 0.4 = 36.3")
        XCTAssertEqual(ProteinMeals.perMeal(weightLb: 90), 20, "floor")
        XCTAssertEqual(ProteinMeals.perMeal(weightLb: 400), 50, "cap")
        XCTAssertEqual(ProteinMeals.perMeal(weightLb: nil), 30)
        XCTAssertEqual(ProteinMeals.perMeal(weightLb: 0), 30)
    }

    func testItemsInTheSameMealAddUp() throws {
        let day = try meals(#"""
        [{"eaten_at":"2026-11-24T08:00:00-06:00","meal_type":"breakfast","item":"Eggs","protein_g":20},
         {"eaten_at":"2026-11-24T08:05:00-06:00","meal_type":"breakfast","item":"Greek yogurt","protein_g":18},
         {"eaten_at":"2026-11-24T12:30:00-06:00","meal_type":"Lunch","item":"Salad","protein_g":12},
         {"eaten_at":"2026-11-24T19:00:00-06:00","item":"Salmon","protein_g":45},
         {"eaten_at":"2026-11-24T22:30:00-06:00","meal_type":"snack","item":"Shake","protein_g":40}]
        """#)
        let p = try XCTUnwrap(ProteinMeals.make(meals: day, weightLb: 200))
        XCTAssertEqual(p.parts.map(\.label), ["Breakfast", "Lunch", "Dinner", "Snacks"])
        XCTAssertEqual(p.parts.map(\.protein), [38, 12, 45, 40])
        XCTAssertEqual(p.parts.map(\.hit), [true, false, true, true])
        XCTAssertEqual(p.hits, 3)
        XCTAssertTrue(p.fromWeight)
        XCTAssertEqual(ProteinMealsLine.text(p, today: true),
                       "3 protein meals today, each 36 g or more. That spread helps keep muscle on a cut.")
        XCTAssertEqual(ProteinMealsLine.footnote(p), "36 g is about 0.4 g per kg of your weight.")
    }

    func testFewHitsAndNoWeight() throws {
        let day = try meals(#"""
        [{"eaten_at":"2026-11-24T12:30:00-06:00","meal_type":"lunch","item":"Chicken","protein_g":32},
         {"eaten_at":"2026-11-24T15:00:00-06:00","meal_type":"snack","item":"Bar","protein_g":10}]
        """#)
        let p = try XCTUnwrap(ProteinMeals.make(meals: day, weightLb: nil))
        XCTAssertEqual(p.hits, 1)
        XCTAssertFalse(p.fromWeight)
        XCTAssertEqual(ProteinMealsLine.text(p, today: true),
                       "1 protein meal so far (30 g or more). 3 or 4 a day helps keep muscle on a cut.")
        XCTAssertEqual(ProteinMealsLine.text(p, today: false),
                       "1 protein meal (30 g or more). 3 or 4 a day helps keep muscle on a cut.")
        XCTAssertEqual(ProteinMealsLine.footnote(p), "Using 30 g until you log a weight.")
    }

    func testNoProteinLoggedShowsNothing() throws {
        let day = try meals(#"[{"eaten_at":"2026-11-24T12:30:00-06:00","item":"Quick add","calories":400}]"#)
        XCTAssertNil(ProteinMeals.make(meals: day, weightLb: 200))
        XCTAssertNil(ProteinMeals.make(meals: [], weightLb: 200))
    }

    func testDemoDayHasALine() throws {
        let d = LogCoreTests.dashboard
        let meals = Analytics.meals(on: "2026-11-24", d)
        let lb = Analytics.smoothWeights(d).last?.trend
        let p = try XCTUnwrap(ProteinMeals.make(meals: meals, weightLb: lb))
        XCTAssertFalse(p.parts.isEmpty)
        XCTAssertGreaterThanOrEqual(p.perMeal, 20)
        XCTAssertLessThanOrEqual(p.perMeal, 50)
    }
}
