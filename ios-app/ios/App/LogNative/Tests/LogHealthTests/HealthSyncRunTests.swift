#if os(iOS)
import XCTest
@testable import LogHealth

final class HealthSyncRunTests: XCTestCase {
    @MainActor
    func testAnExistingSyncRecordMigratesTheDeviceAccessSetup() throws {
        let suite = "HealthSyncRunTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let record = HealthSyncRecord(at: Date(), result: HealthSyncResult())
        defaults.set(try JSONEncoder().encode(record), forKey: HealthSyncStatus.lastKey)

        let status = HealthSyncStatus(defaults: defaults)
        XCTAssertEqual(status.last, record)
        XCTAssertFalse(status.needsHealthAccessRequest)

        defaults.removeObject(forKey: HealthSyncStatus.lastKey)
        XCTAssertFalse(HealthSyncStatus(defaults: defaults).needsHealthAccessRequest)
    }

    @MainActor
    func testNewInstallationSavesCompletedAccessSetup() throws {
        let suite = "HealthSyncRunTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let status = HealthSyncStatus(defaults: defaults)
        XCTAssertTrue(status.needsHealthAccessRequest)
        status.healthAccessRequestCompleted()
        XCTAssertFalse(HealthSyncStatus(defaults: defaults).needsHealthAccessRequest)
    }

    @MainActor
    func testDeadlineDuringAccessSetupShowsAPermissionMessage() async throws {
        let suite = "HealthSyncRunTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let status = HealthSyncStatus(defaults: defaults)
        let result = await status.runSync(.manual, days: 7, timeout: .milliseconds(75)) { _, progress in
            await progress(.authorizing)
            try? await Task.sleep(for: .seconds(10))
            return (HealthSyncResult(), nil)
        }
        XCTAssertEqual(result.error, HealthSyncError.authorizationTimedOut.text)
        XCTAssertTrue(status.needsHealthAccessRequest)
        XCTAssertFalse(status.isSyncing)
    }

    @MainActor
    func testDeadlineReleasesPanelWhileSharedWorkStillWaits() async throws {
        let suite = "HealthSyncRunTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let status = HealthSyncStatus(defaults: defaults)
        let (releases, release) = AsyncStream<Void>.makeStream()
        // A shared sign-in refresh can continue after this sync is cancelled.
        let shared = Task { for await _ in releases {} }
        defer { release.finish() }
        let workerExited = expectation(description: "Worker automatically cancelled after deadline")

        let run = await status.runSync(.manual, days: 30, timeout: .milliseconds(75)) { _, progress in
            await progress(.saving(1, 3))
            await shared.value
            XCTAssertTrue(Task.isCancelled)
            await progress(.meals(1, 3))
            workerExited.fulfill()
            return (HealthSyncResult(), nil)
        }
        XCTAssertEqual(run.error, HealthSyncError.syncDeadline.text)
        XCTAssertFalse(status.isSyncing)
        XCTAssertTrue(status.isError)
        XCTAssertNil(status.last)
        release.finish()
        await fulfillment(of: [workerExited], timeout: 2)
        XCTAssertEqual(status.statusLine, HealthSyncError.syncDeadline.text)
    }

    @MainActor
    func testStopPreservesLastGoodSyncAndAllowsAnImmediateRetry() async throws {
        let suite = "HealthSyncRunTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let status = HealthSyncStatus(defaults: defaults)
        let initialDate = Date(timeIntervalSinceNow: -3_600)
        let first = HealthSyncRecord(at: initialDate, result: HealthSyncResult())
        status.endSync(.catchUp, HealthSyncResult(), record: first)

        let (releases, release) = AsyncStream<Void>.makeStream()
        let shared = Task { for await _ in releases {} }
        defer { release.finish() }
        let started = expectation(description: "Worker published its phase")
        let exited = expectation(description: "Stopped worker finished")
        let work = Task {
            await status.runSync(.catchUp, days: 2, timeout: .seconds(30)) { days, progress in
                XCTAssertEqual(days, 2)
                await progress(.reading(1, 1))
                started.fulfill()
                await shared.value
                XCTAssertTrue(Task.isCancelled)
                await progress(.meals(1, 1))
                exited.fulfill()
                return (HealthSyncResult(), HealthSyncRecord(at: initialDate, result: HealthSyncResult()))
            }
        }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(status.isSyncing)
        XCTAssertEqual(status.statusLine, "Reading Apple Health (1/1)…")
        XCTAssertNil(status.beginBackfill(restart: true))
        status.stopSync()
        let stopped = await work.value
        XCTAssertEqual(stopped.error, HealthSyncError.stopped.text)
        XCTAssertFalse(status.isError)
        XCTAssertFalse(status.isSyncing)
        XCTAssertEqual(status.last, first)

        let retried = HealthSyncRecord(at: Date(), result: HealthSyncResult())
        let result = await status.runSync(.manual, days: 7, timeout: .seconds(2)) { days, _ in
            XCTAssertEqual(days, 7)
            return (HealthSyncResult(), retried)
        }
        XCTAssertNil(result.error)
        release.finish()
        await fulfillment(of: [exited], timeout: 2)
        XCTAssertEqual(status.last, retried)
        XCTAssertEqual(status.statusLine, "Synced. Nothing new in Apple Health.")
    }
}
#endif
