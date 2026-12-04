import XCTest
@testable import LogCore

final class OfficeTests: XCTestCase {
    func report(_ json: String) throws -> OfficeReport { try OfficeReport.decode(Data(json.utf8)) }
    func at(_ s: String) -> Date { LogTime.parse(s)! }

    let json = #"""
    {"now":"2026-11-24T23:20:00Z","visits":[
      {"id":"a","arrived_at":"2026-11-24T14:45:00Z","left_at":null,"minutes":null},
      {"id":"b","arrived_at":"2026-11-23T14:10:00Z","left_at":"2026-11-23T21:40:00Z","minutes":450},
      {"id":"c","arrived_at":"2026-11-17T15:00:00Z","left_at":"2026-11-17T21:30:00Z","minutes":390},
      {"id":"d","arrived_at":"2026-11-18T14:30:00Z","left_at":"2026-11-18T20:00:00Z","minutes":330}
    ]}
    """#

    func testOpenVisitCountsToNow() throws {
        let r = try report(json)
        let now = at("2026-11-24T19:15:00Z") // 1:15 PM CT, in since 8:45 AM CT
        XCTAssertEqual(OfficeCalc.inSince(r), at("2026-11-24T14:45:00Z"))
        let t = try XCTUnwrap(OfficeCalc.today(r, now: now))
        XCTAssertEqual(t.minutes, 270, accuracy: 0.01)
        XCTAssertFalse(t.metTarget)
        XCTAssertEqual(t.share, 0.75, accuracy: 0.001)
    }

    func testWeekRollUpIsSixHoursPerOfficeDay() throws {
        let r = try report(json)
        let now = at("2026-11-24T19:15:00Z")
        let weeks = OfficeCalc.weeks(r, now: now, count: 4)
        XCTAssertEqual(weeks.map(\.monday), ["2026-11-23", "2026-11-16", "2026-11-09", "2026-11-02"])
        let w = weeks[0]
        XCTAssertEqual(w.officeDays, 2)
        XCTAssertEqual(w.minutes, 720, accuracy: 0.01)        // 450 + 270
        XCTAssertEqual(w.targetMinutes, 720)                  // 2 days × 6 h
        XCTAssertEqual(w.daysMet, 1)
        let last = weeks[1]
        XCTAssertEqual(last.officeDays, 2)
        XCTAssertEqual(last.minutes, 720)
        XCTAssertEqual(last.daysMet, 1)                       // 390 met, 330 not
        XCTAssertEqual(weeks[2].officeDays, 0)
    }

    func testDaysUseCentralTime() throws {
        // 11:30 PM CT on Nov 23 is Nov 24 in UTC; it belongs to Monday the 23rd.
        let r = try report(#"{"visits":[{"id":"x","arrived_at":"2026-11-24T05:30:00Z","left_at":"2026-11-24T06:00:00Z","minutes":30}]}"#)
        XCTAssertEqual(OfficeCalc.days(r, now: at("2026-11-24T12:00:00Z")).map(\.key), ["2026-11-23"])
    }

    func testEmptyAndFormat() throws {
        let r = try report(#"{"now":"2026-12-03T18:28:12Z","visits":[]}"#)
        XCTAssertTrue(r.visits.isEmpty)
        XCTAssertNil(OfficeCalc.inSince(r))
        XCTAssertEqual(OfficeCalc.hm(305), "5 h 5 m")
        XCTAssertEqual(OfficeCalc.hm(45), "45 m")
    }

    func testHomeNightIsSplitAtMidnight() throws {
        // Home 4:05 PM Mon to 8:15 AM Tue (Central): 7 h 55 m on Monday, 8 h 15 m on Tuesday.
        let r = try report(#"{"visits":[],"home_visits":[{"id":"h","arrived_at":"2026-11-23T22:05:00Z","left_at":"2026-11-24T14:15:00Z","minutes":970}]}"#)
        let days = OfficeCalc.days(r.home, now: at("2026-11-24T20:00:00Z"))
        XCTAssertEqual(days.map(\.key), ["2026-11-24", "2026-11-23"])
        XCTAssertEqual(days[0].minutes, 495, accuracy: 0.01)
        XCTAssertEqual(days[1].minutes, 475, accuracy: 0.01)
        XCTAssertEqual(days[1].visits, 1)
        XCTAssertEqual(days[0].visits, 0)
        XCTAssertTrue(r.visits.isEmpty)
    }

    func testOpenHomeVisitTodayOnly() throws {
        // Home since 2:30 PM CT; at 11:20 PM CT that is 8 h 50 m today.
        let r = try report(#"{"visits":[],"home_visits":[{"id":"h","arrived_at":"2026-11-24T20:30:00Z","left_at":null,"minutes":null}]}"#)
        let now = at("2026-11-25T05:20:00Z")
        XCTAssertEqual(OfficeCalc.inSince(r.home), at("2026-11-24T20:30:00Z"))
        XCTAssertEqual(try XCTUnwrap(OfficeCalc.today(r.home, now: now)).minutes, 530, accuracy: 0.01)
    }

    func testOlderServerWithoutHome() throws {
        let r = try report(#"{"visits":[]}"#)
        XCTAssertNil(r.homeVisits)
        XCTAssertTrue(r.home.isEmpty)
    }

    func testGymVisits() throws {
        let r = try report(#"{"visits":[],"home_visits":[],"gym_visits":[{"id":"g","arrived_at":"2026-11-24T23:20:00Z","left_at":"2026-11-25T00:35:00Z","minutes":75}]}"#)
        let now = at("2026-11-25T05:00:00Z")
        XCTAssertEqual(r.gym.count, 1)
        XCTAssertEqual(try XCTUnwrap(OfficeCalc.today(r.gym, now: now)).minutes, 75, accuracy: 0.01)
        XCTAssertNil(OfficeCalc.inSince(r.gym))
        XCTAssertEqual(OfficeCalc.weeks(r.gym, now: now, count: 1).first?.officeDays, 1)
        XCTAssertTrue(try report(#"{"visits":[]}"#).gym.isEmpty)
    }
}
