import XCTest
@testable import LogCore
@testable import LogUI

final class MedsTests: XCTestCase {
    var d: Dashboard { LogCoreTests.dashboard }

    func testOverlappingDrugLevelsUseOnlyTheirOwnShotsAndHalfLife() throws {
        var data = d
        let start = "2026-11-01T12:00:00Z"
        let later = "2026-11-06T12:00:00Z"
        let now = try XCTUnwrap(LogTime.parse(later))
        let future = now.addingTimeInterval(86400)
        var tirz = try XCTUnwrap(data.doses.first)
        tirz.takenAt = start
        tirz.compound = "TIRZEPATIDE"
        tirz.doseMg = 4
        var reta = tirz
        reta.compound = "retatrutide"
        reta.doseMg = 3
        var recent = reta
        recent.takenAt = later
        var skipped = recent
        skipped.skipped = true
        var unrecorded = recent
        unrecorded.doseMg = nil
        var laterLog = tirz
        laterLog.takenAt = "2026-11-07T12:00:00Z"
        data.doses = [recent, skipped, laterLog, reta, tirz, unrecorded]
        var protocolRow = try XCTUnwrap(data.protocols.first)
        protocolRow.compound = "retatrutide"
        protocolRow.halfLifeHours = 240
        data.protocols = [protocolRow]
        let planned = Shot(at: future, mg: 2, compound: "retatrutide")
        let levels = Analytics.compoundLevels(data, at: now, planned: [planned])
        XCTAssertEqual(levels.map(\.id), ["retatrutide", "tirzepatide"])
        let r = levels[0], t = levels[1]
        XCTAssertEqual(t.amount(at: now), 2, accuracy: 1e-9)
        XCTAssertEqual(r.amount(at: now), 3 + 3 * sqrt(0.5), accuracy: 1e-9)
        XCTAssertEqual(t.amount(at: future, includingPlan: true), t.amount(at: future))
        XCTAssertEqual(r.amount(at: future, includingPlan: true), r.amount(at: future) + 2)
        XCTAssertEqual(r.samples(from: now, to: future, includingPlan: true).last?.v, r.amount(at: future) + 2)
        XCTAssertEqual(t.samples(from: now, to: future).first?.v, 2)
        data.doses = [skipped, unrecorded, laterLog]
        XCTAssertTrue(Analytics.compoundLevels(data, at: now).isEmpty)
        tirz.compound = nil
        data.doses = [tirz, recent]
        let legacy = Analytics.compoundLevels(data, at: now.addingTimeInterval(-1))
        XCTAssertEqual(legacy.map(\.name), ["Unspecified GLP-1"])
    }

    func testLevelPoints() throws {
        let now = LogTime.parse("2026-11-24T23:20:00-06:00")!
        let lp = try XCTUnwrap(Analytics.levelPoints(d, now: now))
        // 147 six-hourly samples plus the instant before each of the five shots after the first
        // (three taken, two planned).
        XCTAssertEqual(lp.logged.count, 152)
        XCTAssertEqual(lp.withNext.count, 152)
        XCTAssertEqual(lp.start, LogTime.parse("2026-11-02T16:00:00Z"))
        XCTAssertEqual(lp.end, LogTime.parse("2026-12-09T05:20:00Z"))
        XCTAssertEqual(lp.logged.map(\.v).max()!, 4.170032872004458, accuracy: 1e-9)
        XCTAssertEqual(lp.logged.last!.v, 0.423389899146237, accuracy: 1e-9)
        // The two planned shots (tirzepatide 3 mg on Nov 29, retatrutide 2 mg on Dec 6) are in it.
        XCTAssertEqual(lp.withNext.last!.v, 2.7255270729251384, accuracy: 1e-9)
        XCTAssertEqual(lp.logged[100].t, LogTime.parse("2026-11-26T22:00:00Z"))
        XCTAssertEqual(lp.logged[100].v, 2.313470586147773, accuracy: 1e-9)
    }

    /// The demo payload with its dose plan replaced by (planned_on, dose_mg, compound) rows.
    private func dashboard(plan: [(String, Double, String)]) throws -> Dashboard {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "demo", withExtension: "json", subdirectory: "Fixtures"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["dose_plan"] = plan.map { row -> [String: Any] in
            ["planned_on": row.0, "scheduled_at": row.0 + "T10:00:00-06:00", "dose_mg": row.1, "compound": row.2,
             "week": NSNull(), "units": NSNull(), "vial_draw": NSNull(), "notes": NSNull()]
        }
        return try Dashboard.decode(JSONSerialization.data(withJSONObject: json))
    }

    /// The dashed line follows the dose plan: its days, its mg and compound, at the time of day the
    /// shots are usually taken (10:00 here), not one shot seven days after the last.
    func testProjectionFollowsDosePlan() throws {
        let now = LogTime.parse("2026-11-24T23:20:00-06:00")!
        let lp = try XCTUnwrap(Analytics.levelPoints(d, now: now))
        XCTAssertEqual(lp.projected.map(\.at), [LogTime.parse("2026-11-29T16:00:00Z")!, LogTime.parse("2026-12-06T16:00:00Z")!])
        XCTAssertEqual(lp.projected.map(\.mg), [3, 2])
        XCTAssertEqual(lp.projected.map(\.compound), ["tirzepatide", "retatrutide"])
        XCTAssertEqual(lp.next, LogTime.parse("2026-11-29T16:00:00Z"))
    }

    /// A plan that is not seven days apart moves the projected shots with it.
    func testProjectionUsesPlanDaysNotSevenDays() throws {
        let plan = try dashboard(plan: [("2026-11-30", 3, "tirzepatide"), ("2026-12-05", 3, "tirzepatide")])
        let now = LogTime.parse("2026-11-24T23:20:00-06:00")!
        let lp = try XCTUnwrap(Analytics.levelPoints(plan, now: now))
        XCTAssertEqual(lp.projected.map(\.at), [LogTime.parse("2026-11-30T16:00:00Z")!, LogTime.parse("2026-12-05T16:00:00Z")!])
        // Each projected shot is a sharp peak: a sample a minute before it and one at it.
        for shot in lp.projected {
            XCTAssertTrue(lp.withNext.contains { $0.t == shot.at })
            XCTAssertTrue(lp.withNext.contains { $0.t == shot.at.addingTimeInterval(-60) })
        }
    }

    /// An unresolved past slot is never moved to the present.
    func testMissingLogsDoNotProjectAnInjectionNow() throws {
        let now = LogTime.parse("2026-12-01T04:00:00-06:00")!
        let lp = try XCTUnwrap(Analytics.levelPoints(d, now: now))
        XCTAssertEqual(lp.projected.first?.at, LogTime.parse("2026-12-06T16:00:00Z"))
        XCTAssertEqual(lp.projected.count, 2)
        XCTAssertEqual(lp.projected.last?.at, LogTime.parse("2026-12-13T16:00:00Z"))
    }

    func testDateOnlyEntryStaysVisibleWithoutAReminder() throws {
        let now = LogTime.noon("2026-12-07")
        let next = try XCTUnwrap(Analytics.nextPlanned(d, compound: "retatrutide", now: now))
        XCTAssertEqual(next.when, "Thu, Dec 10")
        let requests = ReminderPlanner.requests(d, settings: ReminderSettings(shot: true), now: now)
        XCTAssertFalse(requests.contains { $0.day == next.plannedOn })
    }

    func testNoPlanHasNoProjectedDose() throws {
        let bare = try dashboard(plan: [])
        let now = LogTime.noon("2026-11-24")
        let lp = try XCTUnwrap(Analytics.levelPoints(bare, now: now))
        XCTAssertTrue(lp.projected.isEmpty)
        XCTAssertNil(lp.next)
    }

    /// No planned switch must not sample out to the far future.
    func testLevelPointsNilSwitchIsBounded() throws {
        let saved = LogTime.switchStart
        LogTime.switchStart = nil
        defer { LogTime.switchStart = saved }
        let now = LogTime.parse("2026-11-24T23:20:00-06:00")!
        let lp = try XCTUnwrap(Analytics.levelPoints(d, now: now))
        let last = try XCTUnwrap(d.doses.compactMap(\.takenDate).max())
        XCTAssertEqual(lp.end, max(now, last).addingTimeInterval(14 * 86400))
        XCTAssertLessThan(lp.logged.count, 400)
        XCTAssertEqual(lp.logged.count, lp.withNext.count)
    }

    func testSitesAndTitration() {
        let rot = Analytics.siteRotation(d)
        XCTAssertEqual(rot.lastSite, "Love L")
        XCTAssertEqual(rot.next, "Love R")
        XCTAssertEqual(Analytics.titrationHistory(d.doses).map(\.changed), [true, false, false, true])
    }

    func testVialsAndSwitch() {
        let now = LogTime.parse("2026-11-24T23:20:00-06:00")!
        let r = Analytics.vialRunway(d, now: now)
        XCTAssertTrue(r.ready)
        XCTAssertEqual(r.soonest?.vial.id, "v1")
        XCTAssertEqual(r.soonest?.weeks, 1)
        let tirz = Analytics.compoundRunway(d, "tirzepatide", now: now)
        XCTAssertEqual(tirz.mg, 3)
        XCTAssertEqual(tirz.weeks, 1)
        let reta = Analytics.compoundRunway(d, "retatrutide", now: now)
        XCTAssertEqual(reta.mg, 34)
        XCTAssertNil(reta.units)
        XCTAssertEqual(reta.weeks ?? 0, 34 / 3.75, accuracy: 1e-8)
        XCTAssertEqual(Analytics.retaSwitchAt(d), Optional(LogTime.noon("2026-12-06")))
        XCTAssertNil(Analytics.firstRetaDose(d))
        var dose = d.doses[0]
        dose.site = nil
        dose.notes = "test; site Abd UL; more"
        XCTAssertEqual(Analytics.siteLabel(dose), "Upper left belly")
    }

    /// The first logged retatrutide dose sets the switch. A later, larger dose does not move it.
    @MainActor
    func testFirstRetatrutideDoseSetsTheSwitch() throws {
        let json = """
        {"protocol":[{"compound":"retatrutide","status":"paused","started_on":"2026-12-06","half_life_hours":144}],
         "doses":[
           {"taken_at":"2026-12-13T22:22:00Z","compound":"retatrutide","dose_mg":2.6},
           {"taken_at":"2026-12-06T19:52:00Z","compound":"retatrutide","dose_mg":1.4}
         ],
         "profile":{"settings":{"switch_on":"2026-12-20","switch_compound":"retatrutide"}}}
        """
        let dd = try Dashboard.decode(Data(json.utf8))
        XCTAssertEqual(Analytics.firstRetaDose(dd)?.doseMg, 1.4)
        XCTAssertEqual(Analytics.retaSwitchAt(dd), LogTime.parse("2026-12-06T19:52:00Z"))
        let savedJourneyStart = LogTime.tirzStart
        let savedJourneyName = LogTime.journeyName
        let savedFoodHour = LogTime.foodDayStartHour
        let savedZone = LogTime.zone
        let savedStart = LogTime.switchStart
        let savedName = LogTime.switchName
        defer {
            LogTime.use(zone: savedZone)
            LogTime.use(foodDayStartHour: savedFoodHour)
            LogTime.tirzStart = savedJourneyStart
            LogTime.journeyName = savedJourneyName
            LogTime.switchStart = savedStart
            LogTime.switchName = savedName
        }
        LogStore.applyPlan(dd)
        XCTAssertEqual(LogTime.switchStart, LogTime.parse("2026-12-06T19:52:00Z"))
        XCTAssertEqual(LogTime.switchName, "Retatrutide")
        LogTime.switchStart = LogTime.noon("2026-12-13")
        let owner = """
        {"protocol":[{"compound":"retatrutide","status":"paused","started_on":"2026-12-06"}],
         "doses":[
           {"taken_at":"2026-12-06T19:52:00Z","compound":"retatrutide","dose_mg":1.4},
           {"taken_at":"2026-12-13T22:22:00Z","compound":"retatrutide","dose_mg":2.6}
         ]}
        """
        LogStore.applyPlan(try Dashboard.decode(Data(owner.utf8)))
        XCTAssertEqual(LogTime.switchStart, LogTime.parse("2026-12-06T19:52:00Z"))
    }

    func testVialRunwayCaseInsensitiveActiveProtocolAndExcludesExpired() throws {
        let json = """
        {"protocol":[
            {"id":"p1","compound":"Tirzepatide","typical_dose_mg":2.0,"status":"paused"},
            {"id":"p2","compound":"tirzepatide","typical_dose_mg":5.0,"status":"active"}
          ],
         "vials":[
            {"id":"v_expired","compound":"TIRZEPATIDE","remaining_mg":20,"expired_on":"2026-11-20"},
            {"id":"v_active","compound":"Tirzepatide","remaining_mg":10,"expired_on":"2026-12-31"}
          ]}
        """
        let dd = try Dashboard.decode(Data(json.utf8))
        let now = LogTime.parse("2026-11-24T12:00:00-06:00")!
        let runway = Analytics.vialRunway(dd, now: now)
        XCTAssertTrue(runway.ready)
        XCTAssertEqual(runway.items.map(\.vial.id), ["v_active"])
        XCTAssertEqual(runway.soonest?.weeks ?? 0, 2.0, accuracy: 1e-6) // 10 mg / 5 mg active protocol
        let comp = Analytics.compoundRunway(dd, "Tirzepatide", now: now)
        XCTAssertEqual(comp.mg ?? 0, 10.0, accuracy: 1e-6)
        XCTAssertEqual(comp.weeks ?? 0, 2.0, accuracy: 1e-6)
    }
}

extension MedsTests {
    /// Units are U-100: at 5 mg/mL, 100 units is 1 mL and 5 mg.
    func testDoseStrength() {
        XCTAssertEqual(DoseStrength.mg(units: 25, concentrationMgPerMl: 5), 1.25)
        XCTAssertEqual(DoseStrength.units(mg: 1.25, concentrationMgPerMl: 5), 25)
        XCTAssertEqual(DoseStrength.mg(units: 100, concentrationMgPerMl: 20), 20)
        XCTAssertNil(DoseStrength.mg(units: 25, concentrationMgPerMl: nil))
        XCTAssertNil(DoseStrength.units(mg: 2.5, concentrationMgPerMl: 0))
    }

    func testVialVisualStateAndLegacyBiologyRoute() throws {
        var active = try XCTUnwrap(d.vials.first)
        active.compound = "tirzepatide"
        active.startedOn = "2026-11-20"
        active.openedAt = "2026-11-20T10:00:00Z"
        active.totalMg = 10
        active.remainingMg = 7.5
        let activeState = VialVisualState.make(vial: active)
        XCTAssertEqual(activeState.kind, .active)
        XCTAssertEqual(activeState.fill, 0.75, accuracy: 1e-6)

        var sealed = active
        sealed.compound = "retatrutide"
        sealed.startedOn = nil
        sealed.openedAt = nil
        sealed.totalMg = 12
        sealed.remainingMg = 12
        let sealedState = VialVisualState.make(vial: sealed)
        XCTAssertEqual(sealedState.kind, .sealed)
        XCTAssertEqual(sealedState.fill, 1.0, accuracy: 1e-6)

        var empty = active
        empty.remainingMg = 0
        let emptyState = VialVisualState.make(vial: empty)
        XCTAssertEqual(emptyState.kind, .empty)
        XCTAssertTrue(MLVialsCard.isFinished(empty))

        XCTAssertEqual(TrSection.normalize("biology"), "body")
        XCTAssertTrue(TrSection.all.contains { $0.id == "body" && $0.label == "Body" })
    }
}
