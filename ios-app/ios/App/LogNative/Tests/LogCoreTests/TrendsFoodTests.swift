import XCTest
@testable import LogCore
@testable import LogUI

/// Trends › Food draws GoalCoach's targets, not a second coach and not the raw saved goals.
final class TrendsFoodTests: XCTestCase {
    var d: Dashboard { LogCoreTests.dashboard }
    let clock = LogTime.parse("2026-11-24T23:20:00-06:00")!

    func testFoodTargetsComeFromGoalCoach() throws {
        let saved = Analytics.targets(d)
        XCTAssertNil(saved.calories)
        XCTAssertNil(saved.protein)

        let model = TrFoodModel(d, now: clock)
        let points = Analytics.smoothWeights(d)
        let checkin = try XCTUnwrap(GoalCoach.weeklyCheckin(d, points: points, currentTarget: nil, now: clock))
        let protein = GoalCoach.proteinTarget(goalLb: try XCTUnwrap(d.profile?.goalWeightLb))

        XCTAssertEqual(model.calorieTarget, checkin.target)
        XCTAssertEqual(model.trends.calories?.target, checkin.target)
        XCTAssertEqual(model.trends.protein?.target, protein)
        XCTAssertEqual(model.targetDensity, CalorieBreakdown.targetDensity(protein: protein, calories: checkin.target))
    }

    func testSavedGoalsDoNotOverrideTheCoach() throws {
        var copy = d
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        copy.goals.append(try decoder.decode(Goal.self, from: Data(#"{"kind":"calories","target":2100,"status":"active"}"#.utf8)))
        copy.goals.append(try decoder.decode(Goal.self, from: Data(#"{"kind":"protein","target":160,"status":"active"}"#.utf8)))
        XCTAssertEqual(Analytics.targets(copy).calories, 2100)
        XCTAssertEqual(Analytics.targets(copy).protein, 160)

        let model = TrFoodModel(copy, now: clock)
        let points = Analytics.smoothWeights(copy)
        let checkin = try XCTUnwrap(GoalCoach.weeklyCheckin(copy, points: points, currentTarget: 2100, now: clock))
        XCTAssertEqual(checkin.target, 1950)
        XCTAssertEqual(model.calorieTarget, 1950)
        XCTAssertEqual(model.trends.calories?.target, 1950)
        XCTAssertEqual(model.trends.protein?.target, GoalCoach.proteinTarget(goalLb: 215))
        XCTAssertNotEqual(model.trends.protein?.target, 160)
    }
}
