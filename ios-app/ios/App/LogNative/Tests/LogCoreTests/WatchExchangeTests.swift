import XCTest
@testable import LogCore

final class WatchExchangeTests: XCTestCase {
    private let now = LogTime.noon("2026-12-13")

    private func entry(_ lease: UUID, at timestamp: Date? = nil, amount: Double = 12,
                       kind: WatchSample.Kind = .water) -> WatchSample {
        WatchSample(lease: lease, timestamp: timestamp ?? now, kind: kind, amount: amount)
    }

    func testWatchSharingRequiresExplicitOptInForThisAccount() throws {
        let name = "watch-tests." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        XCTAssertFalse(WatchSharing.allowed(scope: "first", defaults: prefs))
        prefs.set("first", forKey: WatchSharing.key)
        XCTAssertTrue(WatchSharing.allowed(scope: "first", defaults: prefs))
        XCTAssertFalse(WatchSharing.allowed(scope: "second", defaults: prefs))
        XCTAssertFalse(WatchSharing.allowed(scope: nil, defaults: prefs))
        prefs.set("demo", forKey: WatchSharing.key)
        XCTAssertFalse(WatchSharing.allowed(scope: "demo", defaults: prefs))
    }

    func testLeaseInvalidatedOnSignoutOrSwitch() {
        var gate = WatchGate()
        let lease = gate.begin(scope: "first", now: now)
        XCTAssertEqual(gate.admit(entry(lease), scope: nil, now: now), .reply(.locked))
        let second = gate.begin(scope: "first", now: now)
        XCTAssertNotEqual(second, lease)
        XCTAssertEqual(gate.admit(entry(lease), scope: "first", now: now), .reply(.expired))
        XCTAssertEqual(gate.admit(entry(second), scope: "next", now: now), .reply(.expired))
        XCTAssertEqual(gate.admit(entry(second), scope: "first", now: now), .reply(.expired))
        XCTAssertEqual(gate.admit(entry(UUID()), scope: "demo", now: now), .reply(.locked))
    }

    func testReplayKeepsOnePendingOrQueuedWeightAcrossTransportRetry() throws {
        var gate = WatchGate()
        let lease = gate.begin(scope: "first", now: now)
        let sample = entry(lease, amount: 186.2, kind: .weight)
        let data = try JSONEncoder().encode(WatchRequest.save(sample))
        guard case .save(let decoded) = try JSONDecoder().decode(WatchRequest.self, from: data) else {
            return XCTFail("Expected a weight entry")
        }
        XCTAssertEqual(gate.admit(sample, scope: "first", now: now), .write)
        XCTAssertEqual(gate.admit(decoded, scope: "first", now: now), .reply(.pending))
        gate.finish(sample, outcome: .queued)
        XCTAssertEqual(gate.admit(decoded, scope: "first", now: now), .reply(.queued))
        let altered = WatchSample(id: sample.id, lease: lease, timestamp: now, kind: .water, amount: 8)
        XCTAssertEqual(gate.admit(altered, scope: "first", now: now), .reply(.invalid))
    }

    func testStaleAndInvalidRequestsAreNeverReserved() {
        var gate = WatchGate()
        let lease = gate.begin(scope: "first", now: now)
        for delta in [-121.0, 11] {
            let sample = entry(lease, at: now.addingTimeInterval(delta))
            XCTAssertEqual(gate.admit(sample, scope: "first", now: now), .reply(.expired))
        }
        for value in [0, 33, .infinity, .nan] {
            XCTAssertEqual(gate.admit(entry(lease, amount: value), scope: "first", now: now), .reply(.invalid))
        }
        for value in [49.0, 601] {
            XCTAssertEqual(gate.admit(entry(lease, amount: value, kind: .weight), scope: "first", now: now), .reply(.invalid))
        }
        let later = now.addingTimeInterval(301)
        XCTAssertEqual(gate.admit(entry(lease, at: later), scope: "first", now: later), .reply(.expired))
        XCTAssertNotEqual(gate.begin(scope: "first", now: later), lease)
    }
}
