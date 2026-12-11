import XCTest
@testable import LogCore
@testable import LogUI

final class TodayCopyTests: XCTestCase {
    var d: Dashboard { LogCoreTests.dashboard }
    let clock = LogTime.parse("2026-11-24T23:20:00-06:00")!

    func testNextDoseLineNamesTheCompoundAndDose() {
        XCTAssertEqual(TodaySummaryModel.nextDoseLine(compound: "retatrutide", doseMg: 2, days: 2),
                       "Next dose: Retatrutide 2 mg in 2 days.")
        XCTAssertEqual(TodaySummaryModel.nextDoseLine(compound: "tirzepatide", doseMg: 2.5, days: 1),
                       "Next dose: Tirzepatide 2.5 mg tomorrow.")
        XCTAssertEqual(TodaySummaryModel.nextDoseLine(compound: "retatrutide", doseMg: 4, days: 0),
                       "Next dose: Retatrutide 4 mg is due today.")
        XCTAssertEqual(TodaySummaryModel.nextDoseLine(compound: "retatrutide", doseMg: 4, days: -1),
                       "Next dose: Retatrutide 4 mg is overdue.")
        XCTAssertEqual(TodaySummaryModel.nextDoseLine(compound: nil, doseMg: nil, days: 3),
                       "Next dose in 3 days.")
    }

    @MainActor
    func testEmptyHeroTilesSayWhatTheyNeed() {
        let empty = TodayModel(d, offset: -900, now: clock)
        let hero = TodayHeroMetrics.make(empty, readiness: nil)
        XCTAssertEqual(hero.calories.hint, "Not logged")
        XCTAssertEqual(hero.readiness.hint, "Needs Apple Health data")
        XCTAssertEqual(hero.sleep.hint, "Not logged")
        XCTAssertEqual(hero.drug.hint, "None active")

        let today = TodayModel(d, offset: 0, now: clock)
        let filled = TodayHeroMetrics.make(today, readiness: ReadinessCache.day(today.key, in: d))
        XCTAssertNil(filled.sleep.hint)
        XCTAssertNil(filled.calories.hint)
    }

    @MainActor
    func testSummaryKeepsRemainingAmountsSeparateFromTheNextDose() {
        let m = TodayModel(d, offset: 0, now: clock)
        let summary = TodaySummaryModel.make(m, readiness: ReadinessCache.day(m.key, in: d), updatedAt: clock)
        XCTAssertTrue(summary.detail.contains("Estimated remaining:"), summary.detail)
        XCTAssertFalse(summary.detail.contains("(next dose"), summary.detail)
    }
}
