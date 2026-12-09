import XCTest
@testable import LogCore

final class LogCoreTests: XCTestCase {
    static var dashboard: Dashboard = {
        let url = Bundle.module.url(forResource: "demo", withExtension: "json", subdirectory: "Fixtures")!
        return try! Dashboard.decode(Data(contentsOf: url))
    }()
    let clock = LogTime.parse("2026-11-24T23:20:00-06:00")!

    func testDecodesEverySection() {
        let d = Self.dashboard
        XCTAssertEqual(d.weights.count, 128)
        XCTAssertFalse(d.meals.isEmpty)
        XCTAssertFalse(d.dailyHealth.isEmpty)
        XCTAssertEqual(d.healthMetrics.count, 10)
        XCTAssertEqual(d.protocols.count, 2)
        XCTAssertEqual(d.dosePlan.count, 14)
        XCTAssertEqual(d.profile?.heightIn, 70)
        XCTAssertEqual(d.doses.last?.doseMg, 3)
    }

    func testProgressPhotoDecodes() throws {
        let json = """
        {"as_of":"2026-11-24T23:20:00-06:00","progress_photos":[{"id":"p1","taken_at":"2026-11-18T14:00:00Z","day":"2026-11-18","weight_lb":"241.4","weight_id":"11111111-1111-4111-8111-111111111111","url":"https://example.test/p.jpg"}]}
        """.data(using: .utf8)!
        let d = try Dashboard.decode(json)
        XCTAssertEqual(d.progressPhotos.count, 1)
        XCTAssertEqual(d.progressPhotos[0].day, "2026-11-18")
        XCTAssertEqual(d.progressPhotos[0].weightLb ?? 0, 241.4, accuracy: 0.001)
        XCTAssertEqual(d.progressPhotos[0].weightId, "11111111-1111-4111-8111-111111111111")
        XCTAssertEqual(d.progressPhotos[0].url, "https://example.test/p.jpg")
        XCTAssertEqual(d.meals.count, 0)
    }

    func testTimeKeys() {
        XCTAssertEqual(LogTime.dayKey(LogTime.parse("2026-11-25T05:20:00Z")!), "2026-11-24")
        XCTAssertEqual(LogTime.monday("2026-11-24"), "2026-11-23")
        XCTAssertEqual(LogTime.shift("2026-03-07", 2), "2026-03-09")
        XCTAssertEqual(LogTime.dayDiff("2026-12-06", "2026-11-24"), 12)
        XCTAssertEqual(LogTime.parse("2026-11-25T08:01:39.736092+00:00")?.timeIntervalSince1970 ?? 0, 1795593699.736092, accuracy: 0.001)
        XCTAssertEqual(LogTime.parse("2026-11-25 08:01:39.736092+00")?.timeIntervalSince1970 ?? 0, 1795593699.736092, accuracy: 0.001)
        XCTAssertEqual(LogTime.parse("2026-11-23T18:36:41-06:00"), LogTime.parse("2026-11-24T00:36:41Z"))
        XCTAssertEqual(LogTime.shortDate(key: "2026-11-24"), "Nov 24")
    }

    /// A fixed "CT" / "Central" label is wrong once the clock follows the person's zone.
    func testTimeLabelFollowsZone() {
        let original = LogTime.zone
        defer { LogTime.use(zone: original) }
        let winter = LogTime.parse("2026-11-24T14:30:00Z")!
        let summer = LogTime.parse("2026-07-15T18:30:00Z")!

        LogTime.use(zone: TimeZone(identifier: "America/Chicago")!)
        XCTAssertTrue(LogTime.time(winter).hasPrefix("8:30"))
        XCTAssertEqual(LogTime.timeWithZone(winter), LogTime.time(winter) + " CT")
        XCTAssertTrue(LogTime.time(summer).hasPrefix("1:30"))
        XCTAssertEqual(LogTime.timeWithZone(summer), LogTime.time(summer) + " CT")
        XCTAssertEqual(LogTime.zoneName, "Central")

        LogTime.use(zone: TimeZone(identifier: "America/Los_Angeles")!)
        XCTAssertTrue(LogTime.time(winter).hasPrefix("6:30"))
        XCTAssertEqual(LogTime.timeWithZone(winter), LogTime.time(winter) + " PT")
        XCTAssertNotEqual(LogTime.timeWithZone(winter), LogTime.time(winter) + " CT")
        XCTAssertEqual(LogTime.zoneName, "Pacific")

        LogTime.use(zone: TimeZone(identifier: "America/New_York")!)
        XCTAssertTrue(LogTime.time(winter).hasPrefix("9:30"))
        XCTAssertEqual(LogTime.timeWithZone(winter), LogTime.time(winter) + " ET")
        XCTAssertEqual(LogTime.zoneName, "Eastern")
    }

    func testWeightTrend() {
        let sm = Analytics.smoothWeights(Self.dashboard)
        XCTAssertEqual(sm.count, 128)
        XCTAssertEqual(sm.last!.trend, 241.00383544877727, accuracy: 1e-9)
        XCTAssertEqual(Analytics.trendRate(sm, days: 28)!, -1.4504321324328018, accuracy: 1e-9)
    }

    func testDrugLevel() {
        let d = Self.dashboard
        XCTAssertEqual(Analytics.remaining(at: clock, doses: d.doses, protocols: d.protocols), 2.926036254935489, accuracy: 1e-9)
    }

    func testPlanTotalsTargets() {
        let d = Self.dashboard
        let next = Analytics.nextPlanned(d, now: clock)
        XCTAssertEqual(next?.plannedOn, "2026-11-29")
        XCTAssertEqual(next?.doseMg, 3)
        XCTAssertFalse(Analytics.planIsOverdue(next!, now: clock))
        let t = Analytics.totals(on: "2026-11-24", d)
        XCTAssertEqual(t?.calories, 1615)
        XCTAssertEqual(t?.proteinG, 62)
        XCTAssertNil(Analytics.targets(d).calories)
    }

    func testReminderSettingsRoundTrip() {
        let name = "log.reminders.tests"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let saved = ReminderSettings(shot: true, checkin: true, weighIn: false, shotPromptDismissed: true)
        saved.save(defaults)
        XCTAssertEqual(ReminderSettings.load(defaults), saved)
        let legacy = Data(#"{"shot":true,"shotHour":9,"shotMinute":30}"#.utf8)
        defaults.set(legacy, forKey: ReminderSettings.storageKey)
        XCTAssertTrue(ReminderSettings.load(defaults).shot)
        let six = ReminderSettings.clock(18, 0)
        XCTAssertTrue(six.hasPrefix("6:00") && six.contains("PM"), six)
        defaults.removePersistentDomain(forName: name)
    }

    func testHabitRemindersAndDateOnlyPlan() throws {
        let open = try Self.planDashboard(doses: "[]")
        let evening = LogTime.parse("2026-11-24T23:20:00-06:00")!
        XCTAssertTrue(ReminderPlanner.requests(open, settings: ReminderSettings(), now: evening).isEmpty)

        let daily = ReminderSettings(checkin: true, weighIn: true)
        let habits = ReminderPlanner.requests(open, settings: daily, now: evening)
        // One reminder per day ahead; tonight's 6 PM check-in time has already passed.
        let checkins = habits.filter { $0.route == "checkin" }
        let weighs = habits.filter { $0.route == "weigh" }
        XCTAssertEqual(checkins.first?.id, "log.checkin.2026-11-25")
        XCTAssertEqual(checkins.count, ReminderPlanner.habitDays - 1)
        XCTAssertEqual(weighs.first?.id, "log.weigh.2026-11-25")
        XCTAssertEqual(Set(checkins.map(\.hour)), [18])
        XCTAssertEqual(Set(weighs.map(\.hour)), [8])
        // A day that's already done gets no reminder.
        let morning = LogTime.parse("2026-11-24T06:00:00-06:00")!
        let done = try Dashboard.decode(Data(#"{"weights":[{"measured_at":"2026-11-24T05:30:00-06:00","weight_lb":238}]}"#.utf8))
        let todayWeigh = ReminderPlanner.requests(done, settings: daily, now: morning).filter { $0.route == "weigh" }
        XCTAssertEqual(todayWeigh.first?.day, "2026-11-25")
        XCTAssertEqual(ReminderPlanner.requests(open, settings: daily, now: morning).first { $0.route == "weigh" }?.day, "2026-11-24")
        XCTAssertTrue(habits.allSatisfy { $0.day != nil })

        XCTAssertTrue(ReminderPlanner.requests(open, settings: ReminderSettings(shot: true), now: evening).isEmpty)

    }

    private static func planDashboard(doses: String) throws -> Dashboard {
        let json = """
        {"doses":\(doses),"dose_plan":[{"planned_on":"2026-11-29","compound":"tirzepatide","dose_mg":3},{"planned_on":"2026-12-06","compound":"retatrutide","dose_mg":2,"units":20}]}
        """
        return try Dashboard.decode(Data(json.utf8))
    }
}
