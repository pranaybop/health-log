import XCTest
@testable import LogCore
@testable import LogUI

final class TodayCopyTests: XCTestCase {
    var d: Dashboard { LogCoreTests.dashboard }
    private func clock() throws -> Date { try XCTUnwrap(LogTime.parse("2026-11-24T23:20:00-06:00")) }

    @MainActor
    func testEmptySummaryDistinguishesMissingFromZero() throws {
        let now = try clock()
        let empty = TodayModel(d, offset: -900, now: now)
        let hero = TodayHeroMetrics.make(empty, readiness: nil)
        XCTAssertNil(empty.totals?.calories)
        XCTAssertEqual(hero.readiness.hint, "No score")
        XCTAssertEqual(hero.sleep.hint, "Not logged")
        XCTAssertEqual(hero.drug.hint, "None active")

        let today = TodayModel(d, offset: 0, now: now)
        let filled = TodayHeroMetrics.make(today, readiness: ReadinessCache.day(today.key, in: d))
        XCTAssertNil(filled.sleep.hint)
        XCTAssertNotNil(today.totals?.calories)
    }
}
