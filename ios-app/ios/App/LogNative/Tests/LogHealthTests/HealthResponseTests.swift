#if os(iOS)
import XCTest
@testable import LogHealth

final class HealthResponseTests: XCTestCase {
    @MainActor
    func testMissingResponseEndsSyncAndAllowsRetry() async throws {
        let suite = "HealthResponseTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let status = HealthSyncStatus(defaults: defaults)
        let now = Date()
        let stopped = expectation(description: "Stalled request is stopped")
        var lateReply: AsyncThrowingStream<Int, Error>.Continuation?

        XCTAssertEqual(status.beginSync(.manual, days: 30, now: now), 30)
        do {
            let _: Int = try await awaitHealthResponse(timeout: .milliseconds(10)) { reply in
                lateReply = reply
                reply.onTermination = { _ in stopped.fulfill() }
            }
            XCTFail("Expected the request to time out")
        } catch {
            XCTAssertEqual(error as? HealthSyncError, .timedOut)
            var result = HealthSyncResult()
            result.error = HealthText.error(error)
            status.endSync(.manual, result, record: nil)
        }
        await fulfillment(of: [stopped], timeout: 1)
        XCTAssertFalse(status.isSyncing)
        XCTAssertTrue(status.isError)
        XCTAssertNil(status.last)
        XCTAssertEqual(status.beginSync(.manual, days: 30, now: now), 30)

        // A late callback from the first request cannot be mistaken for the retry's result.
        lateReply?.yield(99)
        let value: Int = try await awaitHealthResponse { reply in
            reply.yield(2)
            reply.finish()
        }
        XCTAssertEqual(value, 2)
    }

    func testParentCancellationStopsRequestBeforeDeadline() async {
        let started = expectation(description: "Request started")
        let stopped = expectation(description: "Cancelled request is stopped")
        let work = Task {
            let _: Int = try await awaitHealthResponse {
                $0.onTermination = { _ in stopped.fulfill() }
                started.fulfill()
            }
        }
        await fulfillment(of: [started], timeout: 1)
        work.cancel()
        await fulfillment(of: [stopped], timeout: 1)
        do {
            try await work.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
#endif
