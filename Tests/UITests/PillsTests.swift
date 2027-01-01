import XCTest

/// Pills and vitamins: a dose is recorded only after a person confirmed it, and every record can be corrected.
///
/// The demo week has five products. At 19:40 the vitamin D of the morning and the magnesium of the evening are recorded,
/// the multivitamin of midday and the omega-3 of the evening wait for an answer. At 12:40 both are still ahead.
@MainActor
final class PillsTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func week(_ store: String, at time: String = "19:40", extra: [String] = []) -> AppDriver {
        AppDriver().launch(store: store, now: "2026-12-21T" + time, demo: "week", extra: extra)
    }

    /// The demo week and one of its screens, which takes a while to appear on a busy Mac.
    private func week(
        _ store: String, at time: String = "19:40", screen: String, shows identifier: String, extra: [String] = [],
        file: StaticString = #filePath, line: UInt = #line
    ) -> AppDriver {
        let driver = week(store, at: time, extra: ["-uiTestScreen", screen] + extra)
        XCTAssertTrue(driver[identifier].waitForExistence(timeout: 30), "\(screen) did not open", file: file, line: line)
        return driver
    }

    // MARK: Products and schedules

    /// From an empty screen to a recorded dose. No amount is suggested, the form says what is missing, and permission is
    /// asked only when it is saved.
    func testAddProductWithScheduleThenTakeAndUndo() {
        let driver = AppDriver().launch(store: "pills-add", demo: "fish", extra: ["-uiTestReminders", "notDetermined"])
        driver.tab("Ліки")
        driver.tap("pills.starter.omega3")
        XCTAssertEqual(driver["product.name"].value as? String, "Омега-3")
        driver.app.buttons["product.form"].firstMatch.tap()
        driver.app.buttons["Капсули"].firstMatch.tap()
        driver.tap("product.save")

        driver.expect("schedule.missing", shows: "Виберіть, коли приймати")
        XCTAssertFalse(driver["schedule.save"].isEnabled)
        driver.tap("schedule.part.morning")
        XCTAssertTrue(driver["schedule.part.morning"].isSelected)
        driver.expect("schedule.missing", shows: "Вкажіть кількість: ранок")
        enterAmount("2", into: "schedule.units.morning", in: driver)
        XCTAssertFalse(driver["schedule.missing"].exists)
        driver.expect("schedule.preview", shows: "Завтра, ранок")
        driver.expect("schedule.preview", shows: "2 капсули")
        capture("pills-schedule")
        driver.tap("schedule.save")

        driver.expect("pills.next", shows: "Ранок завтра")
        driver.tap("dose.later")
        driver.expect("dose.last", shows: "Немає записів")
        driver.tap("dose.save")
        driver.tap("undo.button")
        driver.expect("dose.later", shows: "ще попереду")
        driver.expect("dose.later", shows: "2 капсули")
    }

    /// Three rows are always there. One that is switched off and on again keeps its amount and stays the same dose.
    func testPartsOfTheDayAreSwitchedOnAndOff() {
        let driver = week("pills-parts", at: "12:40", screen: "schedule", shows: "schedule.part.evening")
        XCTAssertTrue(driver["schedule.part.evening"].isSelected)
        XCTAssertFalse(driver["schedule.part.morning"].isSelected || driver["schedule.part.midday"].isSelected)
        driver.tap("schedule.part.evening")
        XCTAssertFalse(driver["schedule.part.evening"].isSelected)
        XCTAssertFalse(driver["schedule.units.evening"].exists)
        driver.tap("schedule.part.evening")
        XCTAssertEqual(driver["schedule.units.evening"].value as? String, "2")
        driver.tap("schedule.part.midday")
        enterAmount("1", into: "schedule.units.midday", in: driver)
        capture("pills-parts")
        driver.expect("schedule.preview", shows: "Сьогодні, обід")
        driver.tap("schedule.save")

        driver.expect("pills.next", shows: "Обід сьогодні")
        reveal("dose.later", "Магній цитрат", in: driver)
        driver.expect("dose.later", shows: "Обід")
    }

    /// The morning is taken, and the schedule moves to the evening. That would be a second dose today, so the form says
    /// so and can wait until tomorrow.
    func testMovingATakenDoseCanStartTomorrow() {
        let driver = week("pills-move", at: "12:40", screen: "scheduleTaken", shows: "schedule.part.morning")
        driver.tap("schedule.part.morning")
        driver.tap("schedule.part.evening")
        enterAmount("1", into: "schedule.units.evening", in: driver)
        driver.expect("schedule.today", shows: "прийнято о 08:07")
        driver.expect("schedule.today", shows: "Після зміни додасться: вечір")
        capture("pills-second-dose")
        tapButton(of: "schedule.today", in: driver)
        driver.expect("schedule.today", shows: "новий почнеться завтра")
        driver.expect("schedule.preview", shows: "Завтра, вечір")
        driver.tap("schedule.save")
        // The stock says that it is one. Next to the time of a dose a bare number would read as the dose.
        reveal("pills.product", "Вітамін D3, Далі: завтра, вечір, Лишилося: 50\u{00A0}м’яких капсул", in: driver)
        capture("pills-products")
    }

    /// Two doses today before and after. The one that goes is named as well as the one that comes.
    func testReplacingADoseOfTodayNamesBoth() {
        let driver = week("pills-replace", at: "12:40", screen: "scheduleTaken", shows: "schedule.part.morning")
        driver.tap("schedule.part.evening")
        enterAmount("1", into: "schedule.units.evening", in: driver)
        driver.tap("schedule.save")
        reveal("pills.product", "Вітамін D3", in: driver).tap()
        driver.tap("product.schedule")
        driver.app.buttons["Змінити розклад"].tap()
        driver.tap("schedule.part.evening")
        driver.tap("schedule.part.midday")
        enterAmount("1", into: "schedule.units.midday", in: driver)
        driver.expect("schedule.today", shows: "Замість «вечір, 1 м’яка капсула» буде «обід, 1 м’яка капсула»")
        capture("pills-replaced")
    }

    /// An exact time from an imported schedule can be kept or removed. Nothing offers to add another one.
    func testAnImportedExactTimeCanBeRemoved() {
        let driver = week("pills-exact", at: "12:40", screen: "scheduleExact", shows: "schedule.removeTime")
        XCTAssertEqual(driver["schedule.units.exact"].value as? String, "1")
        capture("pills-exact")
        driver.tap("schedule.removeTime")
        XCTAssertTrue(driver["schedule.units.exact"].waitForNonExistence(timeout: 5))
        driver.expect("schedule.today", shows: "Сьогодні вже не буде: 22:30")
        driver.tap("schedule.save")
        driver.expect("pills.next", shows: "Обід сьогодні")
        XCTAssertFalse(driver.app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "22:30")).firstMatch.exists)
    }

    /// An ampoule every twelve weeks. Nobody wants to tap "+" eighty times.
    func testARareDoseIsTypedInDays() {
        let driver = week("pills-rare", at: "12:40", screen: "scheduleNew", shows: "schedule.part.evening")
        driver.tap("schedule.pattern.everyDays")
        // Empty, the field is named after the choice and not after a number nobody typed.
        driver.tap("schedule.interval")
        driver["schedule.interval"].typeText(XCUIKeyboardKey.delete.rawValue)
        driver.expect("schedule.interval", shows: "Раз на кілька днів")
        enterAmount("84", into: "schedule.interval", in: driver)
        capture("pills-interval")
        driver.tap("schedule.part.evening")
        enterAmount("1", into: "schedule.units.evening", in: driver)
        driver.expect("schedule.preview", shows: "Сьогодні, вечір")
        reveal("schedule.preview", "Пн, 15 березня, вечір", in: driver)
    }

    /// "Once, today, in the morning" at noon would be a dose that never comes.
    func testATimeThatHasPassedIsRefusedInWords() {
        let driver = week("pills-past", at: "12:40", screen: "scheduleNew", shows: "schedule.part.morning")
        driver.tap("schedule.pattern.once")
        driver.tap("schedule.part.morning")
        enterAmount("1", into: "schedule.units.morning", in: driver)
        driver.expect("schedule.missing", shows: "Цей час уже минув")
        XCTAssertFalse(driver["schedule.save"].isEnabled)
        driver.tap("schedule.part.morning")
        driver.tap("schedule.part.evening")
        enterAmount("1", into: "schedule.units.evening", in: driver)
        driver.expect("schedule.preview", shows: "Сьогодні, вечір")
        XCTAssertTrue(driver["schedule.save"].isEnabled)
    }

    /// One place for the three hours. All schedules and their alerts follow, and the choices never cross.
    func testNewHoursMoveTheNextReminder() {
        let driver = week("pills-hours", at: "12:40", screen: "reminderSettings", shows: "reminder.hour.midday")
        driver.tap("reminder.hour.midday")
        XCTAssertTrue(driver.app.buttons["14:00"].waitForExistence(timeout: 5))
        XCTAssertFalse(driver.app.buttons["08:00"].exists || driver.app.buttons["19:00"].exists, "Midday stays between its neighbours")
        capture("pills-hours")
        driver.app.buttons["14:00"].tap()
        driver.tap("reminder.check")
        driver.expect("check.next", shows: "14:00")
    }

    /// What is left in the package follows refills. A pause and the archive stop the plan and keep the product.
    func testStockPauseAndArchive() {
        let driver = week("pills-product", screen: "productLow", shows: "product.stock")
        driver.expect("product.stock", shows: "6")
        reveal("stock.addPack", in: driver).tap()
        driver.enter("30", into: "stock.units")
        driver.tap("stock.save")
        scrollToTop(driver)
        driver.expect("product.stock", shows: "36")

        driver.tap("product.schedule")
        driver.app.buttons["Поставити на паузу"].tap()
        driver.tap("pause.save")
        expectBanner("Розклад на паузі", in: driver)
        driver.expect("product.schedule", shows: "На паузі, доки не відновите")
        capture("pills-paused")
        // A pause survives an edit, so the form may not promise tomorrow's dose.
        driver.tap("product.schedule")
        driver.app.buttons["Змінити розклад"].tap()
        reveal("schedule.pause", in: driver)
        XCTAssertFalse(driver["schedule.preview"].exists)
        driver.app.navigationBars.buttons.firstMatch.tap()
        driver.tap("product.schedule")
        driver.app.buttons["Відновити"].tap()
        expectBanner("Розклад відновлено", in: driver)

        reveal("product.archive", in: driver).tap()
        driver.app.buttons["Так, прибрати"].tap()
        scrollToTop(driver)
        XCTAssertTrue(driver.app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Препарат в архіві"))
            .firstMatch.waitForExistence(timeout: 8))
    }

    /// A course that ended is not something to take when needed. Nobody said that.
    func testAStoppedProductIsListedWithoutASchedule() {
        let driver = week("pills-stopped", screen: "productLow", shows: "product.stock")
        driver.tap("product.schedule")
        driver.app.buttons["Зупинити розклад"].tap()
        driver.app.buttons["Так, зупинити"].tap()
        expectBanner("Розклад зупинено", in: driver)
        driver.app.navigationBars.buttons.firstMatch.tap()
        let title = driver.app.staticTexts["Без розкладу"]
        for _ in 0..<9 where !title.waitForExistence(timeout: 1) { scrollOn(driver) }
        XCTAssertTrue(title.exists)
        reveal("pills.product", "Магній цитрат, Останній прийом", in: driver)
        capture("pills-stopped")
    }

    /// Nothing is saved and nobody touches the phone. The evening comes, and its doses are due.
    func testTheListMovesWithTheClock() {
        let driver = week("pills-clock", at: "18:59")
        driver.tab("Ліки")
        reveal("dose.later", "Омега-3", in: driver)
        let due = driver.app.descendants(matching: .any).matching(identifier: "dose.due")
            .matching(NSPredicate(format: "label CONTAINS %@", "Омега-3")).firstMatch
        XCTAssertFalse(due.exists)
        XCTAssertTrue(due.waitForExistence(timeout: 75))
    }

    // MARK: Recording

    /// Taken, corrected to a partial dose, then withdrawn. One dose stays one row all the time.
    func testRecordCorrectAndWithdraw() {
        let driver = week("pills-record")
        driver.tab("Ліки")
        driver.expect("pills.next", shows: "Обід сьогодні")
        reveal("dose.due", "Омега-3", in: driver).tap()
        driver.expect("dose.last", shows: "Вчора, 19:07")
        driver.expect("dose.save", shows: "Прийнято зараз")
        capture("pills-dose")
        driver.tap("dose.save")

        reveal("dose.taken", "Омега-3", in: driver).tap()
        driver.expect("dose.recorded", shows: "Прийнято о 19:4")
        XCTAssertFalse(driver["dose.save"].isEnabled, "nothing was changed yet")
        reveal("dose.units", in: driver)
        driver.enter("1", into: "dose.units")
        driver.tap("dose.save")
        let partial = reveal("dose.partial", in: driver)
        driver.expect("dose.partial", shows: "частково о 19:4")

        partial.tap()
        reveal("dose.withdraw", in: driver).tap()
        driver.app.buttons["Так, видалити"].tap()
        expectBanner("Запис про прийом видалено", in: driver)
        scrollToTop(driver)
        reveal("dose.due", "Омега-3", in: driver)
        XCTAssertFalse(driver["dose.partial"].exists)
    }

    /// Skipping needs no reason and "Remind me later" is not an answer.
    func testSkipAndSnooze() {
        let driver = week("pills-skip")
        driver.tab("Ліки")
        driver.tap("dose.overdue")
        driver.tap("dose.answer.skipped")
        driver.tap("dose.reason.не було з собою")
        driver.tap("dose.save")
        reveal("dose.skipped", in: driver)
        driver.expect("dose.skipped", shows: "Мультивітаміни")

        scrollToTop(driver)
        driver.tap("dose.due")
        driver.tap("dose.answer.snooze")
        driver.tap("dose.snooze.30")
        driver.tap("dose.save")
        driver.expect("dose.due", shows: "нагадування о 20:1")
    }

    /// An intake without a schedule needs an amount from the person.
    func testRecordAsNeeded() {
        let driver = week("pills-needed")
        driver.tab("Ліки")
        reveal("pills.record", in: driver).tap()
        driver.expect("dose.last", shows: "Сб, 19 грудня, 15:20")
        XCTAssertFalse(driver["dose.save"].isEnabled, "no amount was given yet")
        driver.enter("1", into: "dose.units")
        driver.tap("dose.save")
        reveal("pills.product", "Останній прийом: сьогодні, 19:4", in: driver)
    }

    // MARK: Alerts

    /// "Taken" on an alert opens the dose. Closing it leaves the dose without an answer.
    func testAlertButtonOnlyOpensTheDose() {
        let driver = week("pills-alert", screen: "alertTaken", shows: "dose.save")
        driver.expect("dose.save", shows: "Прийнято зараз")
        driver.tap("dose.close")
        reveal("dose.due", "Омега-3", in: driver)
    }

    /// The alert of another product is tapped while something is being typed. The form stays, and the dose comes after it.
    func testAnAlertWaitsForAnOpenForm() {
        for (screen, field, close) in [
            ("alertDuringProduct", "product.name", "Скасувати"), ("alertDuringSchedule", "schedule.units.evening", "Закрити"),
        ] {
            let driver = week("pills-form", screen: screen, shows: field)
            XCTAssertFalse(driver["dose.save"].waitForExistence(timeout: 4), "\(screen): the dose covers the form")
            XCTAssertTrue(driver[field].exists, "\(screen): the form is gone")
            driver.app.buttons[close].firstMatch.tap()
            XCTAssertTrue(driver["dose.save"].waitForExistence(timeout: 8), "\(screen): the dose is lost")
            driver.app.terminate()
        }
        // Nothing is typed there, so nobody has to close it first.
        _ = week("pills-form", screen: "alertDuringCheck", shows: "dose.save")
    }

    /// The form of a medicine from Apple Health stands on a list that holds nothing. Closing the list took the form along.
    func testAnAlertWaitsForAFormOnAnotherSheet() {
        for screen in ["alertAboveAppleMeds", "alertAboveSettings"] {
            let isList = screen == "alertAboveAppleMeds"
            let driver = week("pills-form-above", screen: screen, shows: isList ? "appleMeds.choose" : "settings.done")
            if !isList { reveal("reminder.appleMeds", in: driver).tap() }
            driver.tap("appleMeds.choose")
            reveal("appleMeds.create", in: driver).tap()
            XCTAssertTrue(driver["product.name"].waitForExistence(timeout: 8))
            XCTAssertFalse(driver["dose.save"].waitForExistence(timeout: 4), "\(screen): the dose covers the form")
            XCTAssertTrue(driver["product.name"].exists, "\(screen): the form is gone")
            driver.app.buttons["Скасувати"].firstMatch.tap()
            XCTAssertTrue(driver["dose.save"].waitForExistence(timeout: 8), "\(screen): the dose is lost")
            driver.app.terminate()
        }
    }

    /// Recording from the alert happens only after it was switched on.
    func testAlertRecordsDirectlyWhenAllowed() {
        let driver = week("pills-direct", screen: "alertDirect", shows: "pills.next")
        reveal("dose.taken", "Омега-3", in: driver)
        XCTAssertFalse(driver["dose.save"].exists)
        scrollToTop(driver)
        XCTAssertFalse(driver.app.descendants(matching: .any).matching(identifier: "dose.due")
            .matching(NSPredicate(format: "label CONTAINS %@", "Омега-3")).firstMatch.exists)
    }

    /// The lock screen names no product, unless the person wants that. Switching it off again works at once. Without a name
    /// nobody could tell which product "Taken" is about, so recording straight away needs it.
    func testAlertTextIsPrivateByDefault() {
        let driver = week("pills-private", screen: "reminderSettings", shows: "reminder.showNames")
        expectNextAlert("Час запланованого прийому", in: driver)
        XCTAssertFalse(reveal("reminder.recordDirectly", in: driver).isEnabled)
        flip("reminder.showNames", to: true, in: driver)
        XCTAssertTrue(reveal("reminder.recordDirectly", in: driver).isEnabled)
        expectNextAlert("Вітамін D3", in: driver)
        flip("reminder.showNames", to: false, in: driver)
        expectNextAlert("Час запланованого прийому", in: driver)
    }

    /// Without permission the list stays complete and says why the phone is silent.
    func testDeniedNotificationsKeepTheList() {
        let driver = week("pills-denied", extra: ["-uiTestReminders", "denied"])
        driver.tab("Ліки")
        driver.expect("pills.denied", shows: "Прийоми видно тут")
        driver.expect("pills.next", shows: "Обід сьогодні")
        reveal("dose.due", "Омега-3", in: driver)
        capture("pills-denied")
    }

    /// Schedules can come from another phone before this one was ever asked.
    func testSchedulesWithoutPermissionOfferToAsk() {
        let driver = week("pills-not-asked", extra: ["-uiTestReminders", "notDetermined"])
        driver.tab("Ліки")
        driver.expect("pills.notAsked", shows: "нагадувань поки немає")
        tapButton(of: "pills.notAsked", in: driver)
        XCTAssertTrue(driver["pills.notAsked"].waitForNonExistence(timeout: 8))

        // The form says that iPhone will ask after saving. That holds although nothing was changed.
        let form = week("pills-ask-form", screen: "schedule", shows: "schedule.save", extra: ["-uiTestReminders", "notDetermined"])
        form.tap("schedule.save")
        form.expect("pills.next", shows: "сьогодні")
        XCTAssertTrue(form["pills.notAsked"].waitForNonExistence(timeout: 8))
    }

    /// In another zone nothing moves until the person says so. Until then the hour on this phone stands first.
    func testTravelAsksFirst() {
        let driver = week("pills-travel", at: "12:40", extra: ["-uiTestZone", "Europe/London"])
        driver.tab("Ліки")
        driver.expect("pills.next", shows: "11:00 сьогодні")
        driver.expect("dose.later", shows: "11:00 · обід (Київ)")
        capture("pills-abroad")
        tapButton(of: "pills.travel", in: driver)
        driver.expect("travel.row", shows: "Сьогодні, обід, 1 таблетка: було 11:00, стане 13:00")
        capture("pills-travel")
        // The clock has a name, because on the way back the doses are not at home.
        XCTAssertEqual(reveal("travel.keep", in: driver).label, "Лишити за часом: Київ")
        driver["travel.keep"].tap()
        driver.expect("dose.later", shows: "11:00 · обід (Київ)")

        tapButton(of: "pills.travel", in: driver)
        driver.tap("travel.move")
        XCTAssertTrue(driver["pills.travel"].waitForNonExistence(timeout: 8))
        driver.expect("pills.next", shows: "Обід сьогодні")
        driver.expect("dose.later", shows: "Обід · ще попереду")
    }

    /// Tonight in Kyiv is two at night in Tokyo, and that is tomorrow on this phone.
    func testFarEastEveryRowNamesItsDay() {
        let driver = week("pills-east", at: "12:40", screen: "travelEast", shows: "travel.row")
        reveal("travel.kept", "Вечір (Київ), Завтра, 02:00", in: driver)
        driver.expect("travel.row", shows: "стане")
        capture("pills-east")
    }

    /// Put off in London, the alert rings by the clock in London, whatever clock the plan follows.
    func testAnAlertPutOffAbroadIsShownByThePhone() {
        let driver = week("pills-snooze-abroad", extra: ["-uiTestZone", "Europe/London"])
        driver.tab("Ліки")
        reveal("dose.due", "Омега-3", in: driver).tap()
        driver.tap("dose.answer.snooze")
        driver.tap("dose.snooze.30")
        driver.tap("dose.save")
        scrollToTop(driver)
        reveal("dose.due", "нагадування о\u{00A0}18:1", in: driver)
    }

    // MARK: Today

    /// While a dose waits, its last intake stands next to it. Once today is answered, tomorrow comes next.
    func testTodayShowsTheNextDoseAndTheLastIntake() {
        let driver = week("pills-today", at: "12:40")
        driver.expect("dose.later", shows: "Мультивітаміни")
        driver.expect("dose.later", shows: "Останній прийом: вчора, 13:07")
        capture("pills-today")
    }

    // MARK: Looking back

    /// Counts with their total, and a comparison only with a number the person typed in.
    func testHistoryAndCoverage() {
        let driver = week("pills-history")
        driver.tab("Ліки")
        reveal("pills.history", in: driver).tap()
        driver.expect("history.taken", shows: "23")
        driver.expect("history.partial", shows: "1")
        driver.expect("history.skipped", shows: "1")
        driver.expect("history.unlogged", shows: "3")
        capture("pills-history")
        driver.app.navigationBars.buttons.firstMatch.tap()

        reveal("pills.coverage", in: driver).tap()
        driver.tap("coverage.vitamin_d")
        driver.expect("nutrient.supplements", shows: "25 мкг")
        XCTAssertFalse(driver["limit.comparison"].exists)
        reveal("limit.value", in: driver)
        driver.enter("20", into: "limit.value")
        reveal("limit.save", in: driver).tap()
        driver.expect("limit.comparison", shows: "Вище за вашу межу")
        capture("pills-coverage")
    }

    /// Everything from Apple Health is a question first.
    func testAppleMedications() {
        let driver = week("pills-apple", screen: "appleMeds", shows: "appleMeds.choose")
        driver.tap("appleMeds.choose")
        driver.tap("appleMeds.link")
        driver.expect("appleMeds.double", shows: "Вітамін D3")
        capture("pills-apple")
        reveal("appleMeds.declineDose", in: driver).tap()
    }

    /// Two apps that remind about one tablet can lead to a second one. The form says so, and the way back to Apple Health
    /// is in the list.
    func testALinkedProductWarnsAboutTwoReminders() {
        let driver = week("pills-linked", screen: "appleMeds", shows: "appleMeds.choose")
        driver.tap("appleMeds.choose")
        driver.tap("appleMeds.link")
        driver.expect("appleMeds.double", shows: "Вітамін D3")
        driver.app.buttons["Закрити"].firstMatch.tap()

        // Nobody chooses the medications again, and the doses logged since are there.
        reveal("pills.appleMeds", in: driver).tap()
        reveal("appleMeds.confirmDose", in: driver)
        driver.app.buttons["Закрити"].firstMatch.tap()
        reveal("pills.product", "Вітамін D3", in: driver).tap()
        driver.tap("product.schedule")
        driver.app.buttons["Змінити розклад"].tap()
        reveal("schedule.alertsTwice", in: driver)
        capture("pills-two-reminders")
    }

    // MARK: Helpers

    /// Rows further down a list exist only after they scrolled into view, and bars at the bottom cover the last ones.
    @discardableResult
    private func reveal(
        _ identifier: String, _ text: String? = nil, in driver: AppDriver, file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIElement {
        let rows = driver.app.descendants(matching: .any).matching(identifier: identifier)
        // A date keeps its day and month together with a no-break space.
        let pattern = text.map { "(?s).*" + NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: " ", with: "\\s") + ".*" }
        let element = pattern.map { rows.matching(NSPredicate(format: "label MATCHES %@", $0)) }?.firstMatch ?? rows.firstMatch
        for _ in 0..<9 {
            // The end of a list comes to rest right above the bar.
            if element.waitForExistence(timeout: 1), element.frame.maxY <= bottom(of: driver) + 1 { return element }
            scrollOn(driver)
        }
        XCTFail("\(identifier) \(text ?? "") was not found", file: file, line: line)
        return element
    }

    /// One step down the list. The finger starts at the side, because on a number field that is being typed into it would
    /// move the cursor.
    private func scrollOn(_ driver: AppDriver) {
        let app = driver.app
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.15)), withVelocity: .slow, thenHoldForDuration: 0.1)
    }

    /// Types an amount and puts the number pad away with a drag into it. While it is open, the bar with the main button
    /// stands in the middle of the screen, and a swipe that starts there moves nothing.
    private func enterAmount(_ text: String, into identifier: String, in driver: AppDriver) {
        driver.enter(text, into: identifier)
        let app = driver.app
        scrollOn(driver)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.35)).press(
            forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.95)), withVelocity: .default,
            thenHoldForDuration: 0
        )
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "The number pad stays")
    }

    private static let bars: Set = [
        "undo.button", "add.button", "schedule.missing", "schedule.save", "product.save", "stock.save", "dose.save", "travel.move", "appleMeds.choose",
    ]

    /// Upper edge of whatever lies over the end of the list, found in one look at the screen.
    private func bottom(of driver: AppDriver) -> CGFloat {
        guard let root = try? driver.app.snapshot() else { return driver.app.frame.maxY - 40 }
        var tops: [CGFloat] = [], open = [root as XCUIElementSnapshot]
        while let next = open.popLast() {
            if Self.bars.contains(next.identifier), next.frame.height > 0, next.frame.minY < root.frame.maxY { tops.append(next.frame.minY) }
            open += next.children
        }
        return tops.min() ?? root.frame.maxY - 40
    }

    private func scrollToTop(_ driver: AppDriver) {
        for _ in 0..<3 { driver.app.swipeDown(velocity: .fast) }
    }

    /// A notice is one element for VoiceOver. Its button is at the lower left.
    private func tapButton(of notice: String, in driver: AppDriver) {
        XCTAssertTrue(driver[notice].waitForExistence(timeout: 8))
        driver[notice].coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.82)).tap()
    }

    /// The switch is at the end of its row.
    private func flip(
        _ identifier: String, to isOn: Bool, in driver: AppDriver, file: StaticString = #filePath, line: UInt = #line
    ) {
        let row = reveal(identifier, in: driver), wanted = isOn ? "1" : "0"
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", wanted), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed, "\(identifier) did not move", file: file, line: line)
    }

    /// What the undo bar says. It leaves by itself after a few seconds.
    private func expectBanner(_ text: String, in driver: AppDriver, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(driver.app.staticTexts[text].waitForExistence(timeout: 6), "No banner “\(text)”", file: file, line: line)
    }

    private func expectNextAlert(_ text: String, in driver: AppDriver, file: StaticString = #filePath, line: UInt = #line) {
        reveal("reminder.check", in: driver).tap()
        driver.expect("check.next", shows: text, file: file, line: line)
        driver.app.navigationBars.buttons.firstMatch.tap()
    }
}
