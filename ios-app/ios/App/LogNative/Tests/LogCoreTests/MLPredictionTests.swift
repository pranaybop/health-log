import XCTest
@testable import LogCore

final class MLPredictionTests: XCTestCase {
    func testDecodesMLPredictionFromDashboardPayload() throws {
        let json = """
        {
          "as_of": "2026-12-06T02:00:00Z",
          "ml_prediction": {
            "day": "2026-12-05",
            "sleep_crash_prob": 0.298,
            "sleep_crash_level": "low",
            "predicted_hrv_ms": 68.0,
            "hrv_baseline_28d": 59.0,
            "drivers": [
              {"label": "HRV vs. 28-day baseline", "direction": "positive", "detail": "67 ms today (+8 ms)."}
            ],
            "patterns": [
              {"signal": "late_meeting_minutes", "target": "target_next_day_hrv", "summary": "More late meetings -> lower next-day HRV", "r": -0.343, "p_value": 0.0055, "n": 64}
            ]
          }
        }
        """.data(using: .utf8)!

        let dash = try Dashboard.decode(json)
        let pred = try XCTUnwrap(dash.mlPrediction)
        XCTAssertEqual(pred.day, "2026-12-05")
        XCTAssertEqual(pred.sleepCrashProb, 0.298)
        XCTAssertEqual(pred.sleepCrashLevel, "low")
        XCTAssertEqual(pred.predictedHrvMs, 68.0)
        XCTAssertEqual(pred.hrvBaseline28d, 59.0)
        XCTAssertEqual(pred.drivers?.count, 1)
        XCTAssertEqual(pred.patterns?.first?.r, -0.343)
    }

    func testMissingMLPredictionDecodesAsNil() throws {
        let json = #"{"as_of":"2026-12-06T02:00:00Z"}"#.data(using: .utf8)!
        let dash = try Dashboard.decode(json)
        XCTAssertNil(dash.mlPrediction)
    }
}
