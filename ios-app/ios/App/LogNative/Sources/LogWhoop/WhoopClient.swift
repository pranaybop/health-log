#if os(iOS)
import Foundation
import BackgroundTasks
import Observation
import LogCore
import WhoopBLE
import Whoop5Protocol
import WhoopRS

/// Connection lifecycle for a WHOOP 5.0 / MG strap.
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

/// CoreBluetooth + Supabase sync manager for a WHOOP strap, backed by `WhoopBLE`
/// (`Asherlc/whoop-ble-swift`) for bonded discovery, handshake, reconnection,
/// realtime HR/R-R streaming, 6-axis IMU streaming, and haptic alarms, plus
/// `WhoopBatteryReader` (`180F`/`2A19`) and `Whoop5Protocol` (`Rudra5417/whoop5-protocol`).
///
/// Lazy-initializes `WhoopBleClient` on first `connect()` so the app never prompts
/// for Bluetooth permission at launch or during `-demo` / `-uiTest` runs.
@MainActor
@Observable
public final class WhoopClient {
    public static let shared = WhoopClient()

    // MARK: - Observable telemetry state

    public private(set) var state: WhoopConnectionState = .disconnected
    public private(set) var strapName: String?
    public private(set) var latestReading: WhoopReading?
    /// Tracks BLE link liveness independently of `latestReading?.valid` (off-wrist flag 0).
    public private(set) var lastPacketAt: Date?
    public private(set) var receivedFrameCount = 0
    public private(set) var lastSampleDebug: String?
    public private(set) var summary: WhoopDailySummary
    public private(set) var isSyncing = false
    public private(set) var lastSyncedAt: Date?
    public private(set) var syncMessage: String?
    public private(set) var errorMessage: String?
    public private(set) var hasSavedStrap = false

    // MARK: - IMU, Haptic Alarm & whoop-rs Offload state

    public private(set) var imuStreaming = false
    public private(set) var latestMotionG: Double?
    public private(set) var scheduledAlarmDate: Date?
    public private(set) var alarmBusy = false
    public private(set) var alarmMessage: String?
    public private(set) var lastStrapTapAt: Date?
    public private(set) var isOffloading = false
    public private(set) var offloadStatus: String?
    public private(set) var lastOffloadAt: Date?
    public var autoOffloadEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoOffloadEnabled, forKey: Keys.autoOffloadEnabled)
            if autoOffloadEnabled { Self.scheduleBackgroundRefresh() }
        }
    }

    public static let backgroundTaskId = "com.pranaybop.log.whoopsync"
    private static var bgRegistered = false

    /// True when the strap is streaming and the latest sample has a valid on-wrist reading.
    public var isOnWrist: Bool {
        latestReading?.valid ?? false
    }

    public var isLive: Bool {
        state == .connected && latestReading != nil
    }

    public var isActive: Bool {
        state == .connected || state == .waitingForData
    }

    // MARK: - Private BLE state

    private var bleClient: WhoopBleClient?
    private let batteryReader = WhoopBatteryReader()
    private let offloadClient = WhoopOffloadClient()
    private var connectTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var imuTask: Task<Void, Never>?
    private var alarmEventTask: Task<Void, Never>?
    private var firstFrameWatchdogTask: Task<Void, Never>?
    private var lastProprietaryValidAt: Date?
    private var lastAutoSyncAt: Date?
    private var hasUnsyncedChanges = false
    /// Earlier days found in a strap offload, synced with the next push and then dropped.
    private var pastDaySummaries: [WhoopDailySummary] = []
    /// BLE packets arrive ~1 Hz; write the summary file at most every 30 s (forced on day roll/offload).
    @ObservationIgnored private lazy var summaryWriter = WhoopSummaryWriteThrottle { [weak self] in
        guard let self else { return }
        WhoopSummaryStore.save(self.summary)
    }

    private enum Keys {
        static let peripheralId = "log.whoop.peripheralId"
        static let strapName = "log.whoop.strapName"
        static let lastSyncedAt = "log.whoop.lastSyncedAt"
        static let lastOffloadAt = "log.whoop.lastOffloadAt"
        static let autoOffloadEnabled = "log.whoop.autoOffloadEnabled"
    }

    private static let unbondedHint =
        "No data received from the strap yet. On iOS, keep the WHOOP 5.0 paired in the official WHOOP app (not flashing blue) so iOS shares the encrypted bond with Log, then tap Reconnect."

    private static let notFoundHint =
        "No bonded WHOOP strap found. Pair your WHOOP 5.0 in the official WHOOP app on this iPhone first (leave it paired there), then tap Connect."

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
        if let saved = WhoopSummaryStore.load(), saved.day == today {
            self.summary = saved
        } else {
            self.summary = WhoopDailySummary(day: today)
        }
        self.strapName = UserDefaults.standard.string(forKey: Keys.strapName)
        self.hasSavedStrap = UserDefaults.standard.string(forKey: Keys.peripheralId) != nil
        self.lastSyncedAt = UserDefaults.standard.object(forKey: Keys.lastSyncedAt) as? Date
        self.lastOffloadAt = UserDefaults.standard.object(forKey: Keys.lastOffloadAt) as? Date
        if UserDefaults.standard.object(forKey: Keys.autoOffloadEnabled) == nil {
            self.autoOffloadEnabled = true
        } else {
            self.autoOffloadEnabled = UserDefaults.standard.bool(forKey: Keys.autoOffloadEnabled)
        }
    }

    // MARK: - Background refresh

    /// Register `com.pranaybop.log.whoopsync` from `application(_:didFinishLaunchingWithOptions:)`.
    public static func registerBackgroundTasks() {
        guard !bgRegistered else { return }
        bgRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundTaskId, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                Self.scheduleBackgroundRefresh()
                let work = Task { @MainActor in
                    let ok = await WhoopClient.shared.catchUpOffloadIfNeeded(minInterval: 1800)
                    refresh.setTaskCompleted(success: ok && !Task.isCancelled)
                }
                refresh.expirationHandler = {
                    work.cancel()
                    Task { @MainActor in WhoopClient.shared.cancelOffload() }
                }
            }
        }
    }

    /// Ask iOS for a background WHOOP history offload in ~1 hour when auto-offload is enabled.
    public static func scheduleBackgroundRefresh() {
        guard !isDemoLaunch,
              shared.autoOffloadEnabled,
              shared.hasSavedStrap,
              PasscodeStore.read() != nil || SessionStore.read() != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: backgroundTaskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: - Connection lifecycle

    /// Discover and connect to a bonded WHOOP strap, then start live HR/R-R streaming,
    /// battery reading, and strap event listening.
    public func connect() {
        guard !Self.isDemoLaunch else {
            errorMessage = "Bluetooth is disabled in demo mode."
            return
        }
        cancelTasks()
        errorMessage = nil
        syncMessage = nil
        alarmMessage = nil
        rollDayIfNeeded()

        let client = bleClient ?? WhoopBleClient()
        bleClient = client
        state = .scanning

        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let device: WhoopDevice
                if let saved = self.savedDevice(), !(saved.name?.uppercased().contains("BP") ?? false) {
                    device = saved
                } else if let discovered = await client.discover() {
                    if discovered.name?.uppercased().contains("BP") == true {
                        self.state = .disconnected
                        self.errorMessage = "Found WHOOP Battery Pack (\(discovered.name ?? "BP")) instead of the strap. Take the battery pack off or move it away, then tap Connect again."
                        return
                    }
                    device = discovered
                } else {
                    self.state = .disconnected
                    if !client.isBluetoothAvailable {
                        self.errorMessage = WhoopBleError.bluetoothUnavailable(state: client.bluetoothState).localizedDescription
                    } else {
                        self.errorMessage = Self.notFoundHint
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

                // Subscribe to streams BEFORE starting streaming so initial frames aren't missed.
                self.state = .handshaking
                self.receivedFrameCount = 0
                let stream = client.realtimeSamples()
                self.streamTask = Task { [weak self] in
                    for await sample in stream {
                        guard !Task.isCancelled, let self else { break }
                        self.handleRealtimeSample(sample)
                    }
                }

                let events = client.alarmEvents()
                self.alarmEventTask = Task { [weak self] in
                    for await event in events {
                        guard !Task.isCancelled, let self else { break }
                        self.handleAlarmEvent(event)
                    }
                }

                try await client.startRealtimeStreaming()
                // Hold at .waitingForData until the first real 0x28 frame arrives, so an unbonded
                // flashing-blue strap never falsely claims "Connected".
                if self.receivedFrameCount == 0 {
                    self.state = .waitingForData
                    self.startFirstFrameWatchdog()
                } else {
                    self.state = .connected
                }

                // Read standard 180F/2A19 battery level, charging state + pack %, and 180D/2A37 HR fallback.
                self.batteryReader.start(
                    peripheralId: device.id,
                    onBattery: { [weak self] pct in
                        guard let self else { return }
                        self.rollDayIfNeeded()
                        self.summary.recordBattery(pct)
                        self.hasUnsyncedChanges = true
                        self.persistSummary()
                    },
                    onCharging: { [weak self] charging in
                        guard let self else { return }
                        self.rollDayIfNeeded()
                        self.summary.recordCharging(charging)
                        self.persistSummary()
                    },
                    onPackBattery: { [weak self] pct in
                        guard let self else { return }
                        self.rollDayIfNeeded()
                        self.summary.recordPackBattery(pct)
                        self.hasUnsyncedChanges = true
                        self.persistSummary()
                    },
                    onStandardHR: { [weak self] reading in
                        guard let self else { return }
                        // Only defer to proprietary 0x28 when 0x28 delivered a valid HR in the last 3 seconds.
                        if let last0x28 = self.lastProprietaryValidAt,
                           Date().timeIntervalSince(last0x28) < 3 {
                            return
                        }
                        self.rollDayIfNeeded()
                        self.firstFrameWatchdogTask?.cancel()
                        self.firstFrameWatchdogTask = nil
                        self.latestReading = reading
                        self.lastPacketAt = reading.receivedAt
                        self.receivedFrameCount += 1
                        self.lastSampleDebug = "2A37 · hr=\(reading.heartRate) rr=\(reading.rrMilliseconds)ms"
                        if self.state == .handshaking || self.state == .waitingForData {
                            self.state = .connected
                            self.errorMessage = nil
                        }
                        self.summary.record(reading)
                        self.hasUnsyncedChanges = true
                        self.persistSummary()
                        self.maybeAutoSync()
                    }
                )

                // Best-effort read of any existing haptic wake alarm on WHOOP 5.0.
                await self.refreshScheduledAlarm(silent: true)
            } catch is CancellationError {
                self.state = .disconnected
            } catch let e as WhoopBleError {
                self.state = .disconnected
                let detail = [e.errorDescription, e.recoverySuggestion].compactMap { $0 }.joined(separator: " ")
                self.errorMessage = detail.isEmpty ? Self.notFoundHint : detail
            } catch {
                self.state = .disconnected
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Stop streaming, disconnect from the strap, and flush any unsynced readings.
    public func disconnect() {
        cancelTasks()
        summaryWriter.flush()
        batteryReader.stop()
        imuStreaming = false
        lastProprietaryValidAt = nil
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
        latestMotionG = nil
        scheduledAlarmDate = nil
        errorMessage = nil
        alarmMessage = nil
    }

    // MARK: - 6-axis IMU streaming

    public func toggleImuStreaming() {
        guard let client = bleClient, isActive else { return }
        if imuStreaming {
            imuTask?.cancel()
            imuTask = nil
            imuStreaming = false
            return
        }
        let stream = client.imuSamples()
        imuTask = Task { [weak self] in
            for await sample in stream {
                guard !Task.isCancelled, let self else { break }
                self.handleImuSample(sample)
            }
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.startImuStreaming()
                self.imuStreaming = true
            } catch {
                self.imuTask?.cancel()
                self.imuTask = nil
                self.imuStreaming = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Haptic alarms (WHOOP 5.0 / MG)

    public func refreshScheduledAlarm(silent: Bool = false) async {
        guard let client = bleClient, isActive else { return }
        if !silent { alarmBusy = true; alarmMessage = nil }
        defer { if !silent { alarmBusy = false } }
        do {
            scheduledAlarmDate = try await client.scheduledAlarm()
            if !silent { alarmMessage = "Alarm read from strap." }
        } catch {
            scheduledAlarmDate = nil
            if !silent { alarmMessage = "No haptic alarm scheduled on strap." }
        }
    }

    public func setAlarm(at date: Date) async {
        guard let client = bleClient, isActive else { return }
        alarmBusy = true
        alarmMessage = nil
        defer { alarmBusy = false }
        do {
            try await client.setAlarm(at: date)
            scheduledAlarmDate = (try? await client.scheduledAlarm()) ?? date
            alarmMessage = "Haptic alarm set for \(LogTime.time(scheduledAlarmDate ?? date))."
        } catch {
            alarmMessage = "Couldn't set alarm: \(error.localizedDescription)"
        }
    }

    public func clearAlarm() async {
        guard let client = bleClient, isActive else { return }
        alarmBusy = true
        alarmMessage = nil
        defer { alarmBusy = false }
        do {
            try await client.clearScheduledAlarm()
            scheduledAlarmDate = nil
            alarmMessage = "Haptic alarm cleared."
        } catch {
            alarmMessage = "Couldn't clear alarm: \(error.localizedDescription)"
        }
    }

    public func stopAlarmVibration() async {
        guard let client = bleClient, isActive else { return }
        alarmBusy = true
        alarmMessage = nil
        defer { alarmBusy = false }
        do {
            try await client.stopAlarmVibration()
            alarmMessage = "Stopped strap vibration."
        } catch {
            alarmMessage = "Couldn't stop vibration: \(error.localizedDescription)"
        }
    }

    /// Trigger a short 2-pulse haptic buzz on the WHOOP 5.0 / MG strap via `whoop-rs`.
    public func buzzStrap() {
        sendCodecCommand(WhoopCodec(gen: .gen5).buzzFrameWith(seq: 2, loops: 2), label: "Buzzed strap.")
    }

    /// Enable standard BLE Heart Rate Broadcast (`2A37`) on the strap via `whoop-rs`.
    public func enableHRBroadcast() {
        sendCodecCommand(WhoopCodec(gen: .gen5).broadcastHrFrame(seq: 2, on: true), label: "Enabled BLE HR broadcast (2A37).")
    }

    private func sendCodecCommand(_ frame: Data, label: String) {
        guard !Self.isDemoLaunch, !isOffloading else { return }
        Task { @MainActor in
            let wasConnected = (state != .disconnected)
            if wasConnected {
                disconnect()
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            let preferredId = savedDevice()?.id
            let result: Result<Void, Error> = await withCheckedContinuation { cont in
                var resumed = false
                offloadClient.sendOneShotCommand(frame, preferredPeripheralId: preferredId) { res in
                    guard !resumed else { return }
                    resumed = true
                    cont.resume(returning: res)
                }
            }
            switch result {
            case .success:
                alarmMessage = label
            case .failure(let err):
                errorMessage = err.localizedDescription
            }
            if wasConnected { connect() }
        }
    }

    // MARK: - whoop-rs Historical Offload (SpO2, Skin Temp, Steps, Sleep, Strain, HRV)

    /// Offload stored historical records directly from the bonded WHOOP 5.0 / MG strap
    /// using `tanarchytan/whoop-rs` (`WhoopCodec`), compute derived metrics, and sync to Supabase.
    public func offloadHistory() {
        Task { _ = await offloadHistoryAndWait(manual: true) }
    }

    /// Automatic foreground / background catch-up offload. Runs silently at most once per
    /// `minInterval` (default 30 min) when auto-offload is on, a strap is saved, and live
    /// streaming isn't currently active.
    @discardableResult
    public func catchUpOffloadIfNeeded(minInterval: TimeInterval = 1800) async -> Bool {
        guard !Task.isCancelled,
              !Self.isDemoLaunch,
              autoOffloadEnabled,
              hasSavedStrap,
              state == .disconnected,
              !isOffloading else { return false }
        if let last = lastOffloadAt, Date().timeIntervalSince(last) < minInterval {
            return false
        }
        return await offloadHistoryAndWait(manual: false)
    }

    public func cancelOffload() {
        offloadClient.stop()
        isOffloading = false
    }

    @discardableResult
    public func offloadHistoryAndWait(manual: Bool) async -> Bool {
        guard !Self.isDemoLaunch else {
            if manual { errorMessage = "Bluetooth is disabled in demo mode." }
            return false
        }
        guard !isOffloading else { return false }
        let wasConnected = (state != .disconnected)
        if wasConnected {
            disconnect()
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        isOffloading = true
        if manual { errorMessage = nil }
        offloadStatus = manual ? "Connecting to strap for history offload…" : "Auto-offloading strap history…"
        rollDayIfNeeded()

        let preferredId = savedDevice()?.id
        let result: Result<[HistorySummary], Error> = await withCheckedContinuation { cont in
            var resumed = false
            offloadClient.startOffload(
                preferredPeripheralId: preferredId,
                onProgress: { [weak self] count in
                    self?.offloadStatus = "Decoded \(count) strap records…"
                },
                onFinish: { result in
                    guard !resumed else { return }
                    resumed = true
                    cont.resume(returning: result)
                }
            )
        }

        isOffloading = false
        guard !Task.isCancelled else { return false }
        let synced: Bool
        switch result {
        case .success(let records):
            rollDayIfNeeded()
            let now = Date()
            lastOffloadAt = now
            UserDefaults.standard.set(now, forKey: Keys.lastOffloadAt)
            if records.isEmpty {
                offloadStatus = "Strap history is up to date (0 new records)."
                synced = true
            } else {
                let bio = Self.currentBiometrics()
                let byDay = WhoopDailySummary.groupByDay(records)
                summary.applyOffload(records: byDay[summary.day] ?? [], biometrics: bio)
                for (day, dayRecords) in byDay where day < summary.day {
                    var past = pastDaySummaries.first(where: { $0.day == day }) ?? WhoopDailySummary(day: day)
                    past.applyOffload(records: dayRecords, biometrics: bio)
                    pastDaySummaries.removeAll { $0.day == day }
                    pastDaySummaries.append(past)
                }
                hasUnsyncedChanges = true
                persistSummary(force: true)
                offloadStatus = "Offloaded \(records.count) records via whoop-rs."
                synced = await syncNow(manual: manual)
            }
        case .failure(let err):
            offloadStatus = manual ? nil : "Couldn’t read strap history. Try Sync strap history."
            if manual { errorMessage = err.localizedDescription }
            synced = false
        }
        if wasConnected {
            connect()
        }
        return synced
    }

    // MARK: - Supabase sync

    var hasReadingsToSync: Bool {
        summary.hasSyncableData || pastDaySummaries.contains { $0.hasSyncableData }
    }

    /// Push today's accumulated WHOOP metrics to `log-write` (`health_metrics`).
    @discardableResult
    public func syncNow(manual: Bool = true) async -> Bool {
        guard !Self.isDemoLaunch, !Task.isCancelled else { return false }
        rollDayIfNeeded()
        let pastDays = pastDaySummaries.map(\.day)
        let rows = pastDaySummaries.flatMap { $0.healthMetricsPayload() } + summary.healthMetricsPayload()
        guard !rows.isEmpty else {
            if manual { syncMessage = "No WHOOP readings to sync yet." }
            return false
        }
        guard !isSyncing else { return false }
        guard let credential = await LogCredentials.shared.current() else {
            if manual { errorMessage = "Sign in to sync WHOOP readings." }
            return false
        }

        guard !Task.isCancelled else { return false }
        isSyncing = true
        if manual { errorMessage = nil }
        defer { isSyncing = false }

        do {
            _ = try await LogAPI.write("health_metrics", payload: ["metrics": rows], credential: credential)
            guard !Task.isCancelled else { return false }
            let now = Date()
            lastSyncedAt = now
            lastAutoSyncAt = now
            hasUnsyncedChanges = false
            pastDaySummaries.removeAll { pastDays.contains($0.day) }
            UserDefaults.standard.set(now, forKey: Keys.lastSyncedAt)
            syncMessage = "Synced \(rows.count) WHOOP metric\(rows.count == 1 ? "" : "s")."
            if manual {
                await LogStore.shared.refresh()
            }
            return true
        } catch let e as LogError {
            guard !Task.isCancelled else { return false }
            if manual { errorMessage = e.message }
            else { syncMessage = "Couldn’t upload WHOOP readings. Try Sync readings." }
            return false
        } catch {
            guard !Task.isCancelled else { return false }
            if manual { errorMessage = error.localizedDescription }
            else { syncMessage = "Couldn’t upload WHOOP readings. Try Sync readings." }
            return false
        }
    }

    /// Height and latest weight from the signed-in log. Age, sex and max HR aren't in the profile
    /// yet, so the formulas that need them are skipped rather than guessed.
    static func currentBiometrics() -> WhoopBiometrics {
        let d = LogStore.shared.dashboard
        let heightCm = d?.profile?.heightIn.map { $0 * 2.54 }
        let latestLb = d?.weights
            .compactMap { w -> (Date, Double)? in
                guard let at = w.measuredDate, let lb = w.weightLb else { return nil }
                return (at, lb)
            }
            .max(by: { $0.0 < $1.0 })?.1
        return WhoopBiometrics(weightKg: latestLb.map { $0 * 0.45359237 }, heightCm: heightCm)
    }

    /// Sign-out: drop the bonded strap and today's readings without syncing them, so one
    /// account's biometrics can never upload into the next account's log.
    public func signOut() {
        hasUnsyncedChanges = false
        summaryWriter.cancel()
        forgetStrap()
        summary = WhoopDailySummary(day: LogTime.today())
        pastDaySummaries = []
        lastSyncedAt = nil
        lastOffloadAt = nil
        lastAutoSyncAt = nil
        syncMessage = nil
        offloadStatus = nil
        offloadClient.stop()
        Self.resetSaved()
    }

    /// Clear persisted local WHOOP state (called on sign-out / UI tests).
    public static func resetSaved() {
        UserDefaults.standard.removeObject(forKey: Keys.peripheralId)
        UserDefaults.standard.removeObject(forKey: Keys.strapName)
        WhoopSummaryStore.clear()
        UserDefaults.standard.removeObject(forKey: Keys.lastSyncedAt)
        UserDefaults.standard.removeObject(forKey: Keys.lastOffloadAt)
        UserDefaults.standard.removeObject(forKey: Keys.autoOffloadEnabled)
    }

    // MARK: - Private helpers

    private func cancelTasks() {
        connectTask?.cancel()
        connectTask = nil
        streamTask?.cancel()
        streamTask = nil
        imuTask?.cancel()
        imuTask = nil
        alarmEventTask?.cancel()
        alarmEventTask = nil
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = nil
    }

    private func startFirstFrameWatchdog() {
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled, let self, self.state == .waitingForData, self.receivedFrameCount == 0 else { return }
            self.errorMessage = Self.unbondedHint
        }
    }

    private func savedDevice() -> WhoopDevice? {
        guard let idStr = UserDefaults.standard.string(forKey: Keys.peripheralId),
              let uuid = UUID(uuidString: idStr) else { return nil }
        return WhoopDevice(id: uuid, name: strapName)
    }

    private func handleRealtimeSample(_ sample: WhoopRealtimeDataSample) {
        rollDayIfNeeded()
        firstFrameWatchdogTask?.cancel()
        firstFrameWatchdogTask = nil
        let now = Date()
        let ts = sample.timestampSeconds > 1_000_000_000
            ? Date(timeIntervalSince1970: TimeInterval(sample.timestampSeconds))
            : now
        let rawHR = Int(sample.heartRate)
        let rr = Int(sample.rrIntervalMs)
        // If reported HR is 0 but a valid R-R interval arrived, derive HR from R-R.
        let hr: Int
        if (25...240).contains(rawHR) {
            hr = rawHR
        } else if (300...2000).contains(rr) {
            hr = Int((60_000.0 / Double(rr)).rounded())
        } else {
            hr = rawHR
        }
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
        let hex = sample.opticalBytes.prefix(6).map { String(format: "%02x", $0) }.joined()
        lastSampleDebug = "Frames: \(receivedFrameCount) · hr=\(rawHR) rr=\(rr)ms · \(hex)"
        if state == .handshaking || state == .waitingForData {
            state = .connected
            errorMessage = nil
        }

        if reading.valid {
            lastProprietaryValidAt = now
            summary.record(reading)
            hasUnsyncedChanges = true
            persistSummary()
            maybeAutoSync()
        }
    }

    private func handleImuSample(_ sample: WhoopImuSample) {
        let ax = Double(sample.accelerometerX)
        let ay = Double(sample.accelerometerY)
        let az = Double(sample.accelerometerZ)
        let totalG = (ax * ax + ay * ay + az * az).squareRoot()
        let linearG = abs(totalG - 1.0)
        latestMotionG = linearG
        rollDayIfNeeded()
        summary.recordMotionG(linearG)
        hasUnsyncedChanges = true
    }

    private func handleAlarmEvent(_ event: WhoopBleAlarmEvent) {
        if event.kind == .doubleTap {
            lastStrapTapAt = event.timestamp
            alarmMessage = "Strap double-tapped at \(LogTime.time(event.timestamp))."
        }
    }

    private func rollDayIfNeeded() {
        let today = LogTime.today()
        if summary.day != today {
            // Keep yesterday's unsynced readings for the next push instead of dropping them.
            if hasUnsyncedChanges, summary.hasSyncableData, summary.day < today {
                pastDaySummaries.removeAll { $0.day == summary.day }
                pastDaySummaries.append(summary)
            }
            summary = WhoopDailySummary(day: today)
            persistSummary(force: true)
        }
    }

    /// Throttled: at most one protected-file write per 30 s unless `force`.
    private func persistSummary(force: Bool = false) {
        summaryWriter.request(force: force)
    }

    private func maybeAutoSync() {
        let now = Date()
        if let last = lastAutoSyncAt, now.timeIntervalSince(last) < 300 { return }
        lastAutoSyncAt = now
        Task { _ = await syncNow(manual: false) }
    }
}
#endif
