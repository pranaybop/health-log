import CoreGraphics
import XCTest
@testable import LogUI

/// Plain numbers only. Making a UIKit view here (no app around the package tests) can stall on the
/// CI simulator; the real taps are covered by testTappingTheCurrentTabGoesBackToTheTop.
final class TabReselectTests: XCTestCase {
    private typealias Math = TabReselect.Math
    private let screen = CGRect(x: 0, y: 0, width: 400, height: 800)

    func testOnlyListsTallerThanTheScreenScroll() {
        XCTAssertTrue(Math.scrollsVertically(contentHeight: 3000, insets: 0, height: 800))
        XCTAssertTrue(Math.scrollsVertically(contentHeight: 760, insets: 116, height: 800), "content hidden under the bars still scrolls")
        XCTAssertFalse(Math.scrollsVertically(contentHeight: 800, insets: 0, height: 800), "Today's sideways pager")
        XCTAssertFalse(Math.scrollsVertically(contentHeight: 200, insets: 0, height: 300))
    }

    func testOnlyTheDayShowingIsOnScreen() {
        XCTAssertTrue(Math.isVisible(CGRect(x: 0, y: 0, width: 400, height: 800), on: screen))
        XCTAssertFalse(Math.isVisible(CGRect(x: -416, y: 0, width: 400, height: 800), on: screen), "yesterday, parked to the left")
        XCTAssertFalse(Math.isVisible(CGRect(x: 400, y: 0, width: 400, height: 800), on: screen), "touching the edge isn't showing")
        XCTAssertTrue(Math.isVisible(CGRect(x: 200, y: 0, width: 400, height: 800), on: screen), "half-swiped")
    }

    func testTopSitsUnderTheBars() {
        XCTAssertEqual(Math.top(x: 0, insetTop: 116, growth: 0), CGPoint(x: 0, y: -116))
        XCTAssertEqual(Math.top(x: 832, insetTop: 0, growth: 0), CGPoint(x: 832, y: 0), "keeps the sideways position")
    }

    func testShrunkenBigTitleOpensAgain() {
        // Measured on iOS 26: the bar is 54 pt with the title shrunk and 106 pt with it open.
        let growth = Math.growth(open: 106, current: 54)
        XCTAssertEqual(growth, 52)
        XCTAssertEqual(Math.top(x: 0, insetTop: 116, growth: growth), CGPoint(x: 0, y: -168))
        XCTAssertEqual(Math.growth(open: 106, current: 106), 0, "already open")
        XCTAssertEqual(Math.growth(open: 44, current: 54), 0, "never negative")
    }
}
