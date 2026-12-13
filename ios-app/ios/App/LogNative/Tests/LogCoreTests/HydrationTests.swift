import XCTest
@testable import LogCore

final class HydrationTests: XCTestCase {
    @MainActor func testWaterPersistsReplaysAndRemovalStayScoped() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try XCTUnwrap(LogStore.localScope("FIRST"))
        let b = try XCTUnwrap(LogStore.localScope("second"))
        XCTAssertEqual(a, LogStore.localScope("first"))
        XCTAssertNotEqual(a, b)
        XCTAssertNil(LogStore.localScope(""))
        XCTAssertNil(LogStore.localScope(nil))
        let at = LogTime.noon("2026-12-12")
        let id = UUID()
        let book = HydrationJournal(directory: dir)
        try book.log(ounces: 12, at: at, id: id, scope: a)
        try book.setGoal(60, scope: a)
        let reopened = HydrationJournal(directory: dir)
        try reopened.log(ounces: 12, at: at, id: id, scope: a)
        XCTAssertThrowsError(try reopened.log(ounces: 16, at: at, id: id, scope: a))
        XCTAssertEqual(reopened.total(day: "2026-12-12", scope: a), 12)
        XCTAssertEqual(reopened.total(day: "2026-12-13", scope: a), 0)
        XCTAssertEqual(reopened.total(day: "2026-12-12", scope: b), 0)
        XCTAssertEqual(try reopened.goal(scope: a), 60)
        XCTAssertNil(try reopened.goal(scope: b))
        try reopened.remove(id: id, scope: a)
        let again = HydrationJournal(directory: dir)
        XCTAssertThrowsError(try again.log(ounces: 12, at: at, id: id, scope: a))
        XCTAssertTrue(try again.drinks(scope: a).isEmpty)
    }

    @MainActor func testDemoNeverWritesAndRejectsInvalidAmounts() async throws {
        let journal = HydrationJournal(directory: nil)
        for amount in [Double.nan, -1, 0, .infinity, 129] {
            XCTAssertThrowsError(try journal.log(ounces: amount, at: Date(), id: UUID(), scope: "demo"))
        }
        XCTAssertThrowsError(try journal.setGoal(.nan, scope: "demo"))
        XCTAssertThrowsError(try journal.log(ounces: 8, at: Date(), id: UUID(), scope: "../outside"))
        try journal.log(ounces: 12, at: Date(), id: UUID(), scope: "demo")
        XCTAssertEqual(try journal.drinks(scope: "demo").count, 1)
        XCTAssertTrue(try HydrationJournal(directory: nil).drinks(scope: "demo").isEmpty)
    }
}
