#if os(macOS)
import Foundation
import Observation
import SwiftUI
import LogCore

public enum WhoopConnectionState: String, Sendable, Equatable {
    case disconnected
    case scanning
    case connecting
    case handshaking
    case waitingForData
    case connected

    public var label: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .scanning: return "Scanning…"
        case .connecting: return "Connecting…"
        case .handshaking: return "Opening session…"
        case .waitingForData: return "Waiting for strap data…"
        case .connected: return "Connected"
        }
    }
}

public struct WhoopReading: Sendable, Equatable, Codable {
    public let timestamp: Date
    public let receivedAt: Date
    public let heartRate: Int
    public let rrMilliseconds: Int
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

public struct WhoopDailySummary: Sendable, Equatable, Codable {
    public var day: String
    public var latestHeartRate: Int?
    public var latestRRMilliseconds: Int?
    public var minHeartRate: Int?
    public var maxHeartRate: Int?
    public var heartRateSum: Int = 0
    public var batteryPercent: Int?
    public var isCharging: Bool = false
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
    public var offloadRecordCount: Int = 0
    public var sampleCount: Int = 0
    public var rrWindow: [Int] = []
    public var updatedAt: Date?
    public var offloadThroughUnix: Int64?

    public init(day: String = "") {
        self.day = day
    }

    public var hasSyncableData: Bool { false }
    public var avgHeartRate: Double? { nil }
    public var hrvRmssdMs: Double? { nil }
    public var hrvSdnnMs: Double? { nil }
}

@MainActor
@Observable
public final class WhoopClient {
    public static let shared = WhoopClient()
    public static let backgroundTaskId = "com.pranaybop.log.whoopsync"

    public private(set) var state: WhoopConnectionState = .disconnected
    public private(set) var strapName: String?
    public private(set) var latestReading: WhoopReading?
    public private(set) var lastPacketAt: Date?
    public private(set) var receivedFrameCount = 0
    public private(set) var summary = WhoopDailySummary()
    public private(set) var isSyncing = false
    public private(set) var lastSyncedAt: Date?
    public private(set) var syncMessage: String?
    public private(set) var errorMessage: String?
    public private(set) var hasSavedStrap = false

    public var isOnWrist: Bool { false }
    public var isLive: Bool { false }
    public var isActive: Bool { false }

    public func signOut() {}
    public func catchUpOffloadIfNeeded() async {}
}

public struct WhoopSyncPanel: View {
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg")
                    .foregroundStyle(.green)
                Text("WHOOP 5.0")
                    .font(.headline)
            }
            Text("WHOOP Bluetooth sync runs on your iPhone. Synced heart rate, HRV, strain, and sleep data appear here automatically.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
#endif
