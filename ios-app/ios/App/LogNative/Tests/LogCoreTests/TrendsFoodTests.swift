import XCTest
@testable import LogCore
@testable import LogUI

/// Food trends and Today use the same saved goals until a suggestion is accepted.
final class TrendsFoodTests: XCTestCase {
    var d: Dashboard { LogCoreTests.dashboard }
    let clock = LogTime.noon("2026-11-24")

    func testSuggestionsAloneDoNotCreateGoalLinesOrCounts() throws {
        let saved = Analytics.targets(d)
        XCTAssertNil(saved.calories)
        XCTAssertNil(saved.protein)
        let points = Analytics.smoothWeights(d)
        XCTAssertNotNil(GoalCoach.weeklyCheckin(d, points: points, currentTarget: nil, now: clock))

        let model = TrFoodModel(d, now: clock)
        let calories = try XCTUnwrap(model.trends.calories)
        let protein = try XCTUnwrap(model.trends.protein)
        XCTAssertNil(model.calorieTarget)
        XCTAssertNil(calories.target)
        XCTAssertNil(protein.target)
        XCTAssertFalse(calories.readoutSub.contains("goal"))
        XCTAssertFalse(protein.readoutSub.contains("goal"))
        XCTAssertNil(model.targetDensity)
    }

    func testSavedGoalsOverrideAnUnacceptedWeeklySuggestion() throws {
        var copy = d
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        copy.goals.append(try decoder.decode(Goal.self, from: Data(#"{"kind":"calories","target":2100,"status":"active"}"#.utf8)))
        copy.goals.append(try decoder.decode(Goal.self, from: Data(#"{"kind":"protein","target":160,"status":"active"}"#.utf8)))
        let clock = try XCTUnwrap(LogTime.parse("2026-11-24T23:20:00-06:00"))
        let points = Analytics.smoothWeights(copy)
        let checkin = try XCTUnwrap(GoalCoach.weeklyCheckin(copy, points: points, currentTarget: 2100, now: clock))
        XCTAssertEqual(checkin.target, 1950)

        let model = TrFoodModel(copy, now: clock)
        XCTAssertEqual(model.calorieTarget, 2100)
        XCTAssertEqual(model.trends.calories?.target, 2100)
        XCTAssertEqual(model.trends.protein?.target, 160)
        XCTAssertEqual(model.targetDensity, CalorieBreakdown.targetDensity(protein: 160, calories: 2100))

        let index = try XCTUnwrap(copy.goals.firstIndex { $0.kind == "calories" })
        copy.goals[index].target = checkin.target
        let accepted = TrFoodModel(copy, now: clock)
        XCTAssertEqual(accepted.trends.calories?.target, checkin.target)
        XCTAssertEqual(accepted.trends.protein?.target, 160)
    }

    func testOnlyDaysWithThatNutrientCountAndTheProteinTilesAgree() throws {
        let data = try Dashboard.decode(Data(#"""
            {"goals":[{"kind":"calories","target":2100},{"kind":"protein","target":160}],
             "daily_totals":[
                {"date":"2026-10-25","calories":1500,"protein_g":100},
                {"date":"2026-11-22","calories":2000,"protein_g":160},
                {"date":"2026-11-23","calories":2100},
                {"date":"2026-11-24","calories":2200,"protein_g":120},
                {"date":"2026-11-25","calories":2300,"protein_g":300}]}
            """#.utf8))
        let model = TrFoodModel(data, now: clock)
        let calories = try XCTUnwrap(model.trends.calories)
        XCTAssertEqual(calories.days.count, 30)
        XCTAssertEqual(calories.days.first?.key, "2026-10-26")
        XCTAssertEqual(calories.days.last?.key, "2026-11-24")
        XCTAssertEqual(calories.readoutSub, "2 of 3 logged days at or under goal")
        XCTAssertEqual(model.trends.protein?.readoutSub, "1 of 2 logged days at or above goal")
        XCTAssertEqual(model.trends.protein?.average, 140)
        XCTAssertEqual(model.protein?.tiles.first?.value, "1 of 2")
        XCTAssertNil(model.trends.fiber)
    }

    func testSingleDayCanShowAChartWithoutFillingMissingMetrics() throws {
        let data = try Dashboard.decode(Data(#"{"daily_totals":[{"date":"2026-11-24","calories":700}]}"#.utf8))
        let model = TrFoodModel(data, now: clock)
        XCTAssertEqual(model.trends.calories?.average, 700)
        XCTAssertNil(model.trends.protein)
        XCTAssertNil(model.protein)
        XCTAssertNil(model.trends.fiber)
    }

    func testFiberReadoutSeparatesPartialMissingAndExplicitZero() {
        func readout(_ values: [Double?]) -> TrScrub {
            let intake = FiberIntake(items: values)
            let day = TrendsCalc.Column(key: "2026-11-24", value: intake.completeGrams)
            return TrFoodTrendsCard.readout(day, metric: .fiber, intake: intake)
        }
        XCTAssertEqual(readout([nil]).main, "Not logged")
        XCTAssertEqual(readout([0]).main, "0 g")
        XCTAssertTrue(readout([0]).sub.contains("Complete"))
        XCTAssertEqual(readout([nil, 3.5]).main, "At least 3.5 g")
        XCTAssertTrue(readout([nil, 3.5]).sub.contains("Partial"))
    }
}
