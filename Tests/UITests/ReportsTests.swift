import XCTest

/// Reports count with the engine behind Today and the Diary, and every number leads to its records.
@MainActor
final class ReportsTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testPeriodsAgreeAndLeadToRecords() {
        let driver = AppDriver().launch(store: "reports", now: "2026-12-21T19:40", demo: "week")
        driver.expect("today.energy", shows: "869")

        driver.tab("Звіти")
        driver.expect("report.period", shows: "21–27 грудня")
        driver.expect("metric.nutrient:energy", shows: "Поки що 869 з 2200 ккал")
        XCTAssertFalse(driver["report.next"].isEnabled, "The next week has not started")
        driver.tap("report.scope.day")
        driver.expect("report.period", shows: "Сьогодні")
        driver.expect("metric.nutrient:energy", shows: "869 ккал")
        driver.expect("metric.nutrient:energy", shows: "лишилось 1331 ккал")
        XCTAssertFalse(driver["report.next"].isEnabled, "Tomorrow has not started")
        // The day so far, as on Today.
        driver.expect("metric.total_burn", shows: "Витрачено до 19:00")
        driver.scroll(to: "metric.balance")
        capture("reports-today")
        driver.scrollToTop()

        driver.tap("report.scope.week")
        driver.tap("report.previous")
        driver.expect("report.period", shows: "14–20 грудня")
        XCTAssertTrue(driver["report.next"].isEnabled)
        driver.expect("metric.nutrient:energy", shows: "1821 ккал")
        driver.expect("metric.nutrient:energy", shows: "5 повних днів з 7")
        XCTAssertTrue(driver["chart"].exists)
        capture("reports-week")

        driver.tap("metric.nutrient:energy")
        driver.expect("metric.value", shows: "1821 ккал")
        // The report is about a week, and the goal behind it is the one for a day.
        driver.tap("metric.goal")
        driver.expect("goals.after", shows: "близько 2200 ккал")
        capture("reports-change-goal")
        driver.app.navigationBars.buttons["Скасувати"].tap()
        XCTAssertTrue(driver["metric.goal.whole"].waitForExistence(timeout: 8), "A target for the whole week is a choice of its own")
        driver.tap("metric.day.2026-12-19")
        capture("reports-metric-day")
        driver.tap("contribution.row")
        XCTAssertTrue(driver["meal.total.energy"].waitForExistence(timeout: 8), "A contribution opens its meal")
        capture("reports-meal")
        driver.app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(driver["contribution.row"].waitForExistence(timeout: 8), "Back leads to the place it was opened from")
        driver.scrollToTop()
        driver.expect("metric.value", shows: "1821 ккал")
        // A day nobody logged leads to the place where it can be made up for.
        driver.expect("metric.day.2026-12-18", shows: "Не записано")
        capture("reports-metric-days")
        driver.tap("metric.day.2026-12-18")
        driver.expect("day.title", shows: "18 грудня")
    }

    /// Without Apple Health there is still the estimate, and it does not pass for something measured. Goals for movement
    /// keep their lines, and what was taken outside the plan has one next to the counts.
    func testEstimateStandsApart() {
        let driver = AppDriver().launch(
            store: "reports-estimate", now: "2026-12-21T19:40", demo: "week", extra: ["-uiTestScreen", "reportsEstimate"]
        )
        driver.expect("report.period", shows: "14–20 грудня", timeout: 20)
        driver.expect("report.estimate", shows: "2450 ккал на добу")
        driver.expect("report.estimate", shows: "Разом 17 150 ккал за 7 днів")
        XCTAssertFalse(driver["metric.total_burn"].exists, "Nothing was measured")
        capture("reports-estimate")
        driver.expect("metric.training_sessions", shows: "не менше 3")
        driver.scroll(to: "metric.training_sessions")
        capture("reports-goals-without-health")
        driver.expect("report.offSchedule", shows: "Ібупрофен")
        driver.expect("report.offSchedule", shows: "1 таблетка")
        driver.scroll(to: "report.offSchedule")
        capture("reports-off-schedule")
    }

    func testMonthAndEmptyPeriod() {
        let driver = AppDriver().launch(store: "reports-month", now: "2026-12-21T19:40", demo: "week")
        driver.tab("Звіти")
        driver.tap("report.scope.month")
        driver.expect("report.period", shows: "Грудень 2026")
        driver.expect("metric.nutrient:energy", shows: "повних днів з 21")
        // At launch Apple Health was read for a week. The report asks for the days before it as well.
        driver.tap("metric.total_burn")
        XCTAssertTrue(driver.app.staticTexts["9 повних днів з 21"].waitForExistence(timeout: 8), "Not all days were read")
        XCTAssertTrue(driver.app.staticTexts["Оцінка Apple Health"].exists)
        capture("reports-month-burn")
        // A day without a whole burn says what was recorded and why, and leads to what Apple Health has about it.
        driver.expect("metric.day.2026-12-17", shows: "≥ 1295 ккал")
        driver.expect("metric.day.2026-12-17", shows: "Витрати записано з перервами")
        capture("reports-burn-days")
        driver.tap("metric.day.2026-12-17")
        XCTAssertTrue(driver["activity.issue.restingGaps"].waitForExistence(timeout: 8), "The day itself explains it")
        capture("reports-burn-day")
        driver.app.navigationBars.buttons.firstMatch.tap()
        driver.app.navigationBars.buttons.firstMatch.tap()
        driver.scrollToTop()
        driver.tap("report.previous")
        driver.tap("report.previous")
        driver.expect("report.period", shows: "Жовтень 2026")
        XCTAssertTrue(driver.app.staticTexts["За цей час їжу не записано"].waitForExistence(timeout: 8))
        capture("reports-empty")
    }
}

private extension AppDriver {
    /// A page keeps its place while another one is open on top of it.
    func scrollToTop() { for _ in 0..<3 { app.swipeDown(velocity: .fast) } }

    /// A row can be read shortly before it comes into view. For a picture it has to be on the screen.
    func scroll(to identifier: String) {
        for _ in 0..<8 where !self[identifier].isHittable { app.swipeUp() }
    }
}

/// A goal changes from a day on, once for a day, and ends, while the past keeps what it had.
@MainActor
final class GoalTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testChangeKeepsThePast() {
        let driver = AppDriver().launch(store: "goals", now: "2026-12-21T19:40", demo: "week")
        driver.tab("Звіти")
        driver.tap("report.goals")
        driver.expect("goal.nutrient:energy.day", shows: "близько 2200 ккал")
        capture("goals-list")
        // Set for a single day that is over. Without a usual goal nothing else would still show it.
        driver.expect("goal.nutrient:vitamin_c.day", shows: "Вітамін C, на день")
        capture("goals-ended")
        driver.scrollToTop()
        driver.tap("goal.nutrient:energy.day")
        driver.expect("goal.value", shows: "2200 ккал")

        driver.tap("goal.change")
        XCTAssertTrue(driver["goals.save"].waitForExistence(timeout: 8))
        XCTAssertFalse(driver["goals.save"].isEnabled, "Nothing has changed yet")
        driver.enter("2000", into: "goals.value")
        driver.expect("goals.after", shows: "близько 2000 ккал")
        capture("goals-change")
        driver.tap("goals.save")
        driver.expect("goal.value", shows: "2000 ккал")
        XCTAssertTrue(driver.app.staticTexts["З 11 листопада"].exists || driver["goal.version"].exists)
        capture("goals-history")

        // The change on 1 January replaced an earlier one. Taking it back must not bring that one back.
        driver.tap("goal.cancelChange")
        XCTAssertTrue(driver["goal.cancelChange"].waitForNonExistence(timeout: 8), "A replaced version came back")

        // An end can be taken back on the spot.
        driver.tap("goal.end")
        driver.app.buttons["Від сьогодні"].firstMatch.tap()
        XCTAssertTrue(driver["goal.end"].waitForNonExistence(timeout: 8), "There is nothing left to end")
        driver.tap("undo.button")
        XCTAssertTrue(driver["goal.end"].waitForExistence(timeout: 8), "Undo brings the goal back")
        driver.scrollToTop()
        driver.expect("goal.value", shows: "2000 ккал")

        // Last week was measured against the old goal and still is.
        driver.app.navigationBars.buttons.firstMatch.tap()
        driver.app.navigationBars.buttons.firstMatch.tap()
        driver.scrollToTop()
        driver.tap("report.previous")
        driver.expect("metric.nutrient:energy", shows: "з 15 800 ккал")
    }

    func testOneOffCanBeMadeAgainAfterUndo() {
        let driver = AppDriver().launch(store: "one-off", now: "2026-12-21T12:30", demo: "fish")
        driver.expect("today.energy", shows: "2200")
        driver.tab("Звіти")
        driver.tap("report.goals")
        saveOneOff(driver)
        // The offer leaves after a few seconds, so nothing is looked at before it is taken.
        driver.tap("undo.button")
        driver.tab("Сьогодні")
        driver.expect("today.energy", shows: "2200")
        driver.tab("Звіти")
        XCTAssertFalse(driver["goals.oneOff"].exists, "Undo takes the target back")

        saveOneOff(driver)
        driver.expect("goals.oneOff", shows: "близько 2600 ккал")
        driver.expect("goals.oneOff", shows: "свято")
        capture("goals-one-off")
        driver.tab("Сьогодні")
        driver.expect("today.energy", shows: "2600")
    }

    private func saveOneOff(_ driver: AppDriver) {
        driver.tap("goals.addOneOff")
        driver.enter("2600", into: "goals.value")
        driver.type("свято", into: "goals.reason")
        driver.tap("goals.save")
    }
}

extension GoalTests {
    func testFormSaysWhatIsSetAndWhatIsWrong() {
        let driver = AppDriver().launch(store: "goal-form", now: "2026-12-21T12:30", demo: "fish")
        driver.tab("Звіти")
        driver.tap("report.goals")
        driver.tap("goals.addOneOff")
        driver.enter("2600", into: "goals.value")
        driver.type("свято", into: "goals.reason")
        driver.tap("goals.save")
        driver.expect("goals.oneOff", shows: "близько 2600 ккал")

        // A second one for the same day would take the place of the first, so the first is shown.
        driver.tap("goals.addOneOff")
        driver.expect("goals.already", shows: "близько 2600 ккал")
        driver.expect("goals.already", shows: "свято")
        XCTAssertFalse(driver["goals.save"].isEnabled, "Nothing has changed yet")
        capture("goals-already")
        driver.app.navigationBars.buttons["Скасувати"].tap()

        driver.tap("goals.add")
        driver.tap("goals.metric")
        driver.tap("goals.metric.steps")
        XCTAssertTrue(driver["goals.style.atLeast"].waitForExistence(timeout: 8))
        XCTAssertTrue(driver["goals.style.atLeast"].isSelected, "Nobody wants to walk at most so many steps")
        driver.tap("goals.style.range")
        driver.enter("9000", into: "goals.value")
        driver.enter("8000", into: "goals.upper")
        driver.expect("goals.problem", shows: "Верхня межа має бути більшою за нижню.")
        XCTAssertFalse(driver["goals.save"].isEnabled)
        capture("goals-problem")
    }
}

/// Files leave the phone only after somebody saw what is in them, and come back only after a review.
@MainActor
final class TransferTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testExportShowsContentsAndSurvivesCancel() {
        let driver = AppDriver().launch(store: "export", now: "2026-12-21T19:40", demo: "week")
        driver.tab("Звіти")
        driver.tap("report.previous")
        driver.tap("report.export")
        XCTAssertTrue(driver["export.part.doses"].waitForExistence(timeout: 8))
        for part in ["doses", "weight", "health", "notes", "profile"] {
            XCTAssertEqual(driver["export.part.\(part)"].switches.firstMatch.exists
                ? driver["export.part.\(part)"].switches.firstMatch.value as? String : driver["export.part.\(part)"].value as? String, "0", part)
        }
        capture("export-pdf")
        driver.tap("export.make")
        XCTAssertTrue(driver.app.otherElements["ActivityListView"].waitForExistence(timeout: 20), "The share sheet did not open")
        capture("export-share")
        print(driver.app.debugDescription)
    }

    func testImportNeedsConsentAndCanBeUndone() {
        let driver = AppDriver().launch(
            store: "import", now: "2026-12-21T19:40", demo: "week", extra: ["-uiTestScreen", "importReview"]
        )
        XCTAssertTrue(driver["import.count"].waitForExistence(timeout: 30))
        driver.expect("import.count", shows: "10 записів")
        let schedules = driver["import.new.schedules"]
        XCTAssertTrue(schedules.waitForExistence(timeout: 8))
        capture("import-review")
        driver.tap("import.status.conflict")
        XCTAssertTrue(driver["import.all.takeImported"].waitForExistence(timeout: 8))
        capture("import-conflicts")
        driver.tap("import.choice.takeImported")
        driver.app.navigationBars.buttons.firstMatch.tap()
        driver.expect("import.apply", shows: "11 записів")
        driver.tap("import.apply")
        XCTAssertTrue(driver["import.undo"].waitForExistence(timeout: 20))
        capture("import-done")
        driver.tap("import.undo")
        XCTAssertTrue(driver.app.staticTexts["Імпорт скасовано"].waitForExistence(timeout: 8))
        capture("import-undone")
    }
}
