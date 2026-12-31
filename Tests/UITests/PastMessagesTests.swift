import XCTest

/// Old chat messages: a dated preview, nothing stored before "Add", one undo for all.
@MainActor
final class PastMessagesTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// The paste button hands its content over outside the main thread.
    func testPasteFillsTheField() {
        UIPasteboard.general.string = "на обід рис 150 г"
        let driver = AppDriver().launch(store: "paste", demo: "empty", extra: ["-uiTestScreen", "past"])
        driver.tap("past.paste")
        let filled = NSPredicate(format: "value CONTAINS %@", "рис 150 г")
        expectation(for: filled, evaluatedWith: driver["past.text"])
        waitForExpectations(timeout: 8)
        driver.tap("past.read")
        XCTAssertTrue(driver["past.entry"].waitForExistence(timeout: 8))
        // A week of messages, read and corrected, is not thrown away without a question.
        driver.tap("past.close")
        driver.tapText("Закрити без збереження")
        XCTAssertTrue(driver["add.button"].waitForExistence(timeout: 5))
    }

    func testOnlyTickedEntriesAreAddedAndOneUndoTakesThemBack() {
        let text = "20 грудня\\nна обід рис 150 г\\nЗавтра на вечерю сібас 200 г\\n21 грудня\\nна обід рис 100 г\\nВітамін D 2000 МО"
        let driver = AppDriver().launch(store: "past", demo: "empty", extra: ["-uiTestScreen", "past", "-uiTestPast", text])
        let entries = driver.app.descendants(matching: .any).matching(identifier: "past.entry")
        expectation(for: NSPredicate(format: "count == 3"), evaluatedWith: entries)
        waitForExpectations(timeout: 10)
        XCTAssertEqual((0..<3).map { entries.element(boundBy: $0).isSelected }, [true, true, false], "A plan is not ticked")
        driver.expect("past.add", shows: "2")
        capture("m2-past")
        driver.tap("past.leftOut")
        driver.tapText("Ліки й вітаміни звідси не переносяться")
        driver.tap("past.add")
        driver.expect("today.energy", shows: "З’їдено 130")
        driver.tap("undo.button")
        driver.expect("today.energy", shows: "З’їдено —")
    }
}
