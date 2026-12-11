import XCTest
@testable import LogCore

final class FoodBarcodeTests: XCTestCase {
    func testNormalizeKeepsOnlyPlainDigitCodes() {
        XCTAssertEqual(FoodBarcode.normalize("5449000000996"), "5449000000996")
        XCTAssertEqual(FoodBarcode.normalize(" 96385074 "), "96385074", "EAN-8 stays as is")
        XCTAssertNil(FoodBarcode.normalize("1234567"), "too short")
        XCTAssertNil(FoodBarcode.normalize("12345678901234567"), "too long")
        XCTAssertNil(FoodBarcode.normalize("54490000/0996"), "no path characters in the URL")
        XCTAssertNil(FoodBarcode.normalize("٥٤٤٩٠٠٠٠٠٠٩٩٦"), "ASCII digits only")
    }

    func testUPCEExpandsToUPCA() {
        XCTAssertEqual(FoodBarcode.normalize("04252614", upcE: true), "042100005264")
        XCTAssertEqual(FoodBarcode.expandUPCE("01234565"), "012345000065", "last digit 5-9: manufacturer keeps 5 digits")
        XCTAssertEqual(FoodBarcode.expandUPCE("01234531"), "012300000451", "last digit 3")
        XCTAssertEqual(FoodBarcode.expandUPCE("01234548"), "012340000058", "last digit 4")
        XCTAssertNil(FoodBarcode.expandUPCE("21234505"), "number system must be 0 or 1")
    }

    func testRequestSendsOnlyTheCodeAndAGenericAppName() throws {
        let req = try XCTUnwrap(FoodBarcode.request("5449000000996"))
        XCTAssertEqual(req.url?.host, "world.openfoodfacts.org")
        XCTAssertEqual(req.url?.path, "/api/v2/product/5449000000996.json")
        XCTAssertEqual(req.value(forHTTPHeaderField: "User-Agent"), "HealthLog/2.0 (iOS app)")
        XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(req.url?.absoluteString.contains("@") ?? true)
    }

    func testServingValuesWin() throws {
        let json = #"""
        {"status":1,"product":{"product_name":"Total 0% Greek Yogurt","brands":"Fage,Fage Total",
         "serving_size":"170 g","serving_quantity":170,
         "nutriments":{"energy-kcal_serving":90,"proteins_serving":"18","carbohydrates_serving":5.1,"fat_serving":0,
                       "energy-kcal_100g":53,"proteins_100g":10.6}}}
        """#
        let item = try XCTUnwrap(FoodBarcode.item(from: Data(json.utf8)))
        XCTAssertEqual(item.item, "Fage Total 0% Greek Yogurt")
        XCTAssertEqual(item.quantity, "1 serving (170 g)")
        XCTAssertEqual(item.calories, 90)
        XCTAssertEqual(item.proteinG, 18, "numbers can arrive as strings")
        XCTAssertEqual(item.carbsG, 5.1)
        XCTAssertEqual(item.fatG, 0)
        XCTAssertNil(item.fiberG)
    }

    func testPer100gScaledToTheServing() throws {
        let json = #"""
        {"status":1,"product":{"product_name":"Protein Bar","brands":"Acme","serving_quantity":"60",
         "nutriments":{"energy-kcal_100g":350,"proteins_100g":33.3,"fat_100g":10}}}
        """#
        let item = try XCTUnwrap(FoodBarcode.item(from: Data(json.utf8)))
        XCTAssertEqual(item.item, "Acme Protein Bar")
        XCTAssertEqual(item.quantity, "1 serving (60 g)")
        XCTAssertEqual(item.calories, 210)
        XCTAssertEqual(item.proteinG, 20)
        XCTAssertEqual(item.fatG, 6)
    }

    func testPer100gWithoutAServingAndKilojoules() throws {
        let json = #"""
        {"status":1,"product":{"product_name":"Oats","nutriments":{"energy_100g":1569,"proteins_100g":13}}}
        """#
        let item = try XCTUnwrap(FoodBarcode.item(from: Data(json.utf8)))
        XCTAssertEqual(item.item, "Oats")
        XCTAssertEqual(item.quantity, "100 g")
        XCTAssertEqual(item.calories, 375, "1569 kJ / 4.184")
        XCTAssertEqual(item.proteinG, 13)
    }

    func testMissingProductOrCaloriesIsNotAMatch() {
        XCTAssertNil(FoodBarcode.item(from: Data(#"{"status":0,"status_verbose":"product not found"}"#.utf8)))
        XCTAssertNil(FoodBarcode.item(from: Data(#"{"status":1,"product":{"product_name":"","nutriments":{"energy-kcal_100g":10}}}"#.utf8)))
        XCTAssertNil(FoodBarcode.item(from: Data(#"{"status":1,"product":{"product_name":"Tea","nutriments":{}}}"#.utf8)))
        XCTAssertNil(FoodBarcode.item(from: Data("not json".utf8)))
    }
}
