import XCTest
@testable import LogCore
@testable import LogUI

final class TodayTests: XCTestCase {
    var d: Dashboard { LogCoreTests.dashboard }
    let clock = LogTime.parse("2026-11-24T23:20:00-06:00")!

    func testPaceJourneyAndStall() {
        let pts = Analytics.smoothWeights(d)
        let rp = Analytics.recentPace(pts, days: 28)
        XCTAssertEqual(rp?.weekly ?? 0, -2.817939543419389, accuracy: 1e-6)
        XCTAssertEqual(rp?.fittedNow ?? 0, 238.638335364273, accuracy: 1e-6)
        XCTAssertEqual(rp?.count, 23)
        let loss = Analytics.lossRate(pts)
        XCTAssertEqual(loss?.pct ?? 0, 1.181030822891613, accuracy: 1e-6)
        XCTAssertEqual(loss?.fast, true)
        let j = Analytics.journey(d)
        XCTAssertEqual(j?.current.lb, 238.6)
        XCTAssertEqual(j?.startLb, 248)
        XCTAssertEqual(j?.goalLb, 215)
        XCTAssertEqual(j?.changeStart ?? 0, -9.4, accuracy: 1e-9)
        let stall = Analytics.stallCheck(pts, now: clock)
        XCTAssertFalse(stall.stalled)
        XCTAssertTrue(stall.ready)
        XCTAssertEqual(stall.weekly ?? 0, -2.9976205542221264, accuracy: 1e-6)
        XCTAssertEqual(stall.change ?? 0, -7.8, accuracy: 1e-9)
        let endOf23 = LogTime.noon("2026-11-23").addingTimeInterval(12 * 3600)
        XCTAssertEqual(Analytics.trend(at: endOf23, in: pts) ?? 0, 241.4397960382286, accuracy: 1e-9)
    }

    /// The countdown uses this plan day, which is not the last shot plus 7 days.
    func testCountdownUsesTheOpenPlan() throws {
        XCTAssertEqual(Analytics.nextPlanned(d)?.plannedOn, "2026-11-29")
        var shifted = d
        shifted.doses[shifted.doses.count - 1].takenAt = "2026-11-30T16:00:00Z"
        let plan = try XCTUnwrap(Analytics.nextPlanned(shifted))
        XCTAssertEqual(plan.plannedOn, "2026-12-06")
        XCTAssertEqual(LogTime.noon(plan.plannedOn), LogTime.noon("2026-12-06"))
        let lastPlusWeek = LogTime.parse("2026-11-30T16:00:00Z")!.addingTimeInterval(7 * 86400)
        XCTAssertGreaterThanOrEqual(lastPlusWeek, try XCTUnwrap(LogTime.switchStart))
        XCTAssertNotEqual(LogTime.dayKey(lastPlusWeek), plan.plannedOn)
    }

    func testDaysDosesAndLevel() {
        XCTAssertEqual(Analytics.earliestDay(d, now: clock), "2024-11-04")
        let logged = Analytics.loggedDays(d)
        XCTAssertTrue(logged.contains("2026-11-24"))
        XCTAssertTrue(logged.contains("2026-11-23"))
        XCTAssertEqual(Analytics.retaSwitchAt(d), Optional(LogTime.noon("2026-12-06")))
        let at = LogTime.noon("2026-11-23").addingTimeInterval(9 * 3600)
        XCTAssertEqual(Analytics.remaining(at: at, doses: d.doses, protocols: d.protocols), 3.406740575045724, accuracy: 1e-9)
    }

    func testSleep() {
        XCTAssertEqual(Analytics.sleepHours(d, on: "2026-11-24"), 6.2)
        let s = Analytics.sleepStages(d, on: "2026-11-24")
        XCTAssertNil(s?.core)
        XCTAssertEqual(s?.deep, 63)
        XCTAssertEqual(s?.rem, 88)
        XCTAssertNil(s?.awake)
        XCTAssertEqual(Analytics.nightKey(d, view: "2026-11-24", now: clock), "2026-11-24")
    }

    func testOffNormal() {
        let c = Analytics.offNormal(d, on: "2026-11-24")
        XCTAssertEqual(c.map(\.spec.id), ["resting_hr", "hrv_ms", "respiratory_rate", "wrist_temp_f"])
        XCTAssertEqual(c.map(\.off), [true, true, true, false])
        XCTAssertEqual(c[0].value, 72)
        XCTAssertEqual(c[0].median, 64)
        XCTAssertEqual(c[1].median, 53)
        XCTAssertEqual(c[2].diff, 3.5, accuracy: 1e-9)
        XCTAssertEqual(c[3].median, 95.535, accuracy: 1e-9)
    }

    @MainActor
    func testVerdictCardMatchesSharedRule() throws {
        let demo = TodayVerdict.make(TodayModel(d, offset: 0, now: clock))
        XCTAssertEqual(demo.label, Analytics.Trends.verdictLabel(d, now: clock))
        XCTAssertTrue(demo.receipts.contains("Weight has moved down clearly since your start."))

        let earlyNow = LogTime.parse("2026-11-08T12:00:00-06:00")!
        let early = try Dashboard.decode(Data(#"{"profile":{"start_weight_lb":200},"weights":[{"measured_at":"2026-11-03T12:00:00-06:00","weight_lb":200},{"measured_at":"2026-11-07T12:00:00-06:00","weight_lb":200}]}"#.utf8))
        let card = TodayVerdict.make(TodayModel(early, offset: 0, now: earlyNow))
        XCTAssertEqual(card.label, Analytics.Trends.verdict(early, now: earlyNow).label)
        XCTAssertTrue(card.receipts.contains("Still early in the first cycles."))

        let none = TodayVerdict.make(TodayModel(try Dashboard.decode(Data("{}".utf8)), offset: 0, now: clock))
        XCTAssertEqual(none.receipts, ["Needs a weigh-in to start a verdict."])
    }

    func testProtein() {
        let p = Analytics.proteinStreak(d, target: 60, now: clock)
        XCTAssertEqual(p.streak, 1)
        XCTAssertTrue(p.hitToday)
        XCTAssertEqual(p.remaining, 0)
        XCTAssertEqual(p.todayProtein, 62)
        let q = Analytics.proteinStreak(d, target: 150, now: clock)
        XCTAssertEqual(q.streak, 0)
        XCTAssertFalse(q.hitToday)
        XCTAssertEqual(q.remaining, 88)
    }
}
