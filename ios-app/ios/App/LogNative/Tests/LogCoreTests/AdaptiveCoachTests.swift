import XCTest
@testable import LogCore

final class AdaptiveCoachTests: XCTestCase {
    private func sampleDashboard() throws -> Dashboard {
        let json = """
        {
          "as_of": "2026-12-05T18:00:00Z",
          "profile": { "start_weight_lb": 273.0, "goal_weight_lb": 220.0, "height_in": 71 },
          "goals": [
            { "id": "g1", "kind": "calories", "target": 1900, "unit": "kcal", "status": "active" },
            { "id": "g2", "kind": "protein", "target": 160, "unit": "g", "status": "active" }
          ],
          "doses": [
            { "id": "d1", "taken_at": "2026-11-30T14:00:00Z", "compound": "tirzepatide", "dose_mg": 3.5, "skipped": false }
          ],
          "protocol": [
            { "id": "p1", "compound": "tirzepatide", "half_life_hours": 120, "status": "active" }
          ],
          "daily_totals": [
            { "date": "2026-11-30", "calories": 1500, "protein_g": 150, "meal_count": 3 },
            { "date": "2026-12-01", "calories": 1600, "protein_g": 165, "meal_count": 3 },
            { "date": "2026-12-02", "calories": 1700, "protein_g": 140, "meal_count": 3 },
            { "date": "2026-12-03", "calories": 1800, "protein_g": 155, "meal_count": 3 },
            { "date": "2026-12-04", "calories": 2400, "protein_g": 175, "meal_count": 4 }
          ],
          "weights": [
            { "id": "w1", "measured_at": "2026-11-08T13:00:00Z", "weight_lb": 266.0 },
            { "id": "w2", "measured_at": "2026-11-15T13:00:00Z", "weight_lb": 264.5 },
            { "id": "w3", "measured_at": "2026-11-22T13:00:00Z", "weight_lb": 262.8 },
            { "id": "w4", "measured_at": "2026-11-29T13:00:00Z", "weight_lb": 261.2 },
            { "id": "w5", "measured_at": "2026-12-05T13:00:00Z", "weight_lb": 260.0 }
          ],
          "daily_health": [
            { "day": "2026-11-25", "active_kcal": 800, "steps": 9000 },
            { "day": "2026-11-26", "active_kcal": 850, "steps": 9500 },
            { "day": "2026-11-27", "active_kcal": 780, "steps": 8800 },
            { "day": "2026-11-28", "active_kcal": 900, "steps": 10200 },
            { "day": "2026-11-29", "active_kcal": 820, "steps": 9100 },
            { "day": "2026-11-30", "active_kcal": 840, "steps": 9300 },
            { "day": "2026-12-01", "active_kcal": 810, "steps": 8900 },
            { "day": "2026-12-02", "active_kcal": 830, "steps": 9200 },
            { "day": "2026-12-03", "active_kcal": 790, "steps": 8600 },
            { "day": "2026-12-04", "active_kcal": 910, "steps": 10500 }
          ]
        }
        """.data(using: .utf8)!
        return try Dashboard.decode(json)
    }

    func testWeeklyBankTracksBankedCaloriesAndProteinFloor() throws {
        let d = try sampleDashboard()
        let now = LogTime.noon("2026-12-05")
        let bank = try XCTUnwrap(AdaptiveCoach.weeklyBank(d, on: "2026-12-05", calorieTarget: 1900, proteinFloor: 160, now: now))
        // Mon..Fri eaten = 1500+1600+1700+1800+2400 = 9000 vs 5*1900 = 9500 -> +500 banked!
        XCTAssertEqual(bank.eatenWeek, 9000, accuracy: 0.1)
        XCTAssertEqual(bank.bankedKcal, 500, accuracy: 0.1)
        XCTAssertEqual(bank.remainingWeek, 4300, accuracy: 0.1)
        XCTAssertEqual(bank.daysLeft, 2) // Sat + Sun left (Sat has no food logged yet)
        XCTAssertEqual(bank.rebalancedDaily, 2150, accuracy: 1)
        // Protein >= 90% of 160 (144g): 150, 165, 155, 175 = 4 days hit
        XCTAssertEqual(bank.proteinDaysHit, 4)
        XCTAssertEqual(bank.doseDay, 5)
    }

    func testGLP1OverlayProducesDailySerumCurve() throws {
        let d = try sampleDashboard()
        let now = LogTime.noon("2026-12-05")
        let curve = Analytics.Trends.overlayDaily(d, "glp1", now: now)
        XCTAssertFalse(curve.isEmpty)
        XCTAssertGreaterThan(curve["2026-11-30"] ?? 0, 2.5)
        XCTAssertLessThan(curve["2026-12-05"] ?? 99, curve["2026-11-30"] ?? 0)
    }

    func testCycleNoteUsesDynamicShotDayAndAlignedFloor() throws {
        let d = try sampleDashboard()
        // Last shot in sampleDashboard is 2026-11-30 (Monday). Rebound days 4..6 are Fri..Sun.
        let bank = try XCTUnwrap(AdaptiveCoach.weeklyBank(d, on: "2026-12-01", calorieTarget: 1900, proteinFloor: 160, now: LogTime.noon("2026-12-01")))
        XCTAssertEqual(bank.doseDay, 1)
        XCTAssertTrue(bank.cycleNote.contains("Fri–Sun"), "Expected dynamic Fri–Sun for Monday shot, got: \(bank.cycleNote)")
        XCTAssertFalse(bank.cycleNote.contains("Thu–Sat"))

        // Heavy over-eating clamps rebalancedDaily to min(CaloriePlan.floorKcal, target) = 1500.
        let heavyJson = """
        {"daily_totals":[
            {"date":"2026-11-30","calories":4000},
            {"date":"2026-12-01","calories":4000},
            {"date":"2026-12-02","calories":4000}
        ]}
        """
        let heavy = try Dashboard.decode(Data(heavyJson.utf8))
        let floored = try XCTUnwrap(AdaptiveCoach.weeklyBank(heavy, on: "2026-12-03", calorieTarget: 1900, proteinFloor: nil, now: LogTime.noon("2026-12-03")))
        XCTAssertEqual(floored.rebalancedDaily, CaloriePlan.floorKcal, accuracy: 0.1)

        // When target itself is below floorKcal, floor respects target.
        let lowTarget = try XCTUnwrap(AdaptiveCoach.weeklyBank(heavy, on: "2026-12-03", calorieTarget: 1350, proteinFloor: nil, now: LogTime.noon("2026-12-03")))
        XCTAssertEqual(lowTarget.rebalancedDaily, 1350, accuracy: 0.1)
    }
}
