import XCTest
@testable import LogCore

final class FoodDayClockTests: XCTestCase {
    func testFoodCutoffUsesWallTimeOnBothClockChanges() throws {
        let originalZone = LogTime.zone, originalCutoff = LogTime.foodDayStartHour
        defer {
            LogTime.use(zone: originalZone)
            LogTime.use(foodDayStartHour: originalCutoff)
        }
        LogTime.use(zone: try XCTUnwrap(TimeZone(identifier: "America/Chicago")))
        LogTime.use(foodDayStartHour: 3)
        for (time, key) in [
            ("2026-03-08T01:59:00-06:00", "2026-03-07"),
            ("2026-03-08T03:00:00-05:00", "2026-03-08"),
            ("2026-03-08T03:30:00-05:00", "2026-03-08"),
            ("2026-11-01T01:30:00-05:00", "2026-10-31"),
            ("2026-11-01T01:30:00-06:00", "2026-10-31"),
            ("2026-11-01T02:30:00-06:00", "2026-10-31"),
            ("2026-11-01T03:00:00-06:00", "2026-11-01")
        ] {
            XCTAssertEqual(LogTime.foodDayKey(try XCTUnwrap(LogTime.parse(time))), key, time)
        }
    }
}
