import XCTest
@testable import LogCore

final class ReportSharingTests: XCTestCase {
    func testShareOnlySelectedDaysAndMeasurements() throws {
        let d = try Dashboard.decode(Data(#"""
        {"daily_totals":[{"date":"2026-12-02","protein_g":55},{"date":"2026-12-03","calories":456,"protein_g":66},{"date":"2026-12-03 private","protein_g":77}],
         "meals":[{"notes":"private test note","item":"personal"}],"weights":[{"weight_lb":210,"measured_at":"2026-12-03T13:00:00Z"}]}
        """#.utf8))
        let report = try XCTUnwrap(DiaryReport(dashboard: d, from: "2026-12-03", through: "2026-12-04", metrics: [.protein], water: []))
        let text = try XCTUnwrap(report.agentJSON())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(json["format"] as? String, "log.daily.v1")
        XCTAssertEqual(json["metrics"] as? [String], ["protein"])
        XCTAssertEqual(json["days"] as? [String:[String: Double]], ["2026-12-03": ["protein":66]])
        for prohibited in ["2026-12-02", "private", "personal", "weight", "calories"] {
            XCTAssertFalse(text.contains(prohibited))
        }
    }
}
