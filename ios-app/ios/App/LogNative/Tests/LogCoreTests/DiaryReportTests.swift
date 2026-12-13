import XCTest
@testable import LogCore

final class DiaryReportTests: XCTestCase {
    func testMissingDaySplitAndPreviousPeriod() throws {
        let d = try Dashboard.decode(Data(#"""
        {"daily_totals":[{"date":"2026-11-01","calories":120},{"date":"2026-11-04","calories":0},{"date":"2026-11-06","calories":200,"protein_g":12}],
        "weights":[{"weight_lb":172,"measured_at":"2026-11-04T17:00:00Z"},{"weight_lb":175,"measured_at":"2026-11-04T13:00:00Z"}]}
        """#.utf8))
        let report = try XCTUnwrap(DiaryReport(dashboard: d, from: "2026-11-04", through: "2026-11-06",
                                               metrics: [.weight, .calories], water: []))
        let series = try XCTUnwrap(report.series.first)
        XCTAssertEqual(series.average, 100)
        XCTAssertEqual(series.previousMean, 120)
        XCTAssertEqual(series.previousCount, 1)
        XCTAssertEqual(series.points.map(\.segment), [0, 1])
        XCTAssertEqual(report.data["2026-11-04"]?["weight"], 172)
        XCTAssertNil(report.data["2026-11-06"]?["protein"])
        XCTAssertTrue(report.csv.contains("2026-11-05,,\r\n"))
        XCTAssertFalse(report.csv.contains("2026-11-01"))
        XCTAssertEqual(report.days.count, 3)
    }

    func testCustomRangeAndWaterSources() throws {
        let d = try Dashboard.decode(Data(#"{"health_metrics":{"water_oz":[["2026-03-08",16]]}}"#.utf8))
        let drinks = [HydrationJournal.Drink(id: UUID(), at: LogTime.noon("2026-03-08"), day: "2026-03-08", ounces: 8)]
        let report = try XCTUnwrap(DiaryReport(dashboard: d, from: "2026-03-07", through: "2026-03-09",
                                                metrics: [.healthWater, .water], water: drinks))
        XCTAssertEqual(report.days, ["2026-03-07","2026-03-08","2026-03-09"])
        XCTAssertEqual(report.data["2026-03-08"], ["healthWater": 16, "water": 8])
        for dates in [("2026-12-01","2026-11-30"),("2026-01-01","2027-01-01"),("2026-02-30","2026-03-01")] {
            XCTAssertNil(DiaryReport(dashboard: d, from: dates.0, through: dates.1, metrics: [.water], water: []))
        }
        XCTAssertNil(DiaryReport(dashboard: d, from: "2026-03-08", through: "2026-03-08", metrics: [], water: []))
    }
}
