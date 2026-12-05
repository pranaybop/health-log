import Foundation
import Whoop5Protocol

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

/// Accumulates one calendar day's valid WHOOP 5.0 readings and produces `log.health_metrics` rows.
public struct WhoopDailySummary: Sendable, Equatable, Codable {
    public var day: String
    public var latestHeartRate: Int?
    public var latestRRMilliseconds: Int?
    public var minHeartRate: Int?
    public var maxHeartRate: Int?
    public var heartRateSum: Int
    public var batteryPercent: Int?
    public var peakMotionG: Double?
    public var sampleCount: Int
    public var rrWindow: [Int]
    public var updatedAt: Date?

    private static let maxRRWindow = 60

    public init(day: String) {
        self.day = day
        self.heartRateSum = 0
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
        }
    }

    public mutating func recordBattery(_ percent: Int, at now: Date = Date()) {
        guard (0...100).contains(percent) else { return }
        batteryPercent = percent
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

    public var hasSyncableData: Bool {
        latestHeartRate != nil || batteryPercent != nil || peakMotionG != nil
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
        if let motion = peakMotionG { add("whoop_motion_g", motion, unit: "g") }
        return rows
    }
}
