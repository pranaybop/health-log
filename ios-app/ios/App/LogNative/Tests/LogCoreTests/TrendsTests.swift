import XCTest
@testable import LogCore

final class TrendsTests: XCTestCase {
    typealias T = Analytics.Trends
    static var dashboard: Dashboard = {
        let url = Bundle.module.url(forResource: "demo", withExtension: "json", subdirectory: "Fixtures")!
        return try! Dashboard.decode(Data(contentsOf: url))
    }()
    let now = LogTime.parse("2026-11-24T23:20:00-06:00")!
    var d: Dashboard { Self.dashboard }

    func testSummaryDistinguishesEmptySeriesFromRecordedData() throws {
        let empty = try Dashboard.decode(Data(#"{"health_metrics":{"steps":[]},"goals":[]}"#.utf8))
        XCTAssertFalse(empty.hasTrendRecords)
        let historical = try Dashboard.decode(Data(#"{"workout_count":1}"#.utf8))
        XCTAssertTrue(historical.hasTrendRecords)
        XCTAssertTrue(d.hasTrendRecords)
    }

    func testMaintenance() {
        let m = T.maintenance(d, now: now)
        XCTAssertEqual(m.burn.count, 27)
        XCTAssertEqual(m.logged.count, 21)
        XCTAssertEqual(m.weighIns, 23)
        XCTAssertEqual(m.watch ?? 0, 2833, accuracy: 1e-9)
        XCTAssertEqual(m.intake ?? 0, 2081.7619047619046, accuracy: 1e-6)
        XCTAssertEqual(m.rate ?? 0, -1.3414419850699701, accuracy: 1e-6)
        XCTAssertEqual(m.fromLogs ?? 0, 2752.48289729689, accuracy: 1e-4)
    }

    private func weighIns(_ items: [(String, Double)]) -> String {
        items.enumerated().map { i, w in
            #"{"id":"w\#(i)","measured_at":"\#(w.0)T08:00:00-06:00","weight_lb":\#(w.1)}"#
        }.joined(separator: ",")
    }

    private func days(from: String, count: Int) -> [String] {
        (0..<count).map { LogTime.shift(from, $0) }
    }

    /// Weigh-ins resume after months off: the old weight is not spread over 28 days.
    func testTrendRateAfterGapUsesTheDaysItCovers() throws {
        let old = days(from: "2026-06-01", count: 10).map { ($0, 250.0) }
        let short = days(from: "2026-11-15", count: 10).map { ($0, 230.0) }
        let d1 = try Dashboard.decode(Data(#"{"weights":[\#(weighIns(old + short))]}"#.utf8))
        XCTAssertNil(Analytics.trendRate(Analytics.smoothWeights(d1), days: 28), "9 days back is too short to call a rate")

        let resumed = days(from: "2026-11-01", count: 24).enumerated().map { ($0.element, 230.0 - Double($0.offset) * 0.2) }
        let d2 = try Dashboard.decode(Data(#"{"weights":[\#(weighIns(old + resumed))]}"#.utf8))
        let sm = Analytics.smoothWeights(d2)
        let rate = try XCTUnwrap(Analytics.trendRate(sm, days: 28))
        XCTAssertLessThan(abs(rate), 2, "a resumed log must not read as a 5 lb/week loss")
    }

    func testMaintenanceAfterGapStaysBelievable() throws {
        let now = LogTime.parse("2026-11-24T23:20:00-06:00")!
        let old = days(from: "2026-06-01", count: 10).map { ($0, 250.0) }
        let resumed = days(from: "2026-11-08", count: 16).map { ($0, 230.0) }
        let food = days(from: "2026-10-27", count: 28).map { #"{"date":"\#($0)","calories":2000}"# }.joined(separator: ",")
        let d = try Dashboard.decode(Data(#"{"weights":[\#(weighIns(old + resumed))],"daily_totals":[\#(food)]}"#.utf8))
        let m = T.maintenance(d, now: now)
        // Steady weight on 2,000 a day: maintenance is about 2,000, not 2,000 + 20 lb / 28 days.
        let est = try XCTUnwrap(m.fromLogs)
        XCTAssertEqual(est, 2000, accuracy: 150)
    }

    func testImplausibleLogEstimateFallsBackToWatchBurn() throws {
        let now = LogTime.parse("2026-11-24T23:20:00-06:00")!
        let gain = days(from: "2026-10-20", count: 35).enumerated().map { ($0.element, 200.0 + Double($0.offset) * 0.7) }
        let window = days(from: "2026-10-27", count: 28)
        let food = window.map { #"{"date":"\#($0)","calories":1500}"# }.joined(separator: ",")
        let burn = window.map { #"["\#($0)",2500]"# }.joined(separator: ",")
        let d = try Dashboard.decode(Data(#"{"weights":[\#(weighIns(gain))],"daily_totals":[\#(food)],"health_metrics":{"total_kcal":[\#(burn)]}}"#.utf8))
        let m = T.maintenance(d, now: now)
        // Water gain makes intake − change negative; that's not a maintenance, so use the Watch.
        XCTAssertNil(m.fromLogs)
        XCTAssertEqual(m.best ?? 0, 2500, accuracy: 1e-9)
    }

    func testStallCheck() {
        let s = T.stallCheck(d, now: now)
        XCTAssertTrue(s.ready)
        XCTAssertEqual(s.summary, "No stall — weight moved -6.2 lb over the last 3 weeks (-2.4 lb/week).")
        XCTAssertEqual(s.changed, [
            "2.0 mg tirzepatide on Nov 8; 2.0 mg tirzepatide on Nov 15; 3.0 mg tirzepatide on Nov 22",
            "15 food days logged, averaging 2,037 calories.",
            "Dose feel logged on 19 days.",
        ])
    }

    /// Today and the Trends summary used to disagree (−2.8 vs −1.5 lb a week) for the same weigh-ins.
    func testTrendsSummaryUsesTheSamePaceAsToday() throws {
        let sm = Analytics.smoothWeights(d)
        let pace = try XCTUnwrap(Analytics.recentPace(sm, days: 28))
        let tile = try XCTUnwrap(T.summary(d, now: now, calorieTarget: nil, proteinTarget: nil).first { $0.label == "Weight trend" })
        XCTAssertEqual(tile.sub, "\(T.signed(pace.weekly, 1)) lb a week, last 4 weeks")
    }

    func testWeightPaceAndProjection() {
        let sm = Analytics.smoothWeights(d)
        XCTAssertEqual(Analytics.recentPace(sm, days: 28)?.weekly ?? 0, -2.817939543419389, accuracy: 1e-6)
        XCTAssertEqual(Analytics.recentPace(sm, days: 28)?.count, 23)
        XCTAssertEqual(T.weightProjection(sm)?.weekly ?? 0, -2.9673597206806246, accuracy: 1e-6)
        XCTAssertEqual(Analytics.trendRate(sm, days: 28) ?? 0, -1.4504321324328018, accuracy: 1e-6)
        XCTAssertEqual(T.firstGlp1At(d), LogTime.parse("2026-11-02T16:00:00Z"))
    }

    func testFirstGlp1AtSemaglutideOnly() throws {
        let json = #"{"doses":[{"taken_at":"2026-03-08T15:00:00Z","compound":"semaglutide","dose_mg":0.25}]}"#
        let d = try Dashboard.decode(Data(json.utf8))
        XCTAssertEqual(T.firstGlp1At(d), LogTime.parse("2026-03-08T15:00:00Z"))
    }

    func testCyclesAndWearOff() {
        let c = T.cycleRecaps(d, now: now)
        XCTAssertEqual(c.count, 4)
        XCTAssertEqual(c[0].delta ?? 0, -2.6, accuracy: 1e-6)
        XCTAssertEqual(c[3].delta ?? 0, -0.7, accuracy: 1e-6)
        XCTAssertEqual(c[0].feel, "fading")
        XCTAssertEqual(c[3].ate, "less")
        XCTAssertEqual(c[1].foodNoise ?? 0, 4.714285714285714, accuracy: 1e-9)
        XCTAssertNil(c[0].vsPrevWeight)
        XCTAssertEqual(c[3].vsPrevWeight ?? 0, 2.0, accuracy: 1e-6)
        XCTAssertTrue(c[3].cycle.open)
        let w = T.wearOff(d, now: now)
        XCTAssertEqual(w.summary, "Wear-off pattern in 3 of 3 completed cycles.")
        XCTAssertEqual(w.details, ["Cycle 1: fading tags.", "Cycle 2: fading tags and late-cycle food noise rose.",
                                   "Cycle 3: fading tags and late-cycle food noise rose."])
        let f = T.feelReport(d)
        XCTAssertTrue(f.ready)
        XCTAssertEqual(f.count, 22)
        XCTAssertEqual(f.mood?.mean ?? 0, 7.2727272727272725, accuracy: 1e-9)
    }

    func testAppetiteByLevel() {
        let a = T.appetite(d, now: now)!
        XCTAssertEqual(a.noise.map(\.n), [11, 7, 4])
        XCTAssertEqual(a.noise[0].avg ?? 0, 5.545454545454546, accuracy: 1e-9)
        XCTAssertEqual(a.thoughts.map(\.n), [9, 4, 1])
        XCTAssertEqual(a.thoughts[0].perDay ?? 0, 2.057142857142857, accuracy: 1e-6)
        XCTAssertEqual(a.thoughts[2].perDay ?? 0, 0.3529411764705882, accuracy: 1e-6)
        XCTAssertEqual(a.trackedDays, 10.972222222222221, accuracy: 1e-6)
        XCTAssertEqual(a.nowShare ?? 0, 0.6057586161605162, accuracy: 1e-9)
        XCTAssertEqual(a.lead, "Food noise runs 3.0 points lower when the level is high than when it's low.")
    }

    func testOffNormal() {
        let r = T.offNormal(T.signalMaps(d), key: "2026-11-24")
        XCTAssertEqual(r.checked.map(\.def.id), ["resting_hr", "hrv_ms", "respiratory_rate", "wrist_temp_f"])
        XCTAssertEqual(r.checked.map(\.off), [true, true, true, false])
        XCTAssertEqual(r.checked.map(\.diffText), ["+8 bpm", "−42%", "+3.5/min", "−0.1°F"])
    }

    func testRetaBaseline() throws {
        let r = try XCTUnwrap(T.retaVsTirz(d, now: now))
        XCTAssertNil(r.reta)
        XCTAssertEqual(r.tirz.delta ?? 0, -9.1, accuracy: 1e-6)
        XCTAssertEqual(r.tirz.noise ?? 0, 4.523809523809524, accuracy: 1e-9)
        XCTAssertEqual(r.tirz.effectAvg ?? 0, 2.5, accuracy: 1e-9)
        XCTAssertEqual(r.tirz.rhr ?? 0, 63.785714285714285, accuracy: 1e-9)
        XCTAssertEqual(r.tirz.burn ?? 0, 2833, accuracy: 1e-9)
        // Oct 27 through Nov 23 contains 27 reported nights, totalling 191.22 h.
        // Nov 22 has only Deep + REM (147 min), so it cannot stand in for a full night.
        XCTAssertNil(Analytics.sleepHours(d, on: "2026-11-22"))
        XCTAssertEqual(try XCTUnwrap(r.tirz.sleep), 191.22 / 27.0, accuracy: 1e-9)
    }

    func testExplorerAndWall() {
        XCTAssertEqual(T.alignedPair(T.dailySeries(d, "weight"), T.dailySeries(d, "steps")).count, 73)
        XCTAssertEqual(T.thoughtsByDay(d, now: now).count, 11)
        XCTAssertEqual(T.earnDays(d, now: now).count, 56)
        XCTAssertTrue(T.prescriberCSV(d).hasPrefix("MEALS\neaten_at,meal_type,item"))
    }

    func testVerdictThresholds() throws {
        let early = LogTime.parse("2026-11-08T12:00:00-06:00")!
        let later = LogTime.parse("2026-11-24T12:00:00-06:00")!
        func verdict(start: Double, lb: Double, now: Date) throws -> T.Verdict {
            let d = try Self.board(start: start, lb: lb)
            let v = T.verdict(d, now: now)
            XCTAssertEqual(T.verdictLabel(d, now: now), v.label)
            return v
        }
        XCTAssertEqual(T.verdict(try Dashboard.decode(Data("{}".utf8)), now: later), .building)
        XCTAssertEqual(try verdict(start: 200, lb: 200, now: early), .building)
        XCTAssertEqual(try verdict(start: 200, lb: 204, now: early), .building)
        XCTAssertEqual(try verdict(start: 200, lb: 197, now: early), .working)
        XCTAssertEqual(try verdict(start: 200, lb: 199.5, now: later), .steady)
        XCTAssertEqual(try verdict(start: 200, lb: 190, now: later), .down)
        XCTAssertEqual(try verdict(start: 200, lb: 196, now: later), .working)
        XCTAssertEqual(try verdict(start: 200, lb: 204, now: later), .up)
        XCTAssertEqual(try verdict(start: 200, lb: 198, now: later), .working)
        XCTAssertEqual(try verdict(start: 200, lb: 202, now: later), .working)
        let flat = (0..<8).map { i -> (String, Double) in
            ("\(LogTime.shift("2026-10-20", i * 5))T12:00:00-06:00", 200)
        }
        let stalled = try Self.board(start: 210, weights: flat)
        XCTAssertEqual(T.verdict(stalled, now: later), .stalled)
        XCTAssertEqual(T.verdict(d, now: now), .down)
        XCTAssertEqual(T.verdictLabel(d, now: now), "Working")
    }

    private static func board(start: Double, lb: Double) throws -> Dashboard {
        try board(start: start, weights: [
            ("2026-11-03T12:00:00-06:00", start),
            ("2026-11-07T12:00:00-06:00", lb),
        ])
    }

    private static func board(start: Double, weights: [(String, Double)]) throws -> Dashboard {
        let rows = weights.map { #"{"measured_at":"\#($0.0)","weight_lb":\#($0.1)}"# }.joined(separator: ",")
        return try Dashboard.decode(Data(#"{"profile":{"start_weight_lb":\#(start)},"weights":[\#(rows)]}"#.utf8))
    }

    func testLevelModelShareClampedOnStepDown() throws {
        let json = """
        {"doses":[
            {"taken_at":"2026-11-01T12:00:00-06:00","compound":"tirzepatide","dose_mg":10.0},
            {"taken_at":"2026-11-08T12:00:00-06:00","compound":"tirzepatide","dose_mg":2.5}
          ]}
        """
        let dd = try Dashboard.decode(Data(json.utf8))
        let model = T.LevelModel(dd)
        let share = try XCTUnwrap(model.share(at: LogTime.parse("2026-11-08T13:00:00-06:00")!))
        XCTAssertLessThanOrEqual(share, 1.0)
        XCTAssertGreaterThanOrEqual(share, 0.0)
    }

    func testWhoopDoseRecoveryIgnoresSkippedDoses() throws {
        let json = """
        {"doses":[
            {"taken_at":"2026-11-01T12:00:00-06:00","compound":"tirzepatide","dose_mg":2.5,"skipped":true}
          ],
         "daily_health":[
            {"day":"2026-11-01","resting_hr":70,"hrv_ms":40},
            {"day":"2026-11-05","resting_hr":60,"hrv_ms":55}
          ]}
        """
        let dd = try Dashboard.decode(Data(json.utf8))
        XCTAssertNil(WhoopAnalytics.doseRecovery(dashboard: dd))
    }

    func testDataDigestFiltersByLocalDayKeyNotUTCPrefix() throws {
        // 2026-11-11T03:00:00Z is 2026-11-10 21:00 CST.
        // With compact size (14 days ending 2026-11-24), `from` is 2026-11-11.
        // The local day key is 2026-11-10 (< from), so it must be excluded.
        let json = """
        {"doses":[
            {"taken_at":"2026-11-11T03:00:00Z","compound":"tirzepatide","dose_mg":2.5}
          ],
         "workouts":[
            {"started_at":"2026-11-11T03:00:00Z","activity":"Running","duration_min":30}
          ]}
        """
        let dd = try Dashboard.decode(Data(json.utf8))
        let digest = DataDigest.make(dd, now: LogTime.parse("2026-11-24T12:00:00-06:00")!, size: .compact)
        XCTAssertFalse(digest.contains("Doses (date|compound|mg|site|skipped):"))
        XCTAssertFalse(digest.contains("Workouts (day|activity|min|mi|avg_hr):"))
    }
}
