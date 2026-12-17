import Foundation
import Observation
#if canImport(UserNotifications)
import UserNotifications
#endif

/// The app's shared state: the dashboard payload, whether you're signed in, and refresh/write.
/// Screens read `LogStore.shared` (it's also put in the SwiftUI environment).
///
/// Signed in means a session (Google or email, from log-auth) or the owner's passcode, both in the
/// Keychain. Opens instantly from the last payload saved on the phone, then refreshes. A rejected
/// sign-in signs out. Debug builds launched with `-demo <tab>` (the CI simulator check) read made-up
/// data from demo.json in the app bundle and never touch the network or the Keychain. The Debug
/// build copies that file from ios/screenshots/demo.json; Release builds leave it out.
@MainActor
@Observable
public final class LogStore {
    public static let shared = LogStore()

    public private(set) var dashboard: Dashboard?
    /// Office visits (office-report). Nil for anyone but the owner, or until loaded.
    public private(set) var office: OfficeReport?
    public private(set) var officeError: String?
    @ObservationIgnored private var officeRequest = 0
    /// The separate visit report can change even when the dashboard returns 304.
    public private(set) var refreshRevision = 0
    /// When the shown data was produced (the payload's as_of), else when it was loaded.
    public private(set) var dataTime: Date?
    public internal(set) var isRefreshing = false
    /// Showing the copy saved on the phone while a refresh runs (or after one failed).
    public private(set) var fromCache = false
    /// The last refresh failed but saved data is showing.
    public private(set) var refreshFailed = false
    public private(set) var errorMessage: String?
    public internal(set) var isLocked: Bool
    /// Signed in with an account (not only the passcode). Stored so SwiftUI never hits Keychain on every render.
    public private(set) var hasAccount: Bool
    /// The signed-in account's email (nil when using the passcode).
    public private(set) var accountEmail: String?
    /// This account holds the original (passcode) log, so the OpenBot Log bot logs meals for it.
    public private(set) var isOwner: Bool
    public let isDemo: Bool
    /// `-demo <tab>` and `-section <id>` launch arguments (debug builds only).
    public let demoTab: String?
    public let demoSection: String?

    /// Monotonic session generation; bumped on lock/signIn/unlock so in-flight refreshes & queue flushes discard stale results.
    @ObservationIgnored private var sessionEpoch: Int = 0
    @ObservationIgnored private var changingSignIn = false

    /// Set by the app to catch up Apple Health and connected wearables in the background.
    @ObservationIgnored public var healthSync: ((_ days: Int) async -> Void)?
    @ObservationIgnored private var pendingWearableEpoch: Int?
    @ObservationIgnored private var wearableCatchUp: (epoch: Int, task: Task<Void, Never>)?
    /// Tests pin a credential so a write does not need the Keychain.
    @ObservationIgnored var credentialOverride: LogCredential?
    /// Set by the app: called when the app locks or unlocks.
    @ObservationIgnored public var onLockChange: ((_ locked: Bool) -> Void)?
    /// Set by the app: called after new data, so it can show or hide first-run setup.
    @ObservationIgnored public var onDataChange: (() -> Void)?

    private init() {
        var demo = false
        var tab: String?
        var section: String?
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-demo") {
            demo = true
            tab = i + 1 < args.count ? args[i + 1] : "today"
        }
        if let i = args.firstIndex(of: "-section"), i + 1 < args.count { section = args[i + 1] }
        #endif
        isDemo = demo
        demoTab = tab
        demoSection = section
        let session = demo ? nil : SessionStore.read()
        isLocked = demo ? false : (session == nil && PasscodeStore.read() == nil)
        hasAccount = !demo && session != nil
        accountEmail = session?.email
        isOwner = demo || session == nil || UserDefaults.standard.bool(forKey: Self.ownerKey)
        if !isLocked && !demo {
            loadCache()
            reloadPendingCount()
        }
    }

    private static let ownerKey = "log.account.owner"

    /// What the next request signs in with.
    public func credential() async -> LogCredential? {
        if isDemo { return .passcode("demo") }
        if let credentialOverride { return credentialOverride }
        return await LogCredentials.shared.current()
    }

    /// A new account that hasn't finished first-run setup.
    public var needsOnboarding: Bool {
        guard !isDemo, !isLocked, let d = dashboard, d.account?.kind == "user" else { return false }
        return d.profile?.onboardedAt == nil
    }

    /// How "Log a meal" works: "bot" (the OpenBot Log bot; the owner's default), "app" (describe it
    /// here; everyone else's default) or "mfp" (open MyFitnessPal).
    public var mealLoggingMode: String {
        if let mode = dashboard?.profile?.settings?.mealLogging, ["bot", "app", "mfp"].contains(mode) {
            return mode == "bot" && !isOwner ? "app" : mode
        }
        return isOwner ? "bot" : "app"
    }

    // MARK: Loading

    /// First launch work: refresh, then an Apple Health catch-up if native sync is on.
    public func start() async {
        guard !isLocked else { return }
        await refresh(syncHealth: true)
    }

    /// One more pass when `refresh` was called while this one was still running (a save does that).
    @ObservationIgnored var refreshAgain = false
    /// Last ETag returned by log-dashboard so unchanged polls return 304 Not Modified.
    @ObservationIgnored var lastETag: String?

    /// Fetch the dashboard independently of wearable catch-up. Fetch first so a new account's
    /// time zone is known, then let the sources work without holding the dashboard refresh open.
    public func refresh(syncHealth: Bool = false) async {
        guard !isLocked else { return }
        if syncHealth && !isDemo { pendingWearableEpoch = sessionEpoch }
        if isRefreshing {
            refreshAgain = true
            return
        }
        isRefreshing = true
        defer {
            isRefreshing = false
            refreshRevision &+= 1
            startWearableCatchUp()
        }
        while true {
            refreshAgain = false
            let epoch = sessionEpoch
            if isDemo {
                #if DEBUG && targetEnvironment(simulator)
                if let port = UserDefaults.standard.string(forKey: "demoDashboardPort"), let portNumber = UInt16(port), portNumber > 0 {
                    await loadLocalDemo(port: portNumber)
                    if refreshAgain { continue }
                    return
                }
                #endif
                loadDemo()
                return
            }
            guard let cred = await credential() else {
                guard epoch == sessionEpoch else { return }
                signedOutByServer()
                return
            }
            guard epoch == sessionEpoch, !isLocked else { return }
            await flushQueue(cred, epoch: epoch)
            guard epoch == sessionEpoch, !isLocked else { return }
            do {
                let result = try await LogAPI.fetchDashboard(cred, ifNoneMatch: dashboard != nil ? lastETag : nil)
                guard epoch == sessionEpoch, !isLocked else { return }
                switch result {
                case .updated(let d, let data, let etag):
                    lastETag = etag
                    apply(d)
                    fromCache = false
                    refreshFailed = false
                    errorMessage = nil
                    saveCache(data)
                case .notModified:
                    fromCache = false
                    refreshFailed = false
                    errorMessage = nil
                }
            } catch LogError.unauthorized {
                guard epoch == sessionEpoch else { return }
                if case .session = cred {
                    SessionStore.clear()
                    hasAccount = false
                    accountEmail = nil
                    errorMessage = "You were signed out. Sign in again."
                } else {
                    errorMessage = "That passcode didn’t work. Enter it again."
                }
                signedOutByServer()
                return
            } catch {
                guard epoch == sessionEpoch else { return }
                refreshFailed = true
                errorMessage = (error as? LogError)?.message ?? "Couldn’t refresh."
            }
            guard refreshAgain, !isLocked, epoch == sessionEpoch else { return }
        }
    }

    private func startWearableCatchUp() {
        guard let epoch = pendingWearableEpoch else { return }
        pendingWearableEpoch = nil
        guard epoch == sessionEpoch, !isLocked, let sync = healthSync else { return }
        if let wearableCatchUp {
            guard wearableCatchUp.epoch != epoch else { return }
            wearableCatchUp.task.cancel()
        }

        wearableCatchUp = (epoch, Task { [weak self] in
            guard let self else { return }
            if !Task.isCancelled, self.sessionEpoch == epoch {
                await sync(2)
            }
            guard self.wearableCatchUp?.epoch == epoch else { return }
            self.wearableCatchUp = nil
            guard !Task.isCancelled, self.sessionEpoch == epoch, !self.isLocked else { return }
            await self.refresh()
        })
    }

    public func cancelWearableCatchUp() {
        pendingWearableEpoch = nil
        wearableCatchUp?.task.cancel()
        wearableCatchUp = nil
    }

    // MARK: Lock

    /// Check a passcode against the log; keep it in the Keychain if it works.
    public func unlock(_ code: String) async -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { errorMessage = "Enter your passcode."; return false }
        sessionEpoch += 1
        let epoch = sessionEpoch
        changingSignIn = true
        defer { if epoch == sessionEpoch { changingSignIn = false } }
        do {
            let (d, data) = try await LogAPI.fetchDashboard(passcode: trimmed)
            guard epoch == sessionEpoch else { return false }
            SessionStore.clear()
            hasAccount = false
            accountEmail = nil
            PasscodeStore.write(trimmed)
            reloadPendingCount()
            isOwner = true
            office = nil
            officeError = nil
            apply(d)
            fromCache = false
            refreshFailed = false
            errorMessage = nil
            saveCache(data)
            isLocked = false
            onLockChange?(false)
            return true
        } catch LogError.unauthorized {
            guard epoch == sessionEpoch else { return false }
            errorMessage = "That passcode didn’t work."
            return false
        } catch {
            guard epoch == sessionEpoch else { return false }
            errorMessage = (error as? LogError)?.message ?? "Couldn’t reach the log."
            return false
        }
    }

    /// Signed in with Google, Apple or email: keep the session, link the passcode log if this phone
    /// has the passcode and the account is new, then load. Returns an error sentence, or nil.
    @discardableResult
    public func signIn(_ result: LogAuth.Result) async -> String? {
        sessionEpoch += 1
        let epoch = sessionEpoch
        changingSignIn = true
        defer { if epoch == sessionEpoch { changingSignIn = false } }
        clearCache()
        dashboard = nil
        office = nil
        officeError = nil
        dataTime = nil
        let session = SessionStore.write(result.session)
        reloadPendingCount()
        hasAccount = true
        accountEmail = result.session.email
        var owner = result.owner
        if !owner, let code = PasscodeStore.read() {
            // The owner moving from the passcode to an account: bring the log along.
            if (try? await LogAuth.claim(accessToken: session.accessToken, passcode: code)) != nil { owner = true }
        }
        guard epoch == sessionEpoch else { return nil }
        // Clear any leftover passcode once the session is saved so it can never silently fall back.
        PasscodeStore.clear()
        isOwner = owner
        if owner { movePasscodeQueue(to: session.userId) }
        UserDefaults.standard.set(owner, forKey: Self.ownerKey)
        do {
            let (d, data) = try await LogAPI.fetchDashboard(session.credential)
            guard epoch == sessionEpoch else { return nil }
            apply(d)
            fromCache = false
            refreshFailed = false
            errorMessage = nil
            saveCache(data)
            let changed = isLocked
            isLocked = false
            if changed { onLockChange?(false) }
            return nil
        } catch {
            guard epoch == sessionEpoch else { return nil }
            let msg = (error as? LogError)?.message ?? "Couldn’t load your log."
            errorMessage = msg
            return msg
        }
    }

    /// Link the passcode log to the signed-in account (from Account). Throws LogError.
    public func linkPasscodeLog(_ code: String) async throws {
        guard hasAccount else { throw LogError.server("Sign in first.") }
        let epoch = sessionEpoch
        guard case .session(let token, _) = try await credentialForWrite(epoch) else { throw LogError.unauthorized }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        try await LogAuth.claim(accessToken: token, passcode: trimmed)
        try checkWriteSession(epoch)
        PasscodeStore.clear()
        isOwner = true
        if let user = SessionStore.read() { movePasscodeQueue(to: user.userId) }
        UserDefaults.standard.set(true, forKey: Self.ownerKey)
        await refresh()
    }

    /// Sign out of the account (and forget the passcode) on this phone. Logs that haven't been
    /// sent yet are deleted too, so Account warns first when `pendingCount` isn't 0.
    public func signOut() async {
        let token = SessionStore.read()?.accessToken
        lock()
        if let token { await LogAuth.signOut(accessToken: token) }
    }

    private static let accountScopedDefaultsKeys = [
        ownerKey,
        "log.appLock.on",
        "log.progressAlerts",
        "log.progressAlerts.enabled",
        "log.progressAlerts.milestones",
        "log.weeklyCheckin.done",
        "log.remindersPrompt.dismissed",
        "log.photoPrompt.seen",
        ReminderSettings.storageKey,
    ]

    /// Forget this sign-in, the passcode and its local data on this phone, including logs
    /// that haven't been sent yet. For Sign out and Lock, which the person chose.
    public func lock() {
        endSession(keepUnsent: false)
    }

    /// The log stopped accepting this sign-in (or it's gone from the Keychain). Same as `lock()`,
    /// but keep the logs that haven't been sent: each is tagged with its account, so it sends after
    /// that account (or the passcode) signs in again and never under anyone else.
    func signedOutByServer() {
        endSession(keepUnsent: true)
    }

    private func endSession(keepUnsent: Bool) {
        guard !isDemo else { return }
        sessionEpoch += 1
        changingSignIn = false
        // Resolve the owner before clearing the Keychain. Never guess when it is unavailable.
        if !keepUnsent, let owner = currentQueueOwner { clearOfflineQueue(owner: owner) }
        SessionStore.clear()
        PasscodeStore.clear()
        MealAIConfig.clear()
        pendingCount = 0
        unassignedPendingCount = 0
        rejectedSaves = []
        hasAccount = false
        accountEmail = nil
        office = nil
        officeError = nil
        dashboard = nil
        dataTime = nil
        fromCache = false
        refreshFailed = false
        isOwner = true
        clearCache()
        LogTime.resetDefaults()
        URLCache.shared.removeAllCachedResponses()
        let defaults = UserDefaults.standard
        for key in Self.accountScopedDefaultsKeys {
            defaults.removeObject(forKey: key)
        }
        #if canImport(UserNotifications)
        // UNUserNotificationCenter needs an app bundle (it traps in `swift test`).
        if Bundle.main.bundleURL.pathExtension == "app" {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["log.progress.recap"])
            center.getPendingNotificationRequests { requests in
                let ids = requests.map(\.identifier).filter { $0.hasPrefix("log.progress.") }
                // Look the center up again: it isn't Sendable, so it can't be captured here.
                if !ids.isEmpty { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids) }
            }
        }
        #endif
        clearExportTempFiles()
        let changed = !isLocked
        isLocked = true
        if changed { onLockChange?(true) }
    }

    private func clearExportTempFiles() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil) else { return }
        for url in items {
            let name = url.lastPathComponent
            if name.hasPrefix("log-") || url.pathExtension == "csv" || url.pathExtension == "json" {
                try? fm.removeItem(at: url)
            }
        }
    }

    // MARK: Writes

    // A successful local save must close its slot while the dashboard catches up.
    private var doseReceipts: [Dose] = []
    private var queuedDoses: [Dose] = []

    public var awaitingMedicationRefresh: Bool { !isDemo && !doseReceipts.isEmpty }

    private static func containsDose(_ dose: Dose, in data: Dashboard) -> Bool {
        let rows = Dose.isGLP1(dose.compound) ? data.doses : data.peptideDoses
        return rows.contains { existing in
            if let id = dose.id, let other = existing.id { return id == other }
            guard let time = dose.takenDate else { return false }
            return existing.takenDate == time &&
                Analytics.compoundKey(existing.compound) == Analytics.compoundKey(dose.compound)
        }
    }

    public var medicationDashboard: Dashboard? {
        guard var data = dashboard else { return nil }
        for dose in doseReceipts + queuedDoses where !Self.containsDose(dose, in: data) {
            if Dose.isGLP1(dose.compound) { data.doses.append(dose) } else { data.peptideDoses.append(dose) }
        }
        return data
    }

    public func recordDose(_ payload: [String: Any], now: Date) async throws -> [String: Any] {
        let epoch = sessionEpoch
        var submission = payload
        if submission["taken_at"] == nil { submission["taken_at"] = ISO8601DateFormatter().string(from: now) }
        let result = try await write("dose_log", submission)
        if isDemo {
            // Demo writes stop before networking and persistent receipt storage.
            if let dose = Self.localDose(submission) { doseReceipts.append(dose) }
        } else {
            try checkWriteSession(epoch)
        }
        return result
    }

    private static func localDose(_ payload: [String: Any]) -> Dose? {
        guard let bytes = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(Dose.self, from: bytes)
    }

    /// Upload a JPEG and link it to the weigh-in, then refresh. Throws LogError.
    public func uploadProgressPhoto(jpeg: Data, weightLb: Double, weightId: String?, takenAt: String) async throws {
        if isDemo { return }
        guard jpeg.count > 0, jpeg.count <= 2_097_152 else { throw LogError.server("That photo is too large.") }
        let epoch = sessionEpoch
        let code = try await credentialForWrite(epoch)
        var signPayload: [String: Any] = ["weight_lb": weightLb, "taken_at": takenAt, "time_zone": LogTime.zone.identifier]
        if let weightId, !weightId.isEmpty { signPayload["weight_id"] = weightId }
        let signed: [String: Any]
        do { signed = try await LogAPI.write("progress_photo_sign", payload: signPayload, credential: code) }
        catch LogError.unauthorized {
            try checkWriteSession(epoch)
            signedOutByServer()
            throw LogError.unauthorized
        }
        try checkWriteSession(epoch)
        if (signed["ok"] as? Bool) == false {
            throw LogError.server((signed["error"] as? String) ?? "sign_failed")
        }
        guard let urlString = signed["signed_url"] as? String, let uploadURL = URL(string: urlString),
              let path = signed["path"] as? String, !path.isEmpty else {
            throw LogError.server("Could not start the photo upload.")
        }
        try await LogAPI.putSigned(uploadURL, body: jpeg, contentType: "image/jpeg")
        try checkWriteSession(epoch)
        var savePayload: [String: Any] = [
            "path": path,
            "weight_lb": weightLb,
            "taken_at": takenAt,
            "byte_size": jpeg.count,
        ]
        if let weightId, !weightId.isEmpty { savePayload["weight_id"] = weightId }
        let saved: [String: Any]
        do { saved = try await LogAPI.write("progress_photo_save", payload: savePayload, credential: code) }
        catch LogError.unauthorized {
            try checkWriteSession(epoch)
            signedOutByServer()
            throw LogError.unauthorized
        }
        try checkWriteSession(epoch)
        if (saved["ok"] as? Bool) == false {
            throw LogError.server((saved["error"] as? String) ?? "save_failed")
        }
        await refresh()
    }

    /// Delete one progress photo (the row and the private object), then refresh.
    public func deleteProgressPhoto(id: String) async throws {
        let result = try await write("progress_photo_delete", ["id": id])
        if (result["ok"] as? Bool) == false {
            throw LogError.server((result["error"] as? String) ?? "delete_failed")
        }
    }

    /// Send a log-write action, then refresh in the background. Throws LogError.
    @discardableResult
    public func write(_ action: String, _ payload: [String: Any]) async throws -> [String: Any] {
        if isDemo { return ["ok": true, "demo": true] }
        let epoch = sessionEpoch
        let code = try await credentialForWrite(epoch)
        var submission = payload
        let timeField: String?
        switch action {
        case "food_thought": timeField = "at"
        case "weigh_in": timeField = "measured_at"
        case "dose_log": timeField = "taken_at"
        default: timeField = nil
        }
        // A timeout counts as offline, so a save the server already stored can be queued and
        // sent again. The server keeps one receipt per request_id, so the replay is a no-op.
        if Self.queueable.contains(action), submission["request_id"] == nil {
            submission["request_id"] = UUID().uuidString
        }
        if let timeField, submission[timeField] == nil {
            submission[timeField] = ISO8601DateFormatter().string(from: Date())
        }
        do {
            let result = try await LogAPI.write(action, payload: submission, credential: code)
            try checkWriteSession(epoch)
            if action == "dose_log", result["ok"] as? Bool == true, let owner = queueOwner(for: code) {
                _ = keepReceipt(submission, result: result, owner: owner)
            }
            Task { [weak self] in
                guard let self, self.sessionEpoch == epoch else { return }
                await self.refresh()
            }
            return result
        } catch LogError.unauthorized {
            try checkWriteSession(epoch)
            signedOutByServer()
            throw LogError.unauthorized
        } catch LogError.network(let message) {
            try checkWriteSession(epoch)
            guard Self.queueable.contains(action), let owner = queueOwner(for: code),
                  enqueue(action, submission, owner: owner) else { throw LogError.network(message) }
            return ["ok": true, "queued": true]
        }
    }

    private func checkWriteSession(_ epoch: Int) throws {
        guard epoch == sessionEpoch, !isLocked, !changingSignIn else {
            throw LogError.server("The sign-in changed. Open your log and try again.")
        }
    }

    private func credentialForWrite(_ epoch: Int) async throws -> LogCredential {
        try checkWriteSession(epoch)
        let code = await credential()
        try checkWriteSession(epoch)
        guard let code else { signedOutByServer(); throw LogError.unauthorized }
        return code
    }

    // MARK: Offline queue

    /// Logs that are safe to send later, in order, once the connection is back.
    static let queueable: Set<String> = ["weigh_in", "dose_log", "food_thought", "checkin_upsert", "side_effect_upsert", "earn_it", "meal_log", "measurement"]
    static let pendingLimit = 200
    /// Waiting to send for the current account.
    public private(set) var pendingCount = 0
    /// Older saves with no verified account. Never replay these under a guessed identity.
    public private(set) var unassignedPendingCount = 0

    func reloadPendingCount() {
        let current = currentQueueOwner
        if let owner = current {
            updatePending(readQueue(), owner: owner)
            doseReceipts = readQueue(at: receiptURL).compactMap { Self.receiptDose($0, owner: owner) }
        } else {
            pendingCount = 0
            queuedDoses = []
            doseReceipts = []
        }
        updateRejected(readQueue(at: rejectedURL), owner: current)
        stashLegacyQueue()
    }

    private var queueDirectory: URL? { cacheURL?.deletingLastPathComponent() }
    private var queueURL: URL? { queueDirectory?.appendingPathComponent("pending-v2.json") }
    private var legacyQueueURL: URL? { queueDirectory?.appendingPathComponent("pending.json") }
    private var unassignedQueueURL: URL? { queueDirectory?.appendingPathComponent("pending-unassigned.json") }
    private var receiptURL: URL? { queueDirectory?.appendingPathComponent("confirmed-doses.json") }
    private var rejectedURL: URL? { queueDirectory?.appendingPathComponent("pending-rejected.json") }

    private static let passcodeQueueOwner = "passcode-owner"

    private var currentQueueOwner: String? {
        if let credentialOverride { return queueOwner(for: credentialOverride) }
        if let session = SessionStore.read() { return session.userId.lowercased() }
        if PasscodeStore.read() != nil { return Self.passcodeQueueOwner }
        return nil
    }

    private func queueOwner(for credential: LogCredential) -> String? {
        switch credential {
        case .session:
            guard let session = SessionStore.read(), session.matches(credential) else { return nil }
            return session.userId.lowercased()
        case .passcode(let passcode):
            if credentialOverride == credential { return Self.passcodeQueueOwner }
            guard SessionStore.read() == nil, PasscodeStore.read() == passcode else { return nil }
            return Self.passcodeQueueOwner
        }
    }

    /// Called after the server confirms this account contains the original passcode log.
    private func movePasscodeQueue(to userId: String) {
        let owner = userId.lowercased()
        var list = readQueue()
        var changed = false
        for index in list.indices where list[index]["owner"] as? String == Self.passcodeQueueOwner {
            list[index]["owner"] = owner
            changed = true
        }
        if changed { writeQueue(list, owner: owner) }
        var rejected = readQueue(at: rejectedURL)
        changed = false
        for index in rejected.indices where rejected[index]["owner"] as? String == Self.passcodeQueueOwner {
            rejected[index]["owner"] = owner
            changed = true
        }
        if changed, writeList(rejected, to: rejectedURL) { updateRejected(rejected, owner: owner) }
        var receipts = readQueue(at: receiptURL)
        changed = false
        for index in receipts.indices where receipts[index]["owner"] as? String == Self.passcodeQueueOwner {
            receipts[index]["owner"] = owner
            changed = true
        }
        if changed, writeList(receipts, to: receiptURL) {
            doseReceipts = receipts.compactMap { Self.receiptDose($0, owner: owner) }
        }
    }

    private func readQueue(at file: URL? = nil) -> [[String: Any]] {
        guard let url = file ?? queueURL, let data = try? Data(contentsOf: url),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return list
    }

    private func updatePending(_ list: [[String: Any]], owner: String) {
        let own = list.filter { $0["owner"] as? String == owner }
        pendingCount = own.count
        queuedDoses = own.compactMap { item in
            guard item["action"] as? String == "dose_log", let payload = item["payload"] as? [String: Any] else { return nil }
            return Self.localDose(payload)
        }
    }

    private func stashLegacyQueue() {
        guard let old = legacyQueueURL, let held = unassignedQueueURL else { return }
        let fm = FileManager.default
        if fm.fileExists(atPath: old.path) && !fm.fileExists(atPath: held.path) {
            try? fm.moveItem(at: old, to: held)
        }
        unassignedPendingCount = readQueue(at: old).count + readQueue(at: held).count
    }

    private func clearOfflineQueue(owner: String) {
        for file in [queueURL, rejectedURL, receiptURL].compactMap({ $0 }) {
            let rows = readQueue(at: file)
            let kept = rows.filter { $0["owner"] as? String != owner }
            if kept.count != rows.count { _ = writeList(kept, to: file) }
        }
        // Legacy and unassigned saves have no verified owner. Leave them quarantined.
    }

    private static func receiptDose(_ row: [String: Any], owner: String) -> Dose? {
        guard row["owner"] as? String == owner, let payload = row["payload"] as? [String: Any] else { return nil }
        return localDose(payload)
    }

    // These records are never replayed. Persist before dropping the queued request so that
    // a crash between the two leaves at least one copy, keyed by the original request ID.
    private func keepReceipt(_ payload: [String: Any], result: [String: Any], owner: String) -> Bool {
        let fields: Set<String> = ["id", "compound", "taken_at", "dose_mg", "site", "skipped", "units"]
        let saved = payload.merging(result) { _, returned in returned }.filter { fields.contains($0.key) }
        guard let dose = Self.localDose(saved), dose.takenDate != nil else { return false }
        let id = payload["request_id"] as? String ?? dose.id ?? UUID().uuidString
        var rows = readQueue(at: receiptURL)
        rows.removeAll { $0["owner"] as? String == owner && $0["id"] as? String == id }
        rows.append(["owner": owner, "id": id, "payload": saved])
        if !doseReceipts.contains(dose) { doseReceipts.append(dose) }
        return writeList(rows, to: receiptURL)
    }

    // Only a successfully cached dashboard containing this record supersedes its receipt.
    // A stale 200, an error or a 304 must never reopen a slot after the server accepted it.
    private func reconcileReceipts(with data: Dashboard) {
        guard !doseReceipts.isEmpty, let owner = currentQueueOwner else { return }
        doseReceipts.removeAll { Self.containsDose($0, in: data) }
        let rows = readQueue(at: receiptURL)
        let kept = rows.filter { row in
            guard let dose = Self.receiptDose(row, owner: owner) else { return true }
            return !Self.containsDose(dose, in: data)
        }
        if kept.count != rows.count { _ = writeList(kept, to: receiptURL) }
    }

    @discardableResult
    private func writeQueue(_ list: [[String: Any]], owner: String) -> Bool {
        guard writeList(list, to: queueURL) else { return false }
        updatePending(list, owner: owner)
        return true
    }

    /// Save a list next to the cache (an empty list removes the file).
    private func writeList(_ list: [[String: Any]], to file: URL?) -> Bool {
        guard let url = file else { return false }
        let fm = FileManager.default
        do {
            if list.isEmpty {
                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            } else {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try JSONSerialization.data(withJSONObject: list)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            return true
        } catch {
            return false
        }
    }

    private func enqueue(_ action: String, _ payload: [String: Any], owner: String) -> Bool {
        var list = readQueue()
        guard list.filter({ $0["owner"] as? String == owner }).count < Self.pendingLimit else { return false }
        list.append(["id": UUID().uuidString, "owner": owner, "action": action, "payload": payload])
        return writeQueue(list, owner: owner)
    }

    /// Send only this account's saves. Retain offline and transient failures for retry.
    private func flushQueue(_ cred: LogCredential, epoch: Int) async {
        guard let owner = queueOwner(for: cred) else { return }
        var list = readQueue()
        // If the process stopped between persisting a receipt and retiring its queue row,
        // finish that handoff locally instead of making a second write.
        if !doseReceipts.isEmpty, !list.isEmpty {
            let accepted = Set(readQueue(at: receiptURL).compactMap { row -> String? in
                guard row["owner"] as? String == owner else { return nil }
                return row["id"] as? String
            })
            let prior = list.count
            list.removeAll { row in
                guard row["owner"] as? String == owner, row["action"] as? String == "dose_log",
                      let payload = row["payload"] as? [String: Any], let id = payload["request_id"] as? String else { return false }
                return accepted.contains(id)
            }
            if prior != list.count, !writeQueue(list, owner: owner) { return }
        }
        updatePending(list, owner: owner)
        while let index = list.firstIndex(where: { $0["owner"] as? String == owner }) {
            guard epoch == sessionEpoch, !isLocked, !changingSignIn, queueOwner(for: cred) == owner else { return }
            let item = list[index]
            guard let id = item["id"] as? String, let action = item["action"] as? String,
                  let payload = item["payload"] as? [String: Any] else {
                list.remove(at: index)
                guard writeQueue(list, owner: owner) else { return }
                continue
            }
            var rejection: String?
            var result: [String: Any] = [:]
            do {
                result = try await LogAPI.write(action, payload: payload, credential: cred)
            } catch LogError.network, LogError.unauthorized, LogError.transientServer {
                return
            } catch is CancellationError {
                return
            } catch {
                // A permanent rejection applies to this item only. Keep a note so it isn't lost silently.
                rejection = Self.reasonCode(error)
            }
            guard epoch == sessionEpoch, !isLocked, queueOwner(for: cred) == owner else { return }
            list = readQueue()
            guard let sent = list.firstIndex(where: { $0["id"] as? String == id }) else { return }
            if let rejection {
                keepRejected(list[sent], reason: rejection, owner: owner)
            } else if action == "dose_log" {
                guard result["ok"] as? Bool == true, keepReceipt(payload, result: result, owner: owner) else { return }
            }
            list.remove(at: sent)
            guard writeQueue(list, owner: owner) else { return }
        }
    }

    // MARK: Offline saves the log turned down

    /// A save kept offline that the log turned down when it was sent (for example a value out of
    /// range). Listed until dismissed, so it doesn't disappear without a word.
    public struct RejectedSave: Identifiable, Equatable, Sendable {
        public let id: String
        public let action: String
        /// When it was logged (from the save itself), if known.
        public let loggedAt: Date?
        /// The log's reason code, for example "out_of_range".
        public let reason: String

        /// "weigh-in", "dose", "food note"…
        public var label: String {
            switch action {
            case "weigh_in": return "weigh-in"
            case "dose_log": return "dose"
            case "food_thought": return "food note"
            case "checkin_upsert": return "check-in"
            case "side_effect_upsert": return "side effect"
            case "earn_it": return "earned-it entry"
            case "meal_log": return "meal"
            case "measurement": return "measurement"
            default: return "entry"
            }
        }
    }

    /// This account's turned-down offline saves, oldest first.
    public private(set) var rejectedSaves: [RejectedSave] = []
    static let rejectedLimit = 50

    /// Clear the notice: forget this account's turned-down saves.
    public func dismissRejectedSaves() {
        let owner = currentQueueOwner
        let rest = readQueue(at: rejectedURL).filter { owner == nil || $0["owner"] as? String != owner }
        _ = writeList(rest, to: rejectedURL)
        rejectedSaves = []
    }

    private func keepRejected(_ item: [String: Any], reason: String, owner: String) {
        let payload = item["payload"] as? [String: Any] ?? [:]
        let time = ["measured_at", "taken_at", "at", "eaten_at", "day", "recorded_on", "measured_on"]
            .lazy.compactMap { payload[$0] as? String }.first
        var entry: [String: Any] = [
            "id": item["id"] as? String ?? UUID().uuidString,
            "owner": owner,
            "action": item["action"] as? String ?? "",
            "reason": reason,
        ]
        if let time { entry["logged_at"] = time }
        var list = readQueue(at: rejectedURL)
        list.append(entry)
        let own = list.indices.filter { list[$0]["owner"] as? String == owner }
        if own.count > Self.rejectedLimit {
            for index in own.prefix(own.count - Self.rejectedLimit).reversed() { list.remove(at: index) }
        }
        guard writeList(list, to: rejectedURL) else { return }
        updateRejected(list, owner: owner)
    }

    private func updateRejected(_ list: [[String: Any]], owner: String?) {
        guard let owner else {
            rejectedSaves = []
            return
        }
        rejectedSaves = list.compactMap { item in
            guard item["owner"] as? String == owner, let id = item["id"] as? String,
                  let action = item["action"] as? String else { return nil }
            return RejectedSave(id: id, action: action, loggedAt: LogTime.parse(item["logged_at"] as? String),
                                reason: item["reason"] as? String ?? "")
        }
    }

    private static func reasonCode(_ error: Error) -> String {
        switch error as? LogError {
        case .server(let code)?: return code
        case .forbidden?: return "forbidden"
        default: return "rejected"
        }
    }

    // MARK: Cache (the last payload, so the app opens with data)

    private var cacheURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("log", isDirectory: true).appendingPathComponent("dashboard.json")
    }

    private func loadCache() {
        guard let url = cacheURL, let data = try? Data(contentsOf: url), let d = try? Dashboard.decode(data) else { return }
        apply(d)
        dataTime = d.asOfDate
        fromCache = true
    }

    /// Show a payload: the person's time zone and plan dates first, so every screen counts days
    /// the same way.
    private func apply(_ d: Dashboard) {
        Self.applyPlan(d)
        dashboard = d
        dataTime = d.asOfDate ?? Date()
        if let a = d.account, a.kind == "owner" { isOwner = true }
        onDataChange?()
    }

    /// Time zone and the GLP-1 journey dates from the profile, else from the logged shots.
    public static func applyPlan(_ d: Dashboard) {
        if let id = d.profile?.timeZone, let z = TimeZone(identifier: id) {
            LogTime.use(zone: z)
        } else if d.account?.kind == "user" {
            LogTime.use(zone: .current)
        }
        LogTime.use(foodDayStartHour: d.profile?.settings?.dayStartHour)
        // The original log keeps its built-in dates unless settings say otherwise.
        // A logged retatrutide dose still replaces the built-in switch date.
        let s = d.profile?.settings
        guard d.account?.kind == "user" || s?.journeyStart != nil || s?.switchOn != nil else {
            if let at = Analytics.firstRetaDose(d)?.takenDate {
                LogTime.switchStart = at
                LogTime.switchName = "Retatrutide"
            }
            return
        }
        let shots = d.doses.filter { $0.skipped != true }.compactMap { dose in dose.takenDate.map { ($0, dose.compound) } }.sorted { $0.0 < $1.0 }
        if let key = s?.journeyStart, let t = LogTime.parse(key) {
            LogTime.tirzStart = t
        } else if let first = shots.first {
            LogTime.tirzStart = first.0
        } else if let w = d.weights.compactMap({ LogTime.parse($0.measuredAt) }).min() {
            LogTime.tirzStart = w
        }
        let regimenCompound: String? = d.regimens.first(where: { Dose.isGLP1($0.compound) })?.compound
        let firstCompound: String = shots.first?.1 ?? regimenCompound ?? "tirzepatide"
        LogTime.journeyName = firstCompound.capitalized
        if let at = Analytics.firstRetaDose(d)?.takenDate {
            LogTime.switchStart = at
            LogTime.switchName = "Retatrutide"
        } else if let key = s?.switchOn, let t = LogTime.parse(key) {
            LogTime.switchStart = t
            LogTime.switchName = (s?.switchCompound ?? "retatrutide").capitalized
        } else {
            LogTime.switchStart = nil
        }
    }

    private func saveCache(_ data: Data) {
        guard let url = cacheURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if let dashboard { reconcileReceipts(with: dashboard) }
        } catch {
            // Keep receipts for the next successful cache write.
            lastETag = nil
        }
    }

    private func clearCache() {
        lastETag = nil
        doseReceipts = []
        queuedDoses = []
        guard let url = cacheURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    #if DEBUG && targetEnvironment(simulator)
    private func loadLocalDemo(port: UInt16) async {
        guard let url = URL(string: "http://127.0.0.1:\(port)/functions/v1/log-dashboard") else { return }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (bytes, response) = try await session.data(from: url)
            guard case .updated(let d, _, _) = try LogAPI.dashboardResponse(bytes, response) else {
                throw LogError.server("The fixture returned an unexpected 304.")
            }
            apply(d)
            errorMessage = nil
            refreshFailed = false
        } catch {
            refreshFailed = true
            errorMessage = (error as? LogError)?.message ?? "Couldn’t reach the local dashboard fixture."
        }
    }
    #endif

    private func loadDemo() {
        guard let url = Bundle.main.url(forResource: "demo", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let d = try? Dashboard.decode(data) else {
            errorMessage = "No demo data in this build."
            return
        }
        apply(d)
        fromCache = false
        if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let o = obj["office_report"],
           let raw = try? JSONSerialization.data(withJSONObject: o) {
            office = try? OfficeReport.decode(raw)
        }
    }

    /// Only requested when viewing visits. The server checks the original log owner.
    /// A saved sign-in can outlive the local isOwner preference after a reinstall.
    public func refreshOffice() async {
        guard !isDemo, !isLocked, !Task.isCancelled else { return }
        let epoch = sessionEpoch
        officeRequest &+= 1
        let request = officeRequest
        func current() -> Bool {
            epoch == sessionEpoch && request == officeRequest && !isLocked
        }
        officeError = nil
        do {
            let cred = await credential()
            guard current() else { return }
            guard let cred else { throw LogError.unauthorized }
            let report = try await LogAPI.fetchOfficeReport(cred)
            guard current() else { return }
            office = report
        } catch LogError.unauthorized, LogError.forbidden {
            guard current() else { return }
            office = nil
            officeError = "Visit times are private. Sign in with the account linked to the original log."
        } catch {
            guard current() else { return }
            officeError = office == nil ? "Couldn’t load visit times." : "Couldn’t update visit times. Showing the last report."
        }
    }
}
