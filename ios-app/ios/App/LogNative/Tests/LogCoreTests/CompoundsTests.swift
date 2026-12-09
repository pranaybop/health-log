import XCTest
@testable import LogCore

final class CompoundsTests: XCTestCase {
    func testCatalogKeysAreUniqueLowercaseAndLabeled() {
        let keys = Compounds.all.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count)
        for k in keys { XCTAssertEqual(k, k.lowercased()) }
        XCTAssertEqual(Compounds.label("bpc-157"), "BPC-157")
        XCTAssertEqual(Compounds.label("NAD"), "NAD+")
        XCTAssertEqual(Compounds.label("somethingnew"), "Somethingnew")
        XCTAssertTrue(Compounds.isKnown("tirzepatide"))
        XCTAssertFalse(Compounds.isKnown(nil))
        for f in Compounds.Family.allCases { XCTAssertFalse(Compounds.inFamily(f).isEmpty) }
        for c in Compounds.all { XCTAssertFalse(c.sizes.isEmpty, c.key) }
    }
}
