#if os(iOS)
import Foundation
import HealthKit
import Observation
import LogCore

/// What the Apple Health panel shows: whether a sync is running, the last sync, the last message
/// and the backfill. NativeHealthSync updates it; HealthSyncPanel reads it. The last sync and the
/// backfill cursor are kept in UserDefaults (times and counts only, never health values).
@MainActor
@Observable
public final class HealthSyncStatus {
    public static let shared = HealthSyncStatus()

    public struct Message: Equatable, Sendable {
        public var ok: Bool
        public var text: String
    }

    enum Phase: Sendable {
        case connecting
        case authorizing
        case reading(Int, Int)
        case saving(Int, Int)
        case meals(Int, Int)

        var text: String {
            switch self {
            case .connecting: return "Connecting to Log…"
            case .authorizing: return "Requesting Apple Health access…"
            case .reading(let window, let total): return "Reading Apple Health (\(window)/\(total))…"
            case .saving(let window, let total): return "Saving to Log (\(window)/\(total))…"
            case .meals(let window, let total): return "Syncing Apple Health meals (\(window)/\(total))…"
            }
        }
    }

    typealias Progress = @MainActor @Sendable (Phase) -> Void
    typealias Outcome = (HealthSyncResult, HealthSyncRecord?)

    public private(set) var isSyncing = false
    public private(set) var last: HealthSyncRecord?
    public private(set) var message: Message?
    public private(set) var backfill: HealthBackfillState
    /// False until the backfill has been started or decided once on this phone.
    public private(set) var hasBackfillRecord: Bool
    /// Bumped after each sync you asked for that worked (for the success haptic).
    public private(set) var manualSyncs = 0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var cancelSync: (() -> Void)?
    @ObservationIgnored private var activeAttempt: UUID?
    private var phase: Phase?
    static let lastKey = "log.native.healthSync"
    static let backfillKey = "log.native.healthBackfill"
    private static let accessRequestKey = "log.native.healthAccessRequest"
    // Increment when the set of requested HealthKit types changes.
    private static let accessRequestVersion = 1

    /// Drop the saved sync and backfill cursor. UI tests call this before the panel is created.
    public static func resetSaved() {
        let status = shared
        status.stopSync()
        status.activeAttempt = nil
        status.isSyncing = false
        status.phase = nil
        status.cancelSync = nil
        status.last = nil
        status.message = nil
        status.backfill = HealthBackfillState()
        status.hasBackfillRecord = false
        status.defaults.removeObject(forKey: lastKey)
        status.defaults.removeObject(forKey: backfillKey)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let decoder = JSONDecoder()
        let previous = defaults.data(forKey: Self.lastKey).flatMap { try? decoder.decode(HealthSyncRecord.self, from: $0) }
        last = previous
        if previous != nil, defaults.object(forKey: Self.accessRequestKey) == nil {
            // An older app install already completed access setup. iOS still enforces each permission.
            defaults.set(1, forKey: Self.accessRequestKey)
        }
        if let saved = defaults.data(forKey: Self.backfillKey).flatMap({ try? decoder.decode(HealthBackfillState.self, from: $0) }) {
            var b = saved
            b.running = false
            backfill = b
            hasBackfillRecord = true
        } else {
            backfill = HealthBackfillState()
            hasBackfillRecord = false
        }
    }

    // MARK: For the panel

    /// Why syncing can't run here at all, or nil.
    public var blockedReason: String? {
        if LogStore.shared.isDemo { return HealthSyncError.demo.text }
        if !HKHealthStore.isHealthDataAvailable() { return HealthSyncError.unavailable.text }
        return nil
    }

    /// The message from the last sync, else when it last synced.
    public var statusLine: String {
        if let phase { return phase.text }
        if let m = message { return m.text }
        if let l = last { return HealthText.lastSynced(l.at) }
        return "Not synced yet"
    }

    var lastSuccessLine: String {
        last.map { HealthText.lastSynced($0.at) } ?? "No successful sync yet"
    }

    var currentLine: String {
        phase?.text ?? message?.text ?? "Ready to sync"
    }

    public var isError: Bool { !isSyncing && (message.map { !$0.ok } ?? false) }
    public var backfillLine: String { HealthText.backfill(backfill) }
    public var backfillButtonTitle: String { HealthText.backfillButton(backfill) }

    var needsHealthAccessRequest: Bool {
        defaults.integer(forKey: Self.accessRequestKey) < Self.accessRequestVersion
    }

    func healthAccessRequestCompleted() {
        defaults.set(Self.accessRequestVersion, forKey: Self.accessRequestKey)
    }

    // MARK: Updates (NativeHealthSync)

    func runSync(
        _ mode: NativeHealthSync.Mode, days: Int, timeout: Duration,
        perform: @escaping @Sendable (Int, Progress) async -> Outcome
    ) async -> HealthSyncResult {
        guard let days = beginSync(mode, days: days) else {
            var skipped = HealthSyncResult()
            skipped.skipped = true
            return skipped
        }
        let id = UUID()
        activeAttempt = id
        phase = .connecting

        let (responses, reply) = AsyncThrowingStream<Outcome, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let progress: Progress = { [weak self] phase in
            guard let self, self.activeAttempt == id else { return }
            self.phase = phase
        }
        // Waiting on a shared sign-in refresh can outlive cancellation. Own the work separately so
        // Stop and the deadline release the panel immediately. Each upload checks cancellation.
        let work = Task {
            let outcome = await perform(days, progress)
            reply.yield(outcome)
            reply.finish()
        }
        cancelSync = { reply.finish(throwing: HealthSyncError.stopped) }

        var result: HealthSyncResult
        var record: HealthSyncRecord?
        var stopped = false
        do {
            (result, record) = try await waitForHealthResponse(responses, timeout: timeout, timeoutError: .syncDeadline)
        } catch {
            result = HealthSyncResult()
            if (error as? HealthSyncError) == .syncDeadline, case .authorizing? = phase {
                result.error = HealthSyncError.authorizationTimedOut.text
            } else {
                result.error = HealthText.error(error)
            }
            stopped = (error as? HealthSyncError) == .stopped
        }
        work.cancel()
        reply.finish()
        guard activeAttempt == id else {
            result.skipped = true
            return result
        }
        cancelSync = nil
        activeAttempt = nil
        phase = nil
        endSync(mode, result, record: record, stopped: stopped)
        return result
    }

    func stopSync() {
        cancelSync?()
    }

    /// Start a sync, or nil to skip it (one is running, or a catch-up ran under a minute ago).
    func beginSync(_ mode: NativeHealthSync.Mode, days: Int, now: Date = Date()) -> Int? {
        guard !isSyncing else { return nil }
        if mode == .catchUp, let l = last, l.at <= now, now.timeIntervalSince(l.at) < 60 { return nil }
        isSyncing = true
        if mode == .manual { message = nil }
        return max(1, days)
    }

    func endSync(_ mode: NativeHealthSync.Mode, _ result: HealthSyncResult,
                 record: HealthSyncRecord?, stopped: Bool = false) {
        isSyncing = false
        if let record {
            last = record
            if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: Self.lastKey) }
        }
        if let e = result.error {
            message = Message(ok: stopped, text: e)
        } else if mode == .manual {
            message = Message(ok: true, text: HealthText.summary(result))
            manualSyncs += 1
        } else {
            message = nil
        }
    }

    /// Start (or restart) the backfill; nil if it's running or already done.
    func beginBackfill(restart: Bool) -> HealthBackfillState? {
        guard !isSyncing, !backfill.running else { return nil }
        var b = backfill
        if restart {
            b = HealthBackfillState()
        } else if b.done {
            return nil
        }
        b.running = true
        b.error = nil
        setBackfill(b)
        return b
    }

    func setBackfill(_ b: HealthBackfillState) {
        backfill = b
        hasBackfillRecord = true
        var saved = b
        saved.running = false
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.backfillKey) }
    }
}
#endif
