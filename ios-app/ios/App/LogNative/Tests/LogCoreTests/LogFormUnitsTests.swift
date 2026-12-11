import XCTest
@testable import LogUI

final class LogFormUnitsTests: XCTestCase {
    func testEachMetricOnlyOffersUnitsThatFit() {
        XCTAssertEqual(MLMeasurementForm.units(for: "waist"), ["in", "cm"])
        XCTAssertEqual(MLMeasurementForm.units(for: "arm"), ["in", "cm"])
        XCTAssertEqual(MLMeasurementForm.units(for: "body_fat_pct"), ["%"])
        XCTAssertEqual(MLMeasurementForm.units(for: "lean_mass_lb"), ["lb"])
        for option in MLMeasurementForm.metrics {
            XCTAssertFalse(MLMeasurementForm.units(for: option.value).isEmpty, option.value)
        }
    }

    func testSwitchingMetricKeepsAFittingUnitAndReplacesTheRest() {
        XCTAssertEqual(MLMeasurementForm.unit("cm", for: "chest"), "cm")
        XCTAssertEqual(MLMeasurementForm.unit("in", for: "body_fat_pct"), "%")
        XCTAssertEqual(MLMeasurementForm.unit("%", for: "waist"), "in")
        XCTAssertEqual(MLMeasurementForm.unit("kg", for: "lean_mass_lb"), "lb")
    }

    func testMeasurementRowsNameTheUnitOnce() {
        XCTAssertEqual(MLMeasurementForm.rowTitle(metric: "body_fat_pct", value: 35.2, unit: "%"), "Body fat: 35.2%")
        XCTAssertEqual(MLMeasurementForm.rowTitle(metric: "lean_mass_lb", value: 154.6, unit: "lb"), "Lean mass: 154.6 lb")
        XCTAssertEqual(MLMeasurementForm.rowTitle(metric: "waist", value: 38.5, unit: "in"), "Waist: 38.5 in")
        XCTAssertEqual(MLMeasurementForm.rowTitle(metric: "waist", value: 97, unit: nil), "Waist: 97.0")
    }

    func testWeighInHintIsTheLastWeightOrEmpty() {
        XCTAssertEqual(MLWeighInCard.hint(lastWeight: 238.6), "238.6")
        XCTAssertEqual(MLWeighInCard.hint(lastWeight: nil), "")
        XCTAssertEqual(MLWeighInCard.hint(lastWeight: 0), "")
    }
}
