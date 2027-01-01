import XCTest

/// Recording a dose without a clock: now, or the part of the day it was. The demo week has a dose of yesterday that nobody
/// answered and one of today that is due.
@MainActor
final class DoseRecordingTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func week(_ store: String, screen: String = "pills") -> AppDriver {
        AppDriver().launch(store: store, now: "2026-12-21T19:40", demo: "week", extra: ["-uiTestScreen", screen])
    }

    /// What was missed yesterday is offered as taken yesterday. Only a deliberate choice makes it now.
    func testADoseOfYesterdayStartsAsPlanned() {
        let driver = week("record-yesterday")
        driver.tap("dose.unlogged")
        driver.expect("dose.save", shows: "Прийнято: вчора")
        driver.tap("dose.when.now")
        driver.expect("dose.save", shows: "Прийнято зараз")
        XCTAssertFalse(driver["dose.date"].exists, "now needs no date")
        driver.tap("dose.when.morning")
        driver.expect("dose.save", shows: "Прийнято: вчора, ранок")
        XCTAssertTrue(driver["dose.date"].exists)
        capture("dose-yesterday")
        driver.tap("dose.save")
        XCTAssertTrue(driver["dose.save"].waitForNonExistence(timeout: 8))
        XCTAssertFalse(driver["dose.unlogged"].exists)
    }

    /// "Don't remember" becomes "taken" at the planned part of the day, not at the moment of the first answer.
    func testAnAnswerThatBecomesTakenStartsAsPlanned() {
        let driver = week("record-changed")
        driver.tap("dose.unlogged")
        driver.tap("dose.answer.unknown")
        driver.expect("dose.save", shows: "Записати як невідомо")
        driver.tap("dose.save")
        driver.tap("pills.history")
        tapRow("history.row", "невідомо", in: driver)
        driver.expect("dose.recorded", shows: "Невідомо")
        XCTAssertFalse(driver["dose.save"].isEnabled, "nothing was changed yet")
        driver.tap("dose.answer.taken")
        driver.expect("dose.save", shows: "Прийнято: вчора")
        driver.tap("dose.save")
        tapRow("history.row", "прийнято ввечері", below: "Вчора", in: driver)
        // The first answer stays readable.
        driver.expect("dose.past", shows: "Невідомо")
        capture("dose-past")
    }

    /// Outside the plan the day is asked for as soon as it was not now. The amount is never filled in.
    func testAnIntakeOutsideThePlanAsksForTheDay() {
        let driver = week("record-needed", screen: "doseAsNeeded")
        driver.expect("dose.save", shows: "Прийнято зараз")
        XCTAssertFalse(driver["dose.date"].exists)
        driver.tap("dose.when.midday")
        XCTAssertTrue(driver["dose.date"].waitForExistence(timeout: 5))
        driver.expect("dose.save", shows: "Прийнято: сьогодні, обід")
        XCTAssertFalse(driver["dose.save"].isEnabled, "no amount was given yet")
        driver.enter("1", into: "dose.units")
        capture("dose-outside-plan")
        driver.tap("dose.save")
        XCTAssertTrue(driver["dose.save"].waitForNonExistence(timeout: 8))
    }

    /// The page of a product leads to the dose that is due before it records another one.
    func testTheProductPageShowsTheDueDoseFirst() {
        let driver = week("record-product")
        tapRow("pills.product", "Омега-3", in: driver)
        driver.expect("product.waiting", shows: "Сьогодні")
        capture("product-waiting")
        driver.tap("product.record")
        driver.app.buttons["Так, записати його"].tap()
        driver.expect("dose.save", shows: "Прийнято зараз")
        driver.tap("dose.save")
        XCTAssertTrue(driver["product.waiting"].waitForNonExistence(timeout: 8))
    }

    /// time-4 and words-1. Six in the evening in New York is already tomorrow in the diary, which goes by Kyiv. The sheet called
    /// this morning's tablet "yesterday", the very line that keeps somebody from taking a second one.
    func testOnATripTheSheetGoesByTheDateOfThePhone() {
        let driver = AppDriver().launch(
            store: "record-trip", now: "2026-12-22T01:00", demo: "week", extra: ["-uiTestScreen", "pills", "-uiTestZone", "America/New_York"]
        )
        tapRow("dose.later", "Вітамін D3", in: driver)
        driver.expect("dose.last", shows: "Сьогодні, 08:07 (Київ)")
        driver.expect("dose.planned", shows: "завтра")
        capture("dose-trip")
        driver.tap("dose.close")
        tapRow("pills.product", "Вітамін D3", in: driver)
        driver.expect("product.history", shows: "Сьогодні, 08:07 (Київ)")
    }

    /// words-11. iPhone has no switch for the app before it has asked, so the sheet asks instead of sending there.
    func testPuttingOffAsksForPermissionThatNobodyWasAskedFor() {
        let driver = AppDriver().launch(
            store: "record-ask", now: "2026-12-21T19:40", demo: "week", extra: ["-uiTestScreen", "dose", "-uiTestReminders", "notDetermined"]
        )
        driver.tap("dose.answer.snooze")
        XCTAssertFalse(driver["dose.save"].isEnabled)
        driver.app.buttons["Дозволити сповіщення"].firstMatch.tap()
        XCTAssertTrue(driver.app.buttons["dose.snooze.30"].waitForExistence(timeout: 8))
        XCTAssertTrue(driver["dose.save"].isEnabled)
    }

    /// energy-6 and diary-20. A week adds up to more than a daily reference can be held against, so the mean per day stands
    /// next to it. For a vitamin that cooking takes away, one sentence says that the loss is not counted.
    func testAWeekOfVitaminsSaysHowMuchThatIsPerDay() {
        let driver = week("record-week", screen: "coverage")
        XCTAssertTrue(driver["coverage.vitamin_c"].waitForExistence(timeout: 20))
        driver.expect("coverage.vitamin_c", shows: "Їжа ")
        XCTAssertFalse(driver["coverage.vitamin_c"].label.contains("на день"), "one day needs no mean")
        driver.app.buttons["7 днів"].tap()
        driver.expect("coverage.vitamin_c", shows: "на день, дані за")
        capture("vitamins-week")
        driver.tap("coverage.vitamin_c")
        driver.expect("nutrient.perDay", shows: "на день, дані за")
        XCTAssertTrue(driver.app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "втрату не враховано")).firstMatch.exists)
        capture("vitamin-week")
        driver.tap("nutrient.done")
        driver.tap("coverage.calcium")
        XCTAssertTrue(driver["nutrient.perDay"].waitForExistence(timeout: 5))
        XCTAssertFalse(driver.app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "втрату не враховано")).firstMatch.exists)
    }

    /// Rows further down exist only once they are scrolled to. The bar at the bottom covers the last ones, and so does the
    /// offer to undo above it.
    private func tapRow(_ identifier: String, _ text: String, below heading: String? = nil, in driver: AppDriver) {
        let rows = driver.app.descendants(matching: .any).matching(identifier: identifier)
            .matching(NSPredicate(format: "label CONTAINS %@", text))
        _ = rows.firstMatch.waitForExistence(timeout: 5)
        for _ in 0..<9 {
            let title = heading.map { driver.app.staticTexts[$0].firstMatch }
            if title?.exists != false {
                let top = title?.frame.maxY ?? 0, undo = driver["undo.button"]
                let bottom = undo.exists ? undo.frame.minY - 16 : driver["add.button"].frame.minY
                if let row = rows.allElementsBoundByIndex.first(where: { $0.frame.minY >= top && $0.frame.maxY < bottom }) { return row.tap() }
            }
            driver.app.swipeUp(velocity: .slow)
        }
        XCTFail("no row with “\(text)”")
    }
}
