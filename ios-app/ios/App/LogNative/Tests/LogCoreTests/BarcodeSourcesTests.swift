import XCTest
@testable import LogCore

final class BarcodeSourcesTests: XCTestCase {
    private func json(_ s: String) -> Data { Data(s.utf8) }

    func testUsesSameBarcodeAndNeverSearchesAmbiguousAliases() throws {
        let code = try XCTUnwrap(FoodBarcode.normalize("036000291452"))
        XCTAssertEqual(BarcodeSources.queries(code), ["036000291452", "0036000291452", "00036000291452"])
        XCTAssertTrue(BarcodeSources.matches("00036000291452", code))
        XCTAssertFalse(BarcodeSources.matches("036000291453", code))
        let compressed = try XCTUnwrap(FoodBarcode.normalize("04252614", hint: .upcE))
        XCTAssertTrue(BarcodeSources.matches("042100005264", compressed))
        XCTAssertFalse(BarcodeSources.queries(compressed).contains("04252614"))
        let ean = try XCTUnwrap(FoodBarcode.normalize("96385074", hint: .ean8))
        XCTAssertEqual(BarcodeSources.queries(ean), ["96385074"])
        XCTAssertFalse(BarcodeSources.matches("0000096385074", ean))
    }

    func testSearchUsesBrandedEndpointAndNoCredentialInURL() throws {
        let r = try XCTUnwrap(BarcodeSources.searchRequest("036000291452"))
        let url = try XCTUnwrap(r.url)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.nal.usda.gov")
        XCTAssertEqual(url.path, "/fdc/v1/foods/search")
        let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Set(fields.map(\.name)), ["query", "dataType", "pageSize", "sortBy", "sortOrder"])
        XCTAssertEqual(fields.first { $0.name == "dataType" }?.value, "Branded")
        XCTAssertNil(BarcodeSources.searchRequest("036000291452?injected"))
    }

    func testRecentExactMatchWinsOverSimilarItems() throws {
        let code = try XCTUnwrap(FoodBarcode.normalize("036000291452"))
        let results = json(#"""
        {"foods":[
            {"dataType":"Branded","fdcId":101,"gtinUpc":"4006381333931"},
            {"dataType":"Foundation","fdcId":102,"gtinUpc":"036000291452"},
            {"dataType":"Branded","fdcId":103,"gtinUpc":"0036000291452"},
            {"dataType":"Branded","fdcId":104,"gtinUpc":"036000291452"}
        ]}
        """#)
        XCTAssertEqual(try BarcodeSources.matchID(results, code: code), 103)
        XCTAssertNil(try BarcodeSources.matchID(json(#"{"foods":[]}"#), code: code))
        XCTAssertThrowsError(try BarcodeSources.matchID(json("[]"), code: code))
    }

    func testUSDALabelIsPerServingAndMissingDoesNotMeanZero() throws {
        let code = try XCTUnwrap(FoodBarcode.normalize("036000291452"))
        let data = json(#"""
        {"dataType":"Branded","description":"Test shake","gtinUpc":"036000291452","brandName":"ABC",
         "servingSizeUnit":"mL","servingSize":250,"labelNutrients":{
             "calories":{"value":150},"carbohydrates":{"value":10},"protein":{"value":20},
             "fiber":{"value":0},"fat":{"value":false}
         }}
        """#)
        let product = try BarcodeSources.fromUSDA(data, code: code)
        XCTAssertEqual(product.nutrients.energy, 60)
        XCTAssertEqual(product.nutrients.protein, 8)
        XCTAssertEqual(product.nutrients.fibre, 0)
        XCTAssertNil(product.nutrients.fat)
        var row = try XCTUnwrap(FoodBarcode.item(from: product))
        XCTAssertEqual(row.quantity, "250 ml")
        XCTAssertEqual(row.calories, 150)
        row.quantity = "0.5 serving"
        XCTAssertEqual(row.calories, 75)
        XCTAssertEqual(row.proteinG, 10)
        let other = try XCTUnwrap(FoodBarcode.normalize("4006381333931"))
        XCTAssertThrowsError(try BarcodeSources.fromUSDA(data, code: other)) {
            XCTAssertEqual($0 as? BarcodeSources.Failure, .missing)
        }
    }

    func testUnknownServingUnitIsNeverTreatedAsGramsAndNoCaloriesIsIncomplete() throws {
        let code = try XCTUnwrap(FoodBarcode.normalize("036000291452"))
        let data = json(#"""
        {"dataType":"Branded","description":"Test bar","gtinUpc":"036000291452",
         "servingSizeUnit":"piece","servingSize":2,"labelNutrients":{"calories":{"value":180}}}
        """#)
        let p = try BarcodeSources.fromUSDA(data, code: code)
        XCTAssertEqual(p.basisUnit, "serving")
        XCTAssertEqual(FoodBarcode.item(from: p)?.portionUnits, ["serving"])
        let bad = json(#"{"dataType":"Branded","gtinUpc":"036000291452","description":"Test","labelNutrients":{"calories":{"value":-1}}}"#)
        XCTAssertThrowsError(try BarcodeSources.fromUSDA(bad, code: code)) {
            XCTAssertEqual($0 as? BarcodeSources.Failure, .incomplete)
        }
    }

    func testLocalLabelIsScopedAndScalesFromOriginalValues() throws {
        let code = try XCTUnwrap(FoodBarcode.normalize("036000291452"))
        let alias = try XCTUnwrap(FoodBarcode.normalize("0036000291452"))
        XCTAssertEqual(BarcodeSources.slot("one", for: code), BarcodeSources.slot("one", for: alias))
        XCTAssertNotEqual(BarcodeSources.slot("one", for: code), BarcodeSources.slot("two", for: code))
        XCTAssertNotEqual(BarcodeSources.slot("one", for: code), BarcodeSources.slot("one"))
        XCTAssertFalse(BarcodeSources.hasKey(scope: "demo"))
        var p = PackageLabel()
        p.name = "Example"
        p.size = 50
        p.calories = 200
        p.carbs = 24
        let product = try XCTUnwrap(p.product)
        XCTAssertEqual(product.nutrients.energy, 400)
        XCTAssertEqual(product.nutrients.carbohydrate, 48)
        XCTAssertNil(product.nutrients.protein)
        XCTAssertFalse(BarcodeSources.save(p, code: code, scope: "demo"))
        p.size = 0
        XCTAssertNil(p.product)
        p.size = .infinity
        XCTAssertNil(p.product)
        p.size = 20
        p.fiber = -1
        XCTAssertNil(p.product)
    }

    func testNetworkErrorsAreDifferentFromMissingData() throws {
        try BarcodeSources.check(status: 200, usda: true)
        let errors: [(Int, BarcodeSources.Failure)] = [
            (404, .missing), (401, .rejected), (403, .rejected), (429, .tooMany),
            (302, .unavailable), (503, .unavailable)
        ]
        for (status, issue) in errors {
            XCTAssertThrowsError(try BarcodeSources.check(status: status, usda: true)) {
                XCTAssertEqual($0 as? BarcodeSources.Failure, issue)
            }
        }
        XCTAssertThrowsError(try BarcodeSources.check(status: 401, usda: false)) {
            XCTAssertEqual($0 as? BarcodeSources.Failure, .unavailable)
        }
    }
}
