import XCTest
@testable import LogCore

final class LabStandardizationTests: XCTestCase {
    func testResolvesSynonymsAndLanguagesToSameLOINC() {
        XCTAssertEqual(LabCatalog.resolve("HbA1c").analyte?.loinc, "4548-4")
        XCTAssertEqual(LabCatalog.resolve("Glycated Hemoglobin").analyte?.loinc, "4548-4")
        XCTAssertEqual(LabCatalog.resolve("Hemoglobin A1c").analyte?.loinc, "4548-4")

        XCTAssertEqual(LabCatalog.resolve("Hemoglobin").analyte?.loinc, "718-7")
        XCTAssertEqual(LabCatalog.resolve("血红蛋白").analyte?.loinc, "718-7")
        XCTAssertEqual(LabCatalog.resolve("ヘモグロビン").analyte?.loinc, "718-7")

        XCTAssertEqual(LabCatalog.resolve("LDL-C").analyte?.loinc, "13457-7")
        XCTAssertEqual(LabCatalog.resolve("Low-Density Lipoprotein Cholesterol").analyte?.loinc, "13457-7")
        XCTAssertEqual(LabCatalog.resolve("Serum Creatinine").analyte?.loinc, "2160-0")
    }

    func testRejectsBroadPanelCategories() {
        let lipidPanel = LabCatalog.resolve("Lipid Panel")
        XCTAssertFalse(lipidPanel.resolved)
        XCTAssertTrue(lipidPanel.rejectedAsCategory)

        let bloodLipids = LabCatalog.resolve("血脂")
        XCTAssertFalse(bloodLipids.resolved)
        XCTAssertTrue(bloodLipids.rejectedAsCategory)

        let cmp = LabCatalog.resolve("Comprehensive Metabolic Panel")
        XCTAssertFalse(cmp.resolved)
        XCTAssertTrue(cmp.rejectedAsCategory)
    }

    func testDeterministicMolarAndMassUnitConversions() {
        // LDL 3.16 mmol/L -> 122 mg/dL (3.16 * 38.665 = 122.18)
        let ldl = LabReading.standardized(rawName: "LDL Cholesterol", rawValue: 3.16, rawUnit: "mmol/L", collectedOn: "2026-03-14")
        XCTAssertEqual(ldl.loincCode, "13457-7")
        XCTAssertEqual(ldl.unit, "mg/dL")
        XCTAssertTrue(ldl.convertedFromRaw)
        XCTAssertEqual(ldl.value, 122, accuracy: 1.0)

        // Hemoglobin 135 g/L -> 13.5 g/dL
        let hgb = LabReading.standardized(rawName: "Hemoglobin", rawValue: 135, rawUnit: "g/L", collectedOn: "2026-03-14")
        XCTAssertEqual(hgb.unit, "g/dL")
        XCTAssertTrue(hgb.convertedFromRaw)
        XCTAssertEqual(hgb.value, 13.5, accuracy: 0.05)

        // Glucose 5.0 mmol/L -> 90 mg/dL
        let glu = LabReading.standardized(rawName: "Fasting Glucose", rawValue: 5.0, rawUnit: "mmol/L", collectedOn: "2026-03-14")
        XCTAssertEqual(glu.unit, "mg/dL")
        XCTAssertEqual(glu.value, 90, accuracy: 1.0)

        // Creatinine 88.4 umol/L -> 1.00 mg/dL
        let cr = LabReading.standardized(rawName: "Creatinine", rawValue: 88.4, rawUnit: "µmol/L", collectedOn: "2026-03-14")
        XCTAssertEqual(cr.unit, "mg/dL")
        XCTAssertEqual(cr.value, 1.0, accuracy: 0.02)

        // HbA1c IFCC 42 mmol/mol -> 6.0 %
        let a1c = LabReading.standardized(rawName: "A1c", rawValue: 42, rawUnit: "mmol/mol", collectedOn: "2026-03-14")
        XCTAssertEqual(a1c.unit, "%")
        XCTAssertTrue(a1c.convertedFromRaw)
        XCTAssertEqual(a1c.value, 6.0, accuracy: 0.1)

        // Vitamin D 75 nmol/L -> ~30.1 ng/mL
        let vitD = LabReading.standardized(rawName: "25-OH Vitamin D", rawValue: 75, rawUnit: "nmol/L", collectedOn: "2026-03-14")
        XCTAssertEqual(vitD.unit, "ng/mL")
        XCTAssertEqual(vitD.value, 30.1, accuracy: 0.2)

        // Total Testosterone 20 nmol/L -> ~577 ng/dL
        let test = LabReading.standardized(rawName: "Total Testosterone", rawValue: 20, rawUnit: "nmol/L", collectedOn: "2026-03-14")
        XCTAssertEqual(test.unit, "ng/dL")
        XCTAssertEqual(test.value, 577, accuracy: 2.0)
    }

    func testRefusesUnsafeLpaMassToMolarConversion() {
        let lpa = LabReading.standardized(rawName: "Lipoprotein (a)", rawValue: 30, rawUnit: "mg/dL", collectedOn: "2026-03-14")
        XCTAssertEqual(lpa.loincCode, "10835-7")
        XCTAssertFalse(lpa.convertedFromRaw)
        XCTAssertEqual(lpa.value, 30, accuracy: 0.01)
        XCTAssertEqual(lpa.unit, "mg/dL")
        XCTAssertNotNil(lpa.unitNote)
        // Must not merge into nmol/L series key.
        let lpaMolar = LabReading.standardized(rawName: "Lp(a)", rawValue: 80, rawUnit: "nmol/L", collectedOn: "2026-09-14")
        XCTAssertNotEqual(lpa.seriesKey, lpaMolar.seriesKey)
    }

    func testParsesMultiPageQuestReportWithDatesAndPageNumbers() {
        let page1 = LabPageText(pageNumber: 1, text: """
        Quest Diagnostics
        Collection Date: 03/14/2026
        Lipid Panel
        Total Cholesterol  184 mg/dL  <200
        LDL Cholesterol    3.16 mmol/L  (<2.59)  H
        HDL Cholesterol    52 mg/dL  >40
        Triglycerides      110 mg/dL  <150
        """)
        let page2 = LabPageText(pageNumber: 2, text: """
        Hemoglobin A1c  5.4 %  4.0-5.6
        ALT (SGPT)      26 U/L  7-46
        """)
        let parsed = LabParser.parse(pages: [page1, page2])
        XCTAssertEqual(parsed.detectedLabName, "Quest Diagnostics")
        XCTAssertEqual(parsed.detectedDate, "2026-03-14")
        XCTAssertEqual(parsed.rows.count, 6)
        XCTAssertFalse(parsed.rows.contains { $0.rawName.lowercased().contains("lipid panel") })
        let a1c = parsed.rows.first { $0.rawName.contains("A1c") }
        XCTAssertEqual(a1c?.pageNumber, 2)
        XCTAssertEqual(a1c?.refLowText, "4")
        XCTAssertEqual(a1c?.refHighText, "5.6")
    }

    @MainActor
    func testAccountIsolatedStoreAndDeleteCascade() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lab-store-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = LabStore(baseDirectory: tmp)
        store.load(scope: "acct-alpha")
        let reading = LabReading.standardized(rawName: "LDL-C", rawValue: 88, rawUnit: "mg/dL", collectedOn: "2026-09-18", pageNumber: 2, sourceLine: "LDL-C 88 mg/dL")
        let doc = store.importReport(
            title: "Fall Labs",
            filename: "fall.pdf",
            labName: "LabCorp",
            collectedOn: "2026-09-18",
            pageCount: 2,
            mediaKind: .pdf,
            sourceData: Data("%PDF-1.4".utf8),
            fileExtension: "pdf",
            readings: [reading]
        )
        XCTAssertEqual(store.documents.count, 1)
        XCTAssertEqual(store.readings.count, 1)
        XCTAssertNotNil(store.sourceFileURL(for: doc))

        // Different account sees nothing.
        store.load(scope: "acct-beta")
        XCTAssertTrue(store.documents.isEmpty)
        XCTAssertTrue(store.readings.isEmpty)

        // Switching back restores persisted report, and deleting cascades.
        store.load(scope: "acct-alpha")
        XCTAssertEqual(store.documents.count, 1)
        XCTAssertEqual(store.readings.count, 1)
        store.deleteDocument(id: doc.id)
        XCTAssertTrue(store.documents.isEmpty)
        XCTAssertTrue(store.readings.isEmpty)
    }

    func testAskToolsGetLabsReturnsLOINCAndSourcePageCitations() throws {
        let demoDashboard = try Dashboard.decode(Data("{}".utf8))
        let snap = LabStore.demoSnapshot()
        let overview = AskTools.run("get_labs", arguments: [:], d: demoDashboard, labsOverride: snap)
        XCTAssertTrue(overview.contains("LDL Cholesterol|13457-7"))
        XCTAssertTrue(overview.contains("LabCorp p.1"))

        let history = AskTools.run("get_labs", arguments: ["query": "ldl"], d: demoDashboard, labsOverride: snap)
        XCTAssertTrue(history.contains("2026-09-18"))
        XCTAssertTrue(history.contains("2026-03-14"))
        XCTAssertTrue(history.contains("3.16 mmol/L"))
        XCTAssertTrue(history.contains("Quest Diagnostics p.1"))
    }
}
