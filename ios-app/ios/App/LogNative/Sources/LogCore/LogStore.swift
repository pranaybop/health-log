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

    /// Set by the app: run the native Apple Health sync for the last `days` days, then return.
    @ObservationIgnored public var healthSync: ((_ days: Int) async -> Void)?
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

    /// Fetch the payload. With `syncHealth`, run the native Apple Health sync first (last 2 days).
    /// A refresh asked for while one is running is done once more when this one finishes.
    public func refresh(syncHealth: Bool = false) async {
        guard !isLocked else { return }
        if isRefreshing {
            refreshAgain = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        var syncFirst = syncHealth
        while true {
            refreshAgain = false
            let epoch = sessionEpoch
            if syncFirst, let sync = healthSync, !isDemo {
                await sync(2)
                guard epoch == sessionEpoch, !isLocked else { return }
            }
            syncFirst = false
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
                lock()
                return
            }
            guard epoch == sessionEpoch, !isLocked else { return }
            let receiptsBeforeFetch = doseReceipts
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
                doseReceipts.removeAll { receiptsBeforeFetch.contains($0) }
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
                lock()
                return
            } catch {
                guard epoch == sessionEpoch else { return }
                refreshFailed = true
                errorMessage = (error as? LogError)?.message ?? "Couldn’t refresh."
            }
            guard refreshAgain, !isLocked, epoch == sessionEpoch else { return }
        }
    }

    // MARK: Lock

    /// Check a passcode against the log; keep it in the Keychain if it works.
    public func unlock(_ code: String) async -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { errorMessage = "Enter your passcode."; return false }
        sessionEpoch += 1
        let epoch = sessionEpoch
        do {
            let (d, data) = try await LogAPI.fetchDashboard(passcode: trimmed)
            guard epoch == sessionEpoch else { return false }
            SessionStore.clear()
            hasAccount = false
            accountEmail = nil
            PasscodeStore.write(trimmed)
            isOwner = true
            apply(d)
            fromCache = false
            refreshFailed = false
            errorMessage = nil
            saveCache(data)
            isLocked = false
            onLockChange?(false)
            return true
        } catch LogError.unauthorized {
            errorMessage = "That passcode didn’t work."
            return false
        } catch {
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
        SessionStore.write(result.session)
        hasAccount = true
        accountEmail = result.session.email
        var owner = result.owner
        if !owner, let code = PasscodeStore.read() {
            // The owner moving from the passcode to an account: bring the log along.
            if (try? await LogAuth.claim(accessToken: result.session.accessToken, passcode: code)) != nil { owner = true }
        }
        // Clear any leftover passcode once the session is saved so it can never silently fall back.
        PasscodeStore.clear()
        guard epoch == sessionEpoch else { return nil }
        isOwner = owner
        UserDefaults.standard.set(owner, forKey: Self.ownerKey)
        clearCache()
        dashboard = nil
        office = nil
        do {
            let (d, data) = try await LogAPI.fetchDashboard(.session(result.session.accessToken))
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
        guard case .session(let token)? = await LogCredentials.shared.current() else { throw LogError.unauthorized }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        try await LogAuth.claim(accessToken: token, passcode: trimmed)
        PasscodeStore.clear()
        isOwner = true
        UserDefaults.standard.set(true, forKey: Self.ownerKey)
        await refresh()
    }

    /// Sign out of the account (and forget the passcode) on this phone.
    public func signOut() async {
        if let s = SessionStore.read() { await LogAuth.signOut(accessToken: s.accessToken) }
        lock()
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

    /// Forget the sign-in, the passcode and all saved account data on this phone.
    public func lock() {
        guard !isDemo else { return }
        sessionEpoch += 1
        SessionStore.clear()
        PasscodeStore.clear()
        MealAIConfig.clear()
        writeQueue([])
        hasAccount = false
        accountEmail = nil
        office = nil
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
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["log.progress.recap"])
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix("log.progress.") }
            if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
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

    public var medicationDashboard: Dashboard? {
        guard var data = dashboard else { return nil }
        for dose in doseReceipts + queuedDoses {
            let isGLP1 = Dose.isGLP1(dose.compound)
            let existing = isGLP1 ? data.doses : data.peptideDoses
            let found = existing.contains {
                if let id = dose.id, id == $0.id { return true }
                return $0.takenDate == dose.takenDate && Analytics.compoundKey($0.compound) == Analytics.compoundKey(dose.compound)
            }
            if !found {
                if isGLP1 { data.doses.append(dose) } else { data.peptideDoses.append(dose) }
            }
        }
        return data
    }

    public func recordDose(_ payload: [String: Any], now: Date) async throws -> [String: Any] {
        var submission = payload
        if submission["taken_at"] == nil { submission["taken_at"] = ISO8601DateFormatter().string(from: now) }
        let result = try await write("dose_log", submission)
        if result["ok"] as? Bool == true {
            submission.merge(result) { _, returned in returned }
            if let dose = Self.localDose(submission) { doseReceipts.append(dose) }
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
        guard let code = await credential() else { lock(); throw LogError.unauthorized }
        var signPayload: [String: Any] = ["weight_lb": weightLb, "taken_at": takenAt, "time_zone": LogTime.zone.identifier]
        if let weightId, !weightId.isEmpty { signPayload["weight_id"] = weightId }
        let signed: [String: Any]
        do { signed = try await LogAPI.write("progress_photo_sign", payload: signPayload, credential: code) }
        catch LogError.unauthorized { lock(); throw LogError.unauthorized }
        if (signed["ok"] as? Bool) == false {
            throw LogError.server((signed["error"] as? String) ?? "sign_failed")
        }
        guard let urlString = signed["signed_url"] as? String, let uploadURL = URL(string: urlString),
              let path = signed["path"] as? String, !path.isEmpty else {
            throw LogError.server("Could not start the photo upload.")
        }
        try await LogAPI.putSigned(uploadURL, body: jpeg, contentType: "image/jpeg")
        var savePayload: [String: Any] = [
            "path": path,
            "weight_lb": weightLb,
            "taken_at": takenAt,
            "byte_size": jpeg.count,
        ]
        if let weightId, !weightId.isEmpty { savePayload["weight_id"] = weightId }
        let saved: [String: Any]
        do { saved = try await LogAPI.write("progress_photo_save", payload: savePayload, credential: code) }
        catch LogError.unauthorized { lock(); throw LogError.unauthorized }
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
        guard let code = await credential() else { lock(); throw LogError.unauthorized }
        var submission = payload
        if action == "dose_log" {
            submission["request_id"] = UUID().uuidString
            if submission["taken_at"] == nil {
                submission["taken_at"] = ISO8601DateFormatter().string(from: Date())
            }
        }
        do {
            let result = try await LogAPI.write(action, payload: submission, credential: code)
            Task { await self.refresh() }
            return result
        } catch LogError.unauthorized {
            lock()
            throw LogError.unauthorized
        } catch LogError.network(let msg) {
            // No connection: keep simple logs on the phone and send them when it's back.
            guard Self.queueable.contains(action) else { throw LogError.network(msg) }
            var p = submission
            let nowISO = ISO8601DateFormatter().string(from: Date())
            if action == "food_thought", p["at"] == nil { p["at"] = nowISO }
            if action == "weigh_in", p["measured_at"] == nil { p["measured_at"] = nowISO }
            // ok/queued means the form saved it. A full queue did not, so this has to fail.
            guard enqueue(action, p) else { throw LogError.network(msg) }
            return ["ok": true, "queued": true]
        }
    }

    // MARK: Offline queue

    /// Logs that are safe to send later, in order, once the connection is back.
    static let queueable: Set<String> = ["weigh_in", "dose_log", "food_thought", "checkin_upsert", "side_effect_upsert", "earn_it", "meal_log", "measurement"]
    static let pendingLimit = 200
    /// Waiting to send (shown on Today so nothing looks lost).
    public private(set) var pendingCount = 0

    /// Refreshes `pendingCount` from disk (called on startup so offline queues show immediately).
    func reloadPendingCount() {
        updatePending(readQueue())
    }

    private var queueURL: URL? { cacheURL?.deletingLastPathComponent().appendingPathComponent("pending.json") }

    private func readQueue() -> [[String: Any]] {
        guard let url = queueURL, let data = try? Data(contentsOf: url),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return list
    }

    private func updatePending(_ list: [[String: Any]]) {
        pendingCount = list.count
        queuedDoses = list.compactMap { item in
            guard item["action"] as? String == "dose_log", let payload = item["payload"] as? [String: Any] else { return nil }
            return Self.localDose(payload)
        }
    }

    private func writeQueue(_ list: [[String: Any]]) {
        guard let url = queueURL else { return }
        updatePending(list)
        if list.isEmpty { try? FileManager.default.removeItem(at: url); return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: list) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func enqueue(_ action: String, _ payload: [String: Any]) -> Bool {
        var list = readQueue()
        guard list.count < Self.pendingLimit else {
            pendingCount = list.count
            return false
        }
        list.append(["action": action, "payload": payload])
        writeQueue(list)
        return true
    }

    /// Send what's waiting. Stops on network, auth, or transient 5xx/429 failures so nothing is lost;
    /// drops an item only when the log permanently rejects it (4xx validation error).
    private func flushQueue(_ cred: LogCredential, epoch: Int) async {
        let initialCount = readQueue().count
        pendingCount = initialCount
        for _ in 0..<initialCount {
            guard epoch == sessionEpoch, !isLocked else { return }
            var list = readQueue()
            guard let first = list.first else { return }
            guard let action = first["action"] as? String, var payload = first["payload"] as? [String: Any] else {
                list.removeFirst()
                writeQueue(list)
                continue
            }
            if action == "dose_log", payload["request_id"] == nil {
                // Give previously queued doses a stable key before their first replay on this build.
                payload["request_id"] = UUID().uuidString
                list[0]["payload"] = payload
                writeQueue(list)
            }
            do {
                _ = try await LogAPI.write(action, payload: payload, credential: cred)
            } catch LogError.network, LogError.unauthorized, LogError.transientServer {
                return
            } catch {
                // A permanent validation error drops this item and continues with the others.
            }
            guard epoch == sessionEpoch, !isLocked else { return }
            // A save can append another dose while the request is in flight.
            var current = readQueue()
            guard let head = current.first, NSDictionary(dictionary: head).isEqual(to: list[0]) else { return }
            current.removeFirst()
            writeQueue(current)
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
        // The original log keeps its built-in dates unless settings say otherwise.
        let s = d.profile?.settings
        guard d.account?.kind == "user" || s?.journeyStart != nil || s?.switchOn != nil else { return }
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
        if let key = s?.switchOn, let t = LogTime.parse(key) {
            LogTime.switchStart = t
            LogTime.switchName = (s?.switchCompound ?? "retatrutide").capitalized
        } else {
            LogTime.switchStart = nil
        }
    }

    private func saveCache(_ data: Data) {
        guard let url = cacheURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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

    /// Today's Office card asks for this after each refresh. Best effort: a failure keeps the
    /// last report; a 401/403 (not the owner) hides the card. Demo data loads with the dashboard.
    public func refreshOffice() async {
        guard !isDemo else { return }
        guard !isLocked, isOwner else {
            office = nil
            return
        }
        let epoch = sessionEpoch
        guard let cred = await credential(), epoch == sessionEpoch, !isLocked else { return }
        do {
            let report = try await LogAPI.fetchOfficeReport(cred)
            guard epoch == sessionEpoch, !isLocked else { return }
            office = report
        } catch LogError.unauthorized, LogError.forbidden {
            guard epoch == sessionEpoch else { return }
            office = nil
        } catch {}
    }
}
