import XCTest
@testable import LogActivity
@testable import LogCore

final class HomeWidgetsTests: XCTestCase {
    private let today = "2026-11-24"

    func testReadinessOmitsYesterday() throws {
        let now = LogTime.noon(today)
        let yesterday = LogTime.shift(today, -1)
        let d = try dashboard(heart(through: yesterday, todayHrv: nil))
        let trend = Analytics.smoothWeights(d)
        let prior = try XCTUnwrap(Readiness.day(yesterday, d: d, trend: trend))
        XCTAssertNil(Readiness.day(today, d: d, trend: trend))

        let snap = WidgetSnapshot.make(d, now: now)
        XCTAssertNil(snap.readiness)
        XCTAssertNil(snap.readinessBand)

        let stale = snapStored(asOf: LogTime.noon(yesterday), readiness: prior.score, band: prior.band)
        XCTAssertNil(ReadinessWidgetView(entry: SnapshotEntry(date: now, snap: stale)).todayScore)
        XCTAssertNil(ReadinessWidgetView(entry: SnapshotEntry(date: now, snap: snap)).todayScore)
    }

    func testReadinessUsesTodaysScore() throws {
        let now = LogTime.noon(today)
        let yesterday = LogTime.shift(today, -1)
        let d = try dashboard(heart(through: yesterday, todayHrv: 80))
        let trend = Analytics.smoothWeights(d)
        let day = try XCTUnwrap(Readiness.day(today, d: d, trend: trend))
        let prior = try XCTUnwrap(Readiness.day(yesterday, d: d, trend: trend))
        XCTAssertNotEqual(day.score, prior.score)

        let snap = WidgetSnapshot.make(d, now: now)
        XCTAssertEqual(snap.readiness ?? -1, day.score, accuracy: 1e-9)
        XCTAssertEqual(snap.readinessBand, day.band)
        XCTAssertEqual(ReadinessWidgetView(entry: SnapshotEntry(date: now, snap: snap)).todayScore ?? -1, day.score, accuracy: 1e-9)
    }

    func testFoodRingMatchesCaloriesLeft() {
        let now = LogTime.noon(today)
        let s = snapStored(asOf: now, calories: 500, calorieTarget: 2000, protein: 75, proteinTarget: 150)
        let view = FoodWidgetView(entry: SnapshotEntry(date: now, snap: s))
        XCTAssertEqual(view.left(s) ?? 0, 1500, accuracy: 1e-9)
        XCTAssertEqual(view.calorieGauge(s) ?? -1, 0.75, accuracy: 1e-9)
        XCTAssertEqual(view.proteinBar(75, s) ?? -1, 0.5, accuracy: 1e-9)

        let over = snapStored(asOf: now, calories: 2500, calorieTarget: 2000, protein: 180, proteinTarget: 150)
        let overView = FoodWidgetView(entry: SnapshotEntry(date: now, snap: over))
        XCTAssertEqual(overView.left(over) ?? 0, -500, accuracy: 1e-9)
        XCTAssertEqual(overView.calorieGauge(over) ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(overView.proteinBar(180, over) ?? -1, 1, accuracy: 1e-9)

        // A snapshot from yesterday is a new day: the full target is left, and the ring is full.
        let stale = snapStored(asOf: LogTime.noon(LogTime.shift(today, -1)), calories: 500, calorieTarget: 2000, protein: 80, proteinTarget: 150)
        let staleView = FoodWidgetView(entry: SnapshotEntry(date: now, snap: stale))
        XCTAssertEqual(staleView.left(stale) ?? 0, 2000, accuracy: 1e-9)
        XCTAssertEqual(staleView.calorieGauge(stale) ?? -1, 1, accuracy: 1e-9)
        XCTAssertEqual(staleView.proteinBar(0, stale) ?? -1, 0, accuracy: 1e-9)
    }

    func testFoodDrawsNoBarWithoutATarget() {
        let now = LogTime.noon(today)
        let s = snapStored(asOf: now, calories: 800, protein: 40)
        let view = FoodWidgetView(entry: SnapshotEntry(date: now, snap: s))
        XCTAssertNil(view.left(s))
        XCTAssertNil(view.calorieGauge(s))
        XCTAssertNil(view.proteinBar(40, s))

        let zero = snapStored(asOf: now, calories: 800, calorieTarget: 0, protein: 40, proteinTarget: 0)
        let zeroView = FoodWidgetView(entry: SnapshotEntry(date: now, snap: zero))
        XCTAssertNil(zeroView.left(zero))
        XCTAssertNil(zeroView.calorieGauge(zero))
        XCTAssertNil(zeroView.proteinBar(40, zero))
    }

    /// Eleven heart-rate rows ending on `yesterday`, so that day can score and today cannot unless `todayHrv` is set.
    private func heart(through yesterday: String, todayHrv: Double?) -> [[String: Any]] {
        var rows: [[String: Any]] = (0..<11).map { i in
            ["day": LogTime.shift(yesterday, -i), "hrv_ms": 50, "resting_hr": 55]
        }
        if let todayHrv {
            rows.append(["day": today, "hrv_ms": todayHrv, "resting_hr": 55])
        }
        return rows
    }

    private func dashboard(_ health: [[String: Any]]) throws -> Dashboard {
        let obj: [String: Any] = ["daily_health": health, "workouts": [] as [Any]]
        return try Dashboard.decode(JSONSerialization.data(withJSONObject: obj))
    }

    private func snapStored(asOf: Date, readiness: Double? = nil, band: String? = nil,
                            calories: Double? = nil, calorieTarget: Double? = nil,
                            protein: Double? = nil, proteinTarget: Double? = nil) -> WidgetSnapshot {
        WidgetSnapshot(asOf: asOf, trend: nil, lost: nil, goal: nil, fraction: nil, weekly: nil, goalETA: nil,
                       spark: [], readiness: readiness, readinessBand: band, calories: calories,
                       calorieTarget: calorieTarget, protein: protein, proteinTarget: proteinTarget)
    }
}
