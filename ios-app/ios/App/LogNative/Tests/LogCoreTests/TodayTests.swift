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
        XCTAssertEqual(Analytics.nextPlanned(d, now: clock)?.plannedOn, "2026-11-29")
        var shifted = d
        shifted.doses[shifted.doses.count - 1].takenAt = "2026-11-29T16:00:00Z"
        let plan = try XCTUnwrap(Analytics.nextPlanned(shifted, now: clock))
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

    func testCaloriePlan() throws {
        let p = try XCTUnwrap(CaloriePlan.make(d, currentLb: 238.6, now: clock))
        XCTAssertEqual(p.maintenance, 2752.48289729689, accuracy: 1e-6)
        XCTAssertEqual(p.intake, 2216)
        XCTAssertEqual(p.intakeDays, 4)
        // (2216 - 2752.5) kcal a day x 7 / 3500 per lb
        XCTAssertEqual(p.intakeWeekly ?? 0, -1.0729657945937796, accuracy: 1e-9)
        XCTAssertEqual(LogTime.dayKey(try XCTUnwrap(p.intakeETA)), "2027-04-27")
        // 0.75% of 238.6 lb a week = 1.79 lb, 895 kcal a day under maintenance, rounded to 50
        XCTAssertEqual(p.suggested, 1850)
        XCTAssertEqual(p.suggestedWeekly, -1.8049657945937798, accuracy: 1e-9)
        XCTAssertEqual(LogTime.dayKey(try XCTUnwrap(p.suggestedETA)), "2027-02-24")
        XCTAssertFalse(p.atGoal)

        let atGoal = try XCTUnwrap(CaloriePlan.make(d, currentLb: 214, now: clock))
        XCTAssertTrue(atGoal.atGoal)
        XCTAssertEqual(atGoal.suggested, 2750)
        XCTAssertNil(atGoal.suggestedETA)
        XCTAssertNil(atGoal.intakeETA)

        XCTAssertNil(CaloriePlan.make(try Dashboard.decode(Data("{}".utf8)), currentLb: 238.6, now: clock))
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

    func testPagerWindowBoundsAndShift() {
        XCTAssertEqual(TodayPagerWindow.range(minOffset: -500, selected: 0, radius: 21), -21...0)
        XCTAssertEqual(TodayPagerWindow.range(minOffset: -10, selected: 0, radius: 21), -10...0)
        XCTAssertEqual(TodayPagerWindow.range(minOffset: -500, selected: -100, radius: 21), -121...(-79))
        XCTAssertEqual(TodayPagerWindow.range(minOffset: 0, selected: -5, radius: 21), 0...0)

        let start = TodayPagerWindow.range(minOffset: -500, selected: 0, radius: 21)
        XCTAssertFalse(TodayPagerWindow.needsShift(current: start, minOffset: -500, selected: 0))
        XCTAssertFalse(TodayPagerWindow.needsShift(current: start, minOffset: -500, selected: -10))
        XCTAssertTrue(TodayPagerWindow.needsShift(current: start, minOffset: -500, selected: -16))
        XCTAssertTrue(TodayPagerWindow.needsShift(current: start, minOffset: -500, selected: -90))

        let short = TodayPagerWindow.range(minOffset: -10, selected: 0, radius: 21)
        XCTAssertFalse(TodayPagerWindow.needsShift(current: short, minOffset: -10, selected: -10))
    }

    func testPinnedHeaderInitials() {
        XCTAssertEqual(TodayPinnedHeader.initials(for: "Pranay Boppana"), "PB")
        XCTAssertEqual(TodayPinnedHeader.initials(for: "pranay"), "P")
        XCTAssertEqual(TodayPinnedHeader.initials(for: "  Pranay  K  Boppana "), "PB")
        XCTAssertNil(TodayPinnedHeader.initials(for: "   "))
        XCTAssertNil(TodayPinnedHeader.initials(for: nil))
    }

    @MainActor
    func testTodayModelCacheServesMultipleDayOffsets() {
        let today = TodayModelCache.model(for: d, offset: 0, now: clock)
        let yesterday = TodayModelCache.model(for: d, offset: -1, now: clock)
        XCTAssertEqual(today.key, "2026-11-24")
        XCTAssertEqual(yesterday.key, "2026-11-23")
        XCTAssertTrue(today.isToday)
        XCTAssertFalse(yesterday.isToday)
        XCTAssertEqual(today.points.count, yesterday.points.count)
    }

    @MainActor
    func testHeroRingsIncludeCaloriesReadinessSleepAndDrugLevel() throws {
        let m = TodayModel(d, offset: 0, now: clock)
        let readiness = ReadinessCache.day(m.key, in: d)
        let hero = TodayHeroMetrics.make(m, readiness: readiness)

        XCTAssertEqual(hero.calories.label, "Calories")
        XCTAssertEqual(hero.readiness.label, "Readiness")
        XCTAssertEqual(hero.sleep.label, "Sleep")
        XCTAssertEqual(hero.sleep.primary, "6.2")
        XCTAssertEqual(hero.sleep.unit, "h")
        XCTAssertEqual(hero.drug.label, "Est. medication")
        XCTAssertEqual(hero.calories.unit, "kcal")
        XCTAssertEqual(hero.calories.primary, Fmt.num(try XCTUnwrap(m.totals?.calories), 0))
        XCTAssertEqual(hero.drug.unit, "mg")
        XCTAssertGreaterThan(hero.drug.fill, 0)
        XCTAssertLessThanOrEqual(hero.drug.fill, 1)

        let summary = TodaySummaryModel.make(m, readiness: readiness, updatedAt: clock)
        XCTAssertFalse(summary.headline.isEmpty)
        XCTAssertTrue(summary.detail.contains("mg"), summary.detail)
        XCTAssertFalse(summary.detail.contains("in in "), summary.detail)

        let biomarkers = BiomarkerBuilder.items(for: m)
        XCTAssertEqual(biomarkers.map(\.id), ["weight", "hrv", "rhr", "body_fat", "lean_mass", "vo2max", "blood_pressure"])
        XCTAssertGreaterThan(biomarkers.first(where: { $0.id == "weight" })?.values.count ?? 0, 1)
        XCTAssertEqual(biomarkers.first(where: { $0.id == "hrv" })?.unitText, "ms")
        XCTAssertEqual(biomarkers.first(where: { $0.id == "blood_pressure" })?.unitText, "mmHg")

        let bio = BiologicalAgeCalc.compute(d, through: m.key, chronologicalAge: 28.0)
        XCTAssertNotNil(bio.biologicalAge)
        XCTAssertEqual(bio.arcMin, 23.0, accuracy: 1e-6)
        XCTAssertEqual(bio.arcMax, 33.0, accuracy: 1e-6)
        XCTAssertFalse(bio.factors.isEmpty)
        XCTAssertGreaterThanOrEqual(bio.arcPosition, 0)
        XCTAssertLessThanOrEqual(bio.arcPosition, 1)
    }

    func testLogTimeParseFormatsAndPerformance() throws {
        // UTC with +00:00, +00, Z, fractional seconds, space separator, negative offset, bare date
        let a = try XCTUnwrap(LogTime.parse("2026-11-24T17:29:17+00:00"))
        let b = try XCTUnwrap(LogTime.parse("2026-11-24T17:29:17Z"))
        let c = try XCTUnwrap(LogTime.parse("2026-11-24 17:29:17+00"))
        let d = try XCTUnwrap(LogTime.parse("2026-11-24T11:29:17-06:00"))
        XCTAssertEqual(a.timeIntervalSince1970, b.timeIntervalSince1970, accuracy: 1e-6)
        XCTAssertEqual(a.timeIntervalSince1970, c.timeIntervalSince1970, accuracy: 1e-6)
        XCTAssertEqual(a.timeIntervalSince1970, d.timeIntervalSince1970, accuracy: 1e-6)

        let frac = try XCTUnwrap(LogTime.parse("2026-11-25 08:01:39.736092+00"))
        let whole = try XCTUnwrap(LogTime.parse("2026-11-25T08:01:39Z"))
        XCTAssertEqual(frac.timeIntervalSince(whole), 0.736092, accuracy: 1e-5)

        let dayOnly = try XCTUnwrap(LogTime.parse("2026-12-04"))
        XCTAssertEqual(dayOnly.timeIntervalSince1970, LogTime.noon("2026-12-04").timeIntervalSince1970, accuracy: 1e-6)

        // Leap day check
        let leap = try XCTUnwrap(LogTime.parse("2024-02-29T00:00:00Z"))
        let next = try XCTUnwrap(LogTime.parse("2024-03-01T00:00:00Z"))
        XCTAssertEqual(next.timeIntervalSince(leap), 86400, accuracy: 1e-6)

        XCTAssertNil(LogTime.parse(nil))
        XCTAssertNil(LogTime.parse(""))
        XCTAssertNil(LogTime.parse("not-a-date"))

        // Speed: guards against a big slowdown (like a new formatter per call), not small noise.
        // Best of 3 rounds, so one slow round on a busy CI Mac doesn't fail the build.
        var best = Double.infinity
        for _ in 0..<3 {
            let t0 = CFAbsoluteTimeGetCurrent()
            for _ in 0..<10_000 {
                _ = LogTime.parse("2026-11-25T08:01:39.736092+00:00")
            }
            best = min(best, CFAbsoluteTimeGetCurrent() - t0)
        }
        XCTAssertLessThan(best, 0.5, "LogTime.parse too slow: best \(best)s for 10k calls")
    }
}
