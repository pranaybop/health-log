import XCTest
@testable import LogCore

final class HevyHistoryTests: XCTestCase {
    func testPaginatedHistoryAndWorkingSets() async throws {
        let old = workout(id: "old", day: "2026-11-20", kg: 50)
        let new = workout(id: "new", day: "2026-11-25", kg: 60)
        let result = try await HevyHistory.fetchPages { page in
            if page == 1 { return Data(#"{"page_count":2,"workouts":[\#(old)]}"#.utf8) }
            XCTAssertEqual(page, 2)
            return Data(#"{"page_count":2,"workouts":[\#(old),\#(new)]}"#.utf8)
        }
        XCTAssertEqual(result.map(\.id), ["new", "old"])
        let lift = try XCTUnwrap(HevyHistory.lifts(result).first)
        XCTAssertEqual(lift.title, "Leg Press")
        XCTAssertEqual(lift.sets.map(\.reps), [10, 10])
        XCTAssertEqual(try XCTUnwrap(lift.sets.first).weightLb, 132.277, accuracy: 0.01)
    }

    func testMatchingStrengthSessionCountsOnceAndKeepsSeparateWorkouts() async throws {
        let source = workout(id: "hevy", day: "2026-11-25", kg: 60)
        let hevy = try await HevyHistory.fetchPages { _ in
            Data(#"{"page_count":1,"workouts":[\#(source)]}"#.utf8)
        }
        let log = try Dashboard.decode(Data("""
        {"workouts":[
          {"id":"apple","started_at":"2026-11-25T18:03:00Z","ended_at":"2026-11-25T18:47:00Z","activity":"traditional strength training","source":"apple_health"},
          {"id":"manual-copy","started_at":"2026-11-25T18:01:00Z","duration_min":45,"activity":"traditional strength training","source":"Hevy"},
          {"id":"cardio","started_at":"2026-11-25T18:03:00Z","duration_min":40,"activity":"running","source":"apple_health"},
          {"id":"next","started_at":"2026-11-25T18:35:00Z","duration_min":40,"activity":"traditional strength training","source":"apple_health"}
        ]}
        """.utf8))
        XCTAssertEqual(HevyHistory.unmatchedWorkouts(log.workouts, hevy: hevy).compactMap(\.id), ["cardio", "next"])
    }

    private func workout(id: String, day: String, kg: Int) -> String {
        """
        {"id":"\(id)","title":"Strength A","start_time":"\(day)T18:00:00Z","end_time":"\(day)T18:45:00Z","exercises":[
          {"exercise_template_id":"leg-press","title":"Leg Press","sets":[
            {"type":"warmup","weight_kg":90,"reps":2},
            {"type":"normal","weight_kg":\(kg),"reps":6},
            {"type":"normal","weight_kg":\(kg),"reps":10}
          ]}
        ]}
        """
    }
}
