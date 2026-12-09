import XCTest
@testable import LogHealth
import LogCore

final class HealthMealsTests: XCTestCase {
    let mfp = "com.myfitnesspal.mfp"
    func t(_ s: String) -> Date { LogTime.parse(s)! }
    func s(_ k: HealthFoodSample.Kind, _ at: String, _ v: Double, _ meal: String?, bundle: String? = nil) -> HealthFoodSample {
        HealthFoodSample(kind: k, start: t(at), value: v, meal: meal, sourceName: "MyFitnessPal", sourceBundle: bundle ?? mfp)
    }

    func testMyFitnessPalMealsGroupByName() {
        let rows = HealthMeals.group([
            s(.kcal, "2026-12-03T14:26:00-06:00", 160, "Breakfast"),
            s(.protein, "2026-12-03T14:26:00-06:00", 30, "Breakfast"),
            s(.carbs, "2026-12-03T14:26:00-06:00", 5, "Breakfast"),
            s(.fat, "2026-12-03T14:26:00-06:00", 3, "Breakfast"),
            s(.fiber, "2026-12-03T14:26:00-06:00", 3, "Breakfast"),
            // A second food in the same meal a little later adds to it.
            s(.kcal, "2026-12-03T14:40:00-06:00", 90, "breakfast"),
            s(.protein, "2026-12-03T14:40:00-06:00", 6.04, "breakfast"),
            s(.kcal, "2026-12-03T19:05:00-06:00", 620, "Dinner"),
        ], ownBundle: "com.pranaybop.log")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].meal, "Breakfast")
        XCTAssertEqual(rows[0].eatenAt, t("2026-12-03T14:26:00-06:00"))
        XCTAssertEqual(rows[0].calories, 250)
        XCTAssertEqual(rows[0].proteinG, 36)
        XCTAssertEqual(rows[0].carbsG, 5)
        XCTAssertEqual(rows[0].sourceApp, "MyFitnessPal")
        XCTAssertEqual(rows[1].meal, "Dinner")
        XCTAssertNil(rows[1].proteinG)
    }

    func testSameMealOnTwoDaysStaysApart() {
        let rows = HealthMeals.group([
            s(.kcal, "2026-12-02T08:00:00-06:00", 300, "Breakfast"),
            s(.kcal, "2026-12-03T08:00:00-06:00", 200, "Breakfast"),
        ], ownBundle: nil)
        XCTAssertEqual(rows.map(\.calories), [300, 200])
    }

    func testNoMealNameGroupsByTimeAndSkipsOwnAndEmpty() {
        let rows = HealthMeals.group([
            s(.kcal, "2026-12-03T12:00:00-06:00", 400, nil),
            s(.protein, "2026-12-03T12:00:00-06:00", 25, nil),
            s(.protein, "2026-12-03T13:00:00-06:00", 10, nil),           // no calories: left out
            s(.kcal, "2026-12-03T15:00:00-06:00", 500, "Lunch", bundle: "com.pranaybop.log"), // this app
        ], ownBundle: "com.pranaybop.log")
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0].meal)
        XCTAssertEqual(rows[0].calories, 400)
        XCTAssertEqual(rows[0].proteinG, 25)
    }

    func testObservedZeroNutrientDiffersFromMissingNutrient() throws {
        let rows = HealthMeals.group([
            s(.kcal, "2026-12-03T14:26:00-06:00", 160, "Breakfast"),
            s(.carbs, "2026-12-03T14:26:00-06:00", 0, "Breakfast"),
        ], ownBundle: nil)
        let p = HealthMeals.payload(from: "2026-12-03", to: "2026-12-03", meals: rows)
        let m = try XCTUnwrap((p["meals"] as? [[String: Any]])?.first)
        XCTAssertEqual(m["carbs_g"] as? Int, 0)
        XCTAssertNil(m["protein_g"])
    }

    func testPayload() {
        let rows = HealthMeals.group([s(.kcal, "2026-12-03T14:26:00-06:00", 160, "Breakfast"),
                                      s(.protein, "2026-12-03T14:26:00-06:00", 30, "Breakfast")], ownBundle: nil)
        let p = HealthMeals.payload(from: "2026-12-02", to: "2026-12-03", meals: rows)
        XCTAssertEqual(p["from"] as? String, "2026-12-02")
        XCTAssertEqual(p["to"] as? String, "2026-12-03")
        let m = try! XCTUnwrap((p["meals"] as? [[String: Any]])?.first)
        XCTAssertEqual(m["meal"] as? String, "Breakfast")
        XCTAssertEqual(m["source_app"] as? String, "MyFitnessPal")
        XCTAssertEqual(m["source_bundle"] as? String, mfp)
        XCTAssertEqual(m["calories"] as? Int, 160)
        XCTAssertEqual(m["protein_g"] as? Int, 30)
        XCTAssertEqual(m["eaten_at"] as? String, "2026-12-03T20:26:00Z")
        XCTAssertNil(m["carbs_g"])
        XCTAssertTrue(HealthMeals.payload(from: "2026-12-03", to: "2026-12-03", meals: [])["meals"] is [[String: Any]])
    }
}
