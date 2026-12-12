// Test cases ported from openNutrition by Duarte Santos (https://github.com/DuarteSantos8/openNutrition):
// tests/unit/barcode.test.ts and tests/unit/sources.test.ts. openNutrition, Copyright (C) 2026
// Duarte Santos, is licensed under the GNU AGPL v3.0 or later; this file is under the same licence.
// Product values are Open Food Facts data (ODbL 1.0).

import XCTest
@testable import LogCore

final class FoodBarcodeTests: XCTestCase {
    // MARK: GTIN check digits

    func testComputesAndValidatesCheckDigits() throws {
        XCTAssertEqual(FoodBarcode.gtinCheckDigit(try XCTUnwrap(FoodBarcode.digits("400638133393"))), 1)
        XCTAssertTrue(FoodBarcode.isValidGTIN("4006381333931"))
        XCTAssertFalse(FoodBarcode.isValidGTIN("4006381333932"))
        XCTAssertTrue(FoodBarcode.isValidGTIN("96385074"), "EAN-8")
        XCTAssertTrue(FoodBarcode.isValidGTIN("036000291452"), "UPC-A")
        XCTAssertFalse(FoodBarcode.isValidGTIN("abc"))
    }

    // MARK: normalize

    func testKeepsEAN13AsIs() {
        XCTAssertEqual(FoodBarcode.normalize("4006381333931"),
                       FoodBarcode.Code(canonical: "4006381333931", format: .ean13, aliases: []))
    }

    func testPadsUPCATo13DigitsAndKeepsThe12DigitAlias() throws {
        let n = try XCTUnwrap(FoodBarcode.normalize("036000291452"))
        XCTAssertEqual(n.canonical, "0036000291452")
        XCTAssertEqual(n.format, .upcA)
        XCTAssertTrue(n.keys.contains("036000291452"))
    }

    func testNeverPadsEAN8IntoEAN13() throws {
        let n = try XCTUnwrap(FoodBarcode.normalize("96385074"))
        XCTAssertEqual(n.canonical, "96385074")
        XCTAssertEqual(n.format, .ean8)
    }

    func testExpandsUPCE() throws {
        XCTAssertEqual(FoodBarcode.expandUPCE("04252614"), "042100005264")
        let n = try XCTUnwrap(FoodBarcode.normalize("04252614", hint: .upcE))
        XCTAssertEqual(n.canonical, "0042100005264")
        XCTAssertEqual(n.format, .upcE)
        // each expansion rule (last digit 0-2, 3, 4, 5-9)
        XCTAssertEqual(FoodBarcode.expandUPCE("00123406"), "001000002346")
        XCTAssertEqual(FoodBarcode.expandUPCE("00123430"), "001200000340")
        XCTAssertEqual(FoodBarcode.expandUPCE("00123444"), "001230000044")
        XCTAssertEqual(FoodBarcode.expandUPCE("00123457"), "001234000057")
        XCTAssertNil(FoodBarcode.expandUPCE("00123458"), "bad check digit")
        XCTAssertNil(FoodBarcode.expandUPCE("21234505"), "number system must be 0 or 1")
    }

    func testStripsSpacesAndDashesAndAcceptsGTIN14WithALeadingZero() {
        XCTAssertEqual(FoodBarcode.normalize("4 006381 333931")?.canonical, "4006381333931")
        XCTAssertEqual(FoodBarcode.normalize("400-6381-333931")?.canonical, "4006381333931")
        XCTAssertEqual(FoodBarcode.normalize("04006381333931")?.canonical, "4006381333931")
    }

    func testRejectsGarbageAndBadCheckDigits() {
        XCTAssertNil(FoodBarcode.normalize("12345"))
        XCTAssertNil(FoodBarcode.normalize("4006381333932"))
        XCTAssertNil(FoodBarcode.normalize("hello world"))
        XCTAssertNil(FoodBarcode.normalize("٤٠٠٦٣٨١٣٣٣٩٣١"), "ASCII digits only")
        XCTAssertNil(FoodBarcode.normalize("4006381/333931"), "nothing that could change the URL path")
    }

    // MARK: Reading a product

    static let nutella: [String: Any] = [
        "code": "3017620422003", "product_name": "Nutella", "brands": "Nutella, Ferrero", "quantity": "400 g e",
        "product_quantity_unit": "g",
        "nutriments": ["energy-kcal_100g": 539, "energy-kj_100g": 2252, "proteins_100g": 6.3,
                       "carbohydrates_100g": 57.5, "fat_100g": 30.9, "fiber_100g": 0],
    ]

    static let cola: [String: Any] = [
        "code": "5449000000996", "product_name": "Coca-Cola Original", "brands": "Coca-Cola", "quantity": "330 ml",
        "product_quantity_unit": "ml", "serving_size": "1 can (330 ml)", "serving_quantity": 330,
        "nutriments": ["energy-kcal_100g": 42.4, "energy-kcal_serving": 140, "proteins_100g": 0,
                       "carbohydrates_100g": 10.6, "fat_100g": 0],
    ]

    func testSolidProductPer100g() throws {
        let p = try XCTUnwrap(FoodBarcode.product(from: Self.nutella))
        XCTAssertEqual(p.basisUnit, "g")
        XCTAssertEqual(p.nutrients.energy, 539)
        XCTAssertEqual(p.nutrients.protein, 6.3)
        XCTAssertEqual(p.nutrients.fibre, 0, "declared zero stays zero")
        XCTAssertEqual(p.qualityFlags, [])

        let item = try XCTUnwrap(FoodBarcode.item(from: p))
        XCTAssertEqual(item.item, "Nutella", "brand already in the name")
        XCTAssertEqual(item.quantity, "100 g")
        XCTAssertEqual(item.calories, 539)
    }

    func testLiquidsKeepTheirServing() throws {
        let p = try XCTUnwrap(FoodBarcode.product(from: Self.cola))
        XCTAssertEqual(p.basisUnit, "ml")
        XCTAssertEqual(p.serving, FoodBarcode.Serving(label: "1 can (330 ml)", quantity: 330, unit: "ml"))

        let item = try XCTUnwrap(FoodBarcode.item(from: p))
        XCTAssertEqual(item.item, "Coca-Cola Original")
        XCTAssertEqual(item.quantity, "1 can (330 ml)")
        XCTAssertEqual(item.calories, 140, "42.4 kcal per 100 ml x 3.3")
        XCTAssertEqual(item.carbsG, 35)
    }

    func testLiquidFromTheQuantityText() {
        XCTAssertTrue(FoodBarcode.isLiquid(["quantity": "1,5 L"]))
        XCTAssertTrue(FoodBarcode.isLiquid(["quantity": "6 x 25cl"]))
        XCTAssertFalse(FoodBarcode.isLiquid(["quantity": "500 g"]))
        XCTAssertFalse(FoodBarcode.isLiquid(["quantity": "330 ml", "product_quantity_unit": "g"]), "the unit field wins")
    }

    func testKcalFromKilojoules() throws {
        let p = try XCTUnwrap(FoodBarcode.product(from: ["code": "4006381333931", "product_name": "Test",
                                                         "nutriments": ["energy-kj_100g": 418.4]]))
        XCTAssertEqual(try XCTUnwrap(p.nutrients.energy), 100, accuracy: 0.001)
        XCTAssertTrue(p.energyDerived)
        // older products only have the plain "energy" key, in kJ
        let old = try XCTUnwrap(FoodBarcode.product(from: ["code": "1", "product_name": "Oats",
                                                           "nutriments": ["energy_100g": "1569", "proteins_100g": "13,5"]]))
        XCTAssertEqual(FoodBarcode.item(from: old)?.calories, 375)
        XCTAssertEqual(old.nutrients.protein, 13.5, "comma decimals")
    }

    func testNoNutritionDataAndNamelessProducts() {
        let bare = FoodBarcode.product(from: ["code": "4006381333931", "product_name": "Bare", "nutriments": [String: Any]()])
        XCTAssertEqual(bare?.qualityFlags, ["no_nutrition_data"])
        XCTAssertNil(bare.flatMap(FoodBarcode.item(from:)), "no calories, no item")
        XCTAssertNil(FoodBarcode.product(from: ["code": "4006381333931", "nutriments": [String: Any]()]))
        XCTAssertEqual(FoodBarcode.product(from: ["code": "1", "generic_name": " Rolled oats ", "nutriments": [String: Any]()])?.name,
                       "Rolled oats", "falls back to the generic name")
    }

    func testFallsBackToPerServingData() throws {
        let p = try XCTUnwrap(FoodBarcode.product(from: [
            "code": "4006381333931", "product_name": "Bar", "serving_quantity": 50, "serving_size": "1 bar (50 g)",
            "nutriments": ["energy-kcal_serving": 200, "proteins_serving": 20],
        ]))
        XCTAssertEqual(p.basisUnit, "g")
        XCTAssertEqual(try XCTUnwrap(p.nutrients.energy), 400, accuracy: 0.001)
        XCTAssertTrue(p.qualityFlags.contains("per_serving_only"))
        let item = try XCTUnwrap(FoodBarcode.item(from: p))
        XCTAssertEqual(item.quantity, "1 bar (50 g)")
        XCTAssertEqual(item.calories, 200)
        XCTAssertEqual(item.proteinG, 20)

        // no serving weight: the serving itself is the unit
        let s = try XCTUnwrap(FoodBarcode.product(from: [
            "code": "1", "product_name": "Shake", "nutriments": ["energy-kcal_serving": 160],
        ]))
        XCTAssertEqual(s.basisUnit, "serving")
        XCTAssertEqual(FoodBarcode.item(from: s)?.quantity, "1 serving")
        XCTAssertEqual(FoodBarcode.item(from: s)?.calories, 160)
    }

    func testReadsTheLabelSetWhenNutrimentsAreEmpty() throws {
        let p = try XCTUnwrap(FoodBarcode.product(from: [
            "code": "5391500000000", "product_name": "Soup", "quantity": "400 g", "nutriments": [String: Any](),
            "nutrition": [
                "input_sets": [
                    ["source": "estimate", "preparation": "as_sold", "per": "100g",
                     "nutrients": ["energy-kcal": ["value": 999, "unit": "kcal"]]],
                    ["source": "packaging", "preparation": "as_sold", "per": "100g",
                     "nutrients": ["energy-kcal": ["value": 16, "unit": "kcal"], "proteins": ["value": 1.0, "unit": "g"],
                                   "fiber": ["value": 800, "unit": "mg"]]],
                ],
                "aggregated_set": ["per": "100g", "nutrients": ["fat": ["value": 0.44, "unit": "g", "source": "estimate"]]],
            ],
        ]))
        XCTAssertEqual(p.nutrients.energy, 16)
        XCTAssertEqual(p.nutrients.protein, 1)
        XCTAssertEqual(try XCTUnwrap(p.nutrients.fibre), 0.8, accuracy: 0.0001, "mg turned into grams")
        XCTAssertNil(p.nutrients.fat, "estimates stay out")
        XCTAssertFalse(p.qualityFlags.contains("no_nutrition_data"))

        let estimateOnly = FoodBarcode.product(from: [
            "code": "1", "product_name": "Soup", "nutriments": [String: Any](),
            "nutrition": ["input_sets": [["source": "estimate", "per": "100g",
                                          "nutrients": ["energy-kcal": ["value": 50, "unit": "kcal"]]]]],
        ])
        XCTAssertEqual(estimateOnly?.qualityFlags, ["no_nutrition_data"])
    }

    func testFlagsImpossibleAndInconsistentValues() throws {
        let kj = try XCTUnwrap(FoodBarcode.product(from: ["code": "1", "product_name": "Soup",
                                                          "nutriments": ["energy-kcal_100g": 1650, "proteins_100g": 12]]))
        XCTAssertTrue(kj.qualityFlags.contains("implausible"))
        XCTAssertNotNil(FoodBarcode.warning(kj.qualityFlags))

        let off = try XCTUnwrap(FoodBarcode.product(from: ["code": "1", "product_name": "Bar", "nutriments": [
            "energy-kcal_100g": 150, "proteins_100g": 30, "carbohydrates_100g": 40, "fat_100g": 20,
        ]]))
        XCTAssertEqual(off.qualityFlags, ["energy_inconsistent"], "macros add up to 460 kcal")
        XCTAssertNil(FoodBarcode.warning(try XCTUnwrap(FoodBarcode.product(from: Self.nutella)).qualityFlags))
    }

    func testNumbersIgnoreTrueFalseAndNegatives() {
        XCTAssertNil(FoodBarcode.num(true))
        XCTAssertNil(FoodBarcode.num(-1))
        XCTAssertNil(FoodBarcode.num("n/a"))
        XCTAssertEqual(FoodBarcode.num(1), 1)
        XCTAssertEqual(FoodBarcode.num(" 2,5 "), 2.5)
    }

    // MARK: The request and the answer

    func testRequestSendsOnlyTheCodeAndAGenericAppName() throws {
        let req = try XCTUnwrap(FoodBarcode.request("5449000000996"))
        XCTAssertEqual(req.url?.host, "world.openfoodfacts.org")
        XCTAssertEqual(req.url?.path, "/api/v2/product/5449000000996.json")
        XCTAssertEqual(req.value(forHTTPHeaderField: "User-Agent"), "HealthLog/2.0 (iOS app)")
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(req.url?.absoluteString.contains("@") ?? true)
    }

    func testAnswerWithoutAProductIsNotAMatch() throws {
        XCTAssertNil(FoodBarcode.product(fromResponse: Data(#"{"status":0,"status_verbose":"product not found"}"#.utf8), code: "1"))
        XCTAssertNil(FoodBarcode.product(fromResponse: Data("not json".utf8), code: "1"))
        let p = try XCTUnwrap(FoodBarcode.product(fromResponse: Data(#"""
        {"status":1,"code":"3017620422003","product":{"product_name":"Nutella","nutriments":{"energy-kcal_100g":539}}}
        """#.utf8), code: "3017620422003"))
        XCTAssertEqual(p.name, "Nutella", "the code can sit next to the product instead of inside it")
    }
}
