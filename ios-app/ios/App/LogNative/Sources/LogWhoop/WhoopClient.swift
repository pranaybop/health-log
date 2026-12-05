import Foundation
import Observation
import LogCore
import WhoopBLE
import Whoop5Protocol

/// Connection lifecycle for a WHOOP 5.0 / MG strap.
public enum WhoopConnectionState: String, Sendable, Equatable {
    case disconnected
    case scanning
    case connecting
    case handshaking
    case connected

    public var label: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .scanning: return "Scanning…"
        case .connecting: return "Connecting…"
        case .handshaking: return "Opening session…"
        case .connected: return "Connected"
        }
    }
}

/// CoreBluetooth + Supabase sync manager for a WHOOP strap, backed by `WhoopBLE`
/// (`Asherlc/whoop-ble-swift`) for bonded discovery, handshake, reconnection, and
/// realtime streaming, alongside `Whoop5Protocol` (`Rudra5417/whoop5-protocol`)
/// for WHOOP 5.0 frame decoding and unit-tested wire verification.
///
/// Lazy-initializes `WhoopBleClient` on first `connect()` so the app never prompts
/// for Bluetooth permission at launch or during `-demo` / `-uiTest` runs.
@MainActor
@Observable
public final class WhoopClient {
    public static let shared = WhoopClient()

    // MARK: - Observable state

    public private(set) var state: WhoopConnectionState = .disconnected
    public private(set) var strapName: String?
    public private(set) var latestReading: WhoopReading?
    /// Tracks BLE link liveness independently of `latestReading?.valid` (off-wrist flag 0).
    public private(set) var lastPacketAt: Date?
    public private(set) var receivedFrameCount = 0
    public private(set) var summary: WhoopDailySummary
    public private(set) var isSyncing = false
    public private(set) var lastSyncedAt: Date?
    public private(set) var syncMessage: String?
    public private(set) var errorMessage: String?
    public private(set) var hasSavedStrap = false

    /// True when the strap is connected and the latest sample has a valid on-wrist reading.
    public var isOnWrist: Bool {
        latestReading?.valid ?? false
    }

    public var isLive: Bool {
        state == .connected && latestReading != nil
    }

    // MARK: - Private BLE state

    private var bleClient: WhoopBleClient?
    private var connectTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var lastAutoSyncAt: Date?
    private var hasUnsyncedChanges = false

    private enum Keys {
        static let peripheralId = "log.whoop.peripheralId"
        static let strapName = "log.whoop.strapName"
        static let summary = "log.whoop.dailySummary"
        static let lastSyncedAt = "log.whoop.lastSyncedAt"
    }

    private static let bondingHint =
        "No bonded WHOOP strap found. Keep the strap paired in the WHOOP app (or unpair in WHOOP Device Settings → Advanced → Unpair, hold off-wrist by the sides with green LEDs off, tap 5–8 times until only the blue LED flashes, then pair in iOS Bluetooth)."

    static var isDemoLaunch: Bool {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-demo") || args.contains("-uiTest")
        #else
        return false
        #endif
    }

    private init() {
        let today = LogTime.today()
        if let data = UserDefaults.standard.data(forKey: Keys.summary),
           let saved = try? JSONDecoder().decode(WhoopDailySummary.self, from: data),
           saved.day == today {
            self.summary = saved
        } else {
            self.summary = WhoopDailySummary(day: today)
        }
        self.strapName = UserDefaults.standard.string(forKey: Keys.strapName)
        self.hasSavedStrap = UserDefaults.standard.string(forKey: Keys.peripheralId) != nil
        self.lastSyncedAt = UserDefaults.standard.object(forKey: Keys.lastSyncedAt) as? Date
    }

    // MARK: - Public actions

    /// Discover and connect to a bonded WHOOP strap, then start live HR/R-R streaming.
    public func connect() {
        guard !Self.isDemoLaunch else {
            errorMessage = "Bluetooth is disabled in demo mode."
            return
        }
        connectTask?.cancel()
        streamTask?.cancel()
        errorMessage = nil
        syncMessage = nil
        rollDayIfNeeded()

        let client = bleClient ?? WhoopBleClient()
        bleClient = client
        state = .scanning

        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let device: WhoopDevice
                if let saved = self.savedDevice() {
                    device = saved
                } else if let discovered = await client.discover() {
                    device = discovered
                } else {
                    self.state = .disconnected
                    if !client.isBluetoothAvailable {
                        self.errorMessage = WhoopBleError.bluetoothUnavailable(state: client.bluetoothState).localizedDescription
                    } else {
                        self.errorMessage = Self.bondingHint
                    }
                    return
                }

                try Task.checkCancellation()
                self.strapName = device.name ?? self.strapName ?? "WHOOP 5.0"
                self.state = .connecting
                try await client.connect(to: device)

                try Task.checkCancellation()
                self.hasSavedStrap = true
                UserDefaults.standard.set(device.id.uuidString, forKey: Keys.peripheralId)
                UserDefaults.standard.set(self.strapName, forKey: Keys.strapName)

                // Subscribe to the AsyncStream before starting realtime streaming so no initial samples are dropped.
                self.state = .handshaking
                let stream = client.realtimeSamples()
                self.streamTask = Task { [weak self] in
                    for await sample in stream {
                        guard !Task.isCancelled, let self else { break }
                        self.handleRealtimeSample(sample)
                    }
                }

                try await client.startRealtimeStreaming()
                self.state = .connected
                self.errorMessage = nil
            } catch is CancellationError {
                self.state = .disconnected
            } catch let e as WhoopBleError {
                self.state = .disconnected
                let detail = [e.errorDescription, e.recoverySuggestion].compactMap { $0 }.joined(separator: " ")
                self.errorMessage = detail.isEmpty ? Self.bondingHint : detail
            } catch {
                self.state = .disconnected
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Stop streaming, disconnect from the strap, and flush any unsynced readings.
    public func disconnect() {
        connectTask?.cancel()
        connectTask = nil
        streamTask?.cancel()
        streamTask = nil
        let client = bleClient
        state = .disconnected
        Task {
            await client?.stopStreaming()
            client?.disconnect()
        }
        if hasUnsyncedChanges {
            Task { _ = await syncNow(manual: false) }
        }
    }

    /// Forget the saved strap identifier and disconnect.
    public func forgetStrap() {
        disconnect()
        UserDefaults.standard.removeObject(forKey: Keys.peripheralId)
        UserDefaults.standard.removeObject(forKey: Keys.strapName)
        strapName = nil
        hasSavedStrap = false
        latestReading = nil
        errorMessage = nil
    }

    /// Push today's accumulated WHOOP metrics (`whoop_hr_bpm`, `whoop_min_hr_bpm`,
    /// `whoop_max_hr_bpm`, `whoop_hrv_rmssd_ms`, `whoop_battery_pct`) to `log-write`.
    @discardableResult
    public func syncNow(manual: Bool = true) async -> Bool {
        guard !Self.isDemoLaunch else { return false }
        rollDayIfNeeded()
        let rows = summary.healthMetricsPayload()
        guard !rows.isEmpty else {
            if manual { syncMessage = "No WHOOP readings to sync yet." }
            return false
        }
        guard !isSyncing else { return false }
        guard let credential = await LogCredentials.shared.current() else {
            if manual { errorMessage = "Sign in to sync WHOOP readings." }
            return false
        }

        isSyncing = true
        if manual { errorMessage = nil }
        defer { isSyncing = false }

        do {
            _ = try await LogAPI.write("health_metrics", payload: ["metrics": rows], credential: credential)
            let now = Date()
            lastSyncedAt = now
            lastAutoSyncAt = now
            hasUnsyncedChanges = false
            UserDefaults.standard.set(now, forKey: Keys.lastSyncedAt)
            syncMessage = "Synced \(rows.count) WHOOP metric\(rows.count == 1 ? "" : "s")."
            if manual {
                await LogStore.shared.refresh()
            }
            return true
        } catch let e as LogError {
            if manual { errorMessage = e.message }
            return false
        } catch {
            if manual { errorMessage = error.localizedDescription }
            return false
        }
    }

    /// Clear persisted local WHOOP state (called on sign-out / UI tests).
    public static func resetSaved() {
        UserDefaults.standard.removeObject(forKey: Keys.peripheralId)
        UserDefaults.standard.removeObject(forKey: Keys.strapName)
        UserDefaults.standard.removeObject(forKey: Keys.summary)
        UserDefaults.standard.removeObject(forKey: Keys.lastSyncedAt)
    }

    // MARK: - Sample handling

    private func savedDevice() -> WhoopDevice? {
        guard let idStr = UserDefaults.standard.string(forKey: Keys.peripheralId),
              let uuid = UUID(uuidString: idStr) else { return nil }
        return WhoopDevice(id: uuid, name: strapName)
    }

    private func handleRealtimeSample(_ sample: WhoopRealtimeDataSample) {
        rollDayIfNeeded()
        let now = Date()
        let ts = sample.timestampSeconds > 1_000_000_000
            ? Date(timeIntervalSince1970: TimeInterval(sample.timestampSeconds))
            : now
        let hr = Int(sample.heartRate)
        let rr = Int(sample.rrIntervalMs)
        // Treat heartRate == 0 as off-wrist / invalid; keep the BLE link alive regardless.
        let flag: UInt8 = (25...240).contains(hr) ? (rr > 0 ? 2 : 1) : 0
        let reading = WhoopReading(
            timestamp: ts,
            receivedAt: now,
            heartRate: hr,
            rrMilliseconds: rr,
            flag: flag
        )
        latestReading = reading
        lastPacketAt = now
        receivedFrameCount += 1
        if state == .handshaking { state = .connected }

        if reading.valid {
            summary.record(reading)
            hasUnsyncedChanges = true
            persistSummary()
            maybeAutoSync()
        }
    }

    private func rollDayIfNeeded() {
        let today = LogTime.today()
        if summary.day != today {
            summary = WhoopDailySummary(day: today)
            persistSummary()
        }
    }

    private func persistSummary() {
        if let data = try? JSONEncoder().encode(summary) {
            UserDefaults.standard.set(data, forKey: Keys.summary)
        }
    }

    private func maybeAutoSync() {
        let now = Date()
        if let last = lastAutoSyncAt, now.timeIntervalSince(last) < 300 { return }
        lastAutoSyncAt = now
        Task { _ = await syncNow(manual: false) }
    }
}
