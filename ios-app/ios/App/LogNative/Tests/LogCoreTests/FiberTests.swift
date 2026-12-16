import XCTest
@testable import LogCore
@testable import LogUI

final class FiberTests: XCTestCase {
    func testUnknownIsNotZeroEvenWithCoalescedServerTotal() {
        var totals = DailyTotal(date: "2026-12-14")
        totals.fiberG = 0
        XCTAssertNil(FiberIntake(items: [], totals: totals).grams)
        XCTAssertNil(FiberIntake(items: [nil, nil], totals: totals).grams)
        XCTAssertEqual(FiberIntake(items: [0], totals: totals).completeGrams, 0)
        let partial = FiberIntake(items: [0, nil, 2.5], totals: totals)
        XCTAssertTrue(partial.isPartial)
        XCTAssertEqual(partial.grams, 2.5)
        XCTAssertNil(partial.completeGrams)
        totals.mealCount = 2
        XCTAssertTrue(FiberIntake(items: [3], totals: totals).isPartial)
    }

    func testSelectedHealthTotalsDoNotAddOrBorrowLogItems() {
        var total = DailyTotal(date: "2026-12-14")
        total.source = "health"
        XCTAssertNil(FiberIntake(items: [8], totals: total).grams)
        total.fiberG = 0
        XCTAssertEqual(FiberIntake(items: [8], totals: total).completeGrams, 0)
        total.fiberG = 20
        XCTAssertEqual(FiberIntake(items: [8, nil], totals: total).completeGrams, 20)
    }

    func testAverageLeavesGapsForUnknownAndPartialDays() throws {
        let d = try Dashboard.decode(Data(#"""
        {"daily_totals":[
          {"date":"2026-12-11","calories":500,"fiber_g":0},
          {"date":"2026-12-12","calories":500,"fiber_g":0},
          {"date":"2026-12-13","calories":500,"fiber_g":3},
          {"date":"2026-12-14","calories":500,"fiber_g":32}],
         "meals":[
          {"eaten_at":"2026-12-11T12:00:00-06:00"},
          {"eaten_at":"2026-12-12T12:00:00-06:00","fiber_g":0},
          {"eaten_at":"2026-12-13T12:00:00-06:00","fiber_g":3},
          {"eaten_at":"2026-12-13T13:00:00-06:00"}]}
        """#.utf8))
        let now = LogTime.noon("2026-12-14")
        let food = Analytics.Trends.foodTrends(d, now: now, calorieTarget: nil, proteinTarget: nil)
        let fiber = try XCTUnwrap(food.fiber)
        XCTAssertEqual(fiber.average, 16)
        XCTAssertEqual(fiber.days.suffix(4).map(\.value), [nil, 0, nil, 32])
        XCTAssertEqual(fiber.target, GoalCoach.Habits.fiberGoal)
        XCTAssertEqual(food.intake["2026-12-13"]?.grams, 3)
        XCTAssertEqual(CalorieBreakdown.average(d, now: now)?.fiber, 16)
    }

    func testLateSnackUsesSameDayInTodayAndTrendsWithoutServerRows() throws {
        let zone = LogTime.zone, cutoff = LogTime.foodDayStartHour
        defer { LogTime.use(zone: zone); LogTime.use(foodDayStartHour: cutoff) }
        LogTime.use(zone: try XCTUnwrap(TimeZone(identifier: "America/Chicago")))
        LogTime.use(foodDayStartHour: 3)
        let now = try XCTUnwrap(LogTime.parse("2026-12-16T01:30:00-06:00"))
        let d = try Dashboard.decode(Data(#"{"meals":[{"eaten_at":"2026-12-16T01:00:00-06:00","fiber_g":5.5}]}"#.utf8))
        let f = Analytics.Trends.foodTrends(d, now: now, calorieTarget: nil, proteinTarget: nil)
        XCTAssertEqual(f.logged, ["2026-12-15"])
        XCTAssertEqual(f.fiber?.days.last?.value, 5.5)
        XCTAssertEqual(GoalCoach.habits(d, now: now).fiberG, 5.5)
        XCTAssertEqual(Analytics.totals(on: LogTime.foodDayKey(now), d)?.fiberG, 5.5)
    }

    func testNoFiberDoesNotMakeAnEmptyChartOrChangeEnergy() throws {
        let d = try Dashboard.decode(Data(#"{"meals":[{"eaten_at":"2026-12-14T12:30:00-06:00","calories":120,"carbs_g":30}]}"#.utf8))
        let food = Analytics.Trends.foodTrends(d, now: LogTime.noon("2026-12-14"), calorieTarget: nil, proteinTarget: nil)
        XCTAssertNil(food.fiber)
        var items = d.meals
        let original = try XCTUnwrap(CalorieBreakdown.make(meals: items, totals: nil))
        XCTAssertNil(original.fiber)
        items[0].fiberG = 5
        let updated = try XCTUnwrap(CalorieBreakdown.make(meals: items, totals: nil))
        XCTAssertEqual(original.calories, updated.calories)
        XCTAssertEqual(original.macros, updated.macros)
        XCTAssertEqual(updated.fiber, 5)
    }

    func testFiberInputValidationAndMealPayload() throws {
        XCTAssertTrue(MLNum.validFiber("", max: 200))
        XCTAssertTrue(MLNum.validFiber("0", max: 200))
        XCTAssertTrue(MLNum.validFiber("2,5", max: 200))
        for raw in ["-1", "abc", "inf", "200.1"] { XCTAssertFalse(MLNum.validFiber(raw, max: 200)) }
        XCTAssertFalse(MLNum.validFiber("151", max: 150))
        let estimate = MealAI.parse(#"{"items":[{"item":"Oats","fiber_g":4.2}]}"#)
        var item = try XCTUnwrap(estimate.items.first)
        XCTAssertEqual(item.fiberG, 4.2)
        item.fiberG = MLNum.double("2,5")
        XCTAssertEqual(item.payload["fiber_g"] as? Double, 2.5)
        XCTAssertNil(MealItem(item: "Tea").payload["fiber_g"])
        XCTAssertEqual(MealItem(item: "Tea", fiberG: 0).payload["fiber_g"] as? Double, 0)
    }
}
