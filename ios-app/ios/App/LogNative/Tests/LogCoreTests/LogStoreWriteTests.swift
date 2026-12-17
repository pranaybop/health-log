import Foundation
import XCTest
@testable import LogCore

/// Offline saves and the refresh a save asks for. The transport is a URLProtocol on `LogAPI.session`
/// so nothing here reaches the network or the Keychain.
@MainActor
final class LogStoreWriteTests: XCTestCase {
    private static var savedSession: URLSession?
    private let store = LogStore.shared

    override func setUp() async throws {
        if Self.savedSession == nil { Self.savedSession = LogAPI.session }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedURL.self]
        config.timeoutIntervalForRequest = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        LogAPI.session = URLSession(configuration: config)
        ScriptedURL.reset()
        clearLogFiles()
        store.cancelWearableCatchUp()
        store.healthSync = nil
        store.isRefreshing = false
        store.refreshAgain = false
        store.lastETag = nil
        store.credentialOverride = .passcode("test")
        store.isLocked = false
        store.reloadPendingCount()
    }

    override func tearDown() async throws {
        store.cancelWearableCatchUp()
        store.healthSync = nil
        store.credentialOverride = nil
        store.refreshAgain = false
        store.lastETag = nil
        store.isRefreshing = false
        store.isLocked = true
        ScriptedURL.reset()
        clearLogFiles()
        if let saved = Self.savedSession { LogAPI.session = saved }
    }

    /// The 201st offline save has to fail. Reporting it queued drops the log and the form says it saved.
    func testFullOfflineQueueFailsTheSave() async throws {
        ScriptedURL.failImmediately = true
        let limit = LogStore.pendingLimit
        do {
            _ = try await store.write("goal_set", ["kind": "calories", "target": 2000])
            XCTFail("goal_set is not kept offline")
        } catch let error as LogError {
            guard case .network = error else { throw error }
        }
        XCTAssertEqual(pendingFileCount(), 0)

        for n in 1...limit {
            let result = try await store.write("food_thought", ["strength": "passing"])
            XCTAssertEqual(result["ok"] as? Bool, true, "item \(n)")
            XCTAssertEqual(result["queued"] as? Bool, true, "item \(n)")
            XCTAssertEqual(store.pendingCount, n, "item \(n)")
        }
        XCTAssertEqual(pendingFileCount(), limit)

        do {
            _ = try await store.write("food_thought", ["strength": "passing"])
            XCTFail("a full queue reported the save as queued")
        } catch let error as LogError {
            guard case .network = error else { throw error }
        }
        XCTAssertEqual(store.pendingCount, limit)
        XCTAssertEqual(pendingFileCount(), limit)
    }

    func testDashboardLoadsBeforeWearableSyncCompletes() async throws {
        let gate = Gate()
        store.healthSync = { _ in await gate.wait() }
        let refreshTask = Task { await self.store.refresh(syncHealth: true) }
        defer { gate.release() }

        let dashboardRequest = try await nextJob()
        XCTAssertEqual(dashboardRequest.url.lastPathComponent, "log-dashboard")
        dashboardRequest.finish(.success((200, dashboard("2026-11-28T00:00:00Z"))))
        await refreshTask.value
        await gate.started()
        XCTAssertEqual(store.dashboard?.asOf, "2026-11-28T00:00:00Z")
        XCTAssertFalse(store.isRefreshing)

        gate.release()
        let afterSync = try await nextJob()
        XCTAssertEqual(afterSync.url.lastPathComponent, "log-dashboard")
        afterSync.finish(.success((200, dashboard("2026-11-28T01:00:00Z"))))
        let updated = await waitUntil { self.store.dashboard?.asOf == "2026-11-28T01:00:00Z" && !self.store.isRefreshing }
        XCTAssertTrue(updated)
    }

    /// A save that finishes while a dashboard request is running should cause another fetch.
    func testSaveDuringRefreshShowsUp() async throws {
        let refreshTask = Task { await self.store.refresh() }
        let first = try await nextJob()
        XCTAssertEqual(first.url.lastPathComponent, "log-dashboard")

        let writeTask = Task { try await self.store.write("measurement", ["kind": "waist", "value": 32]) }
        let writeReq = try await nextJob()
        XCTAssertEqual(writeReq.url.lastPathComponent, "log-write")
        writeReq.finish(.success((200, Data("{\"ok\":true}".utf8))))
        let saved = try await writeTask.value
        XCTAssertEqual(saved["ok"] as? Bool, true)
        let wantsRefresh = await waitUntil { self.store.refreshAgain }
        XCTAssertTrue(wantsRefresh)
        first.finish(.success((200, dashboard("2026-11-28T00:00:00Z"))))

        guard let second = await ScriptedURL.next(timeout: 3) else {
            await refreshTask.value
            XCTFail("a save during refresh never showed up")
            return
        }
        XCTAssertEqual(second.url.lastPathComponent, "log-dashboard")
        second.finish(.success((200, dashboard("2026-11-28T01:00:00Z"))))
        await refreshTask.value
        XCTAssertEqual(store.dashboard?.asOf, "2026-11-28T01:00:00Z")
        XCTAssertFalse(store.isRefreshing)
    }

    /// A save while nothing is refreshing still updates the screen once.
    func testWriteWhileIdleRefreshesOnce() async throws {
        let writeTask = Task { try await self.store.write("measurement", ["kind": "waist", "value": 32]) }
        let writeReq = try await nextJob()
        XCTAssertEqual(writeReq.url.lastPathComponent, "log-write")
        writeReq.finish(.success((200, Data("{\"ok\":true}".utf8))))
        let saved = try await writeTask.value
        XCTAssertEqual(saved["ok"] as? Bool, true)
        XCTAssertNil(saved["queued"])

        let dash = try await nextJob()
        XCTAssertEqual(dash.url.lastPathComponent, "log-dashboard")
        dash.finish(.success((200, dashboard("2026-11-28T02:00:00Z"))))
        let showed = await waitUntil { self.store.dashboard?.asOf == "2026-11-28T02:00:00Z" && !self.store.isRefreshing }
        XCTAssertTrue(showed)

        let extra = await ScriptedURL.next(timeout: 0.2)
        extra?.finish(.success((200, dashboard("2026-11-28T03:00:00Z"))))
        XCTAssertNil(extra)
        XCTAssertEqual(store.dashboard?.asOf, "2026-11-28T02:00:00Z")
    }

    /// Saves ETag on 200, sends If-None-Match on the next refresh, and keeps current dashboard on 304.
    func testRefreshUsesETagAndHandles304NotModified() async throws {
        let r1 = Task { await self.store.refresh() }
        let job1 = try await nextJob()
        XCTAssertEqual(job1.url.lastPathComponent, "log-dashboard")
        XCTAssertNil(job1.headers["If-None-Match"])
        job1.finishWithHeaders(.success((200, dashboard("2026-11-28T10:00:00Z"), ["ETag": "W/\"abc123\""])))
        await r1.value
        XCTAssertEqual(store.dashboard?.asOf, "2026-11-28T10:00:00Z")
        XCTAssertEqual(store.lastETag, "W/\"abc123\"")
        XCTAssertFalse(store.refreshFailed)
        XCTAssertFalse(store.fromCache)

        let revision = store.refreshRevision
        let r2 = Task { await self.store.refresh() }
        let job2 = try await nextJob()
        XCTAssertEqual(job2.url.lastPathComponent, "log-dashboard")
        XCTAssertEqual(job2.headers["If-None-Match"], "W/\"abc123\"")
        job2.finishWithHeaders(.success((304, Data(), ["ETag": "W/\"abc123\""])))
        await r2.value
        XCTAssertNotEqual(store.refreshRevision, revision, "An unchanged dashboard must still refresh visits")
        XCTAssertEqual(store.dashboard?.asOf, "2026-11-28T10:00:00Z")
        XCTAssertFalse(store.refreshFailed)
        XCTAssertFalse(store.fromCache)
    }

    func testVisitReportRetriesAndClearsPrivateDataOnDenial() async throws {
        let visits = Data(#"{"visits":[{"id":"work"}],"home_visits":[{"id":"home"}],"gym_visits":[{"id":"gym"}]}"#.utf8)
        func respond(_ status: Int, _ data: Data = Data()) async throws {
            let load = Task { await self.store.refreshOffice() }
            let job = try await nextJob()
            XCTAssertEqual(job.url.lastPathComponent, "office-report")
            job.finish(.success((status, data)))
            await load.value
        }

        try await respond(503)
        XCTAssertNotNil(store.officeError)
        try await respond(200, visits)
        XCTAssertNil(store.officeError)
        XCTAssertEqual(store.office?.visits.first?.id, "work")
        XCTAssertEqual(store.office?.home.first?.id, "home")
        XCTAssertEqual(store.office?.gym.first?.id, "gym")
        try await respond(200, Data("bad response".utf8))
        XCTAssertNotNil(store.officeError)
        XCTAssertNotNil(store.office)
        for status in [401, 403] {
            try await respond(200, visits)
            try await respond(status)
            XCTAssertNotNil(store.officeError)
            XCTAssertNil(store.office)
        }
    }

    func testOldVisitResponseCannotRestoreAccessAfterDenial() async throws {
        let first = Task { await self.store.refreshOffice() }
        let older = try await nextJob()
        let second = Task { await self.store.refreshOffice() }
        let newer = try await nextJob()
        newer.finish(.success((403, Data())))
        await second.value
        older.finish(.success((200, Data(#"{"visits":[]}"#.utf8))))
        await first.value
        XCTAssertNil(store.office)
        XCTAssertNotNil(store.officeError)
    }

    func testFailedDashboardRefreshRetainsLastSuccessfulResponse() async throws {
        let loaded = Task { await self.store.refresh() }
        let good = try await nextJob()
        good.finishWithHeaders(.success((200, dashboard("2026-11-28T10:00:00Z"), [:])))
        await loaded.value
        let originalTime = store.dataTime

        let refresh = Task { await self.store.refresh() }
        let failed = try await nextJob()
        failed.finishWithHeaders(.success((503, Data(#"{"error":"Fixture unavailable"}"#.utf8), [:])))
        await refresh.value

        XCTAssertTrue(store.refreshFailed)
        XCTAssertEqual(store.errorMessage, "Fixture unavailable")
        XCTAssertEqual(store.dashboard?.asOf, "2026-11-28T10:00:00Z")
        XCTAssertEqual(store.dataTime, originalTime)
    }

    /// Weigh-ins and doses queue offline and preserve the time they were logged.
    func testWeighInAndDoseQueueOfflineWithTimestamps() async throws {
        ScriptedURL.failImmediately = true
        let w = try await store.write("weigh_in", ["weight_lb": "238.4"])
        XCTAssertEqual(w["queued"] as? Bool, true)
        let d = try await store.write("dose_log", ["compound": "retatrutide", "dose_mg": "3"])
        XCTAssertEqual(d["queued"] as? Bool, true)
        XCTAssertEqual(store.pendingCount, 2)

        let items = readPendingItems()
        XCTAssertEqual(items.count, 2)
        let p0 = try XCTUnwrap(items[0]["payload"] as? [String: Any])
        XCTAssertNotNil(p0["measured_at"] as? String)
        let p1 = try XCTUnwrap(items[1]["payload"] as? [String: Any])
        XCTAssertNotNil(p1["taken_at"] as? String)
        XCTAssertNotNil((p1["request_id"] as? String).flatMap(UUID.init(uuidString:)))

        // Startup restore reads the current account's queue before any refresh runs.
        store.reloadPendingCount()
        XCTAssertEqual(store.pendingCount, 2)
    }

    func testQueuedDoseClosesSlotAndAdvancesSiteUntilRefreshReturnsIt() async throws {
        let json = """
        {"dose_plan":[{"compound":"semaglutide","planned_on":"2026-12-14","dose_mg":1}]}
        """
        let refresh = Task { await self.store.refresh() }
        let first = try await nextJob()
        first.finish(.success((200, Data(json.utf8))))
        await refresh.value

        let now = LogTime.noon("2026-12-14")
        ScriptedURL.failImmediately = true
        let result = try await store.recordDose(["compound":"semaglutide", "dose_mg":"1", "site":"Love L"], now: now)
        XCTAssertEqual(result["queued"] as? Bool, true)
        store.reloadPendingCount()
        let pending = try XCTUnwrap(store.medicationDashboard)
        XCTAssertEqual(Analytics.dosesToday(pending, now: now).count, 1)
        XCTAssertTrue(Analytics.openPlan(pending).isEmpty)
        XCTAssertEqual(Analytics.nextSite(pending, compound: "semaglutide"), "Love R")

        ScriptedURL.failImmediately = false
        let replay = Task { await self.store.refresh() }
        let write = try await nextJob()
        write.finish(.success((200, Data(#"{"ok":true}"#.utf8))))
        let read = try await nextJob()
        let synced = """
        {"doses":[{"id":"saved","compound":"semaglutide","dose_mg":1,"site":"Love L",
                   "taken_at":"\(ISO8601DateFormatter().string(from: now))"}]}
        """
        read.finish(.success((200, Data(synced.utf8))))
        await replay.value
        let final = try XCTUnwrap(store.medicationDashboard)
        XCTAssertEqual(Analytics.dosesToday(final, now: now).compactMap(\.id), ["saved"])
        XCTAssertEqual(store.pendingCount, 0)
    }

    /// Simulate restarting with a queued entry, then an accepted replay followed by a failed
    /// refresh. Neither an unchanged response nor another restart should reopen the slot.
    func testAcceptedReplayWaitsForMatchingDashboardAcrossRestarts() async throws {
        let now = LogTime.noon("2026-12-14")
        let timestamp = ISO8601DateFormatter().string(from: now)
        let plan = Data(#"{"dose_plan":[{"compound":"semaglutide","planned_on":"2026-12-14","dose_mg":1}]}"#.utf8)
        let initial = Task { await self.store.refresh() }
        let first = try await nextJob()
        first.finish(.success((200, plan)))
        await initial.value

        ScriptedURL.failImmediately = true
        _ = try await store.recordDose(["compound": "semaglutide", "dose_mg": "1"], now: now)
        store.reloadPendingCount()
        XCTAssertEqual(store.pendingCount, 1)
        XCTAssertFalse(store.awaitingMedicationRefresh)
        XCTAssertTrue(Analytics.openPlan(try XCTUnwrap(store.medicationDashboard)).isEmpty)
        let originalQueue = readPendingItems()

        ScriptedURL.failImmediately = false
        let replay = Task { await self.store.refresh() }
        let sent = try await nextJob()
        XCTAssertEqual(sent.url.lastPathComponent, "log-write")
        sent.finish(.success((200, Data(#"{"ok":true,"id":"new"}"#.utf8))))
        let read = try await nextJob()
        XCTAssertEqual(read.url.lastPathComponent, "log-dashboard")
        read.finish(.success((503, Data("{}".utf8))))
        await replay.value
        XCTAssertTrue(store.refreshFailed)
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(pendingFileCount(), 0)
        XCTAssertTrue(store.awaitingMedicationRefresh)

        // Simulate a crash after the receipt was persisted but before pending-v2 was replaced.
        let root = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        let pending = root.appendingPathComponent("log", isDirectory: true).appendingPathComponent("pending-v2.json")
        try JSONSerialization.data(withJSONObject: originalQueue).write(to: pending)
        store.signedOutByServer()
        XCTAssertFalse(store.awaitingMedicationRefresh)
        store.isLocked = false
        store.reloadPendingCount()
        XCTAssertTrue(store.awaitingMedicationRefresh)
        for status in [200, 304] {
            let refresh = Task { await self.store.refresh() }
            let response = try await nextJob()
            XCTAssertEqual(response.url.lastPathComponent, "log-dashboard", "Do not resend an accepted entry")
            response.finish(.success((status, status == 200 ? plan : Data())))
            await refresh.value
            store.reloadPendingCount()
            let shown = try XCTUnwrap(store.medicationDashboard)
            XCTAssertTrue(store.awaitingMedicationRefresh)
            XCTAssertEqual(store.pendingCount, 0)
            XCTAssertTrue(Analytics.openPlan(shown).isEmpty)
            XCTAssertEqual(Analytics.dosesToday(shown, now: now).count, 1)
        }

        let final = Task { await self.store.refresh() }
        let matched = try await nextJob()
        let synced = """
        {"doses":[{"id":"new","compound":"semaglutide","dose_mg":1,"taken_at":"\(timestamp)"}]}
        """
        matched.finish(.success((200, Data(synced.utf8))))
        await final.value
        store.reloadPendingCount()
        XCTAssertFalse(store.awaitingMedicationRefresh)
        XCTAssertEqual(try XCTUnwrap(store.medicationDashboard).doses.count, 1)
    }

    func testAcceptedOnlineWriteSurvivesUnchangedDashboard() async throws {
        let now = LogTime.noon("2026-12-14")
        let save = Task {
            try await self.store.recordDose(["compound": "semaglutide", "dose_mg": "1"], now: now)
        }
        let sent = try await nextJob()
        sent.finish(.success((200, Data(#"{"ok":true,"id":"new"}"#.utf8))))
        _ = try await save.value
        let refresh = try await nextJob()
        refresh.finish(.success((200, dashboard("2026-12-14T18:00:00Z"))))
        let finished = await waitUntil { !self.store.isRefreshing }
        XCTAssertTrue(finished)
        store.reloadPendingCount()
        XCTAssertTrue(store.awaitingMedicationRefresh)
        let shown = try XCTUnwrap(store.medicationDashboard)
        XCTAssertEqual(Analytics.dosesToday(shown, now: now).count, 1)
        store.lock()
        store.reloadPendingCount()
        XCTAssertFalse(store.awaitingMedicationRefresh)
    }

    func testDoseReplayKeepsTheOriginalRequestIDAndTime() async throws {
        let write = Task { try await store.write("dose_log", ["compound": "retatrutide", "dose_mg": 3]) }
        let original = try await nextJob()
        let originalPayload = try requestPayload(original)
        original.finish(.failure(URLError(.networkConnectionLost)))
        let outcome = try await write.value
        XCTAssertEqual(outcome["queued"] as? Bool, true)

        let refresh = Task { await store.refresh() }
        let replay = try await nextJob()
        let replayPayload = try requestPayload(replay)
        replay.finish(.success((200, Data("{\"ok\":true}".utf8))))
        let dash = try await nextJob()
        dash.finish(.success((200, dashboard("2026-11-28T04:00:00Z"))))
        await refresh.value

        let originalID = try XCTUnwrap(originalPayload["request_id"] as? String)
        let originalTime = try XCTUnwrap(originalPayload["taken_at"] as? String)
        XCTAssertEqual(replayPayload["request_id"] as? String, originalID)
        XCTAssertEqual(replayPayload["taken_at"] as? String, originalTime)
        XCTAssertEqual(store.pendingCount, 0)
    }

    /// A timeout can hide a save the server already stored. Every queued action carries one
    /// request_id from the first try through the replay, so the server can drop the repeat.
    func testEveryQueuedActionReplaysWithTheOriginalRequestID() async throws {
        let actions: [(String, [String: Any])] = [
            ("food_thought", ["text": "Wanted chips"]),
            ("meal_log", ["items": [["item": "Eggs", "calories": 140]]]),
            ("measurement", ["metric": "waist", "value": "38.5", "unit": "in"]),
        ]
        var originals: [String] = []
        for (action, payload) in actions {
            let write = Task { try await store.write(action, payload) }
            let first = try await nextJob()
            let sent = try requestPayload(first)
            first.finish(.failure(URLError(.timedOut)))
            let result = try await write.value
            XCTAssertEqual(result["queued"] as? Bool, true, action)
            originals.append(try XCTUnwrap(sent["request_id"] as? String, action))
        }
        XCTAssertEqual(Set(originals).count, actions.count)
        XCTAssertTrue(originals.allSatisfy { UUID(uuidString: $0) != nil })

        let refresh = Task { await store.refresh() }
        var replayed: [String] = []
        for _ in actions {
            let replay = try await nextJob()
            replayed.append(try XCTUnwrap(requestPayload(replay)["request_id"] as? String))
            replay.finish(.success((200, Data(#"{"ok":true}"#.utf8))))
        }
        let dash = try await nextJob()
        dash.finish(.success((200, dashboard("2026-11-28T04:00:00Z"))))
        await refresh.value

        XCTAssertEqual(replayed, originals)
        XCTAssertEqual(store.pendingCount, 0)
    }

    func testEditsThatNeverQueueSendNoRequestID() async throws {
        let write = Task { try await store.write("weight_update", ["id": "w1", "weight_lb": "238"]) }
        let job = try await nextJob()
        XCTAssertNil(try requestPayload(job)["request_id"])
        job.finish(.success((200, Data(#"{"ok":true}"#.utf8))))
        _ = try await write.value
        // A saved edit refreshes in the background; answer it so it doesn't spill into later tests.
        if let dash = await ScriptedURL.next(timeout: 1) {
            dash.finish(.success((200, dashboard("2026-11-28T04:00:00Z"))))
        }
    }

    func testDelayedFailureAfterSignInChangesDoesNotQueue() async throws {
        let write = Task { try await store.write("weigh_in", ["weight_lb": 238]) }
        let previousAccountRequest = try await nextJob()

        // Beginning a new sign-in invalidates work from the previous session immediately.
        let unlock = Task { await store.unlock("another-test-account") }
        let verify = try await nextJob()
        verify.finish(.success((401, Data())))
        let unlocked = await unlock.value
        XCTAssertFalse(unlocked)

        previousAccountRequest.finish(.failure(URLError(.networkConnectionLost)))
        do {
            _ = try await write.value
            XCTFail("The unfinished write was queued after a sign-in change.")
        } catch let error as LogError {
            guard case .server = error else { throw error }
        }
        XCTAssertEqual(pendingFileCount(), 0)
    }

    func testOnlyCurrentAccountQueueIsReplayed() async throws {
        let root = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        let dir = root.appendingPathComponent("log", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let foreign: [String: Any] = ["id": "other", "owner": "another-account", "action": "weigh_in", "payload": ["weight_lb": 260]]
        try JSONSerialization.data(withJSONObject: [foreign]).write(to: dir.appendingPathComponent("pending-v2.json"))
        let unscoped: [String: Any] = ["action": "weigh_in", "payload": ["weight_lb": 250]]
        try JSONSerialization.data(withJSONObject: [unscoped]).write(to: dir.appendingPathComponent("pending.json"))
        store.reloadPendingCount()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(store.unassignedPendingCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("pending.json").path))

        ScriptedURL.failImmediately = true
        _ = try await store.write("weigh_in", ["weight_lb": 240])
        XCTAssertEqual(store.pendingCount, 1)
        ScriptedURL.failImmediately = false
        let refresh = Task { await store.refresh() }

        let req = try await nextJob()
        XCTAssertEqual(req.url.lastPathComponent, "log-write")
        let payload = try requestPayload(req)
        req.finish(.success((200, Data("{\"ok\":true}".utf8))))
        let dash = try await nextJob()
        XCTAssertEqual(dash.url.lastPathComponent, "log-dashboard")
        dash.finish(.success((200, dashboard("2026-11-28T04:00:00Z"))))
        await refresh.value
        XCTAssertEqual(payload["weight_lb"] as? Int, 240)
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(readPendingItems().first?["owner"] as? String, "another-account")
    }

    func testManualSignOutOnlyClearsTheActiveOwner() throws {
        let root = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        let dir = root.appendingPathComponent("log", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let foreign: [String: Any] = ["id": "other", "owner": "another-account", "action": "weigh_in", "payload": ["weight_lb": 260]]
        let mine: [String: Any] = ["id": "mine", "owner": "passcode-owner", "action": "weigh_in", "payload": ["weight_lb": 240]]
        let legacy: [String: Any] = ["action": "weigh_in", "payload": ["weight_lb": 250]]
        func put(_ rows: [[String: Any]], _ file: String) throws {
            try JSONSerialization.data(withJSONObject: rows).write(to: dir.appendingPathComponent(file))
        }
        func rows(_ file: String) throws -> [[String: Any]] {
            let data = try Data(contentsOf: dir.appendingPathComponent(file))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        }
        try put([foreign], "pending-v2.json")
        try put([foreign, mine], "pending-rejected.json")
        try put([foreign, mine], "confirmed-doses.json")
        try put([legacy], "pending.json")
        store.reloadPendingCount()
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(store.rejectedSaves.count, 1)
        store.lock()
        XCTAssertTrue(store.rejectedSaves.isEmpty)
        for file in ["pending-v2.json", "pending-rejected.json", "confirmed-doses.json"] {
            XCTAssertEqual(try rows(file).compactMap { $0["owner"] as? String }, ["another-account"])
        }
        XCTAssertEqual(try rows("pending-unassigned.json").count, 1)
    }

    private func requestPayload(_ job: ScriptedURL.Job) throws -> [String: Any] {
        let body = try XCTUnwrap(job.body)
        let json = try JSONSerialization.jsonObject(with: body)
        return try XCTUnwrap((json as? [String: Any])?["payload"] as? [String: Any])
    }

    /// Transient 500/401 errors stop flushing without dropping queued items; a permanent 400 takes
    /// only the bad item off the queue and lists it as turned down.
    func testFlushQueueKeepsTransientErrorsAndReportsPermanentErrors() async throws {
        ScriptedURL.failImmediately = true
        _ = try await store.write("weigh_in", ["weight_lb": "240.0"])
        _ = try await store.write("food_thought", ["strength": 2])
        XCTAssertEqual(store.pendingCount, 2)

        ScriptedURL.failImmediately = false

        // 500 server error must keep both queued items.
        let r500 = Task { await self.store.refresh() }
        let req1 = try await nextJob()
        XCTAssertEqual(req1.url.lastPathComponent, "log-write")
        req1.finish(.success((500, Data("{\"error\":\"query_failed\"}".utf8))))
        let dash1 = try await nextJob()
        XCTAssertEqual(dash1.url.lastPathComponent, "log-dashboard")
        dash1.finish(.success((200, dashboard("2026-11-28T04:00:00Z"))))
        await r500.value
        XCTAssertEqual(store.pendingCount, 2)
        XCTAssertEqual(pendingFileCount(), 2)

        // 401 unauthorized must keep both queued items.
        let r401 = Task { await self.store.refresh() }
        let req2 = try await nextJob()
        XCTAssertEqual(req2.url.lastPathComponent, "log-write")
        req2.finish(.success((401, Data("{\"error\":\"unauthorized\"}".utf8))))
        let dash2 = try await nextJob()
        XCTAssertEqual(dash2.url.lastPathComponent, "log-dashboard")
        dash2.finish(.success((200, dashboard("2026-11-28T05:00:00Z"))))
        await r401.value
        XCTAssertEqual(store.pendingCount, 2)
        XCTAssertEqual(pendingFileCount(), 2)

        // 400 validation error takes only the rejected item off the queue and flushes the second.
        XCTAssertTrue(store.rejectedSaves.isEmpty)
        let r400 = Task { await self.store.refresh() }
        let req3 = try await nextJob()
        XCTAssertEqual(req3.url.lastPathComponent, "log-write")
        req3.finish(.success((400, Data("{\"ok\":false,\"error\":\"out_of_range\"}".utf8))))
        let req4 = try await nextJob()
        XCTAssertEqual(req4.url.lastPathComponent, "log-write")
        req4.finish(.success((200, Data("{\"ok\":true}".utf8))))
        let dash3 = try await nextJob()
        XCTAssertEqual(dash3.url.lastPathComponent, "log-dashboard")
        dash3.finish(.success((200, dashboard("2026-11-28T06:00:00Z"))))
        await r400.value
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(pendingFileCount(), 0)

        // The turned-down weigh-in is listed (and survives a restart) until dismissed.
        XCTAssertEqual(store.rejectedSaves.map(\.action), ["weigh_in"])
        XCTAssertEqual(store.rejectedSaves.first?.reason, "out_of_range")
        XCTAssertNotNil(store.rejectedSaves.first?.loggedAt)
        store.reloadPendingCount()
        XCTAssertEqual(store.rejectedSaves.count, 1)
        store.dismissRejectedSaves()
        XCTAssertTrue(store.rejectedSaves.isEmpty)
        store.reloadPendingCount()
        XCTAssertTrue(store.rejectedSaves.isEmpty)
    }

    /// When the log stops accepting the sign-in, unsent logs stay on the phone (tagged with their
    /// account) and send once that account is back. Signing out on purpose still deletes them.
    func testServerSignOutKeepsUnsentLogsUntilTheSameAccountReturns() async throws {
        ScriptedURL.failImmediately = true
        _ = try await store.write("weigh_in", ["weight_lb": 240])
        XCTAssertEqual(store.pendingCount, 1)
        ScriptedURL.failImmediately = false

        let rejected = Task { await self.store.refresh() }
        let flush = try await nextJob()
        XCTAssertEqual(flush.url.lastPathComponent, "log-write")
        flush.finish(.success((401, Data())))
        let dash = try await nextJob()
        XCTAssertEqual(dash.url.lastPathComponent, "log-dashboard")
        dash.finish(.success((401, Data())))
        await rejected.value
        XCTAssertTrue(store.isLocked)
        XCTAssertEqual(store.pendingCount, 0, "nothing shows while signed out")
        XCTAssertEqual(pendingFileCount(), 1, "a forced sign-out deleted an unsent log")

        // The same passcode again: the weigh-in sends.
        store.isLocked = false
        store.reloadPendingCount()
        XCTAssertEqual(store.pendingCount, 1)
        let replay = Task { await self.store.refresh() }
        let write = try await nextJob()
        XCTAssertEqual(write.url.lastPathComponent, "log-write")
        XCTAssertEqual(try requestPayload(write)["weight_lb"] as? Int, 240)
        write.finish(.success((200, Data("{\"ok\":true}".utf8))))
        let after = try await nextJob()
        after.finish(.success((200, dashboard("2026-11-28T07:00:00Z"))))
        await replay.value
        XCTAssertEqual(store.pendingCount, 0)
        XCTAssertEqual(pendingFileCount(), 0)

        // Signing out on purpose (after the warning) deletes what's left.
        ScriptedURL.failImmediately = true
        _ = try await store.write("food_thought", ["strength": 2])
        XCTAssertEqual(pendingFileCount(), 1)
        store.lock()
        XCTAssertEqual(pendingFileCount(), 0)
        XCTAssertEqual(store.pendingCount, 0)
    }

    /// A save queued while the flush is waiting on the server must not be overwritten when the
    /// flush finishes (the flush used to write back its stale copy of the queue).
    func testSaveDuringFlushIsNotClobbered() async throws {
        ScriptedURL.failImmediately = true
        _ = try await store.write("weigh_in", ["weight_lb": "240.0"])
        XCTAssertEqual(pendingFileCount(), 1)

        ScriptedURL.failImmediately = false
        let r = Task { await self.store.refresh() }
        let first = try await nextJob()
        XCTAssertEqual(first.url.lastPathComponent, "log-write")

        ScriptedURL.failImmediately = true
        _ = try await store.write("food_thought", ["strength": 2])
        XCTAssertEqual(pendingFileCount(), 2)

        first.finish(.success((200, Data("{\"ok\":true}".utf8))))
        await r.value
        XCTAssertEqual(pendingFileCount(), 1, "the save made during the flush was lost")
    }

    /// `XCTUnwrap` takes an autoclosure, which cannot await.
    private func nextJob(timeout: TimeInterval = 3) async throws -> ScriptedURL.Job {
        let job = await ScriptedURL.next(timeout: timeout)
        return try XCTUnwrap(job)
    }

    private func dashboard(_ asOf: String) -> Data {
        Data("{\"as_of\":\"\(asOf)\"}".utf8)
    }

    private func waitUntil(_ predicate: () -> Bool, seconds: Double = 2) async -> Bool {
        let steps = Int(seconds / 0.02)
        for _ in 0..<max(steps, 1) {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return predicate()
    }

    private func readPendingItems() -> [[String: Any]] {
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return [] }
        let url = root.appendingPathComponent("log", isDirectory: true).appendingPathComponent("pending-v2.json")
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list
    }

    private func pendingFileCount() -> Int {
        readPendingItems().count
    }

    private func clearLogFiles() {
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        try? FileManager.default.removeItem(at: root.appendingPathComponent("log", isDirectory: true))
    }
}

/// Holds the Apple Health sync inside `refresh` until the test releases it.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var releaseCont: CheckedContinuation<Void, Never>?
    private var startedCont: CheckedContinuation<Void, Never>?
    private var started = false

    func wait() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.lock.lock()
            self.releaseCont = cont
            self.started = true
            let entered = self.startedCont
            self.startedCont = nil
            self.lock.unlock()
            entered?.resume()
        }
    }

    func started() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.lock.lock()
            if self.started {
                self.lock.unlock()
                cont.resume()
            } else {
                self.startedCont = cont
                self.lock.unlock()
            }
        }
    }

    func release() {
        self.lock.lock()
        let cont = self.releaseCont
        self.releaseCont = nil
        self.lock.unlock()
        cont?.resume()
    }
}

/// One scripted response for a `LogAPI` request, or an immediate failure.
private final class ScriptedURL: URLProtocol, @unchecked Sendable {
    struct Job {
        let url: URL
        let headers: [String: String]
        let body: Data?
        let finishWithHeaders: (Result<(Int, Data, [String: String]), Error>) -> Void
        var finish: (Result<(Int, Data), Error>) -> Void {
            { result in
                switch result {
                case .success(let (s, d)): finishWithHeaders(.success((s, d, [:])))
                case .failure(let e): finishWithHeaders(.failure(e))
                }
            }
        }
    }

    private final class Waiter {
        let deliver: (Job) -> Void
        init(_ deliver: @escaping (Job) -> Void) { self.deliver = deliver }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false
        func take() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if taken { return false }
            taken = true
            return true
        }
    }

    private static let lock = NSLock()
    static var failImmediately = false
    private static var pending: [Job] = []
    private static var waiters: [Waiter] = []

    static func reset() {
        lock.lock()
        failImmediately = false
        let jobs = pending
        pending = []
        waiters = []
        lock.unlock()
        for job in jobs { job.finish(.failure(URLError(.cancelled))) }
    }

    static func next(timeout: TimeInterval) async -> Job? {
        let once = Once()
        return await withCheckedContinuation { (cont: CheckedContinuation<Job?, Never>) in
            let waiter = Waiter { job in
                guard once.take() else { return }
                cont.resume(returning: job)
            }
            lock.lock()
            if pending.isEmpty {
                waiters.append(waiter)
                lock.unlock()
            } else {
                let job = pending.removeFirst()
                lock.unlock()
                if once.take() { cont.resume(returning: job) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                lock.withLock { waiters.removeAll { $0 === waiter } }
                if once.take() { cont.resume(returning: nil) }
            }
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let client = self.client
        let url = request.url ?? URL(string: "https://example.invalid")!
        Self.lock.lock()
        let fail = Self.failImmediately
        Self.lock.unlock()
        if fail {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let reqHeaders = request.allHTTPHeaderFields ?? [:]
        let job = Job(url: url, headers: reqHeaders, body: readBody()) { result in
            DispatchQueue.global(qos: .userInitiated).async {
                switch result {
                case .failure(let error):
                    client?.urlProtocol(self, didFailWithError: error)
                case .success(let (status, data, extraHeaders)):
                    var allHeaders = ["Content-Type": "application/json"]
                    for (k, v) in extraHeaders { allHeaders[k] = v }
                    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: allHeaders)!
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                }
            }
        }
        Self.lock.lock()
        if Self.waiters.isEmpty {
            Self.pending.append(job)
            Self.lock.unlock()
        } else {
            let waiter = Self.waiters.removeFirst()
            Self.lock.unlock()
            waiter.deliver(job)
        }
    }

    private func readBody() -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count == 0 { return data }
            if count < 0 { return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    override func stopLoading() {}
}
