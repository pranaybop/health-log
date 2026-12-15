import XCTest
@testable import LogCore

final class SymptomParserTests: XCTestCase {
    func testLogsActiveSymptomAndSkipsNegatedSymptomWithVitals() {
        let res = SymptomParser.parse("headache since last night, BP 150/95, no fever")
        XCTAssertEqual(res.active.map(\.icpc3Code), ["NS01"])
        XCTAssertEqual(res.active.first?.name, "Headache")
        XCTAssertEqual(res.negated.map(\.icpc3Code), ["AS03"])
        XCTAssertEqual(res.vitals.first?.summary, "150/95 mmHg")
    }

    func testCoordinatedNegationAndContrastReset() {
        let res = SymptomParser.parse("No nausea or dizziness today, but mild fatigue and acid reflux 7/10")
        XCTAssertEqual(Set(res.negated.map(\.icpc3Code)), ["DS09", "NS09"])
        XCTAssertEqual(Set(res.active.map(\.icpc3Code)), ["AS04", "DS03"])
        XCTAssertEqual(res.active.first(where: { $0.icpc3Code == "AS04" })?.severity, 3)
        XCTAssertEqual(res.active.first(where: { $0.icpc3Code == "DS03" })?.severity, 7)
    }

    func testColloquialTermsAndPostNegation() {
        let res = SymptomParser.parse("Feeling queasy and backed up; headache resolved")
        XCTAssertEqual(Set(res.active.map(\.icpc3Code)), ["DS09", "DS12"])
        XCTAssertEqual(res.negated.map(\.icpc3Code), ["NS01"])
    }

    func testInherentNoAppetiteIsActiveSymptom() {
        let res = SymptomParser.parse("No appetite after dose, slight sulfur burps")
        XCTAssertEqual(Set(res.active.map(\.icpc3Code)), ["TS03", "DS08"])
        XCTAssertTrue(res.negated.isEmpty)
        XCTAssertEqual(res.active.first(where: { $0.icpc3Code == "DS08" })?.severity, 2)
    }

    func testEmptyOrNegatedOnlyNoteHasNoActiveSymptoms() {
        let res = SymptomParser.parse("Without fever, denies nausea or headache")
        XCTAssertTrue(res.active.isEmpty)
        XCTAssertEqual(res.negated.count, 3)
    }
}
