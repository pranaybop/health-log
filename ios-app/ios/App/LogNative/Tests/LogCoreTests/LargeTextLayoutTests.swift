import XCTest
import SwiftUI
@testable import LogUI

final class LargeTextLayoutTests: XCTestCase {
    func testTrendsSummaryUsesOneColumnAtAccessibilitySizes() {
        XCTAssertEqual(TrSummarySectionView.columns(.large), 2)
        XCTAssertEqual(TrSummarySectionView.columns(.xxxLarge), 2)
        XCTAssertEqual(TrSummarySectionView.columns(.accessibility1), 1)
        XCTAssertEqual(TrSummarySectionView.columns(.accessibility5), 1)
    }
}
