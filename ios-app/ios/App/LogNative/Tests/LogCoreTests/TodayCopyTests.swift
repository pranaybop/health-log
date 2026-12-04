import XCTest
@testable import LogCore
@testable import LogUI

final class TodayCopyTests: XCTestCase {
    let now = LogTime.parse("2026-11-24T12:00:00-06:00")!

    func testGoalLineUsesTheJourneyDirection() {
        XCTAssertEqual(TodayHero.goalLine(currentLb: 210, goal: 215, losing: true), "You’re at or below your goal weight.")
        XCTAssertEqual(TodayHero.goalLine(currentLb: 215, goal: 215, losing: true), "You’re at or below your goal weight.")
        XCTAssertNil(TodayHero.goalLine(currentLb: 220, goal: 215, losing: true))
        XCTAssertNil(TodayHero.goalLine(currentLb: 190, goal: 210, losing: false))
        XCTAssertEqual(TodayHero.goalLine(currentLb: 210, goal: 210, losing: false), "You’re at or above your goal weight.")
        XCTAssertEqual(TodayHero.goalLine(currentLb: 220, goal: 210, losing: false), "You’re at or above your goal weight.")
    }

    func testWeighInLineBranchesOnTheSignOfWeekly() {
        let loss = TodayHero.weighInLine(goal: 215, losing: true, pace: pace(weekly: -2, fitted: 238.6), now: now)
        XCTAssertEqual(loss, "At your pace over the last 4 weeks of weigh-ins, 215 lb lands around Mon, Feb 15, 2027.")

        let gain = TodayHero.weighInLine(goal: 210, losing: false, pace: pace(weekly: 1.5, fitted: 190), now: now)
        XCTAssertEqual(gain, "At your pace over the last 4 weeks of weigh-ins, 210 lb lands around Thu, Feb 25, 2027.")

        XCTAssertEqual(TodayHero.weighInLine(goal: 215, losing: true, pace: pace(weekly: 1.2, fitted: 230), now: now),
                       "Your last 4 weeks of weigh-ins are up, so there’s no arrival date yet.")
        XCTAssertEqual(TodayHero.weighInLine(goal: 210, losing: false, pace: pace(weekly: -1.2, fitted: 190), now: now),
                       "Your last 4 weeks of weigh-ins are down, so there’s no arrival date yet.")
        XCTAssertEqual(TodayHero.weighInLine(goal: 215, losing: true, pace: pace(weekly: 0, fitted: 230), now: now),
                       "Your last 4 weeks of weigh-ins are flat, so there’s no arrival date yet.")
        XCTAssertEqual(TodayHero.weighInLine(goal: 215, losing: true, pace: pace(weekly: -0.1, fitted: 230), now: now),
                       "Your last 4 weeks of weigh-ins are flat, so there’s no arrival date yet.")
        XCTAssertEqual(TodayHero.weighInLine(goal: 210, losing: false, pace: pace(weekly: 0.1, fitted: 190), now: now),
                       "Your last 4 weeks of weigh-ins are flat, so there’s no arrival date yet.")
        XCTAssertEqual(TodayHero.weighInLine(goal: 215, losing: true, pace: nil, now: now),
                       "A few more weigh-ins over the next week will show your pace.")
        XCTAssertEqual(TodayHero.weighInLine(goal: 215, losing: true, pace: pace(weekly: -1, fitted: 200), now: now),
                       "Your last 4 weeks of weigh-ins are down, so there’s no arrival date yet.")
    }

    func testLowReadinessHeadlineHasNoDay() {
        let low = readiness(3)
        XCTAssertEqual(TodayReadiness(day: low, week: [], isToday: false).headline, "Take it easier")
        XCTAssertEqual(TodayReadiness(day: low, week: [], isToday: true).headline, "Take it easier")
        XCTAssertEqual(low.band, "Take it easier")
        XCTAssertEqual(TodayReadiness(day: readiness(4), week: [], isToday: false).headline, "A bit below your normal")
    }

    private func pace(weekly: Double, fitted: Double) -> WeightPace {
        WeightPace(weekly: weekly, fittedNow: fitted, count: 8)
    }

    private func readiness(_ score: Double) -> Readiness.Day {
        Readiness.Day(key: "2026-11-01", score: score, parts: [], daysSinceDose: nil, calories: nil, weightTrend: nil)
    }
}
