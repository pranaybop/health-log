import XCTest
@testable import LogCore
@testable import LogUI

final class TrendsSleepCopyTests: XCTestCase {
    var d: Dashboard { LogCoreTests.dashboard }

    func testNoSleepDataDoesNotReadAsLowDebt() throws {
        let later = try XCTUnwrap(LogTime.parse("2028-06-01T08:00:00-05:00"))
        let r = SleepCalc.report(d, now: later)
        XCTAssertNil(r.hours)
        XCTAssertFalse(r.hasDebtData)
        XCTAssertEqual(r.debtBand, "Needs a night of sleep data")

        let evening = try XCTUnwrap(LogTime.parse("2026-11-24T23:20:00-06:00"))
        let withData = SleepCalc.report(d, now: evening)
        XCTAssertTrue(withData.hasDebtData)
        XCTAssertNotEqual(withData.debtBand, "Needs a night of sleep data")
    }

    func testFoodTileDropsTheOldSparklineWhenThisWeekIsEmpty() throws {
        let tenDaysLater = try XCTUnwrap(LogTime.parse("2026-12-04T12:00:00-06:00"))
        let tiles = TrendsCalc.summary(d, now: tenDaysLater, calorieTarget: nil, proteinTarget: nil)
        let food = try XCTUnwrap(tiles.first { $0.label == "Food, last 7 days" })
        XCTAssertEqual(food.value, "Not logged")
        XCTAssertTrue(food.spark.isEmpty)
        XCTAssertTrue(food.sub.hasPrefix("Last logged "), food.sub)
    }

    func testTrendsHasFiveFocusedSectionsWithoutMoreOrBiology() {
        XCTAssertEqual(TrSection.all.map(\.id), ["weight", "food", "body", "labs", "training"])
        XCTAssertFalse(TrSection.all.contains { $0.label == "More" })
        XCTAssertEqual(TrSection.normalize("summary"), "weight")
        XCTAssertEqual(TrSection.normalize("sleep"), "body")
        XCTAssertEqual(TrSection.normalize("biology"), "body")
    }
}
