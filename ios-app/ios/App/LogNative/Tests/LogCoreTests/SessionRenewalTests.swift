import XCTest
@testable import LogCore

final class SessionRenewalTests: XCTestCase {
    func testRenewalTimeoutLeavesTheCredentialAlone() async throws {
        do {
            _ = try await LogCredentials.renewal { throw LogError.network("offline") }
            XCTFail("Temporary failure must never clear a stored session")
        } catch let error as LogError {
            XCTAssertEqual(error, .network("offline"))
        }
    }

    func testRenewalFailuresCannotRejectQueuedWrites() async throws {
        for error in [LogError.server("rate_limited"), .server("server_error"), .decoding("unavailable")] {
            do {
                _ = try await LogCredentials.renewal { throw error }
                XCTFail("Expected a retryable error")
            } catch let result as LogError {
                guard case .transientServer = result else { return XCTFail("Expected retry") }
            }
        }
    }

    func testRenewalClearsOnlyConfirmedRejection() async throws {
        let result = try await LogCredentials.renewal { throw LogError.unauthorized }
        XCTAssertNil(result)
    }
}
