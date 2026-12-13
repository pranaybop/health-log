import XCTest
@testable import LogCore
@testable import LogUI

final class DayStartTests: XCTestCase {
    private var originalZone: TimeZone = LogTime.zone

    override func setUpWithError() throws {
        originalZone = LogTime.zone
        LogTime.use(zone: try XCTUnwrap(TimeZone(identifier: "America/Chicago")))
    }

    override func tearDown() {
        LogTime.use(foodDayStartHour: nil)
        LogTime.use(zone: originalZone)
    }

    private func at(_ text: String) throws -> Date { try XCTUnwrap(LogTime.parse(text)) }

    /// Dinner Monday night, a 1:15 AM snack, then breakfast Tuesday.
    private func dashboard(settings: String = "{}") throws -> Dashboard {
        try Dashboard.decode(Data(#"""
        {"profile": {"settings": \#(settings)},
         "meals": [
          {"eaten_at": "2026-11-23T20:00:00-06:00", "meal_type": "dinner", "item": "Chicken", "calories": 600, "protein_g": 50},
          {"eaten_at": "2026-11-24T01:15:00-06:00", "meal_type": "snack", "item": "Yogurt", "calories": 300, "protein_g": 20},
          {"eaten_at": "2026-11-24T09:00:00-06:00", "meal_type": "breakfast", "item": "Eggs", "calories": 400, "protein_g": 30}
         ]}
        """#.utf8))
    }

    func testMidnightKeepsCalendarDays() throws {
        LogTime.use(foodDayStartHour: 0)
        XCTAssertEqual(LogTime.foodDayKey(try at("2026-11-24T01:15:00-06:00")), "2026-11-24")
        XCTAssertEqual(LogTime.foodDayKey(try at("2026-11-23T23:59:00-06:00")), "2026-11-23")
    }

    func testLateSnackCountsForTheNightBefore() throws {
        LogTime.use(foodDayStartHour: 2)
        XCTAssertEqual(LogTime.foodDayKey(try at("2026-11-24T01:15:00-06:00")), "2026-11-23")
        XCTAssertEqual(LogTime.foodDayKey(try at("2026-11-24T01:59:00-06:00")), "2026-11-23")
        XCTAssertEqual(LogTime.foodDayKey(try at("2026-11-24T02:00:00-06:00")), "2026-11-24")
        // Calendar days are untouched for everything else.
        XCTAssertEqual(LogTime.dayKey(try at("2026-11-24T01:15:00-06:00")), "2026-11-24")
    }

    func testHourIsKeptBetweenMidnightAndSix() {
        XCTAssertEqual(LogTime.clampDayStart(nil), 0)
        XCTAssertEqual(LogTime.clampDayStart(-3), 0)
        XCTAssertEqual(LogTime.clampDayStart(4), 4)
        XCTAssertEqual(LogTime.clampDayStart(9), 6)
        LogTime.use(foodDayStartHour: 12)
        XCTAssertEqual(LogTime.foodDayStartHour, 6)
    }

    func testSettingIsReadLikeTheServer() throws {
        func hour(_ json: String) throws -> Int? {
            let dec = JSONDecoder()
            dec.keyDecodingStrategy = .convertFromSnakeCase
            return try dec.decode(ProfileSettings.self, from: Data(json.utf8)).dayStartHour
        }
        XCTAssertEqual(try hour(#"{"day_start_hour": 2}"#), 2)
        XCTAssertEqual(try hour(#"{"day_start_hour": 2.7}"#), 2)
        XCTAssertEqual(try hour(#"{"day_start_hour": 9}"#), 6)
        XCTAssertEqual(try hour(#"{"day_start_hour": -1}"#), 0)
        XCTAssertNil(try hour(#"{"day_start_hour": "2"}"#))
        XCTAssertNil(try hour(#"{"meal_logging": "app"}"#))
    }

    @MainActor
    func testPayloadSettingIsApplied() throws {
        LogStore.applyPlan(try dashboard(settings: #"{"day_start_hour": 3}"#))
        XCTAssertEqual(LogTime.foodDayStartHour, 3)
        LogStore.applyPlan(try dashboard())
        XCTAssertEqual(LogTime.foodDayStartHour, 0)
    }

    func testMealsAndTotalsFollowTheFoodDay() throws {
        let d = try dashboard()
        LogTime.use(foodDayStartHour: 2)
        XCTAssertEqual(Analytics.meals(on: "2026-11-23", d).compactMap(\.item), ["Chicken", "Yogurt"])
        XCTAssertEqual(Analytics.meals(on: "2026-11-24", d).compactMap(\.item), ["Eggs"])
        XCTAssertEqual(Analytics.totals(on: "2026-11-23", d)?.calories, 900)
        XCTAssertEqual(Analytics.totals(on: "2026-11-23", d)?.proteinG, 70)
    }

    func testTodayAt130AMShowsTheNightStillGoing() throws {
        let d = try dashboard()
        let now = try at("2026-11-24T01:30:00-06:00")

        LogTime.use(foodDayStartHour: 2)
        let late = TodayModel(d, offset: 0, now: now)
        XCTAssertEqual(late.key, "2026-11-24")
        XCTAssertEqual(late.meals.compactMap(\.item), ["Chicken", "Yogurt"])
        XCTAssertEqual(late.totals?.calories, 900)

        LogTime.use(foodDayStartHour: 0)
        let midnight = TodayModel(d, offset: 0, now: now)
        XCTAssertEqual(midnight.meals.compactMap(\.item), ["Yogurt", "Eggs"])
    }

    func testProteinStreakUsesTheFoodDay() throws {
        let d = try dashboard()
        LogTime.use(foodDayStartHour: 2)
        let s = Analytics.proteinStreak(d, target: 60, now: try at("2026-11-24T01:30:00-06:00"))
        XCTAssertEqual(s.todayProtein, 70)
        XCTAssertTrue(s.hitToday)
    }

    func testAccountWords() {
        XCTAssertEqual(DayStartLabel.text(0), "Midnight")
        XCTAssertEqual(DayStartLabel.text(3), "3 AM")
        XCTAssertEqual(DayStartLabel.footer(3),
                       "Meals before 3 AM count for the day before, so a late snack lands on the night you ate it. Weights, shots and sleep keep calendar days.")
        XCTAssertTrue(DayStartLabel.footer(0).hasPrefix("Meals count for the day they were eaten."))
    }
}
