import XCTest
@testable import LogCore
@testable import LogUI

final class EntryDraftTests: XCTestCase {
    func testBlankFiberIsUnknownAndMeasuredZeroRemainsZero() {
        var draft = MealDraft(MealItem(item: "  Toast  ", calories: 180))
        XCTAssertNil(draft.error)
        XCTAssertNil(draft.reviewed.fiberG)
        XCTAssertEqual(draft.reviewed.item, "Toast")
        draft.fiber = "0"
        XCTAssertNil(draft.error)
        XCTAssertEqual(draft.reviewed.fiberG, 0)
        draft.fiber = "4.5"
        XCTAssertEqual(draft.reviewed.fiberG, 4.5)
    }

    func testManualEntryRetainsInvalidTextUntilCorrected() {
        var draft = MealDraft(MealItem(item: ""))
        XCTAssertTrue(draft.isBlank)
        XCTAssertNotNil(draft.error)
        draft.name = "Bean soup"
        draft.protein = "12x"
        XCTAssertNotNil(draft.error)
        XCTAssertEqual(draft.protein, "12x")
        draft.protein = "12"
        draft.fiber = "-1"
        XCTAssertNotNil(draft.error)
        draft.fiber = "201"
        XCTAssertNotNil(draft.error)
        draft.fiber = ""
        XCTAssertNil(draft.error)
        XCTAssertEqual(draft.reviewed.proteinG, 12)
        XCTAssertFalse(draft.isBlank)
    }
}
