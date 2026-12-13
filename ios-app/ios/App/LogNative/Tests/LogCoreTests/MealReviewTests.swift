import XCTest
@testable import LogCore

final class MealReviewTests: XCTestCase {
    private func scanned(_ label: [String: Any]) throws -> MealItem {
        let product = try XCTUnwrap(FoodBarcode.product(from: label))
        return try XCTUnwrap(FoodBarcode.item(from: product))
    }

    func testScannedPortionRecalculatesFromPackageAndKeepsOverrides() throws {
        var row = try scanned(FoodBarcodeTests.nutella)
        XCTAssertEqual(row.portionUnits, ["g"])
        row.quantity = "50 g"
        XCTAssertEqual(try XCTUnwrap(row.payload["calories"] as? Double), 269.5, accuracy: 0.5)
        XCTAssertEqual(row.proteinG, 3.2)
        XCTAssertEqual(row.carbsG, 28.8)
        XCTAssertEqual(row.fiberG, 0)
        row.edit(.protein, value: 8)
        row.quantity = "25 g"
        XCTAssertEqual(row.calories, 135)
        XCTAssertEqual(row.proteinG, 8)
        row.quantity = "100 g"
        XCTAssertEqual(row.calories, 539)
        row.restoreLabel()
        XCTAssertEqual(row.proteinG, 6.3)
        XCTAssertTrue(row.edited.isEmpty)
        row.quantity = "one handful"
        XCTAssertTrue(row.invalidPortion)
        XCTAssertNil(row.payload["calories"])
    }

    func testServingConversionRetainsNutritionAndRejectsWrongUnits() throws {
        var row = try scanned(FoodBarcodeTests.cola)
        XCTAssertEqual(row.portionUnits, ["ml", "serving"])
        XCTAssertEqual(row.portionAmount, "1")
        row.changeUnit("ml")
        XCTAssertEqual(row.quantity, "330 ml")
        XCTAssertEqual(row.calories, 140)
        row.quantity = "165 ml"
        row.changeUnit("serving")
        XCTAssertEqual(row.portionAmount, "0.5")
        XCTAssertEqual(row.calories, 70)
        row.quantity = "2 serving"
        XCTAssertEqual(row.calories, 280)
        XCTAssertNil(row.fiberG)
        row.quantity = "2 g"
        XCTAssertTrue(row.invalidPortion)
        XCTAssertNil(row.calories)
    }

    func testPlainWeightLabelCanSwitchUnitsInBothDirections() throws {
        var row = try scanned(["code":"1", "product_name":"Bar", "serving_quantity":30,
                               "nutriments":["energy-kcal_100g":400]])
        XCTAssertEqual(row.portionUnit, "g")
        XCTAssertEqual(row.portionAmount, "30")
        row.changeUnit("serving")
        XCTAssertEqual(row.portionAmount, "1")
        row.changeUnit("g")
        XCTAssertEqual(row.portionUnit, "g")
        XCTAssertEqual(row.calories, 120)
    }

    func testServingWithoutWeightUsesOnlyServings() throws {
        var row = try scanned(["code":"1", "product_name":"Bar", "nutriments":["energy-kcal_serving":140]])
        XCTAssertEqual(row.portionUnits, ["serving"])
        row.quantity = "0,5 serving"
        XCTAssertEqual(row.calories, 70)
        row.quantity = "0 serving"
        XCTAssertTrue(row.invalidPortion)
        row.quantity = "50 g"
        XCTAssertNil(row.calories)
    }

    func testEstimateNumbersRejectRangesNegativesBooleansAndAmbiguousUnits() throws {
        let reply = MealAI.parse(#"{"items":[{"item":"A","calories":"250 kcal","protein_g":"12,5 g","carbs_g":"-20","fat_g":"10–12 g","fiber_g":false},{"item":"B","calories":"1,500","protein_g":2000,"carbs_g":"12 mg","fat_g":"2.5 grams","fiber_g":0}]}"#)
        let a = try XCTUnwrap(reply.items.first), b = try XCTUnwrap(reply.items.last)
        XCTAssertEqual(a.calories, 250)
        XCTAssertEqual(a.proteinG, 12.5)
        XCTAssertNil(a.carbsG)
        XCTAssertNil(a.fatG)
        XCTAssertNil(a.fiberG)
        XCTAssertNil(b.calories)
        XCTAssertNil(b.proteinG)
        XCTAssertNil(b.carbsG)
        XCTAssertEqual(b.fatG, 2.5)
        XCTAssertEqual(b.fiberG, 0)
        XCTAssertTrue(a.incomplete)
        XCTAssertNil(MealItem.total(.calories, in: reply.items))
    }

    func testEstimateAppliesToLatestDraftAndUndoPreservesScansAndEdits() throws {
        var draft = MealDraft()
        draft.items = [try scanned(FoodBarcodeTests.cola)]
        let estimate = MealAI.parse(#"{"meal_type":"lunch","items":[{"item":"Toast","calories":120}]}"#)
        draft.items[0].quantity = "165 ml"
        draft.items.append(MealItem(item: "Jam", calories: 50))
        draft.mealType = "breakfast"
        let before = draft.items
        draft.use(estimate, replacing: false)
        XCTAssertEqual(draft.items.count, 3)
        XCTAssertEqual(draft.mealType, "breakfast")
        XCTAssertEqual(MealItem.total(.calories, in: draft.items), 240)
        draft.undo()
        XCTAssertEqual(draft.items, before)
        XCTAssertFalse(draft.usedAI)
        draft.use(estimate, replacing: true)
        XCTAssertEqual(draft.items, estimate.items)
        draft.undo()
        XCTAssertEqual(draft.items, before)
        draft.use(estimate, replacing: false)
        draft.items[0].quantity = "330 ml"
        XCTAssertFalse(draft.canUndo, "Undo must not discard a subsequent edit")
        draft.undo()
        XCTAssertEqual(draft.items.first?.calories, 140)
    }
}
