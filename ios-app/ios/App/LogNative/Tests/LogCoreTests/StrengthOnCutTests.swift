// The liftTrends, strengthVerdict and e1rm cases are ported from openNutrition by Duarte Santos
// (https://github.com/DuarteSantos8/openNutrition), tests/unit/training.test.ts.
// openNutrition, Copyright (C) 2026 Duarte Santos, is licensed under the GNU AGPL v3.0 or later.
// This file is a work based on it and is under the same licence.

import XCTest
@testable import LogCore
@testable import LogUI

final class StrengthOnCutTests: XCTestCase {
    /// 2026-10-31 18:00 UTC, 13:00 in Chicago.
    let now = Date(timeIntervalSince1970: 1_793_469_600)
    let lbPerKg = 2.2046226218

    typealias SetSpec = (type: String, kg: Double, reps: Int)

    /// A Hevy session at noon (UTC-5) on `day`.
    private func workout(_ id: String, _ day: String, _ exercises: [(id: String, title: String, sets: [SetSpec])]) -> String {
        let ex = exercises.map { e in
            let sets = e.sets.map { #"{"type":"\#($0.type)","weight_kg":\#($0.kg),"reps":\#($0.reps)}"# }.joined(separator: ",")
            return #"{"exercise_template_id":"\#(e.id)","title":"\#(e.title)","sets":[\#(sets)]}"#
        }.joined(separator: ",")
        return #"{"id":"\#(id)","title":"Strength","start_time":"\#(day)T12:00:00-05:00","end_time":"\#(day)T13:00:00-05:00","exercises":[\#(ex)]}"#
    }

    /// One single at `kg` (a one-rep set's estimate is the weight itself).
    private func single(_ id: String, _ kg: Double) -> (id: String, title: String, sets: [SetSpec]) {
        (id, id.uppercased(), [("normal", kg, 1)])
    }

    private func decode(_ workouts: [String]) throws -> [HevyWorkout] {
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode([HevyWorkout].self, from: Data("[\(workouts.joined(separator: ","))]".utf8))
    }

    private func point(_ day: String, trend: Double) -> WeightPoint {
        WeightPoint(at: LogTime.noon(day), lb: trend, trend: trend)
    }

    private func lift(pct: Double) -> StrengthOnCut.LiftChange {
        .init(id: "a", title: "A", before: 100, recent: 100, pct: pct)
    }

    func testEpleyLikeOpenGymAndRefusesHighReps() {
        XCTAssertEqual(StrengthOnCut.oneRepMax(weightLb: 100, reps: 1), 100)
        XCTAssertEqual(StrengthOnCut.oneRepMax(weightLb: 100, reps: 5) ?? 0, 116.67, accuracy: 0.01)
        XCTAssertNil(StrengthOnCut.oneRepMax(weightLb: 100, reps: 13))
        XCTAssertNil(StrengthOnCut.oneRepMax(weightLb: 0, reps: 5))
    }

    func testComparesTheLastTwoWeeksWithTheThreeBeforeLiftsTrainedInBothOnly() throws {
        let hevy = try decode([
            workout("1", "2026-10-01", [single("a", 100), single("b", 80)]),
            workout("2", "2026-10-08", [single("a", 102)]),
            workout("3", "2026-10-25", [single("a", 97), single("c", 50)]),
            workout("4", "2026-10-29", [single("a", 98)]),
            workout("5", "2026-08-01", [single("b", 200)]),
        ])
        let s = try XCTUnwrap(StrengthOnCut.make(hevy, weights: [], now: now))
        XCTAssertEqual(s.lifts.map(\.id), ["a"])
        XCTAssertEqual(s.lifts[0].before, 224.9, "102 kg")
        XCTAssertEqual(s.lifts[0].recent, 216.1, "98 kg")
        XCTAssertEqual(s.lifts[0].pct, -3.9)
        XCTAssertEqual(s.verdict, .slipping)
        XCTAssertEqual(StrengthOnCut.verdict([lift(pct: 1)]), .holding)
        XCTAssertEqual(StrengthOnCut.verdict([lift(pct: 4)]), .climbing)
        XCTAssertNil(StrengthOnCut.verdict([]))
        XCTAssertEqual(StrengthOnCutView.line(s),
                       "Your lifts are down, but the diet is not cutting hard. Sleep, stress or a tough block?")
        XCTAssertEqual(StrengthOnCutView.row(s.lifts[0]), "Best estimate 225 lb → 216 lb")
        XCTAssertEqual(StrengthOnCutView.pct(s.lifts[0]), "−3.9%")
    }

    func testWindowsAreCalendarDays() throws {
        // today 10-31: now is 10-18…10-31, before is 09-26…10-17.
        let hevy = try decode([
            workout("1", "2026-09-25", [single("a", 300)]),
            workout("2", "2026-09-26", [single("a", 100)]),
            workout("3", "2026-10-17", [single("a", 101)]),
            workout("4", "2026-10-18", [single("a", 103)]),
            workout("5", "2026-11-01", [single("a", 300)]),
        ])
        let s = try XCTUnwrap(StrengthOnCut.make(hevy, weights: [], now: now))
        XCTAssertEqual(s.lifts[0].before, (101 * lbPerKg * 10).rounded() / 10)
        XCTAssertEqual(s.lifts[0].recent, (103 * lbPerKg * 10).rounded() / 10)
        XCTAssertEqual(s.lifts[0].pct, 2)
        XCTAssertEqual(s.verdict, .holding)
    }

    func testWarmupsAndHighRepSetsDoNotCountAndAHoldOnACutSaysSo() throws {
        let hevy = try decode([
            workout("1", "2026-10-05", [("squat", "Squat", [("warmup", 150, 1), ("normal", 100, 1), ("normal", 140, 15)])]),
            workout("2", "2026-10-28", [("squat", "Squat", [("normal", 101, 1)])]),
        ])
        let weights = [point("2026-09-25", trend: 200), point("2026-10-30", trend: 195)]
        let s = try XCTUnwrap(StrengthOnCut.make(hevy, weights: weights, now: now))
        XCTAssertEqual(s.lifts[0].before, 220.5)
        XCTAssertEqual(s.lifts[0].pct, 1)
        XCTAssertEqual(s.weightChange ?? 0, -0.025, accuracy: 1e-9)
        XCTAssertEqual(s.verdict, .holding)
        XCTAssertEqual(StrengthOnCutView.line(s), "Strength is holding while the weight comes off. That is exactly the goal.")
        XCTAssertEqual(StrengthOnCutView.pct(s.lifts[0]), "+1.0%")
    }

    func testTopThreeByHowOftenTrainedFirstSeenOnATie() throws {
        let hevy = try decode([
            workout("1", "2026-10-03", [single("d", 100), single("c", 100), single("b", 100), single("a", 100)]),
            workout("2", "2026-10-10", [single("a", 100), single("b", 100), single("c", 100)]),
            workout("3", "2026-10-24", [single("a", 104), single("b", 104), single("c", 104), single("d", 50)]),
        ])
        let s = try XCTUnwrap(StrengthOnCut.make(hevy, weights: [point("2026-09-28", trend: 180), point("2026-10-31", trend: 179)], now: now))
        XCTAssertEqual(s.lifts.map(\.id), ["c", "b", "a"], "d was trained less often; c came before b and a in the first session")
        XCTAssertEqual(s.verdict, .climbing)
        XCTAssertEqual(StrengthOnCutView.line(s), "Your lifts are going up. Whatever is on your plate, it works.")
    }

    func testSlippingOnACut() throws {
        let hevy = try decode([
            workout("1", "2026-10-06", [("dl", "Deadlift", [("normal", 140, 5)])]),
            workout("2", "2026-10-29", [("dl", "Deadlift", [("normal", 133, 5)])]),
        ])
        let s = try XCTUnwrap(StrengthOnCut.make(hevy, weights: [point("2026-09-26", trend: 200), point("2026-10-31", trend: 192)], now: now))
        XCTAssertEqual(s.lifts[0].pct, -5)
        XCTAssertEqual(StrengthOnCutView.line(s),
                       "Your lifts are slipping on this cut. A slower pace usually protects strength, and the scale still moves.")
    }

    func testNoComparisonWithoutBothWindows() throws {
        let hevy = try decode([workout("a", "2026-10-28", [("squat", "Squat", [("normal", 100, 5)])])])
        XCTAssertNil(StrengthOnCut.make(hevy, weights: [], now: now))
        XCTAssertNil(StrengthOnCut.make([], weights: [], now: now))
    }
}
