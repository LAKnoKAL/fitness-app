import XCTest

/// Apple Health is replaced by made-up samples here: 2000 kcal at rest and 600 active yesterday, 350 of them in a workout.
@MainActor
final class ActivityTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Nothing is read before the explanation, and a workout inside active energy is never added again.
    func testConnectAfterExplanationAndCountWorkoutOnce() {
        let driver = AppDriver().launch(store: "activity", now: "2026-12-21T19:40", demo: "week", extra: ["-uiTestHealth", "new"])
        driver.tap("energy.connect")
        driver.tap("health.connect")
        // The last full hour of the watch, not the minute of the read.
        driver.expect("energy.card", shows: "Витрачено до 19:00")
        driver.expect("energy.card", shows: "Баланс до 19:00")
        driver.expect("energy.card", shows: "Оновлено сьогодні, 19:4")
        driver.expect("today.energy", shows: "2200")

        driver.app.swipeDown(velocity: .fast)
        driver.app.buttons["Попередній день"].tap()
        driver.expect("energy.card", shows: "2600 ккал")
        driver.expect("today.energy", shows: "2200")
        driver.tap("energy.card")
        driver.expect("activity.burn", shows: "2600")
        driver.expect("activity.resting", shows: "2000 ккал")
        driver.expect("activity.active", shows: "600 ккал")
        driver.expect("activity.balance", shows: "Дефіцит")
        capture("activity")
        driver.app.swipeUp()
        driver.expect("activity.workout", shows: "350 ккал")
        driver.expect("activity.steps", shows: "8100")
        capture("activity-workout")
    }

    /// Health never says whether reading was refused, so the screen may claim neither a refusal nor a zero.
    func testNothingReadableIsNoZero() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "healthEmpty"])
        XCTAssertTrue(driver.app.staticTexts["Немає даних, які можна прочитати"].waitForExistence(timeout: 8))
        XCTAssertTrue(driver["health.refresh"].exists)
        XCTAssertFalse(driver["activity.burn"].exists)
        XCTAssertEqual(texts(in: driver, containing: "0 ккал"), 0)
        XCTAssertEqual(texts(in: driver, containing: "заборон"), 0)
        capture("activity-nothing")
    }

    /// Two hours on the charger: the day keeps its figures, and they say that something is missing.
    func testMissingHoursAreNamedNextToTheBurn() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "activityGap"])
        driver.expect("activity.burn", shows: "≥ 2433")
        driver.expect("activity.gap", shows: "Без даних близько 2 год")
        driver.expect("activity.balance", shows: "≤ −")
        driver.expect("activity.balance", shows: "Дефіцит")
        capture("activity-gap")
        driver.app.navigationBars.buttons.firstMatch.tap()
        driver.app.buttons["Попередній день"].tap()
        driver.expect("energy.card", shows: "Без даних близько 2 год")
        capture("today-gap")
    }

    /// Dinner is logged, and what was burned since the last sample is not there yet.
    func testNoBalanceForFoodThatIsNewerThanTheBurn() {
        let driver = AppDriver().launch(
            store: "activity", now: "2026-12-21T19:40", demo: "week", extra: ["-uiTestScreen", "activityLate"]
        )
        XCTAssertTrue(driver.app.staticTexts["Витрачено до 19:00"].waitForExistence(timeout: 8))
        driver.expect("activity.balance", shows: "Невідомо")
        driver.expect("activity.issue.ateSince", shows: "Після 19:00")
        capture("activity-late")
    }

    /// 350 kcal between 23:30 and 00:30 belong to the evening. The next day has its half hour and no second 350.
    func testWorkoutAcrossMidnightShowsItsCaloriesOnce() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "activityNight"])
        driver.expect("activity.burn", shows: "2380")
        driver.app.swipeUp()
        driver.expect("activity.workout", shows: "350 ккал")
        driver.expect("activity.workout", shows: "30 хв цього дня")
        capture("activity-night")
        AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "activityMorningAfter"])
        driver.expect("activity.burn", shows: "2600")
        driver.app.swipeUp()
        driver.expect("activity.workout", shows: "30 хв")
        driver.expect("activity.workout", shows: "почалося 19 грудня о 23:30")
        capture("activity-morning-after")
    }

    /// Health is closed while the phone is locked. Afterwards the numbers come without a tap, and so do late ones.
    func testFeedComesBackAndFollowsLateData() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "healthRecovers"])
        XCTAssertTrue(driver.app.staticTexts["Apple Health не прочитано"].waitForExistence(timeout: 8))
        capture("activity-locked")
        driver.expect("activity.burn", shows: "2600", timeout: 30)
        driver.expect("activity.burn", shows: "2650", timeout: 30)
        driver.expect("activity.active", shows: "650 ккал")
    }

    /// What was read disappears together with the consent, and the way back is the same explanation.
    func testStopReadingRemovesTheNumbers() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "activityPartial"])
        driver.expect("activity.burn", shows: "≥ 1295")
        driver.expect("activity.balance", shows: "Невідомо")
        driver.tap("activity.access")
        driver.tap("health.stop")
        driver.app.buttons["Так, зупинити"].tap()
        XCTAssertTrue(driver["activity.connect"].waitForExistence(timeout: 8))
        XCTAssertFalse(driver["activity.burn"].exists)
        driver.tap("activity.connect")
        XCTAssertTrue(driver["health.connect"].waitForExistence(timeout: 8))
    }

    /// The scale wrote nothing for six weeks. The way to older entries has to be there without typing one first.
    func testOlderWeightsFromHealthCanBeReached() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "weightOld"])
        XCTAssertTrue(driver.app.staticTexts["За цей час записів немає"].waitForExistence(timeout: 8))
        capture("weight-old")
        driver.tap("weight.period.90")
        XCTAssertTrue(driver["weight.trend"].waitForExistence(timeout: 8))
        XCTAssertTrue(driver["weight.chart"].waitForExistence(timeout: 8))
        capture("weight-old-found")
    }

    /// The form offers the day that is open and asks for no hour, so no screen shows one. The first entry of a day counts.
    func testWeightIsLoggedForADayWithoutAClock() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "weightEarlierDay"])
        let clocks = driver.app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", ".*[0-9]:[0-5][0-9].*"))
        func row(_ weight: String) -> XCUIElement {
            driver.app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == 'weight.entry.manual' AND label CONTAINS %@", weight)).firstMatch
        }
        for weight in ["82,9", "83,2"] {
            driver.tap("weight.log")
            XCTAssertTrue(driver["weight.day"].waitForExistence(timeout: 8))
            XCTAssertTrue(chosenDay(in: driver).hasPrefix("19"), "The day that was open, not today: " + chosenDay(in: driver))
            XCTAssertEqual(clocks.count, 0, "Neither the form nor the list names an hour")
            capture("weight-form")
            driver.enter(weight, into: "weight.value")
            driver.tap("weight.save")
            scroll(driver, to: row(weight))
            XCTAssertTrue(row(weight).label.contains("19\u{00A0}грудня"), row(weight).label)
            XCTAssertEqual(row(weight).label.contains("не входить у середнє"), weight == "83,2", row(weight).label)
        }
        XCTAssertFalse(row("82,9").label.contains("не входить"), row("82,9").label)
        XCTAssertEqual(clocks.count, 0, "Nobody stated an hour")
        capture("weight-two-a-day")
    }

    /// 83,0 was a typing mistake. The entry keeps its day, and undo brings the old number back.
    func testTypedWeightIsCorrectedWithATap() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "weightTrend"])
        driver.expect("weight.entry.manual", shows: "83,0 кг")
        driver.tap("weight.entry.manual")
        XCTAssertTrue(driver["weight.day"].waitForExistence(timeout: 8))
        XCTAssertTrue(chosenDay(in: driver).hasPrefix("20"), "The day of the entry: " + chosenDay(in: driver))
        capture("weight-correct")
        // The old number is selected, so typing replaces it.
        driver["weight.value"].typeText("82,4")
        driver.tap("weight.save")
        driver.expect("weight.entry.manual", shows: "82,4 кг")
        driver.expect("weight.entry.manual", shows: "Вчора")
        driver.tap("undo.button")
        driver.expect("weight.entry.manual", shows: "83,0 кг")
    }

    /// An error is no answer. The screen may not claim that there are no entries.
    func testWeightSaysThatHealthWasNotRead() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "weightNotRead"])
        XCTAssertTrue(driver.app.staticTexts["Apple Health не прочитано"].waitForExistence(timeout: 8))
        XCTAssertFalse(driver.app.staticTexts["За цей час записів немає"].exists)
        driver.tapText("Спробувати ще раз")
        XCTAssertTrue(driver.app.staticTexts["Apple Health не прочитано"].waitForExistence(timeout: 8))
        capture("weight-not-read")
    }

    /// The outlook opens on request, is a range and names no date.
    func testWeightOutlookIsARangeOnRequest() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "weightTrend"])
        let outlook = driver.app.buttons["Якщо темп не зміниться"]
        scroll(driver, to: outlook)
        XCTAssertFalse(driver["weight.outlookRange"].exists)
        outlook.tap()
        driver.expect("weight.outlookRange", shows: "Середнє через 4 тижні")
        driver.expect("weight.outlookRange", shows: "80,4–82,4 кг")
        capture("weight-outlook")
    }

    /// Typed entries can be added, deleted and brought back. Entries from Health appear only on request and stay as they are.
    func testWeightTrendEntriesAndHealthSwitch() {
        let driver = AppDriver().launch(store: "activity", demo: "week", extra: ["-uiTestScreen", "weightTrend"])
        driver.expect("weight.trend", shows: "83,3")
        XCTAssertFalse(driver["weight.entry.health"].exists)

        driver.tap("weight.log")
        driver.enter("82,6", into: "weight.value")
        driver.tap("weight.save")
        driver.expect("weight.trend", shows: "83,1")
        let newest = driver["weight.entry.manual"]
        scroll(driver, to: newest)
        driver.expect("weight.entry.manual", shows: "82,6 кг")
        // The offer to undo leaves after some seconds and would move the list under the finger.
        XCTAssertTrue(driver["undo.button"].waitForNonExistence(timeout: 15))
        reveal(newest)
        driver.app.buttons["Видалити"].tap()
        driver.expect("weight.entry.manual", shows: "83,0 кг")
        driver.tap("undo.button")
        driver.expect("weight.entry.manual", shows: "82,6 кг")
        capture("weight-entries")

        let reading = driver["weight.health"]
        scroll(driver, to: reading)
        // A tap right after scrolling can get lost. Once it is on, the new entries push the switch off the screen.
        for _ in 0..<3 where (try? reading.snapshot())?.value as? String == "0" {
            reading.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            let isOff = NSPredicate { _, _ in (try? reading.snapshot())?.value as? String == "0" }
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSCompoundPredicate(notPredicateWithSubpredicate: isOff), object: nil)], timeout: 3)
        }
        let imported = driver["weight.entry.health"]
        scroll(driver, to: imported, downwards: false)
        capture("weight-health")
        reveal(imported)
        XCTAssertFalse(driver.app.buttons["Видалити"].waitForExistence(timeout: 1))
    }

    /// Without the profile there is a reason instead of a number, and the number appears once the values are there.
    func testEstimateNamesWhatIsMissing() {
        let driver = AppDriver().launch(store: "activity", demo: "week")
        openProfile(driver)
        driver.tap("expenditure.model")
        driver.app.buttons["лише спокій"].tap()
        driver.expect("expenditure.reason", shows: "рік народження, зріст, вага, коефіцієнт формули")
        capture("expenditure-missing")
        // Rows above the fold do not exist until they are scrolled back to.
        for _ in 0..<5 where !driver["profile.birthYear"].isHittable { driver.app.swipeDown() }
        for (field, value) in [("profile.birthYear", "1990"), ("profile.height", "178"), ("profile.weight", "83")] {
            driver.enter(value, into: field)
        }
        driver.tap("profile.coefficient")
        driver.app.buttons["Чоловічий (+5)"].tap()
        // The result follows what is typed above it: 10 × 83 + 6,25 × 178 − 5 × 36 + 5
        driver.expect("expenditure.result", shows: "1768 ккал на добу")
        capture("expenditure")
    }

    /// The day in the weight form as the system writes it: "19 груд. 2026 р.".
    private func chosenDay(in driver: AppDriver) -> String {
        driver.app.datePickers["weight.day"].buttons.firstMatch.value as? String ?? "no day"
    }

    /// Moves the page by a quarter of the screen until the element is clear of the title and of the bar with "Add".
    private func scroll(_ driver: AppDriver, to element: XCUIElement, downwards: Bool = true) {
        let app = driver.app, top = app.frame.height * 0.2, bottom = driver["add.button"].frame.minY - 12
        for _ in 0..<12 {
            if element.exists, element.frame.minY > top, element.frame.maxY < bottom { return }
            let steps = downwards ? (from: 0.7, to: 0.45) : (from: 0.45, to: 0.7)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: steps.from))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: steps.to)))
        }
        XCTFail("\(element) is not on the page")
    }

    /// Pulls a row aside just far enough to show its actions. A full swipe would carry the first one out.
    private func reveal(_ row: XCUIElement) {
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)))
    }

    private func openProfile(_ driver: AppDriver) {
        driver.tap("settings.button")
        driver.tapText("Профіль")
    }

    private func texts(in driver: AppDriver, containing text: String) -> Int {
        driver.app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).count
    }
}
