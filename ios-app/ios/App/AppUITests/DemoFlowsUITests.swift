import XCTest
import Network

/// UI tests on the made-up log. `-demo` loads `demo.json` from the app bundle (Debug only)
/// through `LogStore.loadDemo`, so nothing here touches the network or HealthKit.
/// `-now` freezes the clock. `-scriptedReminders` grants or denies notification permission
/// in the app and records the scheduled ids, so these tests never show a system alert.
final class DemoFlowsUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testSleepSummaryOpensSleepDetailSheet() {
        let app = launch("today", ["-now", "2026-11-24T14:30:00-06:00"])
        waitHittable(app.buttons["Sleep"]).tap()
        XCTAssertTrue(app.navigationBars["Sleep & recovery"].waitForExistence(timeout: 8))
        waitHittable(app.buttons["Done"]).tap()
        XCTAssertTrue(app.tabBars.buttons["Today"].isSelected)
    }

    func testTodayWeightDetailsExpand() {
        let app = launch("today", ["-now", "2026-11-24T23:20:00-06:00", "-scrollTo", "progress"])
        let details = app.buttons["today.weight.details"].firstMatch
        waitHittable(details).tap()
        XCTAssertTrue(app.staticTexts["To goal"].firstMatch.waitForExistence(timeout: 8))
    }

    func testTodayQuickActionsOpenLoggingForms() {
        let app = launch("today", ["-now", "2026-11-24T14:30:00-06:00"])
        XCTAssertTrue(app.buttons["quick.meal"].isHittable)
        waitHittable(app.buttons["quick.checkin"]).tap()
        XCTAssertTrue(app.navigationBars["Today’s check-in"].waitForExistence(timeout: 8))
        waitHittable(app.buttons["Cancel"]).tap()
        waitHittable(app.buttons["quick.weigh"]).tap()
        XCTAssertTrue(app.textFields["weigh.weight"].waitForExistence(timeout: 8))
    }

    func testMealCollapseSurvivesProteinSortAndRankedFoodOpensEditor() {
        let app = launch("today", ["-now", "2026-11-24T21:30:00-06:00", "-scrollTo", "meals"])
        let lunch = app.buttons["meals.group.lunch"]
        let bowl = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Chicken burrito bowl")).firstMatch
        let oats = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Oatmeal with berries")).firstMatch
        waitHittable(lunch).tap()
        XCTAssertTrue(lunch.label.contains("38 g protein"))
        XCTAssertTrue(bowl.waitForNonExistence(timeout: 3))
        XCTAssertTrue(oats.exists)
        waitHittable(app.buttons["Most protein"]).tap()
        XCTAssertTrue(bowl.waitForExistence(timeout: 5))
        XCTAssertLessThan(bowl.frame.minY, oats.frame.minY)
        waitHittable(app.buttons["By meal"]).tap()
        XCTAssertTrue(lunch.waitForExistence(timeout: 5))
        XCTAssertFalse(bowl.exists)
        waitHittable(lunch).tap()
        XCTAssertTrue(bowl.waitForExistence(timeout: 5))
        waitHittable(app.buttons["Most protein"]).tap()
        waitHittable(bowl).tap()
        XCTAssertTrue(app.navigationBars["Edit meal"].waitForExistence(timeout: 8))
    }

    func testVisitCardCanBeOpenedWhenEnabled() {
        let app = launch("today", ["-now", "2026-11-24T14:30:00-06:00", "-log.prefs.showTodayOffice", "NO"])
        waitHittable(app.buttons["Account"]).tap()
        reveal(app.buttons["settings.link.customize"], in: app).tap()
        let toggle = reveal(app.switches["settings.today.office"], in: app)
        let link = app.buttons["settings.link.visits"]
        XCTAssertFalse(turnedOn(toggle))
        reveal(link, in: app).tap()
        XCTAssertTrue(app.navigationBars["Visit times"].waitForExistence(timeout: 8))
        let heading = app.staticTexts.matching(NSPredicate(format: "label == %@", "Office, home and gym")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        app.navigationBars["Visit times"].buttons.firstMatch.tap()
        reveal(toggle, in: app).tap()
        XCTAssertTrue(turnedOn(toggle))
        waitHittable(app.navigationBars["Layout & sensors"].buttons.firstMatch).tap()
        waitHittable(app.buttons["Done"]).tap()
        _ = reveal(heading, in: app)
        waitHittable(app.buttons["Account"]).tap()
        reveal(app.buttons["settings.link.customize"], in: app).tap()
        reveal(toggle, in: app).tap()
        XCTAssertFalse(turnedOn(toggle))
    }

    func testHealthSyncPanelStaysOffOnDemoData() {
        let app = launch("log")
        waitHittable(app.buttons["Account"]).tap()
        reveal(app.buttons["settings.link.sources"], in: app).tap()
        let status = reveal(app.staticTexts["health.status"], in: app)
        XCTAssertEqual(status.label, "Apple Health sync is off in demo mode.")

        let sync = app.buttons["health.sync"]
        let backfill = app.buttons["health.backfill"]
        XCTAssertTrue(sync.exists)
        XCTAssertFalse(sync.isEnabled)
        XCTAssertEqual(sync.label, "Sync the last 30 days")
        XCTAssertTrue(backfill.exists)
        XCTAssertFalse(backfill.isEnabled)
        XCTAssertEqual(backfill.label, "Backfill history")
    }

    func testDoseEntryOffersSaveAndCancelBeforeRecording() {
        let app = launch("meds", ["-now", "2026-11-24T14:30:00-06:00"])
        waitHittable(app.buttons["meds.logDose"]).tap()
        let bar = app.navigationBars["Log a dose"]
        XCTAssertTrue(bar.waitForExistence(timeout: 8))
        XCTAssertFalse(bar.buttons["Done"].exists)
        XCTAssertTrue(waitHittable(app.buttons["dose.save"]).isHittable)
        waitHittable(bar.buttons["Cancel"]).tap()
        XCTAssertTrue(app.buttons["meds.logDose"].waitForExistence(timeout: 8))
    }

    func testMissedDoseShowsOverdueAndCanBeSkipped() {
        let app = launch("meds", [
            "-now", "2026-11-30T08:00:00-06:00",
            "-scrollTo", "plan",
            "-scriptedReminders",
        ])
        let past = app.staticTexts["dose.plan.unlogged"].firstMatch
        waitHittable(past)
        XCTAssertTrue(past.label.contains("Nov 29"), past.label)
        let next = app.staticTexts["dose.plan.next"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertTrue(next.label.contains("Dec 6"), next.label)
        let skip = app.buttons["dose.skip"]
        waitHittable(skip)
        skip.tap()
        let message = app.staticTexts["form.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        XCTAssertEqual(message.label, "Skipped the planned dose.")
    }

    func testRecordingTodaysDoseAdvancesSiteAndKeepsTheTabCompact() {
        let app = launch("meds", ["-now", "2026-11-29T08:00:00-06:00"])
        XCTAssertFalse(app.buttons["meds.vials.add"].exists)
        XCTAssertTrue(app.buttons["meds.chooseSite"].label.contains("Right love handle"))
        waitHittable(app.buttons["Record as taken"]).tap()
        XCTAssertTrue(app.staticTexts["meds.today.status"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["meds.today.status"].label, "Taken today")
        XCTAssertFalse(app.buttons["Record as taken"].exists)
        XCTAssertEqual(app.staticTexts["meds.nextSite"].label, "Next site · Lower right belly")
        waitHittable(app.buttons["meds.section.vials"]).tap()
        XCTAssertTrue(app.buttons["meds.vials.add"].waitForExistence(timeout: 8))
    }

    func testMedsShortcutsOpenDetailsAndReturnToSummary() {
        let app = launch("meds", ["-now", "2026-11-22T18:00:00-06:00"])
        for (section, title) in [("sites", "Injection sites"), ("level", "Active level"), ("history", "History & protocols")] {
            waitHittable(app.buttons["meds.section." + section]).tap()
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.waitForExistence(timeout: 8))
            waitHittable(bar.buttons.firstMatch).tap()
            XCTAssertTrue(app.staticTexts["meds.today.status"].waitForExistence(timeout: 8))
        }
    }

    func testActiveLevelShowsBothLoggedCompoundsAfterSwitch() {
        let app = launch("meds", ["-now", "2026-12-06T08:00:00-06:00"])
        waitHittable(app.buttons["Record as taken"]).tap()
        waitHittable(app.buttons["meds.section.level"]).tap()
        let amounts = app.descendants(matching: .any)
        for name in ["tirzepatide", "retatrutide"] {
            let amount = amounts["meds.amount." + name].firstMatch
            XCTAssertTrue(amount.waitForExistence(timeout: 8), name)
            XCTAssertTrue((amount.label + String(describing: amount.value)).contains("mg"))
        }
    }

    func testPlanWeekExpandsToBothIndividualEntries() {
        let app = launch("meds", ["-now", "2026-12-07T12:00:00-06:00", "-scrollTo", "plan"])
        let week = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Week 3 · 2 shots")).firstMatch
        reveal(week, in: app).tap()
        let amount = app.staticTexts["Retatrutide 1.75 mg (17.5 units)"].firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Thu, Dec 10"].firstMatch.exists)
    }

    func testLogFormUsesMatchingSlotForSelectedCompound() {
        let app = launch("meds", ["-now", "2026-12-10T19:01:00-06:00", "-scrollTo", "dose"])
        let picker = app.buttons["Retatrutide"]
        if !picker.exists { waitHittable(app.buttons["Compound"]).tap() }
        waitHittable(picker).tap()
        let mg = app.textFields["Dose (mg)"]
        XCTAssertTrue(mg.waitForExistence(timeout: 8))
        XCTAssertEqual(mg.value as? String, "1.75")
        XCTAssertEqual(app.textFields["Units (optional)"].value as? String, "17.5")
    }

    func testLocalRemindersScheduleWhenPermissionIsGranted() {
        let app = launch("log", [
            "-now", "2026-11-24T23:20:00-06:00",
            "-scriptedReminders",
        ])
        waitHittable(app.buttons["Account"]).tap()
        reveal(app.buttons["settings.link.reminders"], in: app).tap()
        let weigh = app.switches["reminder.weigh"]
        reveal(weigh, in: app).tap()
        var scheduled = waitProbe(app, contains: "log.weigh.2026-11-25")
        XCTAssertFalse(Set(scheduled.split(separator: " ").map(String.init)).contains("log.weigh.2026-11-24"))
        XCTAssertTrue(turnedOn(weigh))

        reveal(app.switches["reminder.checkin"], in: app).tap()
        scheduled = waitProbe(app, contains: "log.checkin.2026-11-25")

        let shot = app.switches["reminder.shot"]
        reveal(shot, in: app).tap()
        scheduled = waitProbe(app, contains: "log.shot.retatrutide.2026-11-29")
        let ids = Set(scheduled.split(separator: " ").map(String.init))
        XCTAssertTrue(ids.contains("log.weigh.2026-11-25"))
        XCTAssertTrue(ids.contains("log.checkin.2026-11-25"))
        XCTAssertTrue(ids.contains("log.shot.retatrutide.2026-11-29"))
        XCTAssertTrue(turnedOn(shot))
        XCTAssertFalse(app.staticTexts["reminders.denied"].exists)
    }

    func testLocalRemindersStayOffWhenPermissionIsDenied() {
        let app = launch("log", [
            "-now", "2026-11-24T23:20:00-06:00",
            "-scriptedReminders",
            "-reminderDenied",
        ])
        waitHittable(app.buttons["Account"]).tap()
        reveal(app.buttons["settings.link.reminders"], in: app).tap()
        let shot = app.switches["reminder.shot"]
        reveal(shot, in: app).tap()
        let denied = app.staticTexts["reminders.denied"]
        XCTAssertTrue(denied.waitForExistence(timeout: 8))
        XCTAssertTrue(denied.label.contains("Notifications are off for Log"))
        XCTAssertFalse(turnedOn(shot))

        let probe = app.staticTexts["reminders.scheduled"]
        XCTAssertTrue(probe.waitForExistence(timeout: 8))
        let text = (probe.value as? String) ?? probe.label
        XCTAssertFalse(text.contains("log."))
    }

    func testWeighInPhotoPromptOnToday() {
        let app = launch("today", ["-now", "2026-11-24T23:20:00-06:00", "-scrollTo", "photo"])
        let prompt = app.staticTexts["today.photo.prompt"]
        waitHittable(prompt)
        XCTAssertTrue(prompt.label.contains("progress photo"), prompt.label)
        waitHittable(app.buttons["today.photo.add"]).tap()
        let offer = app.staticTexts["weigh.photo"]
        XCTAssertTrue(offer.waitForExistence(timeout: 8))
        waitHittable(app.buttons["weigh.camera"]).tap()
        let note = app.staticTexts["weigh.photo.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 8))
        XCTAssertTrue(note.label.contains("available on this device"), note.label)
        waitHittable(app.buttons["weigh.photo.dismiss"]).tap()
        let offerGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == 0"), object: offer)
        XCTAssertEqual(XCTWaiter().wait(for: [offerGone], timeout: 8), .completed)
        waitHittable(app.buttons["today.photo.dismiss"]).tap()
        let promptGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == 0"), object: prompt)
        XCTAssertEqual(XCTWaiter().wait(for: [promptGone], timeout: 8), .completed)
    }

    func testWeighInOffersAPhotoPrompt() {
        let app = launch("log", ["-scrollTo", "weigh", "-now", "2026-11-24T23:20:00-06:00"])
        let field = app.textFields["weigh.weight"]
        waitHittable(field)
        field.tap()
        field.typeText("200")
        if app.keyboards.count > 0 {
            let done = app.buttons["Done"]
            if done.waitForExistence(timeout: 3) { done.tap() }
        }
        let save = app.buttons["weigh.save"]
        waitHittable(save)
        save.tap()

        let photo = app.staticTexts["weigh.photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        XCTAssertEqual(photo.label, "Add a progress photo")
        let message = app.staticTexts["form.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        XCTAssertEqual(message.label, "Logged 200 lb.")
        XCTAssertTrue(app.buttons["weigh.library"].exists)

        waitHittable(app.buttons["weigh.camera"]).tap()
        let note = app.staticTexts["weigh.photo.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 8))
        XCTAssertTrue(note.label.contains("available on this device"), note.label)

        waitHittable(app.buttons["weigh.photo.dismiss"]).tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == 0"), object: photo)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 8), .completed)
    }

    func testSwitchingToLogTabFromTodayDoesNotFreeze() {
        let app = launch("today", ["-now", "2026-11-24T14:30:00-06:00"])
        let logTab = app.tabBars.buttons["Log"]
        waitHittable(logTab)
        logTab.tap()
        let field = app.textFields["weigh.weight"]
        XCTAssertTrue(field.waitForExistence(timeout: 8), "Log tab did not render after tapping from Today")
        let medsTab = app.tabBars.buttons["Meds"]
        waitHittable(medsTab)
        medsTab.tap()
        XCTAssertTrue(app.navigationBars["Meds"].waitForExistence(timeout: 8))
        let trendsTab = app.tabBars.buttons["Trends"]
        waitHittable(trendsTab)
        trendsTab.tap()
        XCTAssertTrue(app.navigationBars["Trends"].waitForExistence(timeout: 8))
        logTab.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 8))
    }

    func testTappingTheCurrentTabGoesBackToTheTop() {
        let app = launch("log", ["-now", "2026-11-24T14:30:00-06:00"])
        let weigh = waitHittable(app.buttons["quick.weigh"])
        let title = app.navigationBars["Log"]
        for _ in 0..<4 { app.swipeUp() }
        XCTAssertFalse(weigh.isHittable, "Log should be scrolled past its quick actions")
        let shrunk = title.frame.height
        reselect(app.tabBars.buttons["Log"], until: weigh)
        XCTAssertGreaterThan(title.frame.height, shrunk + 30, "the big Log title should open again")
        shot(app, "tab-reselect-top")

        // Today scrolls the day showing, without paging to another day.
        let todayTab = waitHittable(app.tabBars.buttons["Today"])
        todayTab.tap()
        let meal = waitHittable(app.buttons["quick.meal"])
        for _ in 0..<4 { app.swipeUp() }
        XCTAssertFalse(meal.isHittable, "Today should be scrolled past its quick actions")
        reselect(todayTab, until: meal)

        // An open Meds page closes first, and can be opened again afterwards.
        let medsTab = waitHittable(app.tabBars.buttons["Meds"])
        medsTab.tap()
        let history = app.buttons["meds.section.history"]
        waitHittable(history).tap()
        let page = app.navigationBars["History & protocols"]
        XCTAssertTrue(page.waitForExistence(timeout: 8))
        medsTab.tap()
        waitHittable(history).tap()
        XCTAssertTrue(page.waitForExistence(timeout: 8))
    }

    /// iOS 26 shrinks the tab bar while scrolling, so the first tap may only bring it back.
    private func reselect(_ tab: XCUIElement, until element: XCUIElement) {
        for _ in 0..<2 where !element.isHittable {
            waitHittable(tab).tap()
            sleep(1)
        }
        waitHittable(element)
    }

    func testAddTenSealedVialsAndAnInUseVialFromMeds() {
        let app = launch("meds", ["-now", "2026-11-24T14:30:00-06:00"])
        waitHittable(app.buttons["meds.section.vials"]).tap()
        let add = app.buttons["meds.vials.add"]
        for _ in 0..<10 where !(add.exists && add.isHittable) { app.swipeUp() }
        waitHittable(add).tap()
        waitHittable(app.buttons["Sealed stock (one or many)"]).tap()

        waitHittable(app.buttons["vial.count.10"]).tap()
        let save = app.buttons["vial.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertEqual(save.label, "Add 10 vials")
        waitHittable(app.buttons["One more vial"]).tap()
        XCTAssertEqual(save.label, "Add 11 vials")
        shot(app, "vials-bulk")

        // Switch to a vial already in use: the batch count goes away and mg left appears.
        waitHittable(app.segmentedControls["vial.mode"].buttons["In use"]).tap()
        XCTAssertTrue(app.textFields["vial.remainingMg"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["vial.count.10"].exists)
        XCTAssertEqual(save.label, "Add in-use vial")
        shot(app, "vials-live")

        // More peptides are in the compound menu.
        waitHittable(app.buttons["vial.compound"]).tap()
        shot(app, "vials-peptides")
        waitHittable(app.buttons["Cagrilintide"]).tap()
        XCTAssertTrue(app.staticTexts["Cagrilintide"].waitForExistence(timeout: 5))
    }

    func testDeleteSingleAndMultipleVialsFromMeds() {
        let app = launch("meds", ["-now", "2026-11-24T14:30:00-06:00"])
        waitHittable(app.buttons["meds.section.vials"]).tap()
        // Open the active vial and confirm the delete action is available with confirmation.
        let active = app.buttons["meds.vial.v1"]
        for _ in 0..<10 where !(active.exists && active.isHittable) { app.swipeUp() }
        waitHittable(active).tap()
        XCTAssertTrue(app.navigationBars["Edit vial"].waitForExistence(timeout: 8))

        let deleteButton = app.buttons["vial.delete"]
        for _ in 0..<6 where !(deleteButton.exists && deleteButton.isHittable) { app.swipeUp() }
        waitHittable(deleteButton)
        shot(app, "vial-edit-delete")
        deleteButton.tap()
        let confirm = app.buttons["Delete"]
        waitHittable(confirm).tap()
        let sheetGone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == 0"), object: app.navigationBars["Edit vial"])
        XCTAssertEqual(XCTWaiter().wait(for: [sheetGone], timeout: 8), .completed)

        // Expand sealed stock, select multiple vials, and delete them together.
        let manage = app.buttons["meds.vials.manage"]
        for _ in 0..<6 where !(manage.exists && manage.isHittable) { app.swipeUp() }
        waitHittable(manage).tap()
        let select = app.buttons["meds.vials.select"]
        for _ in 0..<4 where !(select.exists && select.isHittable) { app.swipeUp() }
        waitHittable(select).tap()
        // Vial B is open since the Nov 22 switch, so the sealed pair is C and D.
        let rowC = app.buttons["meds.vial.row.v3"]
        let rowD = app.buttons["meds.vial.row.v4"]
        for _ in 0..<4 where !(rowC.exists && rowC.isHittable) { app.swipeUp() }
        waitHittable(rowC).tap()
        for _ in 0..<2 where !(rowD.exists && rowD.isHittable) { app.swipeUp() }
        waitHittable(rowD).tap()
        let bulkDelete = app.buttons["meds.vials.deleteSelected"]
        for _ in 0..<3 where !(bulkDelete.exists && bulkDelete.isHittable) { app.swipeDown() }
        waitHittable(bulkDelete)
        XCTAssertEqual(bulkDelete.label, "Delete (2)")
        shot(app, "vials-bulk-delete")
        bulkDelete.tap()
        waitHittable(app.buttons["Delete"]).tap()
        let message = app.staticTexts["form.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        XCTAssertEqual(message.label, "2 vials deleted.")
    }

    /// Saves a screenshot when SHOT_DIR is set (TEST_RUNNER_SHOT_DIR=... on xcodebuild); otherwise does nothing.
    private func shot(_ app: XCUIApplication, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SHOT_DIR"], !dir.isEmpty else { return }
        sleep(1)
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func launch(_ tab: String, _ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", tab, "-uiTest"] + extra
        app.launch()
        return app
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        for _ in 0..<7 {
            if element.exists && element.isHittable { return element }
            if element.exists && element.frame.midY < app.frame.midY { app.swipeDown() }
            else { app.swipeUp() }
        }
        return waitHittable(element)
    }

    @discardableResult
    private func waitHittable(_ element: XCUIElement, timeout: TimeInterval = 20) -> XCUIElement {
        let ready = NSPredicate(format: "exists == 1 AND isHittable == 1")
        let exp = XCTNSPredicateExpectation(predicate: ready, object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [exp], timeout: timeout), .completed, "\(element) did not become hittable")
        return element
    }

    @discardableResult
    private func waitProbe(_ app: XCUIApplication, contains needle: String, timeout: TimeInterval = 8) -> String {
        let probe = app.staticTexts["reminders.scheduled"]
        let ready = NSPredicate(format: "exists == 1 AND (value CONTAINS %@ OR label CONTAINS %@)", needle, needle)
        let exp = XCTNSPredicateExpectation(predicate: ready, object: probe)
        XCTAssertEqual(XCTWaiter().wait(for: [exp], timeout: timeout), .completed, "scheduled reminders never included \(needle)")
        return (probe.value as? String) ?? probe.label
    }

    private func turnedOn(_ element: XCUIElement) -> Bool {
        switch element.value {
        case let text as String: return text == "1"
        case let number as NSNumber: return number.intValue == 1
        default: return false
        }
    }

    func testTrendsSectionPickerSwitchesToTraining() {
        let app = launch("trends", ["-now", "2026-11-24T14:30:00-06:00", "-section", "weight"])
        let training = app.buttons["Training"].firstMatch
        XCTAssertTrue(training.waitForExistence(timeout: 8))
        training.tap()
        XCTAssertTrue(app.staticTexts["Steps"].waitForExistence(timeout: 8))
    }

    func testTrendsRetriesAnUnavailableDashboardAndShowsEmptyState() throws {
        let queue = DispatchQueue(label: "fixture.trends")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        var unavailable = true
        let started = expectation(description: "Fixture is listening")
        listener.stateUpdateHandler = { if case .ready = $0 { started.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                guard let data else { connection.cancel(); return }
                let request = String(decoding: data, as: UTF8.self)
                XCTAssertTrue(request.hasPrefix("GET /functions/v1/log-dashboard "))
                XCTAssertFalse(request.lowercased().contains("authorization:"))
                XCTAssertFalse(request.lowercased().contains("x-log-passcode:"))
                let status = unavailable ? "503 Service Unavailable" : "200 OK"
                let body = unavailable ? #"{"error":"Fixture unavailable"}"# : "{}"
                let response = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        wait(for: [started], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let app = launch("trends", ["-section", "summary", "-demoDashboardPort", String(port.rawValue)])
        XCTAssertTrue(app.staticTexts["Fixture unavailable"].waitForExistence(timeout: 15))
        queue.sync { unavailable = false }
        app.buttons["Try again"].tap()
        XCTAssertTrue(app.staticTexts["No trends yet"].waitForExistence(timeout: 10))
    }
}
