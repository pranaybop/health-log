import XCTest
@testable import LogCore

final class SleepCoverageTests: XCTestCase {
    func testNoCoreDoesNotFillTheNightOrChangeItsScore() throws {
        let now = LogTime.noon("2026-11-24")
        let onlyHours = try Dashboard.decode(Data(#"{"daily_health":[{"day":"2026-11-24","sleep_hours":6.2}]}"#.utf8))
        let partial = try Dashboard.decode(Data(#"{"daily_health":[{"day":"2026-11-24","sleep_hours":6.2}],"health_metrics":{"sleep_deep_min":[["2026-11-24",63]],"sleep_rem_min":[["2026-11-24",88]]}}"#.utf8))
        let report = SleepCalc.report(partial, now: now)
        XCTAssertEqual(report.hours, 6.2)
        XCTAssertEqual(report.stages?.deep, 63)
        XCTAssertNil(report.restorativePct)
        XCTAssertNil(report.last7Nights.last?.restorativePct)
        XCTAssertEqual(report.score, SleepCalc.report(onlyHours, now: now).score)
    }

    func testPartialStageDataAloneCannotBecomeTotalDuration() throws {
        let d = try Dashboard.decode(Data(#"{"health_metrics":{"sleep_deep_min":[["2026-11-24",63]],"sleep_rem_min":[["2026-11-24",88]]}}"#.utf8))
        XCTAssertNil(Analytics.sleepHours(d, on: "2026-11-24"))
        XCTAssertNil(SleepCalc.report(d, now: LogTime.noon("2026-11-24")).hours)
    }

    func testCompleteStagesMustMatchDurationAndSource() {
        let s = SleepStages(core: 240, deep: 60, rem: 100, awake: 40)
        XCTAssertEqual(s.asleepMinutes, 400)
        XCTAssertEqual(s.restorative(hours: 6.7, source: "Watch"), 40)
        XCTAssertNil(s.restorative(hours: 8, source: "Watch"))
        XCTAssertNil(s.restorative(hours: 6.7, source: "WHOOP"))
        let zero = SleepStages(core: 0, deep: 30, rem: 30, awake: nil)
        XCTAssertEqual(zero.restorative(hours: 1, source: "Watch"), 100)
        XCTAssertNil(zero.restorative(hours: 6.2, source: "Watch"))
    }
}
