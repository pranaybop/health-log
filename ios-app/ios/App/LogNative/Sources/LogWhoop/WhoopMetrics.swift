#if os(iOS)
import Foundation
import LogCore
// Whoop5Reassembler is a plain value type (a byte buffer and a counter) that the package hasn't
// marked Sendable yet.
@preconcurrency import Whoop5Protocol
import WhoopRS

/// A single decoded live heart-rate sample from a WHOOP 5.0 / MG strap.
public struct WhoopReading: Sendable, Equatable, Codable {
    public let timestamp: Date
    public let receivedAt: Date
    public let heartRate: Int
    public let rrMilliseconds: Int
    /// Raw WHOOP flag byte (0 = off-wrist / invalid, 1 or 2 = worn / valid).
    public let flag: UInt8

    public var valid: Bool { flag != 0 }

    public init(timestamp: Date, receivedAt: Date = Date(), heartRate: Int, rrMilliseconds: Int, flag: UInt8) {
        self.timestamp = timestamp
        self.receivedAt = receivedAt
        self.heartRate = heartRate
        self.rrMilliseconds = rrMilliseconds
        self.flag = flag
    }
}

/// Decoded events emitted by `WhoopFrameProcessor`.
public enum WhoopEvent: Sendable, Equatable {
    case realtime(WhoopReading)
    case historical(heartRate: Int, rrMilliseconds: Int, flag: UInt8, quaternion: [Float]?)
    case battery(Int)
    case helloAck(status: UInt8)
}

/// Pure-Swift frame reassembler and packet decoder for WHOOP 5.0 notify streams plus
/// standard BLE Heart Rate (`2A37`) and Battery (`2A19`) characteristics.
public struct WhoopFrameProcessor: Sendable {
    private var reassembler = Whoop5Reassembler()

    public init() {}

    public mutating func reset() {
        reassembler = Whoop5Reassembler()
    }

    /// Feed raw notification bytes from a WHOOP 5.0 framed channel (`fd4b0003` / `4` / `5` / `7`).
    public mutating func ingestFramed(_ data: Data, now: Date = Date()) -> [WhoopEvent] {
        var events: [WhoopEvent] = []
        for frameBytes in reassembler.append(data) {
            guard let frame = try? Whoop5Wire.Frame(frameBytes) else { continue }
            let packet = frame.packet
            if let live = Whoop5Wire.Realtime(packet: packet) {
                let sampleDate = live.timestamp > 1_000_000_000 ? Date(timeIntervalSince1970: live.timestamp) : now
                events.append(.realtime(WhoopReading(
                    timestamp: sampleDate,
                    receivedAt: now,
                    heartRate: live.heartRate,
                    rrMilliseconds: live.rrMilliseconds,
                    flag: live.flag
                )))
            } else if let history = Whoop5Wire.HistoricalRecord(packet: packet) {
                events.append(.historical(
                    heartRate: history.heartRate,
                    rrMilliseconds: history.rrMilliseconds,
                    flag: history.flag,
                    quaternion: history.quaternion
                ))
            } else if let pct = Whoop5Wire.batteryPercent(packet: packet) {
                events.append(.battery(Int(pct.rounded())))
            } else if packet.count >= 5,
                      packet[0] == 0x24,
                      packet[2] == Whoop5Wire.Command.getHello.rawValue {
                events.append(.helloAck(status: packet[4]))
            }
        }
        return events
    }

    /// Parse standard BLE Heart Rate Measurement (`2A37`) as a fallback when `0x28` isn't streaming yet.
    public static func parseStandardHeartRate(_ data: Data, now: Date = Date()) -> WhoopReading? {
        let b = [UInt8](data)
        guard b.count >= 2 else { return nil }
        let flags = b[0]
        let is16Bit = (flags & 0x01) != 0
        let hasEnergy = (flags & 0x08) != 0
        let hasRR = (flags & 0x10) != 0

        var idx = 1
        let hr: Int
        if is16Bit {
            guard b.count >= idx + 2 else { return nil }
            hr = Int(UInt16(b[idx]) | (UInt16(b[idx + 1]) << 8))
            idx += 2
        } else {
            hr = Int(b[idx])
            idx += 1
        }
        if hasEnergy { idx += 2 }

        var rrMs = 0
        if hasRR, b.count >= idx + 2 {
            // Standard BLE R-R is in 1/1024 s units.
            let raw = UInt16(b[idx]) | (UInt16(b[idx + 1]) << 8)
            rrMs = Int((Double(raw) * 1000.0 / 1024.0).rounded())
        }
        guard (25...240).contains(hr) else { return nil }
        return WhoopReading(timestamp: now, receivedAt: now, heartRate: hr, rrMilliseconds: rrMs, flag: 1)
    }

    /// Parse standard BLE Battery Level (`2A19`).
    public static func parseStandardBattery(_ data: Data) -> Int? {
        guard let first = data.first, first <= 100 else { return nil }
        return Int(first)
    }
}

/// The person's body facts for WHOOP formulas. Unknown values stay nil: the metrics that need
/// them are skipped instead of being computed from made-up defaults.
public struct WhoopBiometrics: Sendable, Equatable {
    public var age: Double?
    /// "male" / "female", as whoop-rs expects.
    public var sex: String?
    public var weightKg: Double?
    public var heightCm: Double?
    public var maxHr: Double?

    public init(age: Double? = nil, sex: String? = nil, weightKg: Double? = nil, heightCm: Double? = nil, maxHr: Double? = nil) {
        self.age = age.flatMap { (10...110).contains($0) ? $0 : nil }
        let s = sex?.lowercased()
        self.sex = (s == "male" || s == "female") ? s : nil
        self.weightKg = weightKg.flatMap { (25...350).contains($0) ? $0 : nil }
        self.heightCm = heightCm.flatMap { (100...250).contains($0) ? $0 : nil }
        self.maxHr = maxHr.flatMap { (120...230).contains($0) ? $0 : nil }
    }

    public static let unknown = WhoopBiometrics()
}

/// Accumulates one calendar day's valid WHOOP 5.0 readings and produces `log.health_metrics` rows.
public struct WhoopDailySummary: Sendable, Equatable, Codable {
    public var day: String
    public var latestHeartRate: Int?
    public var latestRRMilliseconds: Int?
    public var minHeartRate: Int?
    public var maxHeartRate: Int?
    public var heartRateSum: Int
    public var batteryPercent: Int?
    public var isCharging: Bool
    public var packBatteryPercent: Int?
    public var peakMotionG: Double?
    public var spo2Percent: Double?
    public var skinTempC: Double?
    public var respiratoryRate: Double?
    public var hrvPnn50Pct: Double?
    public var hrvLfHfRatio: Double?
    public var steps: Int?
    public var stressScore: Double?
    public var strainScore: Double?
    public var sleepHours: Double?
    public var detectedWorkouts: Int?
    public var hrRecovery1Min: Int?
    public var estimatedVo2Max: Double?
    public var zoneMinutes: [Double]?
    public var offloadRecordCount: Int
    public var sampleCount: Int
    public var rrWindow: [Int]
    public var updatedAt: Date?
    /// Newest strap-history timestamp (unix seconds) already applied, so a re-offload of the same
    /// records is never double-counted. Nil until the first offload.
    public var offloadThroughUnix: Int64?

    private static let maxRRWindow = 60

    public init(day: String) {
        self.day = day
        self.heartRateSum = 0
        self.isCharging = false
        self.offloadRecordCount = 0
        self.sampleCount = 0
        self.rrWindow = []
    }

    /// Record a live sample. Off-wrist / flag-0 samples are ignored for daily aggregates
    /// (liveness is tracked separately by the BLE client).
    public mutating func record(_ reading: WhoopReading) {
        guard reading.valid, (25...240).contains(reading.heartRate) else { return }
        latestHeartRate = reading.heartRate
        minHeartRate = min(minHeartRate ?? reading.heartRate, reading.heartRate)
        maxHeartRate = max(maxHeartRate ?? reading.heartRate, reading.heartRate)
        heartRateSum += reading.heartRate
        sampleCount += 1
        updatedAt = reading.receivedAt

        if (300...2000).contains(reading.rrMilliseconds) {
            latestRRMilliseconds = reading.rrMilliseconds
            rrWindow.append(reading.rrMilliseconds)
            if rrWindow.count > Self.maxRRWindow {
                rrWindow.removeFirst(rrWindow.count - Self.maxRRWindow)
            }
            refreshLiveDerivedHRV()
        }
    }

    private mutating func refreshLiveDerivedHRV() {
        guard rrWindow.count >= 5 else { return }
        let u16 = rrWindow.map { UInt16(clamping: $0) }
        if let pnn50 = WhoopRS.hrvPnn50Plain(rrMs: u16), pnn50.isFinite {
            hrvPnn50Pct = pnn50
        }
        if let stress = WhoopRS.stressIndex(rrMs: rrWindow.map { Double($0) }), stress.isFinite {
            stressScore = stress
        }
        if rrWindow.count >= 30, let bands = WhoopRS.hrvFreqDomain(rrMs: u16), let ratio = bands.lfhf, ratio.isFinite {
            hrvLfHfRatio = ratio
        }
    }

    public mutating func recordBattery(_ percent: Int, at now: Date = Date()) {
        guard (0...100).contains(percent) else { return }
        batteryPercent = percent
        updatedAt = now
    }

    public mutating func recordPackBattery(_ percent: Int, at now: Date = Date()) {
        guard (0...100).contains(percent) else { return }
        packBatteryPercent = percent
        updatedAt = now
    }

    public mutating func recordCharging(_ charging: Bool, at now: Date = Date()) {
        isCharging = charging
        updatedAt = now
    }

    /// Record linear motion magnitude in g (e.g. |sqrt(ax^2+ay^2+az^2) - 1.0|).
    public mutating func recordMotionG(_ g: Double, at now: Date = Date()) {
        guard g.isFinite, g >= 0, g < 32 else { return }
        peakMotionG = max(peakMotionG ?? 0, g)
        updatedAt = now
    }

    public var avgHeartRate: Double? {
        guard sampleCount > 0 else { return nil }
        return Double(heartRateSum) / Double(sampleCount)
    }

    /// Rolling RMSSD HRV in milliseconds from the recent valid R-R intervals.
    /// Requires at least 5 consecutive plausible intervals (adjacent jump <= 250 ms).
    public var hrvRmssdMs: Double? {
        guard rrWindow.count >= 5 else { return nil }
        var sumSquares = 0.0
        var pairs = 0
        for i in 1..<rrWindow.count {
            let diff = Double(rrWindow[i] - rrWindow[i - 1])
            guard abs(diff) <= 250 else { continue }
            sumSquares += diff * diff
            pairs += 1
        }
        guard pairs >= 4 else { return nil }
        return (sumSquares / Double(pairs)).squareRoot()
    }

    /// Rolling SDNN HRV in milliseconds (standard deviation of recent valid R-R intervals).
    public var hrvSdnnMs: Double? {
        guard rrWindow.count >= 5 else { return nil }
        let mean = Double(rrWindow.reduce(0, +)) / Double(rrWindow.count)
        let variance = rrWindow.reduce(0.0) { acc, rr in
            let d = Double(rr) - mean
            return acc + d * d
        } / Double(rrWindow.count)
        return variance.squareRoot()
    }

    /// Strap-history records grouped by the person's local day (`LogTime.dayKey`), each day's
    /// records sorted by time with duplicate timestamps removed.
    public static func groupByDay(_ records: [HistorySummary]) -> [String: [HistorySummary]] {
        var seen = Set<UInt32>()
        var out: [String: [HistorySummary]] = [:]
        for rec in records.sorted(by: { $0.unix < $1.unix }) where seen.insert(rec.unix).inserted {
            out[LogTime.dayKey(Date(timeIntervalSince1970: TimeInterval(rec.unix))), default: []].append(rec)
        }
        return out
    }

    /// Apply decoded WHOOP 5.0/MG historical records from `whoop-rs` (`WhoopCodec.feed`),
    /// computing HRV (RMSSD/SDNN), Stress, Strain, SpO2, Skin Temp, Steps, and Sleep.
    /// Only records on this summary's `day` that are newer than `offloadThroughUnix` count, so
    /// other days are never folded in and re-offloads are never double-counted.
    public mutating func applyOffload(records allRecords: [HistorySummary],
                                      biometrics bio: WhoopBiometrics = .unknown,
                                      at now: Date = Date()) {
        let through = offloadThroughUnix ?? Int64.min
        let records = (Self.groupByDay(allRecords)[day] ?? []).filter { Int64($0.unix) > through }
        guard !records.isEmpty else { return }
        offloadThroughUnix = records.map { Int64($0.unix) }.max()
        offloadRecordCount += records.count
        var rrU16: [UInt16] = []
        var rrBeats: [RrBeat] = []
        var hrTicks: [HrTick] = []
        var gravitySamples: [WorkoutGravitySample] = []
        var spo2Vals: [Double] = []
        var tempVals: [Double] = []
        var totalSteps = 0
        var asleepRecords = 0

        for rec in records {
            let ts = Int64(rec.unix)
            if let hr = rec.heartRate, (25...240).contains(Int(hr)) {
                let h = Int(hr)
                latestHeartRate = h
                minHeartRate = min(minHeartRate ?? h, h)
                maxHeartRate = max(maxHeartRate ?? h, h)
                heartRateSum += h
                sampleCount += 1
                hrTicks.append(HrTick(ts: ts, bpm: Int32(h)))
            }
            for rr in rec.rrIntervals where (300...2000).contains(Int(rr)) {
                rrU16.append(rr)
                rrBeats.append(RrBeat(ts: ts, rrMs: rr))
                latestRRMilliseconds = Int(rr)
                rrWindow.append(Int(rr))
            }
            if let g = rec.gravity, g.count >= 3 {
                gravitySamples.append(WorkoutGravitySample(ts: ts, x: Double(g[0]), y: Double(g[1]), z: Double(g[2])))
            }
            if let pct = rec.spo2Pct, (70...100).contains(Int(pct)) {
                spo2Vals.append(Double(pct))
            }
            if let temp = rec.skinTempC, temp.isFinite, (25...42).contains(temp) {
                tempVals.append(Double(temp))
            }
            if let st = rec.steps, st > 0 {
                totalSteps += Int(st)
            }
            if let g = rec.dynamicAccelerationG, g.isFinite, g >= 0, g < 32 {
                peakMotionG = max(peakMotionG ?? 0, Double(g))
            }
            if let sleep = rec.sleepState, sleep > 0 {
                asleepRecords += 1
            }
        }
        if rrWindow.count > Self.maxRRWindow {
            rrWindow.removeFirst(rrWindow.count - Self.maxRRWindow)
        }
        if !spo2Vals.isEmpty {
            spo2Percent = spo2Vals.reduce(0, +) / Double(spo2Vals.count)
        }
        if !tempVals.isEmpty {
            skinTempC = tempVals.reduce(0, +) / Double(tempVals.count)
        }
        if totalSteps > 0 {
            steps = (steps ?? 0) + totalSteps
        }
        if asleepRecords > 0 {
            let hrs = Double(asleepRecords) / 3600.0
            if hrs >= 0.1 { sleepHours = max(sleepHours ?? 0, hrs) }
        }
        if rrU16.count >= 5 {
            if let pnn50 = WhoopRS.hrvPnn50Plain(rrMs: rrU16), pnn50.isFinite {
                hrvPnn50Pct = pnn50
            }
            if let stress = WhoopRS.stressIndex(rrMs: rrU16.map { Double($0) }), stress.isFinite {
                stressScore = stress
            }
            if rrU16.count >= 30, let bands = WhoopRS.hrvFreqDomain(rrMs: rrU16), let ratio = bands.lfhf, ratio.isFinite {
                hrvLfHfRatio = ratio
            }
        }
        if let firstTs = rrBeats.first?.ts, let lastTs = rrBeats.last?.ts, lastTs > firstTs + 60 {
            if let resp = WhoopRS.respRateFromRr(beats: rrBeats, start: firstTs, end: lastTs), resp.isFinite, (6...35).contains(resp) {
                respiratoryRate = resp
            }
        }
        if hrTicks.count >= 10, let rhrInt = minHeartRate {
            let rhr = Double(rhrInt)
            if let sex = bio.sex, let strain = WhoopRS.strainScore(
                hr: hrTicks,
                maxHr: bio.maxHr,
                restingHr: rhr,
                method: .edwards,
                sex: sex,
                denominator: WhoopRS.strainDefaultDenominator()
            ), strain.isFinite {
                strainScore = strain
            }
            if let age = bio.age {
                let zones = WhoopRS.hrTimeInZone(hr: hrTicks, age: age, maxHrOverride: bio.maxHr)
                if zones.seconds.count == 5 {
                    zoneMinutes = zones.seconds.map { $0 / 60.0 }
                }
            }
            let workouts: [WorkoutSession]
            if let sex = bio.sex, let weightKg = bio.weightKg, let heightCm = bio.heightCm {
                workouts = WhoopRS.workoutDetect(
                    hr: hrTicks,
                    gravity: gravitySamples,
                    restingHr: rhr,
                    maxHr: bio.maxHr,
                    age: bio.age,
                    weightKg: weightKg,
                    heightCm: heightCm,
                    sex: sex
                )
            } else {
                workouts = []
            }
            if !workouts.isEmpty {
                detectedWorkouts = workouts.count
                if let lastW = workouts.last,
                   let hrr = WhoopRS.hrRecoveryCalculate(hr: hrTicks, workoutStart: lastW.start, workoutEnd: lastW.end, maxHr: lastW.hrmax ?? 190),
                   let after1 = hrr.after1min {
                    let drop = Int(hrr.endHr - after1)
                    if drop >= 0 { hrRecovery1Min = drop }
                }
            }
            // VO2max needs real age, sex and waist; there is no waist measurement in the log yet,
            // so it is not estimated (it used to come from hardcoded 30 y / male / 88 cm).
        }
        updatedAt = now
    }

    public var hasSyncableData: Bool {
        latestHeartRate != nil || batteryPercent != nil || peakMotionG != nil
            || spo2Percent != nil || skinTempC != nil || steps != nil || strainScore != nil
    }

    /// Build `log-write` `health_metrics` rows matching `^[a-z0-9_]{2,40}$`.
    public func healthMetricsPayload() -> [[String: Any]] {
        var rows: [[String: Any]] = []
        func add(_ metric: String, _ value: Double, unit: String) {
            rows.append([
                "day": day,
                "metric": metric,
                "value": (value * 10).rounded() / 10,
                "unit": unit,
            ])
        }
        if let hr = latestHeartRate { add("whoop_hr_bpm", Double(hr), unit: "bpm") }
        if let lo = minHeartRate { add("whoop_min_hr_bpm", Double(lo), unit: "bpm") }
        if let hi = maxHeartRate { add("whoop_max_hr_bpm", Double(hi), unit: "bpm") }
        if let avg = avgHeartRate { add("whoop_avg_hr_bpm", avg, unit: "bpm") }
        if let hrv = hrvRmssdMs { add("whoop_hrv_rmssd_ms", hrv, unit: "ms") }
        if let sdnn = hrvSdnnMs { add("whoop_hrv_sdnn_ms", sdnn, unit: "ms") }
        if let bat = batteryPercent { add("whoop_battery_pct", Double(bat), unit: "%") }
        if let packBat = packBatteryPercent { add("whoop_pack_battery_pct", Double(packBat), unit: "%") }
        if let motion = peakMotionG { add("whoop_motion_g", motion, unit: "g") }
        if let spo2 = spo2Percent { add("whoop_spo2_pct", spo2, unit: "%") }
        if let temp = skinTempC { add("whoop_skin_temp_c", temp, unit: "C") }
        if let resp = respiratoryRate { add("whoop_resp_rate", resp, unit: "/min") }
        if let pnn50 = hrvPnn50Pct { add("whoop_hrv_pnn50_pct", pnn50, unit: "%") }
        if let lfhf = hrvLfHfRatio { add("whoop_hrv_lf_hf", lfhf, unit: "ratio") }
        if let st = steps { add("whoop_steps", Double(st), unit: "steps") }
        if let stress = stressScore { add("whoop_stress", stress, unit: "score") }
        if let strain = strainScore { add("whoop_strain", strain, unit: "score") }
        if let sleep = sleepHours { add("whoop_sleep_hours", sleep, unit: "h") }
        if let w = detectedWorkouts { add("whoop_workouts", Double(w), unit: "count") }
        if let hrr = hrRecovery1Min { add("whoop_hrr_1m_bpm", Double(hrr), unit: "bpm") }
        if let vo2 = estimatedVo2Max { add("whoop_vo2max", vo2, unit: "mL/kg") }
        if let zones = zoneMinutes, zones.count == 5 {
            for (idx, mins) in zones.enumerated() where mins > 0 {
                add("whoop_z\(idx + 1)_min", mins, unit: "min")
            }
        }
        return rows
    }
}
#endif
