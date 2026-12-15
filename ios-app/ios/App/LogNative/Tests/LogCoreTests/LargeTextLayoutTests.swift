import XCTest
import SwiftUI
@testable import LogUI

final class LargeTextLayoutTests: XCTestCase {
    func testTrendsSummaryUsesOneColumnAtAccessibilitySizes() {
        XCTAssertEqual(TrWeightSectionView.columns(.large), 2)
        XCTAssertEqual(TrWeightSectionView.columns(.xxxLarge), 2)
        XCTAssertEqual(TrWeightSectionView.columns(.accessibility1), 1)
        XCTAssertEqual(TrWeightSectionView.columns(.accessibility5), 1)
    }
}
