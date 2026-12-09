import XCTest
@testable import LogCore
@testable import LogUI

final class DoseSlotTests: XCTestCase {
    private func dashboard() throws -> Dashboard {
        let json = """
        {"dose_plan":[
          {"planned_on":"2026-12-14","week":3,"compound":"semaglutide","dose_mg":1.25,"units":12.5,
           "scheduled_at":"2026-12-14T08:00:00-06:00","scheduled_until":"2026-12-14T08:30:00-06:00"},
          {"planned_on":"2026-12-17","week":3,"compound":"semaglutide","dose_mg":1.25,"units":12.5,
           "scheduled_at":"2026-12-17T20:00:00-06:00"},
          {"planned_on":"2026-12-21","week":4,"compound":"semaglutide","dose_mg":3,"units":30,
           "scheduled_at":"2026-12-21T08:00:00-06:00"},
          {"planned_on":"2026-12-24","week":4,"compound":"semaglutide","dose_mg":3,"units":30,
           "scheduled_at":"2026-12-24T20:00:00-06:00"},
          {"planned_on":"2026-12-14","compound":"tirzepatide","dose_mg":0.5}],
         "protocol":[{"compound":"semaglutide","status":"active","typical_dose_mg":100}],
         "vials":[{"compound":"semaglutide","remaining_mg":24,"remaining_units":240}],
         "doses":[{"taken_at":"2026-12-14T08:08:00-06:00","compound":"Semaglutide","dose_mg":1.25}]}
        """
        return try Dashboard.decode(Data(json.utf8))
    }

    func testMondayLogDoesNotCloseThursdayOrAnotherCompound() throws {
        let d = try dashboard()
        let now = LogTime.noon("2026-12-15")
        let open = Analytics.openPlan(d)
        XCTAssertTrue(open.contains { $0.compound == "tirzepatide" })
        XCTAssertEqual(open.filter { $0.compound == "semaglutide" }.map(\.plannedOn), ["2026-12-17", "2026-12-21", "2026-12-24"])
        let next = try XCTUnwrap(Analytics.nextPlanned(d, compound: "semaglutide", now: now))
        XCTAssertEqual(next.plannedOn, "2026-12-17")
        XCTAssertEqual(Analytics.Trends.planDoseText(next), "Semaglutide 1.25 mg (12.5 units)")
        XCTAssertNil(Analytics.nextPlanned(d, compound: "tirzepatide", now: now))
    }

    func testTwelveHoursInclusiveAndSkipsDoNotCountAsUsed() throws {
        var d = try dashboard()
        d.doses[0].takenAt = "2026-12-13T19:59:59-06:00"
        XCTAssertEqual(Analytics.openPlan(d).count, 5)
        d.doses[0].takenAt = "2026-12-13T20:00:00-06:00"
        XCTAssertEqual(Analytics.openPlan(d).count, 4)
        d.doses[0].skipped = true
        XCTAssertEqual(Analytics.openPlan(d).count, 4)
        XCTAssertEqual(Analytics.recordedMg(d, compound: "semaglutide", since: "2026-12-13", now: LogTime.noon("2026-12-26")), 0)
    }

    func testThursdayEveningSlotMatchesThroughFridayAtEight() throws {
        var d = try dashboard()
        let thursday = try XCTUnwrap(d.dosePlan.firstIndex { $0.plannedOn == "2026-12-17" })
        d.dosePlan[thursday].scheduledUntil = d.dosePlan[thursday].scheduledAt
        var log = try XCTUnwrap(d.doses.first)
        log.takenAt = "2026-12-18T08:00:00-06:00"
        d.doses = [log]
        XCTAssertEqual(Set(Analytics.openPlan(d)), Set(d.dosePlan.filter { $0 != d.dosePlan[thursday] }))

        d.doses[0].takenAt = "2026-12-18T08:00:01-06:00"
        XCTAssertEqual(Set(Analytics.openPlan(d)), Set(d.dosePlan))
    }

    func testLoggingFormKeepsFractionalUnitsAndUsesOnlyTheSelectedSlot() throws {
        let d = try dashboard()
        let afterStart = try XCTUnwrap(LogTime.parse("2026-12-17T21:00:00-06:00"))
        let row = try XCTUnwrap(Analytics.loggingSlot(d, compound: "semaglutide", at: afterStart))
        XCTAssertEqual(row.plannedOn, "2026-12-17")
        XCTAssertEqual(MLStrength.units(mg: "1.25", concentration: 10), "12.5")
        XCTAssertEqual(MLStrength.mg(units: "12.5", concentration: 10), "1.25")
        XCTAssertNil(Analytics.loggingSlot(d, compound: "tirzepatide", at: afterStart))
        XCTAssertNil(Analytics.loggingSlot(d, compound: "semaglutide", at: LogTime.noon("2026-12-14")))
    }

    func testTodayIncludesLateLogAndSkipsAdvanceNeitherSiteNorAnotherCompound() throws {
        let json = """
        {"dose_plan":[{"planned_on":"2026-12-14","compound":"semaglutide","dose_mg":1,
           "scheduled_at":"2026-12-14T07:00:00-06:00"}],
         "protocol":[{"compound":"semaglutide","status":"active","next_site":"Love L"}],
         "doses":[
           {"compound":"semaglutide","dose_mg":1,"taken_at":"2026-12-15T05:30:00Z","notes":"site Abd LR; legacy"},
           {"compound":"tesamorelin","dose_mg":1,"taken_at":"2026-12-14T18:00:00-06:00","site":"Abd LL"},
           {"compound":"semaglutide","skipped":true,"taken_at":"2026-12-15T05:45:00Z","site":"Love R"}]}
        """
        var d = try Dashboard.decode(Data(json.utf8))
        let now = try XCTUnwrap(LogTime.parse("2026-12-15T05:55:00Z"))
        XCTAssertEqual(Analytics.dosesToday(d, now: now).map { $0.skipped == true }, [true, false, false])
        XCTAssertEqual(Analytics.nextSite(d, compound: "semaglutide"), "Abd LL")
        XCTAssertEqual(Analytics.nextSite(d, compound: "tesamorelin"), "Abd UL")
        d.doses.removeAll { $0.skipped == true }
        XCTAssertTrue(Analytics.openPlan(d).isEmpty)
        XCTAssertTrue(Analytics.dosesToday(d, now: now.addingTimeInterval(600)).isEmpty)
        d.doses = []
        XCTAssertEqual(Analytics.nextSite(d, compound: "semaglutide"), "Love L")
        d.protocols = []
        XCTAssertEqual(Analytics.nextSite(d, compound: "semaglutide"), Sites.all.first)
    }

    func testWeeklyRateUsesBothSlotsAndChangesWithWeek() throws {
        let d = try dashboard()
        let weeks = Analytics.planWeeks(d.dosePlan.filter { $0.compound == "semaglutide" })
        XCTAssertEqual(weeks.map { $0.rows.count }, [2, 2])
        XCTAssertEqual(weeks.map(\.mg), [2.5, 6])
        let now = LogTime.noon("2026-12-22")
        let runway = Analytics.compoundRunway(d, "semaglutide", now: now)
        XCTAssertEqual(runway.weeklyMg, 6)
        XCTAssertEqual(runway.weeklyUnits, 60)
        XCTAssertEqual(runway.weeks, 4)
        XCTAssertEqual(Analytics.recordedMg(d, compound: "semaglutide", since: "2026-12-14", now: now), 1.25)
    }

    func testSlotClocksAndMissingTime() throws {
        var d = try dashboard()
        d.doses = []
        let morning = try XCTUnwrap(d.dosePlan.first)
        XCTAssertTrue(morning.when.contains("8:30"))
        XCTAssertTrue(morning.isUpcoming(at: try XCTUnwrap(LogTime.parse("2026-12-14T08:15:00-06:00"))))
        let reminders = ReminderPlanner.requests(d, settings: ReminderSettings(shot: true), now: LogTime.noon("2026-12-13"))
        XCTAssertEqual(reminders.map(\.hour), [8, 20, 8, 20])
        XCTAssertEqual(reminders.map(\.day), ["2026-12-14", "2026-12-17", "2026-12-21", "2026-12-24"])
        XCTAssertTrue(reminders.allSatisfy { $0.id.contains("semaglutide") })
        XCTAssertNil(Analytics.nextPlanned(d, compound: "semaglutide", now: LogTime.noon("2027-01-01")))
    }
}
