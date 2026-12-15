import XCTest
@testable import LogCore
@testable import LogUI

/// What the app says about logs that haven't reached the server.
@MainActor
final class OfflineNoticeTests: XCTestCase {
    func testSignOutWarnsOnlyWhenLogsAreWaiting() {
        XCTAssertNil(SignOutWarning.text(0))
        XCTAssertEqual(SignOutWarning.text(1)?.hasPrefix("1 log hasn’t been sent yet. Signing out deletes it"), true)
        XCTAssertEqual(SignOutWarning.text(3)?.hasPrefix("3 logs haven’t been sent yet. Signing out deletes them"), true)
    }

    func testRejectedSavesNoticeNamesWhatDidNotSave() {
        let day = LogTime.noon("2026-12-09")
        let weigh = LogStore.RejectedSave(id: "a", action: "weigh_in", loggedAt: day, reason: "out_of_range")
        let one = RejectedSavesNotice.message([weigh])
        XCTAssertTrue(one.hasPrefix("A weigh-in (\(LogTime.shortDate(day))) saved offline wasn’t accepted"), one)
        XCTAssertTrue(one.hasSuffix("isn’t there. That weight looks off. Enter a number from 50 to 600 lb."), one)

        let entry = LogStore.RejectedSave(id: "b", action: "earn_it", loggedAt: nil, reason: "forbidden")
        let forbidden = RejectedSavesNotice.message([entry])
        XCTAssertTrue(forbidden.hasPrefix("An earned-it entry saved offline"), forbidden)
        XCTAssertTrue(forbidden.hasSuffix("This account can’t change that."), forbidden)

        // No specific reason: keep the plain next step instead of a vague "try again".
        for code in ["rejected", "", "write_failed"] {
            let vague = LogStore.RejectedSave(id: "c", action: "dose_log", loggedAt: nil, reason: code)
            XCTAssertTrue(RejectedSavesNotice.message([vague]).hasSuffix("Log it again if you still need it."), code)
        }

        let many = (0..<5).map { LogStore.RejectedSave(id: "\($0)", action: "food_thought", loggedAt: nil, reason: "invalid_text") }
        let text = RejectedSavesNotice.message(many)
        XCTAssertTrue(text.hasPrefix("5 entries saved offline weren’t accepted"), text)
        XCTAssertTrue(text.contains("food note, food note, food note and 2 more."), text)
    }
}
