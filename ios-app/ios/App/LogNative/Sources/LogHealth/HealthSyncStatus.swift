import Foundation
import HealthKit
import Observation
import LogCore

/// What the Apple Health panel shows: whether a sync is running, the last sync, the last message
/// and the backfill. NativeHealthSync updates it; HealthSyncPanel reads it. The last sync and the
/// backfill cursor are kept in UserDefaults (times and counts only, never health values), one pair
/// per signed-in account. A device-wide cursor made the next account skip its backfill.
@MainActor
@Observable
public final class HealthSyncStatus {
    public static let shared = HealthSyncStatus()

    /// The account whose cursors are showing, or nil when signed out. A session uses its user id;
    /// the passcode log uses "passcode".
    public static func currentAccountID() -> String? {
        if let id = SessionStore.read()?.userId, !id.isEmpty { return id }
        if PasscodeStore.read() != nil { return "passcode" }
        return nil
    }

    public struct Message: Equatable, Sendable {
        public var ok: Bool
        public var text: String
    }

    public private(set) var isSyncing = false
    public private(set) var last: HealthSyncRecord?
    public private(set) var message: Message?
    public private(set) var backfill: HealthBackfillState
    /// False until the backfill has been started or decided once on this phone.
    public private(set) var hasBackfillRecord: Bool
    /// Bumped after each sync you asked for that worked (for the success haptic).
    public private(set) var manualSyncs = 0

    @ObservationIgnored private let defaults: UserDefaults
    /// Nil uses the unscoped keys (tests, and this phone before the first per-account load).
    @ObservationIgnored var accountID: String?
    /// Signed out: ignore a sync that is still finishing for the previous account.
    @ObservationIgnored private var signedOut = false
    static let lastKey = "log.native.healthSync"
    static let backfillKey = "log.native.healthBackfill"
    private static let adoptedKey = "log.native.healthCursorAdopted"

    static func scoped(_ base: String, _ account: String?) -> String {
        guard let account else { return base }
        return base + "." + account
    }

    /// Drop the saved sync and backfill cursors. UI tests call this before the panel is created.
    public static func resetSaved() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key == lastKey || key == backfillKey || key == adoptedKey
            || key.hasPrefix(lastKey + ".") || key.hasPrefix(backfillKey + ".") {
            defaults.removeObject(forKey: key)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loaded = Self.load(defaults, account: nil)
        last = loaded.last
        backfill = loaded.backfill
        hasBackfillRecord = loaded.hasRecord
    }

    /// Show this account's cursors. Nil clears the screen and keeps each account's saved cursor.
    /// The old device-wide cursor is given to the first account that opens the app, then removed,
    /// so a later account cannot inherit a finished backfill.
    public func useAccount(_ id: String?) {
        if let id {
            guard id != accountID || signedOut else { return }
            signedOut = false
            accountID = id
            isSyncing = false
            message = nil
            adoptLegacyOnce(into: id)
            let loaded = Self.load(defaults, account: id)
            last = loaded.last
            backfill = loaded.backfill
            hasBackfillRecord = loaded.hasRecord
            return
        }
        signedOut = true
        accountID = nil
        isSyncing = false
        message = nil
        discardLegacyOnce()
        last = nil
        backfill = HealthBackfillState()
        hasBackfillRecord = false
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
        if let m = message { return m.text }
        if let l = last { return HealthText.lastSynced(l.at) }
        return "Not synced yet"
    }

    public var isError: Bool { message.map { !$0.ok } ?? false }
    public var backfillLine: String { HealthText.backfill(backfill) }
    public var backfillButtonTitle: String { HealthText.backfillButton(backfill) }

    // MARK: Updates (NativeHealthSync)

    /// Start a sync, or nil to skip it (one is running, signed out, or a catch-up ran under a minute ago).
    func beginSync(_ mode: NativeHealthSync.Mode, days: Int, now: Date = Date()) -> Int? {
        guard !signedOut, !isSyncing else { return nil }
        if mode == .catchUp, let l = last, l.at <= now, now.timeIntervalSince(l.at) < 60 { return nil }
        isSyncing = true
        if mode == .manual { message = nil }
        if mode == .catchUp && last == nil { return max(days, 30) }
        return max(1, days)
    }

    /// `account` is the one the sync started for. A finish for someone else is stored on their
    /// cursor and does not show up on the account now on screen.
    func endSync(_ mode: NativeHealthSync.Mode, _ result: HealthSyncResult, record: HealthSyncRecord?, account: String? = nil) {
        let who = account ?? accountID
        if signedOut || who != accountID {
            if let account, let record { writeLast(record, account: account) }
            return
        }
        isSyncing = false
        if let record {
            last = record
            writeLast(record, account: accountID)
        }
        if let e = result.error {
            message = Message(ok: false, text: e)
        } else if mode == .manual {
            message = Message(ok: true, text: HealthText.summary(result))
            manualSyncs += 1
        } else {
            message = nil
        }
    }

    /// Start (or restart) the backfill; nil if it's running, signed out, or already done.
    func beginBackfill(restart: Bool) -> HealthBackfillState? {
        guard !signedOut, !backfill.running else { return nil }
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

    func setBackfill(_ b: HealthBackfillState, account: String? = nil) {
        let who = account ?? accountID
        if signedOut || who != accountID {
            if let account { writeBackfill(b, account: account) }
            return
        }
        backfill = b
        hasBackfillRecord = true
        writeBackfill(b, account: accountID)
    }

    // MARK: Saved cursors

    private static func load(_ defaults: UserDefaults, account: String?) -> (last: HealthSyncRecord?, backfill: HealthBackfillState, hasRecord: Bool) {
        let decoder = JSONDecoder()
        let last = defaults.data(forKey: scoped(lastKey, account)).flatMap { try? decoder.decode(HealthSyncRecord.self, from: $0) }
        if let saved = defaults.data(forKey: scoped(backfillKey, account)).flatMap({ try? decoder.decode(HealthBackfillState.self, from: $0) }) {
            var b = saved
            b.running = false
            return (last, b, true)
        }
        return (last, HealthBackfillState(), false)
    }

    private func writeLast(_ record: HealthSyncRecord, account: String?) {
        if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: Self.scoped(Self.lastKey, account)) }
    }

    private func writeBackfill(_ b: HealthBackfillState, account: String?) {
        var saved = b
        saved.running = false
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.scoped(Self.backfillKey, account)) }
    }

    /// The pre-account cursor belongs to whoever is signed in the first time this runs.
    private func adoptLegacyOnce(into id: String) {
        guard !defaults.bool(forKey: Self.adoptedKey) else { return }
        let lastK = Self.scoped(Self.lastKey, id)
        let backK = Self.scoped(Self.backfillKey, id)
        if defaults.data(forKey: lastK) == nil, let data = defaults.data(forKey: Self.lastKey) { defaults.set(data, forKey: lastK) }
        if defaults.data(forKey: backK) == nil, let data = defaults.data(forKey: Self.backfillKey) { defaults.set(data, forKey: backK) }
        defaults.removeObject(forKey: Self.lastKey)
        defaults.removeObject(forKey: Self.backfillKey)
        defaults.set(true, forKey: Self.adoptedKey)
    }

    /// Signed out before anyone claimed the old cursor: drop it so the next account starts clean.
    private func discardLegacyOnce() {
        guard !defaults.bool(forKey: Self.adoptedKey) else { return }
        defaults.removeObject(forKey: Self.lastKey)
        defaults.removeObject(forKey: Self.backfillKey)
        defaults.set(true, forKey: Self.adoptedKey)
    }
}
