import XCTest

/// What somebody typed must not disappear without a question, and must stay what they typed.
@MainActor
final class FoodFormTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testNothingTypedIsLostWithoutAQuestion() {
        let driver = AppDriver().launch(store: "careful", demo: "fish")
        driver.tap("add.button")
        driver.tap("add.manual")
        driver.tap("picker.newFood")
        driver.type("Йогурт", into: "food.name")
        driver.enter("96", into: "food.energy")
        driver.tap("food.back")
        driver.tapText("Закрити без збереження")

        driver.tapText("Риба в томатному соусі")
        driver.enter("200", into: "quantity.value")
        driver.tap("quantity.done")
        driver.expect("impact.row", shows: "260 ккал")
        driver.tap("review.back")
        XCTAssertTrue(driver.app.buttons["Закрити без збереження"].waitForExistence(timeout: 5))
        capture("careful-review")
    }

    /// The row of a vitamin once vanished at the comma of "0,3".
    func testAVitaminTakesADecimal() {
        let driver = AppDriver().launch(store: "vitamin", demo: "fish", extra: ["-uiTestScreen", "library"])
        driver.tap("library.starter.eggs")
        driver.enter("0,3", into: "food.iron")
        // A busy Mac shows the last digits a moment after they were typed.
        expectation(for: NSPredicate(format: "value == %@", "0,3"), evaluatedWith: driver["food.iron"])
        waitForExpectations(timeout: 8)
        capture("vitamin-decimal")
    }
}
