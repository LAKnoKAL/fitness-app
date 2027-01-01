import XCTest

/// The main way of using the diary: say it, check it, confirm it.
@MainActor
final class ConversationTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// A sentence becomes one entry after one confirmation. Correcting it changes that entry and adds none.
    func testSentenceThenCorrectionThenUndo() {
        let driver = AppDriver().launch(store: "talk", demo: "fish")
        driver.type("риба в томатному соусі 200 г", into: "quick.field")
        driver.tap("quick.send")
        driver.expect("assistant.energy", shows: "260")
        capture("m2-say")
        driver.tap("assistant.save")
        driver.expect("assistant.outcome", shows: "260 ккал")

        driver.type("а ні, 100 г", into: "assistant.field")
        driver.tap("assistant.send")
        driver.expect("impact.row", shows: "130 ккал")
        capture("m2-correct")
        driver.tap("assistant.saveChange")
        XCTAssertTrue(driver["assistant.undo"].waitForExistence(timeout: 8))
        driver.tap("add.close")

        driver.expect("today.energy", shows: "З’їдено 130")
        XCTAssertEqual(driver.app.keyboards.count, 0, "The field that started the conversation must not take the keyboard back")
        XCTAssertEqual(driver.app.descendants(matching: .any).matching(identifier: "meal.row").count, 1)
    }

    /// The saved line can be taken back where it stands, and the diary is as it was.
    func testUndoInsideTheConversation() {
        let driver = AppDriver().launch(store: "talk3", demo: "fish")
        driver.type("риба в томатному соусі 200 г", into: "quick.field")
        driver.tap("quick.send")
        driver.tap("assistant.save")
        driver.tap("assistant.undo")
        driver.expect("assistant.outcome", shows: "Повернено")
        driver.tap("add.close")
        driver.expect("today.energy", shows: "З’їдено —")
    }

    /// Closing with an entry on screen that nobody saved asks first, and staying keeps it.
    func testClosingAsksBeforeAnEntryIsLost() {
        let driver = AppDriver().launch(store: "talk4", demo: "fish")
        driver.type("риба в томатному соусі 200 г", into: "quick.field")
        driver.tap("quick.send")
        driver.expect("assistant.energy", shows: "260")
        driver.tap("add.close")
        let leave = driver.app.buttons["Закрити без збереження"]
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        capture("m2-unsaved")
        // A tap beside the question means "stay".
        driver.app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        XCTAssertTrue(leave.waitForNonExistence(timeout: 5))
        driver.expect("assistant.energy", shows: "260")
        driver.tap("add.close")
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        leave.tap()
        driver.expect("today.energy", shows: "З’їдено —")
    }

    /// "Не снідав", said by mistake. The row in the diary led nowhere, and only other words could take it back.
    func testASkippedMealOpensAndCanBeDeleted() {
        let driver = AppDriver().launch(store: "talk-skip", demo: "fish", extra: ["-uiTestScreen", "chat"])
        driver.type("не снідав", into: "assistant.field")
        driver.tap("assistant.send")
        driver.tap("assistant.saveChange")
        XCTAssertTrue(driver["assistant.undo"].waitForExistence(timeout: 8))
        driver.tap("add.close")
        driver.tap("meal.skippedRow")
        driver.tap("meal.more")
        let delete = driver.app.buttons["Видалити"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        for missing in ["Поділити на частини", "Повторити"] { XCTAssertFalse(driver.app.buttons[missing].exists, "It holds no food") }
        capture("m2-skipped")
        delete.tap()
        // The question has a button of the same name, and the menu is gone by then.
        XCTAssertTrue(driver.app.staticTexts["Видалити цей запис?"].waitForExistence(timeout: 5))
        driver.app.buttons["Видалити"].firstMatch.tap()
        XCTAssertTrue(driver["meal.more"].waitForNonExistence(timeout: 8))
        XCTAssertFalse(driver["meal.skippedRow"].waitForExistence(timeout: 2))
    }

    /// Asking for a pill never records one, and a question about the day saves nothing.
    func testPillsAndQuestionsSaveNothing() {
        let driver = AppDriver().launch(store: "talk2", demo: "fish")
        driver.type("випив вітамін D", into: "quick.field")
        driver.tap("quick.send")
        XCTAssertTrue(driver.app.buttons["Відкрити ліки"].waitForExistence(timeout: 8))
        driver.type("скільки калорій лишилось?", into: "assistant.field")
        driver.tap("assistant.send")
        // The Today screen stays behind the sheet and has the same number, so look inside the reply only.
        let answer = driver.app.descendants(matching: .any)["assistant.day"]
        XCTAssertTrue(answer.waitForExistence(timeout: 8))
        XCTAssertTrue(answer.buttons["today.energy"].waitForExistence(timeout: 8))
        driver.tap("add.close")
        driver.expect("today.energy", shows: "З’їдено —")
    }
}
