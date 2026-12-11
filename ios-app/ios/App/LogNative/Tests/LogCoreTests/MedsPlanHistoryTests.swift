import XCTest
@testable import LogCore
@testable import LogUI

final class MedsPlanHistoryTests: XCTestCase {
    private func decode<T: Decodable>(_ json: String) throws -> T {
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(T.self, from: Data(json.utf8))
    }

    func testTitrationListsOnlyStrengthChanges() throws {
        let doses: [Dose] = try decode(#"""
        [{"taken_at":"2026-09-01T08:00:00-05:00","compound":"tirzepatide","dose_mg":5},
         {"taken_at":"2026-09-08T08:00:00-05:00","compound":"tirzepatide","dose_mg":5},
         {"taken_at":"2026-09-15T08:00:00-05:00","compound":"retatrutide","dose_mg":2},
         {"taken_at":"2026-09-22T08:00:00-05:00","compound":"retatrutide","dose_mg":2},
         {"taken_at":"2026-09-29T08:00:00-05:00","compound":"retatrutide","skipped":true},
         {"taken_at":"2026-10-06T08:00:00-05:00","compound":"retatrutide","dose_mg":2},
         {"taken_at":"2026-10-13T08:00:00-05:00","compound":"retatrutide","dose_mg":3},
         {"taken_at":"2026-10-20T08:00:00-05:00","compound":"retatrutide","dose_mg":3},
         {"taken_at":"2026-10-27T08:00:00-05:00","compound":"retatrutide","dose_mg":2.5}]
        """#)
        let steps = Analytics.strengthChanges(doses)
        XCTAssertEqual(steps.map(\.mg), [5, 2, 3, 2.5])
        XCTAssertEqual(steps.map { $0.dose.compound }, ["tirzepatide", "retatrutide", "retatrutide", "retatrutide"])

        let notes = steps.indices.map { MLTitrationCard.note(steps[$0], prev: $0 > 0 ? steps[$0 - 1] : nil) }
        XCTAssertEqual(notes, ["Started", "Switched from Tirzepatide", "Up from 2 mg", "Down from 3 mg"])
    }

    func testActivePlanComesFirstAndEndedPlansAreSeparate() throws {
        let rows: [DosePlanRow] = try decode(#"""
        [{"planned_on":"2026-10-01","compound":"tirzepatide","dose_mg":5},
         {"planned_on":"2026-10-08","compound":"tirzepatide","dose_mg":5},
         {"planned_on":"2026-12-06","compound":"retatrutide","dose_mg":2},
         {"planned_on":"2026-12-13","compound":"retatrutide","dose_mg":2},
         {"planned_on":"2026-11-01","compound":"semaglutide","dose_mg":1}]
        """#)
        let groups = Analytics.planGroups(rows, today: "2026-12-11")
        XCTAssertEqual(groups.active.map { $0.first?.compound }, ["retatrutide"])
        XCTAssertEqual(groups.active.first?.count, 2)
        XCTAssertEqual(groups.ended.map { $0.first?.compound }, ["semaglutide", "tirzepatide"])

        let later = Analytics.planGroups(rows, today: "2026-12-14")
        XCTAssertTrue(later.active.isEmpty)
        XCTAssertEqual(later.ended.count, 3)
    }
}
