// The proteinFeedings cases are ported from openNutrition by Duarte Santos
// (https://github.com/DuarteSantos8/openNutrition), tests/unit/training.test.ts.
// openNutrition, Copyright (C) 2026 Duarte Santos, is licensed under the GNU AGPL v3.0 or later.
// This file is a work based on it and is under the same licence.

import XCTest
@testable import LogCore
@testable import LogUI

final class ProteinMealsTests: XCTestCase {
    func decode<T: Decodable>(_ json: String) throws -> T {
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(T.self, from: Data(json.utf8))
    }

    func testFeedingsMatchOpenNutrition() {
        XCTAssertEqual(ProteinMeals.feedings([30, 10, 45, 29], weightKg: 75), .init(per: 30, count: 2, goal: 4))
        XCTAssertEqual(ProteinMeals.feedings([22, 21], weightKg: 40), .init(per: 20, count: 2, goal: 4))
        XCTAssertEqual(ProteinMeals.feedings([40], weightKg: nil, proteinTarget: 160).per, 40)
        XCTAssertEqual(ProteinMeals.feedings([40], weightKg: nil).per, 25)
        XCTAssertEqual(ProteinMeals.feedings([], weightKg: 70, slots: 3).goal, 3)
        XCTAssertEqual(ProteinMeals.feedings([60], weightKg: 180).per, 72, "no upper cap")
    }

    func testItemsInTheSameMealAddUp() throws {
        let day: [Meal] = try decode(#"""
        [{"eaten_at":"2026-11-24T08:00:00-06:00","meal_type":"breakfast","item":"Eggs","protein_g":20},
         {"eaten_at":"2026-11-24T08:05:00-06:00","meal_type":"breakfast","item":"Greek yogurt","protein_g":18},
         {"eaten_at":"2026-11-24T12:30:00-06:00","meal_type":"Lunch","item":"Salad","protein_g":12},
         {"eaten_at":"2026-11-24T19:00:00-06:00","item":"Salmon","protein_g":45},
         {"eaten_at":"2026-11-24T22:30:00-06:00","meal_type":"snack","item":"Shake","protein_g":40}]
        """#)
        let p = try XCTUnwrap(ProteinMeals.make(meals: day, weightLb: 200, proteinTarget: 180))
        XCTAssertEqual(p.perMeal, 36, "200 lb = 90.7 kg x 0.4 = 36.3; the weight wins over the target")
        XCTAssertEqual(p.parts.map(\.label), ["Breakfast", "Lunch", "Dinner", "Snacks"])
        XCTAssertEqual(p.parts.map(\.protein), [38, 12, 45, 40])
        XCTAssertEqual(p.parts.map(\.hit), [true, false, true, true])
        XCTAssertEqual(p.hits, 3)
        XCTAssertEqual(p.goal, 4)
        XCTAssertEqual(ProteinMealsLine.title, "Protein meals")
        XCTAssertEqual(ProteinMealsLine.count(p), "3 of 4")
        XCTAssertEqual(ProteinMealsLine.footnote(p),
                       "A meal counts from 36 g. Spread over the day, protein builds more than one big dinner.")
    }

    func testNoWeightUsesAQuarterOfTheTargetAndLiftDayAddsANudge() throws {
        let day: [Meal] = try decode(#"""
        [{"eaten_at":"2026-11-24T12:30:00-06:00","meal_type":"lunch","item":"Chicken","protein_g":32},
         {"eaten_at":"2026-11-24T15:00:00-06:00","meal_type":"snack","item":"Bar","protein_g":10}]
        """#)
        let p = try XCTUnwrap(ProteinMeals.make(meals: day, weightLb: nil, proteinTarget: 120, lifted: true))
        XCTAssertEqual(p.perMeal, 30)
        XCTAssertEqual(ProteinMealsLine.count(p), "1 of 4")
        XCTAssertEqual(ProteinMealsLine.footnote(p),
                       "A meal counts from 30 g. Spread over the day, protein builds more than one big dinner. "
                       + "Lift day: make one of them soon after training.")
    }

    func testCountStopsAtTheGoalAndTheLiftNudgeGoesOnceItIsMet() throws {
        let day: [Meal] = try decode(#"""
        [{"eaten_at":"2026-11-24T07:00:00-06:00","meal_type":"breakfast","item":"A","protein_g":40},
         {"eaten_at":"2026-11-24T10:00:00-06:00","meal_type":"brunch","item":"B","protein_g":40},
         {"eaten_at":"2026-11-24T12:00:00-06:00","meal_type":"lunch","item":"C","protein_g":40},
         {"eaten_at":"2026-11-24T19:00:00-06:00","meal_type":"dinner","item":"D","protein_g":40},
         {"eaten_at":"2026-11-24T21:00:00-06:00","meal_type":"snack","item":"E","protein_g":40}]
        """#)
        let p = try XCTUnwrap(ProteinMeals.make(meals: day, weightLb: 180, proteinTarget: nil, lifted: true))
        XCTAssertEqual(p.hits, 5)
        XCTAssertEqual(ProteinMealsLine.count(p), "4 of 4")
        XCTAssertFalse(ProteinMealsLine.footnote(p).contains("Lift day"))
    }

    func testNothingWithoutMealsProteinOrAMark() throws {
        let quick: [Meal] = try decode(#"[{"eaten_at":"2026-11-24T12:30:00-06:00","item":"Quick add","calories":400}]"#)
        XCTAssertNil(ProteinMeals.make(meals: quick, weightLb: 200, proteinTarget: 150))
        XCTAssertNil(ProteinMeals.make(meals: [], weightLb: 200, proteinTarget: 150))
        let lunch: [Meal] = try decode(#"[{"eaten_at":"2026-11-24T12:30:00-06:00","item":"Chicken","protein_g":35}]"#)
        XCTAssertNil(ProteinMeals.make(meals: lunch, weightLb: nil, proteinTarget: nil), "no weight and no target")
        XCTAssertNotNil(ProteinMeals.make(meals: lunch, weightLb: nil, proteinTarget: 150))
    }

    func testLiftDayIsAStrengthWorkoutThatDay() throws {
        let ws: [Workout] = try decode(#"""
        [{"started_at":"2026-11-24T12:00:00-06:00","activity":"traditional strength training"},
         {"started_at":"2026-11-25T12:00:00-06:00","activity":"running"}]
        """#)
        XCTAssertTrue(ProteinMeals.lifted(ws, on: "2026-11-24"))
        XCTAssertFalse(ProteinMeals.lifted(ws, on: "2026-11-25"))
        XCTAssertFalse(ProteinMeals.lifted([], on: "2026-11-24"))
    }

    func testDemoDayHasALine() throws {
        let d = LogCoreTests.dashboard
        let meals = Analytics.meals(on: "2026-11-24", d)
        let lb = Analytics.smoothWeights(d).last?.trend
        let p = try XCTUnwrap(ProteinMeals.make(meals: meals, weightLb: lb, proteinTarget: Analytics.targets(d).protein))
        XCTAssertFalse(p.parts.isEmpty)
        XCTAssertGreaterThanOrEqual(p.perMeal, 20)
        XCTAssertEqual(p.goal, 4)
    }
}
