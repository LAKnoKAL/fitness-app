import XCTest

@MainActor
final class DiaryFlowTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// 200 g of a 500 g pack is 260 kcal, 100 g is 130, and undo brings 260 back. Day, week and month
    /// each show the entry once, and it is still there after a relaunch.
    func testLogEditUndoAndRelaunch() {
        let driver = AppDriver().launch(store: "flow", demo: "fish")
        driver.expect("today.energy", shows: "2200")
        driver.tap("add.button")
        driver.tap("add.manual")
        driver.tapText("Риба в томатному соусі")
        driver.enter("200", into: "quantity.value")
        driver.expect("quantity.energy", shows: "260 ккал")
        capture("m1-amount")
        driver.tap("quantity.done")
        driver.expect("impact.row", shows: "260 ккал")
        capture("m1-review")
        driver.tap("entry.save")

        driver.expect("today.energy", shows: "З’їдено 260")
        driver.expect("today.energy", shows: "1940")
        capture("m1-today-260")
        driver.tab("Щоденник")
        driver.expect("diary.week.tile", shows: "260 ккал")
        driver.expect("diary.month.tile", shows: "260 ккал")
        capture("m1-diary")

        driver.tap("meal.row")
        driver.tap("component.amount")
        driver.enter("100", into: "quantity.value")
        driver.tap("quantity.done")
        driver.expect("impact.row", shows: "130 ккал")
        capture("m1-before-after")
        driver.tap("review.save")
        driver.expect("meal.total.energy", shows: "130 ккал")
        driver.tap("undo.button")
        driver.expect("meal.total.energy", shows: "260 ккал")

        driver.app.terminate()
        driver.launch(store: "flow", reset: false)
        driver.expect("today.energy", shows: "З’їдено 260")
        driver.tab("Щоденник")
        driver.expect("diary.week.tile", shows: "260 ккал")
        driver.tap("meal.row")
        driver.tap("meal.history")
        XCTAssertTrue(driver["history.row"].waitForExistence(timeout: 5))
        capture("m1-history")
    }
}

/// A meal has a day and a name. Nobody is asked for a date or an hour.
@MainActor
final class MealNameTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testOnlyTheMealIsChosenAndADayWhenItMoves() {
        let driver = AppDriver().launch(store: "slots", now: "2026-12-21T12:30", demo: "fish")
        driver.tap("add.button")
        driver.tap("add.manual")
        driver.tapText("Риба в томатному соусі")
        driver.enter("200", into: "quantity.value")
        driver.tap("quantity.done")
        XCTAssertTrue(driver["slot.lunch"].waitForExistence(timeout: 8))
        XCTAssertTrue(driver["slot.lunch"].isSelected, "Half past twelve is lunch until somebody says otherwise")
        XCTAssertEqual(driver.app.datePickers.count, 0)
        for slot in ["breakfast", "dinner", "snack"] { XCTAssertTrue(driver["slot." + slot].exists) }
        driver.tap("slot.breakfast")
        capture("m1-meal-names")
        driver.tap("entry.save")
        driver.expect("today.energy", shows: "З’їдено 260")

        driver.tap("meal.row")
        XCTAssertTrue(driver.app.staticTexts["Сьогодні, сніданок"].waitForExistence(timeout: 5))
        driver.tap("meal.more")
        driver.tapText("Перенести")
        driver.tap("slot.dinner")
        driver.app.navigationBars.buttons["Далі"].tap()
        capture("m1-move")
        driver.tap("review.save")
        XCTAssertTrue(driver.app.staticTexts["Сьогодні, вечеря"].waitForExistence(timeout: 5))
    }
}

/// One shake made from powder and milk, half today and half tomorrow. Ingredients are counted once.
@MainActor
final class SplitShakeTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testHalfTodayHalfTomorrow() {
        let driver = AppDriver().launch(store: "shake", now: "2026-12-21T19:00", demo: "shake")
        driver.expect("today.energy", shows: "З’їдено 330")
        driver.tap("meal.row")
        driver.tap("meal.more")
        driver.tapText("Поділити на частини")
        driver.expect("split.part", shows: "165 ккал")
        capture("m1-split")
        driver.tap("split.next")
        driver.expect("impact.row", shows: "165 ккал")
        capture("m1-split-review")
        driver.tap("review.save")
        driver.expect("meal.total.energy", shows: "165 ккал")

        driver.app.navigationBars.buttons.firstMatch.tap()
        driver.expect("today.energy", shows: "З’їдено 165")
        driver.app.buttons["Наступний день"].tap()
        // The other half is a plan until it is confirmed.
        driver.expect("today.energy", shows: "2200")
        XCTAssertTrue(driver["plan.confirm"].waitForExistence(timeout: 5))
        capture("m1-planned-half")
        // Eaten the evening before, it counts for the evening before.
        driver.tap("plan.confirm")
        driver.expect("today.energy", shows: "З’їдено 330")

        driver.tap("meal.row")
        driver.tapText("Звідки ці числа")
        driver.tap("component.batch")
        XCTAssertTrue(driver.app.staticTexts["Інгредієнти"].waitForExistence(timeout: 5))
        capture("m1-batch")
    }
}

/// The very first start, with and without goals.
@MainActor
final class FirstStartTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Without food and goals the day says what to do instead of showing a page of dashes.
    func testAnEmptyDaySaysWhatToDo() {
        let driver = AppDriver().launch(store: "first")
        driver.tap("onboarding.start")
        driver.expect("onboarding.finish", shows: "Продовжити без цілей")
        driver.tap("onboarding.finish")
        driver.expect("today.blank", shows: "Ще нічого")
        XCTAssertFalse(driver["today.energy"].exists)
        capture("m1-first-day")
        driver.tap("today.setGoals")
        XCTAssertTrue(driver.app.navigationBars["Цілі"].waitForExistence(timeout: 5))
    }

    func testGoalsFromTheStartMakeTheBudget() {
        let driver = AppDriver().launch(store: "firstGoals")
        driver.tap("onboarding.start")
        driver.enter("2200", into: "onboarding.energy")
        driver.expect("onboarding.finish", shows: "Зберегти")
        driver.tap("onboarding.finish")
        driver.expect("today.energy", shows: "2200")
    }
}

/// Settings that take something over without a button of their own, and the one that removes everything.
@MainActor
final class SettingsTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Going back is enough. The food once vanished without a word, and the next menu advice could recommend it.
    func testAFoodThatWasTypedIsKeptOnTheWayBack() {
        let driver = AppDriver().launch(store: "exclusions", demo: "empty", extra: ["-uiTestScreen", "settings"])
        driver.tapText("Не пропонувати")
        driver.type("арахіс", into: "exclusions.field")
        capture("settings-exclusions")
        driver.app.navigationBars.buttons.firstMatch.tap()
        driver.tapText("Не пропонувати")
        XCTAssertTrue(driver.app.staticTexts["арахіс"].waitForExistence(timeout: 8))
    }

    /// Whoever reads English gets the first screen of the empty diary in English too.
    func testErasingStartsOverInTheSameLanguage() {
        let driver = AppDriver().launch(store: "erase", demo: "fish", language: "en")
        driver.tap("settings.button")
        driver.tap("settings.erase")
        driver.tap("settings.eraseConfirm")
        driver.expect("onboarding.start", shows: "Set daily targets")
    }
}

/// A broken file must not lock anybody out of the app, and nothing of it is thrown away in silence.
@MainActor
final class DamagedDiaryTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testANewDiaryStartsNextToTheBrokenOne() {
        let driver = AppDriver().launch(store: "broken", demo: "fish")
        XCTAssertTrue(driver["add.button"].waitForExistence(timeout: 8))
        driver.app.terminate()
        driver.launch(store: "broken", reset: false, extra: ["-uiTestDamage", "YES"])
        XCTAssertTrue(driver["damaged.share"].waitForExistence(timeout: 8))
        capture("damaged-diary")
        driver.tap("damaged.startAgain")
        driver.tapText("Так, почати з порожнього")
        driver.tap("onboarding.start")
        driver.tap("onboarding.finish")
        driver.expect("today.blank", shows: "Ще нічого")

        // The old files wait in the settings until the person decides.
        driver.tap("settings.button")
        driver.tap("damaged.remove")
        driver.tapText("Так, видалити")
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: driver["damaged.shareOld"])
        waitForExpectations(timeout: 8)
    }
}
