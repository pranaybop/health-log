import XCTest
@testable import LogCore
@testable import LogUI

final class StrengthOnCutTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_795_647_600) // 2026-11-25 23:00 UTC
    let lbPerKg = 2.2046226218

    typealias SetSpec = (type: String, kg: Double, reps: Int)

    private func workout(_ id: String, daysAgo: Double, _ exercises: [(id: String, title: String, sets: [SetSpec])]) -> String {
        let start = now.addingTimeInterval(-daysAgo * 86_400)
        let iso = ISO8601DateFormatter()
        let ex = exercises.map { e in
            let sets = e.sets.map { #"{"type":"\#($0.type)","weight_kg":\#($0.kg),"reps":\#($0.reps)}"# }.joined(separator: ",")
            return #"{"exercise_template_id":"\#(e.id)","title":"\#(e.title)","sets":[\#(sets)]}"#
        }.joined(separator: ",")
        return #"{"id":"\#(id)","title":"Strength","start_time":"\#(iso.string(from: start))","end_time":"\#(iso.string(from: start.addingTimeInterval(3600)))","exercises":[\#(ex)]}"#
    }

    private func decode(_ workouts: [String]) throws -> [HevyWorkout] {
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode([HevyWorkout].self, from: Data("[\(workouts.joined(separator: ","))]".utf8))
    }

    private func point(daysAgo: Double, trend: Double) -> WeightPoint {
        WeightPoint(at: now.addingTimeInterval(-daysAgo * 86_400), lb: trend, trend: trend)
    }

    func testEpleyEstimate() {
        XCTAssertEqual(StrengthOnCut.oneRepMax(weightLb: 100, reps: 1), 100)
        XCTAssertEqual(StrengthOnCut.oneRepMax(weightLb: 100, reps: 10) ?? 0, 133.333, accuracy: 0.001)
        XCTAssertNil(StrengthOnCut.oneRepMax(weightLb: 100, reps: 13), "high reps estimate poorly")
        XCTAssertNil(StrengthOnCut.oneRepMax(weightLb: 100, reps: 0))
        XCTAssertNil(StrengthOnCut.oneRepMax(weightLb: 0, reps: 5), "bodyweight sets have no load to compare")
    }

    func testHoldingOnACut() throws {
        let hevy = try decode([
            workout("a", daysAgo: 30, [("squat", "Squat", [("warmup", 150, 1), ("normal", 100, 1)]),
                                        ("bench", "Bench Press", [("normal", 80, 1), ("normal", 90, 15)])]),
            workout("b", daysAgo: 5, [("squat", "Squat", [("normal", 101, 1)]),
                                       ("bench", "Bench Press", [("normal", 79, 1)]),
                                       ("curl", "Curl", [("normal", 20, 8)])]),
        ])
        let weights = [point(daysAgo: 36, trend: 200), point(daysAgo: 20, trend: 198), point(daysAgo: 1, trend: 195)]
        let s = try XCTUnwrap(StrengthOnCut.make(hevy, weights: weights, now: now))
        XCTAssertEqual(s.lifts.map(\.title), ["Bench Press", "Squat"], "curl only trained recently; ties sort by name")
        XCTAssertEqual(s.lifts[1].before, 100 * lbPerKg, accuracy: 0.001, "warmup and 15-rep sets don't count")
        XCTAssertEqual(s.lifts[1].change, 0.01, accuracy: 1e-9)
        XCTAssertEqual(s.weightChange ?? 0, -0.025, accuracy: 1e-9)
        XCTAssertEqual(s.verdict, .holding)
        XCTAssertEqual(StrengthOnCutView.headline(s), "Strength is holding on this cut.")
        XCTAssertEqual(StrengthOnCutView.detail(s),
                       "Your top lifts are level with the 3 weeks before, while your weight is down 2.5% over 5 weeks.")
        XCTAssertEqual(StrengthOnCutView.row(s.lifts[1]), "220 → 223 lb (+1%)")
    }

    func testSlippingSaysWhatUsuallyHelps() throws {
        let hevy = try decode([
            workout("a", daysAgo: 25, [("dl", "Deadlift", [("normal", 140, 5)])]),
            workout("b", daysAgo: 2, [("dl", "Deadlift", [("normal", 133, 5)])]),
        ])
        let s = try XCTUnwrap(StrengthOnCut.make(hevy, weights: [], now: now))
        XCTAssertEqual(s.change, -0.05, accuracy: 1e-9)
        XCTAssertEqual(s.verdict, .slipping)
        XCTAssertNil(s.weightChange)
        XCTAssertEqual(StrengthOnCutView.headline(s), "Strength is slipping.")
        XCTAssertEqual(StrengthOnCutView.detail(s),
                       "Your top lift is down 5% vs the 3 weeks before. Hitting your protein target and keeping the weights heavy usually helps.")
    }

    func testClimbingAndTopThreeByHowOftenTrained() throws {
        let hevy = try decode([
            workout("1", daysAgo: 28, [("a", "A", [("normal", 100, 1)]), ("b", "B", [("normal", 100, 1)]),
                                        ("c", "C", [("normal", 100, 1)]), ("d", "D", [("normal", 100, 1)])]),
            workout("2", daysAgo: 21, [("a", "A", [("normal", 100, 1)]), ("b", "B", [("normal", 100, 1)]),
                                        ("c", "C", [("normal", 100, 1)])]),
            workout("3", daysAgo: 7, [("a", "A", [("normal", 104, 1)]), ("b", "B", [("normal", 104, 1)]),
                                       ("c", "C", [("normal", 104, 1)]), ("d", "D", [("normal", 50, 1)])]),
            workout("old", daysAgo: 40, [("d", "D", [("normal", 100, 1)]), ("d", "D", [("normal", 100, 1)])]),
        ])
        let s = try XCTUnwrap(StrengthOnCut.make(hevy, weights: [point(daysAgo: 30, trend: 180), point(daysAgo: 0, trend: 181)], now: now))
        XCTAssertEqual(s.lifts.map(\.id), ["a", "b", "c"], "D was trained less often in the window; the 40-day-old session is outside it")
        XCTAssertEqual(s.verdict, .climbing)
        XCTAssertEqual(s.weightChange ?? 0, 1.0 / 180, accuracy: 1e-9, "first weigh-in inside the window, 30 days back")
        XCTAssertEqual(StrengthOnCutView.headline(s), "Strength is climbing.")
        XCTAssertEqual(StrengthOnCutView.detail(s),
                       "Your top lifts are up 4% on average vs the 3 weeks before, while your weight is up 0.6% over 5 weeks.")
    }

    func testNoComparisonWithoutBothWindows() throws {
        let hevy = try decode([workout("a", daysAgo: 3, [("squat", "Squat", [("normal", 100, 5)])])])
        XCTAssertNil(StrengthOnCut.make(hevy, weights: [], now: now))
        XCTAssertNil(StrengthOnCut.make([], weights: [], now: now))
    }
}
