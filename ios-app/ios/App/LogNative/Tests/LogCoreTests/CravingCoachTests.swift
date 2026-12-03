import XCTest
@testable import LogCore

final class CravingCoachTests: XCTestCase {
    var d: Dashboard { LogCoreTests.dashboard }
    func at(_ s: String) -> Date { LogTime.parse(s)! }

    func testPassingThoughtGetsNoTip() {
        XCTAssertNil(CravingCoach.tip(d, strength: 1, now: at("2026-11-24T15:30:00-06:00")))
    }

    func testNoReasonSaysSoAndSuggestsWater() throws {
        let t = try XCTUnwrap(CravingCoach.tip(d, strength: 2, now: at("2026-11-24T15:30:00-06:00")))
        XCTAssertEqual(t.title, "Strong pull at 3:30 PM")
        XCTAssertTrue(t.reasons.isEmpty)
        XCTAssertFalse(t.eatInstead)
        XCTAssertEqual(t.body, "Nothing in your log points to real hunger, so this is likely a passing urge. Drink a glass of water, wait 10 minutes, and see if it passes.")
    }

    func testLongGapSaysEat() throws {
        let t = try XCTUnwrap(CravingCoach.tip(d, strength: 3, now: at("2026-11-25T11:00:00-06:00")))
        XCTAssertEqual(t.reasons, ["it's been 15 hours since you last ate"])
        XCTAssertTrue(t.eatInstead)
        XCTAssertTrue(t.body.hasSuffix("Have a protein-forward snack or meal rather than grazing, and drink a glass of water with it."))
    }

    func testLowDrugLevel() throws {
        let t = try XCTUnwrap(CravingCoach.tip(d, strength: 3, now: at("2026-11-28T16:00:00-06:00")))
        XCTAssertEqual(t.reasons, ["your drug level is about 36% of peak on day 7 after your shot, when appetite tends to come back"])
        XCTAssertFalse(t.eatInstead)
        XCTAssertTrue(t.body.hasSuffix("Drink a glass of water, wait 10 minutes, and see if it passes."))
    }

    func testEveryTipEndsWithWater() {
        for time in ["2026-11-24T15:30:00-06:00", "2026-11-25T11:00:00-06:00", "2026-11-28T16:00:00-06:00"] {
            for strength in [2, 3] {
                let body = CravingCoach.tip(d, strength: strength, now: at(time))?.body ?? ""
                XCTAssertTrue(body.contains("glass of water"), "\(time) \(strength): \(body)")
            }
        }
    }

    func testNoDataStillHelps() throws {
        let t = try XCTUnwrap(CravingCoach.tip(nil, strength: 3, now: at("2026-11-28T16:00:00-06:00")))
        XCTAssertTrue(t.body.hasPrefix("Drink a glass of water"))
    }
}
