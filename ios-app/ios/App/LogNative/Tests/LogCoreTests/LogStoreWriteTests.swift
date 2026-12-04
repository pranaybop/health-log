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
        store.healthSync = nil
        store.isRefreshing = false
        store.refreshAgain = false
        store.lastETag = nil
        store.credentialOverride = .passcode("test")
        store.isLocked = false
    }

    override func tearDown() async throws {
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

    /// Sign-out drops the previous account's office card, journey dates, and Health cursors.
    func testLockResetsAccountState() throws {
        let tirz = LogTime.tirzStart
        let sw = LogTime.switchStart
        let journey = LogTime.journeyName
        let switchName = LogTime.switchName
        let zone = LogTime.zone
        let locked = store.isLocked
        let previousWipe = LogStore.clearHealthCursors
        defer {
            LogTime.tirzStart = tirz
            LogTime.switchStart = sw
            LogTime.journeyName = journey
            LogTime.switchName = switchName
            LogTime.use(zone: zone)
            store.isLocked = locked
            LogStore.clearHealthCursors = previousWipe
            UserDefaults.standard.removeObject(forKey: LogStore.healthSyncKey)
            UserDefaults.standard.removeObject(forKey: LogStore.healthBackfillKey)
        }
        LogTime.use(zone: TimeZone(identifier: "Europe/London")!)
        LogTime.tirzStart = Date(timeIntervalSince1970: 10)
        LogTime.switchStart = Date(timeIntervalSince1970: 20)
        LogTime.journeyName = "Previous"
        LogTime.switchName = "Other"
        store.office = try OfficeReport.decode(Data(#"{"visits":[]}"#.utf8))
        UserDefaults.standard.set(Data([1]), forKey: LogStore.healthSyncKey)
        UserDefaults.standard.set(Data([2]), forKey: LogStore.healthBackfillKey)
        var wiped = false
        LogStore.clearHealthCursors = { wiped = true }
        store.isLocked = false
        store.lock()
        XCTAssertNil(store.office)
        XCTAssertTrue(store.isLocked)
        XCTAssertTrue(wiped)
        XCTAssertEqual(LogTime.zone.identifier, "America/Chicago")
        XCTAssertEqual(LogTime.tirzStart, LogTime.parse("2026-11-02T12:00:00-06:00"))
        XCTAssertEqual(LogTime.switchStart, LogTime.parse("2026-12-06T12:00:00-06:00"))
        XCTAssertEqual(LogTime.journeyName, "Tirzepatide")
        XCTAssertEqual(LogTime.switchName, "Retatrutide")
        XCTAssertNil(UserDefaults.standard.data(forKey: LogStore.healthSyncKey))
        XCTAssertNil(UserDefaults.standard.data(forKey: LogStore.healthBackfillKey))
    }

    /// Every account gets dates from its own payload. An empty one does not keep the previous dates.
    func testApplyPlanReplacesPreviousAccount() throws {
        let tirz = LogTime.tirzStart
        let sw = LogTime.switchStart
        let journey = LogTime.journeyName
        let switchName = LogTime.switchName
        let zone = LogTime.zone
        defer {
            LogTime.tirzStart = tirz
            LogTime.switchStart = sw
            LogTime.journeyName = journey
            LogTime.switchName = switchName
            LogTime.use(zone: zone)
        }
        LogTime.tirzStart = Date(timeIntervalSince1970: 10)
        LogTime.switchStart = Date(timeIntervalSince1970: 20)
        LogTime.journeyName = "Previous"
        LogTime.switchName = "Other"

        let empty = try Dashboard.decode(Data(#"{"account":{"kind":"user"}}"#.utf8))
        LogStore.applyPlan(empty)
        XCTAssertEqual(LogTime.tirzStart, LogTime.parse("2026-11-02T12:00:00-06:00"))
        XCTAssertNil(LogTime.switchStart)
        XCTAssertEqual(LogTime.journeyName, "Tirzepatide")

        let owner = try Dashboard.decode(Data(
            #"{"account":{"kind":"owner"},"doses":[{"taken_at":"2026-03-08T15:00:00Z","compound":"semaglutide","dose_mg":0.25}]}"#.utf8))
        LogStore.applyPlan(owner)
        XCTAssertEqual(LogTime.tirzStart, LogTime.parse("2026-03-08T15:00:00Z"))
        XCTAssertEqual(LogTime.journeyName, "Semaglutide")
        XCTAssertNil(LogTime.switchStart)

        let planned = try Dashboard.decode(Data(
            #"{"account":{"kind":"owner"},"profile":{"settings":{"journey_start":"2024-01-02","switch_on":"2024-06-01","switch_compound":"retatrutide"}}}"#.utf8))
        LogStore.applyPlan(planned)
        XCTAssertEqual(LogTime.tirzStart, LogTime.noon("2024-01-02"))
        XCTAssertEqual(LogTime.switchStart, LogTime.noon("2024-06-01"))
        XCTAssertEqual(LogTime.switchName, "Retatrutide")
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

    /// A save while launch is still in the Apple Health sync has to show up on that refresh.
    func testSaveDuringHealthSyncRefreshShowsUp() async throws {
        let gate = Gate()
        store.healthSync = { _ in await gate.wait() }
        let refreshTask = Task { await self.store.refresh(syncHealth: true) }
        defer { gate.release() }
        guard await waitUntil({ self.store.isRefreshing }) else {
            XCTFail("refresh did not start")
            return
        }
        await gate.started()

        let writeTask = Task { try await self.store.write("measurement", ["kind": "waist", "value": 32]) }
        let writeReq = try await nextJob()
        XCTAssertEqual(writeReq.url.lastPathComponent, "log-write")
        writeReq.finish(.success((200, Data("{\"ok\":true}".utf8))))
        let saved = try await writeTask.value
        XCTAssertEqual(saved["ok"] as? Bool, true)
        // The save's refresh is its own task. It has to run while this one is still in the sync,
        // which is the moment the old code threw that refresh away.
        let deadline = Date().addingTimeInterval(2)
        while !store.refreshAgain && Date() < deadline { await Task.yield() }
        XCTAssertTrue(store.refreshAgain)
        XCTAssertTrue(store.isRefreshing)

        gate.release()
        let first = try await nextJob()
        XCTAssertEqual(first.url.lastPathComponent, "log-dashboard")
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

        let r2 = Task { await self.store.refresh() }
        let job2 = try await nextJob()
        XCTAssertEqual(job2.url.lastPathComponent, "log-dashboard")
        XCTAssertEqual(job2.headers["If-None-Match"], "W/\"abc123\"")
        job2.finishWithHeaders(.success((304, Data(), ["ETag": "W/\"abc123\""])))
        await r2.value
        XCTAssertEqual(store.dashboard?.asOf, "2026-11-28T10:00:00Z")
        XCTAssertFalse(store.refreshFailed)
        XCTAssertFalse(store.fromCache)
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

        // Startup restore reads pending.json so pendingCount is accurate before any refresh runs.
        store.reloadPendingCount()
        XCTAssertEqual(store.pendingCount, 2)
    }

    /// Transient 500/401 errors stop flushing without dropping queued items; permanent 400 drops only the bad item.
    func testFlushQueueKeepsTransientErrorsAndDropsPermanentErrors() async throws {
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

        // 400 validation error drops only the rejected item and flushes the second.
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
        let url = root.appendingPathComponent("log", isDirectory: true).appendingPathComponent("pending.json")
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
                lock.lock()
                waiters.removeAll { $0 === waiter }
                lock.unlock()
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
        let job = Job(url: url, headers: reqHeaders) { result in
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

    override func stopLoading() {}
}
