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
}
