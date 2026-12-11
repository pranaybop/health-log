import XCTest
@testable import LogCore
@testable import LogUI

final class SaveTextTests: XCTestCase {
    func testServerCodesBecomeSentences() {
        XCTAssertEqual(SaveText.failure(code: "out_of_range", field: "weight_lb"),
                       "That weight looks off. Enter a number from 50 to 600 lb.")
        XCTAssertEqual(SaveText.failure(code: "out_of_range", action: "weigh_in"),
                       "That weight looks off. Enter a number from 50 to 600 lb.")
        XCTAssertEqual(SaveText.failure(code: "out_of_range", action: "dose_log"),
                       "That dose looks off. Enter a number from 0.05 to 50 mg.")
        XCTAssertEqual(SaveText.failure(code: "rate_limited"),
                       "Too many saves in a row. Wait a minute and try again.")
        XCTAssertEqual(SaveText.failure(code: "write_failed"),
                       "Your log couldn’t save this right now. Try again in a moment.")
        XCTAssertEqual(SaveText.failure(code: "sign_failed"),
                       "The photo upload couldn’t start. Try again.")
    }

    func testNoCodeLeaksThrough() {
        let codes = ["out_of_range", "invalid_number", "invalid_enum", "required", "invalid_date",
                     "invalid_timestamp", "date_out_of_range", "invalid_id", "rate_limited", "write_failed",
                     "query_failed", "server_error", "empty_result", "validation_failed", "too_long",
                     "too_many", "invalid_list", "invalid_entry", "invalid_text", "invalid_action",
                     "invalid_json", "sign_failed", "save_failed", "delete_failed", "unauthorized", "forbidden"]
        for code in codes {
            let text = SaveText.failure(code: code, action: "food_thought")
            XCTAssertFalse(text.contains("_"), "\(code) -> \(text)")
            XCTAssertTrue(text.hasSuffix("."), "\(code) -> \(text)")
        }
    }

    func testSentencesPassThrough() {
        XCTAssertEqual(SaveText.failure(code: "Not available."), "Not available.")
        XCTAssertEqual(SaveText.failure(LogError.network("Couldn’t reach the log. Check your connection.")),
                       "Couldn’t reach the log. Check your connection.")
        XCTAssertEqual(SaveText.failure(LogError.server("out_of_range"), action: "weigh_in"),
                       "That weight looks off. Enter a number from 50 to 600 lb.")
    }

    func testRejectedSignInSaysSignedOutForEveryKindOfAccount() {
        XCTAssertEqual(SaveText.failure(LogError.unauthorized), "You were signed out. Sign in again, then save.")
        XCTAssertFalse(SaveText.failure(LogError.unauthorized).contains("Passcode"))
    }

    @MainActor
    func testEveryQueuedSaveSaysItIsStillOnThisIPhone() {
        let queued: [String: Any] = ["ok": true, "queued": true]
        XCTAssertEqual(MLWrite.successText("Logged 200 lb.", action: "weigh_in", result: queued), SaveText.queued)
        XCTAssertEqual(MLWrite.successText("Saved.", action: "food_thought", result: queued), SaveText.queued)
        XCTAssertEqual(MLWrite.successText("Logged.", action: "dose_log", result: queued),
                       SaveText.queued + " Vial inventory is checked after it sends.")
        XCTAssertEqual(MLWrite.successText("Logged 200 lb.", action: "weigh_in", result: ["ok": true]), "Logged 200 lb.")
        XCTAssertEqual(MLWrite.successText("Logged.", action: "dose_log", result: ["ok": true, "vial_inventory": "updated"]),
                       "Logged. Vial inventory updated.")
    }
}
