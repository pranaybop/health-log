#if os(iOS)
import XCTest
import LogCore
import Whoop5Protocol
import WhoopRS
@testable import LogWhoop

final class WhoopTests: XCTestCase {

    private func hexData(_ hex: String) -> Data {
        let clean = hex.filter { !$0.isWhitespace }
        var bytes: [UInt8] = []
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            bytes.append(UInt8(clean[idx..<next], radix: 16)!)
            idx = next
        }
        return Data(bytes)
    }

    func testDeviceFamilyDetection() {
        XCTAssertEqual(
            DeviceFamily.detect(fromServiceUUIDs: ["fd4b0001-cce1-4033-93ce-002d5875f58a"]),
            .whoop5
        )
        XCTAssertEqual(
            DeviceFamily.detect(fromServiceUUIDs: ["61080001-8d6d-82b8-614a-1c8cb0f8dcc6"]),
            .whoop4
        )
        XCTAssertNil(DeviceFamily.detect(fromServiceUUIDs: ["180d"]))
    }

    func testBatteryFixturesFromRealHardware() {
        var processor = WhoopFrameProcessor()
        // Captured WHOOP 5.0 0x1A battery frames from rudra5417/whoop5-protocol: 41% and 45%.
        let frame41 = hexData("aa0110000100208124021a040129000000000000d5a361c3")
        let frame45 = hexData("aa01100001002081244a1a02012d000000000000e606bf28")

        // Split across two BLE notifications to verify reassembly.
        XCTAssertTrue(processor.ingestFramed(frame41.prefix(10)).isEmpty)
        XCTAssertEqual(processor.ingestFramed(frame41.dropFirst(10)), [.battery(41)])
        XCTAssertEqual(processor.ingestFramed(frame45), [.battery(45)])
    }

    func testRealtimePacketDecodingAndOffWristFlag() {
        // Captured WHOOP 5.0 0x28 packet (HR 81, flag 2, R-R 708 ms).
        let packetBytes = [UInt8](hexData("28021070b06a0a375102c402bf020000000001003ce5fab7"))
        let live = Whoop5Wire.Realtime(packet: packetBytes)
        XCTAssertNotNil(live)
        XCTAssertEqual(live?.heartRate, 81)
        XCTAssertEqual(live?.flag, 2)
        XCTAssertEqual(live?.valid, true)
        XCTAssertEqual(live?.rrMilliseconds, 708)

        // Wrap in a valid WHOOP 5.0 frame and feed through WhoopFrameProcessor.
        var payload = Array(packetBytes.prefix(20))
        payload += Whoop5Wire.littleEndian32(Whoop5Wire.crc32IEEE(payload))
        let framed = Whoop5Wire.wrap(payload)
        var processor = WhoopFrameProcessor()
        let events = processor.ingestFramed(framed)
        XCTAssertEqual(events.count, 1)
        if case .realtime(let r) = events.first {
            XCTAssertEqual(r.heartRate, 81)
            XCTAssertEqual(r.rrMilliseconds, 708)
            XCTAssertTrue(r.valid)
        } else {
            XCTFail("Expected .realtime event")
        }
    }

    func testDailySummaryRMSSDAndMetricsPayload() {
        var summary = WhoopDailySummary(day: "2026-12-04")
        let now = Date()

        // Off-wrist (flag 0) sample must be ignored for daily aggregation.
        summary.record(WhoopReading(timestamp: now, receivedAt: now, heartRate: 99, rrMilliseconds: 600, flag: 0))
        XCTAssertNil(summary.latestHeartRate)
        XCTAssertEqual(summary.sampleCount, 0)

        // Record 6 valid samples with known R-R intervals: diffs = +20, -20, +20, -20, +20 -> RMSSD = 20.0 ms.
        let rrs = [800, 820, 800, 820, 800, 820]
        let hrs = [72, 70, 75, 74, 73, 71]
        for (hr, rr) in zip(hrs, rrs) {
            summary.record(WhoopReading(timestamp: now, receivedAt: now, heartRate: hr, rrMilliseconds: rr, flag: 2))
        }
        summary.recordBattery(84, at: now)
        summary.recordPackBattery(92, at: now)
        summary.recordCharging(true, at: now)
        summary.recordMotionG(0.42, at: now)

        XCTAssertEqual(summary.latestHeartRate, 71)
        XCTAssertEqual(summary.minHeartRate, 70)
        XCTAssertEqual(summary.maxHeartRate, 75)
        XCTAssertEqual(summary.avgHeartRate ?? 0, 72.5, accuracy: 0.01)
        XCTAssertEqual(summary.batteryPercent, 84)
        XCTAssertEqual(summary.packBatteryPercent, 92)
        XCTAssertTrue(summary.isCharging)
        XCTAssertEqual(summary.hrvRmssdMs ?? 0, 20.0, accuracy: 0.01)
        XCTAssertEqual(summary.hrvSdnnMs ?? 0, 10.0, accuracy: 0.01)

        let rows = summary.healthMetricsPayload()
        let byMetric = Dictionary(uniqueKeysWithValues: rows.map { ($0["metric"] as! String, $0["value"] as! Double) })
        XCTAssertEqual(byMetric["whoop_hr_bpm"], 71)
        XCTAssertEqual(byMetric["whoop_min_hr_bpm"], 70)
        XCTAssertEqual(byMetric["whoop_max_hr_bpm"], 75)
        XCTAssertEqual(byMetric["whoop_avg_hr_bpm"], 72.5)
        XCTAssertEqual(byMetric["whoop_hrv_rmssd_ms"], 20.0)
        XCTAssertEqual(byMetric["whoop_hrv_sdnn_ms"], 10.0)
        XCTAssertEqual(byMetric["whoop_battery_pct"], 84)
        XCTAssertEqual(byMetric["whoop_pack_battery_pct"], 92)
        XCTAssertEqual(byMetric["whoop_motion_g"], 0.4)

        // Every metric name must satisfy log.health_metrics CHECK (metric ~ '^[a-z0-9_]{2,40}$').
        let regex = try! NSRegularExpression(pattern: "^[a-z0-9_]{2,40}$")
        for key in byMetric.keys {
            let range = NSRange(key.startIndex..., in: key)
            XCTAssertNotNil(regex.firstMatch(in: key, range: range), "Invalid metric key: \(key)")
        }
    }

    func testStandardHeartRateFallbackParser() {
        // 8-bit HR (76 bpm) + R-R interval (819 -> ~800 ms).
        let data = Data([0x10, 76, 0x33, 0x03])
        let reading = WhoopFrameProcessor.parseStandardHeartRate(data)
        XCTAssertEqual(reading?.heartRate, 76)
        XCTAssertEqual(reading?.rrMilliseconds, 800)
        XCTAssertEqual(reading?.valid, true)
    }

    func testWhoopRSCodecAndPhysioMath() {
        let codec = WhoopCodec(gen: .gen5)
        let hello = codec.getHelloFrame(seq: 1)
        XCTAssertGreaterThan(hello.count, 12)
        XCTAssertEqual(hello.first, 0xAA)

        let offload = codec.offloadStart()
        XCTAssertGreaterThan(offload.count, 12)

        // Verify physio-algo RMSSD via WhoopFFI.xcframework.
        let rmssd = WhoopRS.hrvRmssd(rrMs: [800, 820, 800, 820, 800, 820])
        XCTAssertNotNil(rmssd)
        XCTAssertEqual(rmssd ?? 0, 20.0, accuracy: 0.5)
    }

    func testWhoopEnrichesReadinessAndSleepWhenAppleWatchMissing() throws {
        // 10 baseline days with Apple Health HRV/RHR/Sleep, then day 11 missing Apple Watch
        // entirely but populated by WHOOP metrics in health_metrics.
        // WHOOP has its own 10-day baseline: its RMSSD and minimum heart rate are judged against
        // that, never against the Apple Watch SDNN / resting heart rate.
        let baselineDays: [[String: Any]] = (1...10).map { i in
            let day = String(format: "2026-11-%02d", i)
            return ["day": day, "hrv_ms": 50.0, "resting_hr": 60.0, "sleep_hours": 7.5]
        }
        func whoopSeries(_ base: Double, _ today: Double) -> [[Any]] {
            (1...10).map { [String(format: "2026-11-%02d", $0), base] } + [["2026-11-11", today]]
        }
        let payload: [String: Any] = [
            "daily_health": baselineDays,
            "health_metrics": [
                "whoop_hrv_rmssd_ms": whoopSeries(52, 62.0),
                "whoop_min_hr_bpm": whoopSeries(58, 56.0),
                "whoop_sleep_hours": whoopSeries(7.4, 8.1),
                "whoop_resp_rate": [["2026-11-11", 14.2]],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let dashboard = try Dashboard.decode(data)

        XCTAssertEqual(Analytics.sleepHours(dashboard, on: "2026-11-11") ?? 0, 8.1, accuracy: 0.01)

        let readiness = try XCTUnwrap(Readiness.day("2026-11-11", d: dashboard))
        let byId = Dictionary(uniqueKeysWithValues: readiness.parts.map { ($0.id, $0.value) })
        XCTAssertEqual(byId["hrv"] ?? 0, 62.0, accuracy: 0.01)
        XCTAssertEqual(byId["rhr"] ?? 0, 56.0, accuracy: 0.01)
        XCTAssertEqual(byId["sleep"] ?? 0, 8.1, accuracy: 0.01)
        XCTAssertGreaterThan(readiness.score, 5.0)
    }

    /// A day with only WHOOP data must not read as a drop just because WHOOP's RMSSD runs lower
    /// than the Watch's SDNN (and its skin temperature lower than wrist temperature).
    func testWhoopOnlyDayIsJudgedAgainstItsOwnBaseline() throws {
        let days = (1...10).map { String(format: "2026-11-%02d", $0) }
        let payload: [String: Any] = [
            "daily_health": days.enumerated().map { i, day in
                ["day": day, "hrv_ms": i % 2 == 0 ? 49.0 : 51.0, "resting_hr": 60.0] as [String: Any]
            },
            "health_metrics": [
                "whoop_hrv_rmssd_ms": days.enumerated().map { i, day in [day, i % 2 == 0 ? 29.0 : 31.0] } + [["2026-11-11", 30.0]],
                "whoop_min_hr_bpm": days.map { [$0, 52.0] } + [["2026-11-11", 52.0]],
            ],
        ]
        let d = try Dashboard.decode(JSONSerialization.data(withJSONObject: payload))

        let readiness = try XCTUnwrap(Readiness.day("2026-11-11", d: d))
        let hrv = try XCTUnwrap(readiness.parts.first { $0.id == "hrv" })
        XCTAssertEqual(hrv.value, 30, accuracy: 0.01)
        XCTAssertEqual(hrv.normal, 30, accuracy: 0.01)
        XCTAssertEqual(hrv.z, 0, accuracy: 0.01)
        let rhr = try XCTUnwrap(readiness.parts.first { $0.id == "rhr" })
        XCTAssertEqual(rhr.z, 0, accuracy: 0.01)

        let checks = Analytics.offNormal(d, on: "2026-11-11")
        let hrvCheck = try XCTUnwrap(checks.first { $0.spec.id == "hrv_ms" })
        XCTAssertEqual(hrvCheck.median, 30, accuracy: 0.01)
        XCTAssertFalse(hrvCheck.off)
        XCTAssertFalse(checks.contains { $0.off })
    }

    /// Both sensors on the day: each is scored against its own normal and the scores averaged.
    func testReadinessAveragesPerSensorScores() throws {
        let days = (1...10).map { String(format: "2026-11-%02d", $0) }
        let payload: [String: Any] = [
            "daily_health": days.map { ["day": $0, "hrv_ms": 50.0, "resting_hr": 60.0] as [String: Any] }
                + [["day": "2026-11-11", "hrv_ms": 50.0, "resting_hr": 60.0]],
            "health_metrics": [
                "whoop_hrv_rmssd_ms": days.map { [$0, 30.0] } + [["2026-11-11", 36.0]],
            ],
        ]
        let d = try Dashboard.decode(JSONSerialization.data(withJSONObject: payload))
        let hrv = try XCTUnwrap(Readiness.day("2026-11-11", d: d)?.parts.first { $0.id == "hrv" })
        // Watch: 0. WHOOP: +6 ms over a 3 ms minimum spread = +2. Averaged: +1. Shown: the Watch value.
        XCTAssertEqual(hrv.z, 1, accuracy: 0.01)
        XCTAssertEqual(hrv.value, 50, accuracy: 0.01)
        XCTAssertEqual(hrv.normal, 50, accuracy: 0.01)
    }

    private func record(_ unix: UInt32, steps: UInt16) -> HistorySummary {
        HistorySummary(version: 24, unix: unix, heartRate: 60, rrIntervals: [], gravity: nil, skinTempC: nil,
                       skinTempRaw: nil, spo2Red: nil, spo2Ir: nil, spo2Pct: nil, respRaw: nil, steps: steps,
                       activityClass: nil, sleepState: nil, signalFlags: nil, signalQuality: nil,
                       dynamicAccelerationG: nil, opticalBaselineA: nil, opticalBaselineB: nil, opticalAmpA: nil,
                       opticalAmpB: nil, opticalSignalPoor: nil, recordIndex: nil, tempAux1Raw: nil, tempAux2Raw: nil,
                       sleepStateRaw: nil, rawU828: nil, rawU829: nil, rawU1630: nil, rawF32105: nil, rawU1626: nil,
                       unpinned: nil)
    }

    /// A multi-day offload is split by local day, and offloading the same records again adds nothing.
    func testOffloadSplitsByDayAndIgnoresReOffload() {
        let day1 = LogTime.noon("2026-12-04")
        let day2 = LogTime.noon("2026-12-05")
        let recs = [
            record(UInt32(day1.timeIntervalSince1970), steps: 100),
            record(UInt32(day1.timeIntervalSince1970) + 60, steps: 50),
            record(UInt32(day1.timeIntervalSince1970) + 60, steps: 50), // duplicate timestamp
            record(UInt32(day2.timeIntervalSince1970), steps: 30),
        ]
        let groups = WhoopDailySummary.groupByDay(recs)
        XCTAssertEqual(groups["2026-12-04"]?.count, 2)
        XCTAssertEqual(groups["2026-12-05"]?.count, 1)

        var s = WhoopDailySummary(day: "2026-12-05")
        s.applyOffload(records: recs)
        XCTAssertEqual(s.offloadRecordCount, 1)
        let afterFirst = s.steps
        s.applyOffload(records: recs)
        XCTAssertEqual(s.offloadRecordCount, 1)
        XCTAssertEqual(s.steps, afterFirst)
    }

    /// Unknown age/sex/size: strain, zones and VO2max are skipped, not computed from made-up values.
    func testOffloadWithoutBiometricsSkipsPersonalFormulas() {
        let start = UInt32(LogTime.noon("2026-12-05").timeIntervalSince1970)
        let recs = (0..<30).map { record(start + UInt32($0), steps: 0) }
        var s = WhoopDailySummary(day: "2026-12-05")
        s.applyOffload(records: recs, biometrics: .unknown)
        XCTAssertNil(s.strainScore)
        XCTAssertNil(s.estimatedVo2Max)
        XCTAssertEqual(WhoopBiometrics(age: 5, sex: "other", weightKg: 2000, heightCm: 40), .unknown)
    }

    func testSummaryStoreUsesProtectedFileAndMigratesDefaults() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("whoop-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "whoop-store-test-\(UUID().uuidString)"))
        var legacy = WhoopDailySummary(day: "2026-12-05")
        legacy.steps = 1234
        defaults.set(try JSONEncoder().encode(legacy), forKey: WhoopSummaryStore.legacyDefaultsKey)

        let migrated = try XCTUnwrap(WhoopSummaryStore.load(directory: dir, defaults: defaults))
        XCTAssertEqual(migrated.steps, 1234)
        XCTAssertNil(defaults.data(forKey: WhoopSummaryStore.legacyDefaultsKey))
        XCTAssertTrue(FileManager.default.fileExists(atPath: WhoopSummaryStore.fileURL(in: dir).path))
        let excluded = try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(excluded, true)

        WhoopSummaryStore.clear(directory: dir, defaults: defaults)
        XCTAssertNil(WhoopSummaryStore.load(directory: dir, defaults: defaults))
    }

    @MainActor
    func testSummaryWritesAreThrottled() {
        var writes = 0
        let throttle = WhoopSummaryWriteThrottle(interval: 30) { writes += 1 }
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        throttle.request(now: t0)
        throttle.request(now: t0.addingTimeInterval(1))
        throttle.request(now: t0.addingTimeInterval(2))
        XCTAssertEqual(writes, 1)
        throttle.request(force: true, now: t0.addingTimeInterval(3))
        XCTAssertEqual(writes, 2)
        throttle.cancel()
    }

    func testWhoopFuelCueAndDoseRecoveryCorrelation() throws {
        let payload: [String: Any] = [
            "goals": [
                ["kind": "calories", "target": 2000, "status": "active"],
                ["kind": "protein", "target": 180, "status": "active"],
            ],
            "daily_totals": [
                ["date": "2026-12-04", "calories": 1100, "protein_g": 95],
            ],
            "doses": [
                ["id": "d1", "taken_at": "2026-11-20T14:00:00Z", "compound": "retatrutide", "dose_mg": 4.0],
                ["id": "d2", "taken_at": "2026-11-27T14:00:00Z", "compound": "retatrutide", "dose_mg": 4.0],
            ],
            "health_metrics": [
                "whoop_strain": [["2026-12-04", 14.5]],
                "whoop_min_hr_bpm": [
                    ["2026-11-20", 64.0], ["2026-11-21", 65.0],
                    ["2026-11-24", 58.0], ["2026-11-25", 59.0],
                    ["2026-11-27", 63.0], ["2026-11-28", 64.0],
                    ["2026-12-01", 58.0], ["2026-12-02", 59.0],
                ],
                "whoop_hrv_rmssd_ms": [
                    ["2026-11-20", 42.0], ["2026-11-21", 44.0],
                    ["2026-11-24", 56.0], ["2026-11-25", 54.0],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let dashboard = try Dashboard.decode(data)

        let fuel = try XCTUnwrap(WhoopAnalytics.fuelCue(dashboard: dashboard, dayKey: "2026-12-04"))
        XCTAssertTrue(fuel.isUnderFueled)
        XCTAssertTrue(fuel.message.contains("High strain (14.5)"))

        let recovery = try XCTUnwrap(WhoopAnalytics.doseRecovery(dashboard: dashboard))
        XCTAssertGreaterThan(recovery.rhrDelta ?? 0, 4.0)
        XCTAssertLessThan(recovery.hrvDelta ?? 0, -8.0)
    }

    func testSensorPriorityCombineModes() {
        let blended = LogPreferences.combine(watch: 50, whoop: 70, blend: true, priority: .autoBlend)
        XCTAssertEqual(blended?.value, 60)
        XCTAssertEqual(blended?.source, "Blended")

        let whoopFirst = LogPreferences.combine(watch: 50, whoop: 70, blend: true, priority: .whoopFirst)
        XCTAssertEqual(whoopFirst?.value, 70)
        XCTAssertEqual(whoopFirst?.source, "WHOOP")

        let watchFirst = LogPreferences.combine(watch: 50, whoop: 70, blend: true, priority: .watchFirst)
        XCTAssertEqual(watchFirst?.value, 50)
        XCTAssertEqual(watchFirst?.source, "Watch")

        let fallback = LogPreferences.combine(watch: nil, whoop: 70, blend: true, priority: .watchFirst)
        XCTAssertEqual(fallback?.value, 70)
        XCTAssertEqual(fallback?.source, "WHOOP")
    }

    func testSleepCalcScoreDebtAndMetabolicCue() throws {
        let payload: [String: Any] = [
            "daily_health": [
                ["day": "2026-12-01", "sleep_hours": 7.5],
                ["day": "2026-12-02", "sleep_hours": 6.5],
                ["day": "2026-12-03", "sleep_hours": 5.5],
            ],
            "health_metrics": [
                "whoop_sleep_hours": [["2026-12-04", 5.4]],
                "sleep_in_bed_h": [["2026-12-04", 6.0]],
                "sleep_core_min": [["2026-12-04", 180.0]],
                "sleep_deep_min": [["2026-12-04", 72.0]],
                "sleep_rem_min": [["2026-12-04", 72.0]],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let dashboard = try Dashboard.decode(data)
        let now = LogTime.noon("2026-12-04")
        let report = SleepCalc.report(dashboard, now: now)

        XCTAssertEqual(report.hours ?? 0, 5.4, accuracy: 0.01)
        XCTAssertEqual(report.efficiencyPct ?? 0, 90.0, accuracy: 0.5)
        XCTAssertEqual(report.restorativePct ?? 0, 44.4, accuracy: 0.5)
        XCTAssertGreaterThan(report.debt7dHours, 4.0)
        XCTAssertTrue(report.metabolicIsWarning)
        XCTAssertNotNil(report.score)
        XCTAssertEqual(report.last7Nights.count, 7)
    }
}
#endif
