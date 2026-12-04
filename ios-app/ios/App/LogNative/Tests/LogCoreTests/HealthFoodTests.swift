import XCTest
@testable import LogCore

final class HealthFoodTests: XCTestCase {
    func dash(_ json: String) throws -> Dashboard { try Dashboard.decode(Data(json.utf8)) }

    func testHealthOnlyDayBecomesTheDaysFood() throws {
        let d = try dash(#"""
        {"daily_totals":[],"health_metrics":{
          "dietary_kcal":[["2026-12-03",1450]],"dietary_protein_g":[["2026-12-03",112.5]],
          "dietary_carbs_g":[["2026-12-03",140]],"dietary_fat_g":[["2026-12-03",48]],"dietary_fiber_g":[["2026-12-03",21]]}}
        """#)
        let t = try XCTUnwrap(Analytics.totals(on: "2026-12-03", d))
        XCTAssertTrue(t.fromHealth)
        XCTAssertEqual(t.calories, 1450)
        XCTAssertEqual(t.proteinG, 112.5)
        XCTAssertEqual(t.carbsG, 140)
        XCTAssertEqual(t.fatG, 48)
        XCTAssertEqual(t.fiberG, 21)
    }

    func testLoggedMealsWinWhenTheyAreMore() throws {
        let d = try dash(#"""
        {"daily_totals":[{"date":"2026-12-02","calories":1900,"protein_g":130,"meal_count":3}],
         "health_metrics":{"dietary_kcal":[["2026-12-02",160]]}}
        """#)
        let t = try XCTUnwrap(Analytics.totals(on: "2026-12-02", d))
        XCTAssertFalse(t.fromHealth)
        XCTAssertEqual(t.calories, 1900)
        XCTAssertEqual(d.dailyTotals.count, 1)
    }

    func testHealthWinsWhenItHasMoreAndIsNotAdded() throws {
        let d = try dash(#"""
        {"daily_totals":[{"date":"2026-12-03","calories":400,"protein_g":30,"meal_count":1},{"date":"2026-12-01","calories":2000}],
         "health_metrics":{"dietary_kcal":[["2026-12-03",1600]],"dietary_protein_g":[["2026-12-03",120]]}}
        """#)
        let t = try XCTUnwrap(Analytics.totals(on: "2026-12-03", d))
        XCTAssertTrue(t.fromHealth)
        XCTAssertEqual(t.calories, 1600)   // not 2000: Health replaces, it doesn't add
        XCTAssertEqual(t.proteinG, 120)
        XCTAssertEqual(d.dailyTotals.map(\.date), ["2026-12-03", "2026-12-01"]) // server order kept
    }

    func testNoHealthFoodLeavesTotalsAlone() throws {
        let d = try dash(#"{"daily_totals":[{"date":"2026-12-01","calories":2000}],"health_metrics":{"steps":[["2026-12-01",9000]]}}"#)
        XCTAssertEqual(d.dailyTotals.count, 1)
        XCTAssertNil(d.dailyTotals[0].source)
    }
}
