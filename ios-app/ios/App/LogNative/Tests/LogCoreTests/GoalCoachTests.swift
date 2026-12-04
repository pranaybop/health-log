import XCTest
@testable import LogCore

final class GoalCoachTests: XCTestCase {
    var d: Dashboard { LogCoreTests.dashboard }
    let clock = LogTime.parse("2026-11-24T23:20:00-06:00")!

    func testWeeklyCheckin() throws {
        let pts = Analytics.smoothWeights(d)
        let c = try XCTUnwrap(GoalCoach.weeklyCheckin(d, points: pts, currentTarget: 2100, now: clock))
        XCTAssertEqual(c.week, "2026-11-16")
        XCTAssertEqual(c.loggedDays, 5)
        XCTAssertEqual(c.intake ?? 0, 2177.6, accuracy: 1e-9)
        XCTAssertEqual(c.scaleWeekly ?? 0, -2.7863090082321946, accuracy: 1e-9)
        XCTAssertEqual(c.foodWeekly ?? 0, -1.1497657945937798, accuracy: 1e-9)
        // The plan says 1,850; from a 2,100 target it moves at most 150.
        XCTAssertEqual(c.target, 1950)
        XCTAssertTrue(c.disagree)
        let fresh = try XCTUnwrap(GoalCoach.weeklyCheckin(d, points: pts, currentTarget: nil, now: clock))
        XCTAssertEqual(fresh.target, 1850)
    }

    func testProteinAndHabits() {
        XCTAssertEqual(GoalCoach.proteinTarget(goalLb: 215), 135)
        XCTAssertEqual(GoalCoach.proteinTarget(goalLb: 235), 150)
        let h = GoalCoach.habits(d, now: clock)
        XCTAssertEqual(h.strength, 1)
        XCTAssertNil(h.waterOz)
        XCTAssertEqual(h.fiberG, 8)
    }

    func testMaintenance() throws {
        XCTAssertNil(GoalCoach.maintenance(d, points: Analytics.smoothWeights(d)))
        // 240 down to 234 over 30 days, then back up to 239 over the next 20: the trend reached the 236 goal and lags the regain, so it's still in range.
        var rows: [String] = []
        for i in 0..<50 {
            let lb = i < 30 ? 240 - Double(i) * 0.2 : 234 + Double(i - 29) * 0.25
            let at = LogTime.noon("2026-10-01").addingTimeInterval(Double(i) * 86400)
            rows.append(#"{"measured_at":"\#(ISO8601DateFormatter().string(from: at))","weight_lb":\#(lb)}"#)
        }
        let json = #"{"profile":{"start_weight_lb":240,"goal_weight_lb":236},"weights":[\#(rows.joined(separator: ","))]}"#
        let dd = try Dashboard.decode(Data(json.utf8))
        let hold = try XCTUnwrap(GoalCoach.maintenance(dd, points: Analytics.smoothWeights(dd)))
        XCTAssertEqual(hold.goalLb, 236)
        XCTAssertEqual(hold.offset, 1.5506217097341448, accuracy: 1e-6)
        XCTAssertTrue(hold.inBand)
        XCTAssertFalse(GoalCoach.Maintenance(goalLb: 236, trendLb: 239.5, band: 3, offset: 3.5).inBand)

        // Weigh-ins below the goal from before the first GLP-1 shot don't count as reaching it.
        let old = #"{"measured_at":"2025-06-01T12:00:00Z","weight_lb":230},{"measured_at":"2025-06-08T12:00:00Z","weight_lb":230}"#
        let now = #"{"measured_at":"2026-11-20T12:00:00Z","weight_lb":260},{"measured_at":"2026-11-27T12:00:00Z","weight_lb":259}"#
        let dose = #"{"taken_at":"2026-11-01T12:00:00Z","compound":"tirzepatide","dose_mg":2.5}"#
        let past = try Dashboard.decode(Data(#"{"profile":{"start_weight_lb":265,"goal_weight_lb":235},"weights":[\#(old),\#(now)],"doses":[\#(dose)]}"#.utf8))
        XCTAssertNil(GoalCoach.maintenance(past, points: Analytics.smoothWeights(past)))
    }

    func testSwitchReview() throws {
        let pts = Analytics.smoothWeights(d)
        XCTAssertNil(GoalCoach.switchReview(d, points: pts, now: clock))
        let r = try XCTUnwrap(GoalCoach.switchReview(d, points: pts, now: LogTime.parse("2026-12-21T20:00:00-06:00")!))
        XCTAssertEqual(r.daysSince, 15)
        XCTAssertEqual(r.noiseBefore ?? 0, 3.3333333333333335, accuracy: 1e-9)
        XCTAssertNil(r.noiseAfter)
        XCTAssertEqual(r.paceBefore ?? 0, -0.7590251968089174, accuracy: 1e-9)
    }

    func testStrengthActivities() throws {
        let w = try JSONDecoder().decode([Workout].self, from: Data(#"[{"activity":"Traditional Strength Training"},{"activity":"running"},{"activity":"functional strength training"},{"activity":"Strength training","source":"manual"},{"activity":"Core training","source":"manual"}]"#.utf8))
        XCTAssertEqual(w.map(GoalCoach.isStrength), [true, false, true, true, true])
    }
}
