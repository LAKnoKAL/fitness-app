import XCTest

/// What the package says: ingredients typed exactly as printed, and amounts that never change their meaning unnoticed.
@MainActor
final class ProductFormTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func week(_ store: String, screen: String) -> AppDriver {
        AppDriver().launch(store: store, now: "2026-12-21T19:40", demo: "week", extra: ["-uiTestScreen", screen])
    }

    /// Nothing about the serving or the form of a mineral is assumed, and what is missing is said next to "save".
    func testIngredientsAskInsteadOfAssuming() {
        let driver = week("form-panel", screen: "productNew")
        driver.tap("product.panel")
        XCTAssertEqual(driver.app.textFields["panel.serving"].value as? String ?? "", "—", "nobody has said how many units it is for")
        driver.tap("panel.add")
        choose("nutrient.magnesium", in: driver)
        type("1000", into: "ingredient.amount", in: driver)
        XCTAssertFalse(driver["ingredient.save"].isEnabled, "the weight of what?")
        driver.tap("ingredient.form.compound")
        capture("panel-mineral")
        driver.tap("ingredient.save")
        driver.expect("panel.line", shows: "Вага сполуки")
        XCTAssertTrue(driver["panel.serving.missing"].waitForExistence(timeout: 5))

        driver.tap("panel.add")
        choose("nutrient.vitamin_a", in: driver)
        type("6", into: "ingredient.amount", in: driver)
        driver.tap("ingredient.form")
        driver.app.buttons["Бета-каротин у добавці"].tap()
        driver.tap("ingredient.carotene.substance")
        capture("panel-carotene")
        driver.tap("ingredient.save")
        driver.expect("panel.line", shows: "Магній")
        XCTAssertTrue(driver.app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "вага бета-каротину")).firstMatch.exists)
        capture("panel-lines")

        driver.app.navigationBars.buttons.firstMatch.tap()
        chooseForm("Капсули", in: driver)
        driver.expect("product.missing", shows: "на скільки одиниць")
        XCTAssertFalse(driver["product.save"].isEnabled)
    }

    /// panel-11 and words-7. "1,000 mg" as printed was stored as one milligram.
    func testAThousandWithACommaIsAQuestion() {
        let driver = week("form-thousand", screen: "productNew")
        driver.tap("product.panel")
        driver.tap("panel.add")
        choose("nutrient.vitamin_c", in: driver)
        type("1,000", into: "ingredient.amount", in: driver)
        XCTAssertTrue(driver["ingredient.amount.1000"].waitForExistence(timeout: 5))
        XCTAssertFalse(driver["ingredient.save"].isEnabled)
        capture("panel-thousand")
        driver.tap("ingredient.amount.1000")
        driver.tap("ingredient.save")
        driver.expect("panel.line", shows: "1000 мг")
        // International units are never printed with three decimals.
        driver.tap("panel.add")
        choose("nutrient.vitamin_d", in: driver)
        type("5,000", into: "ingredient.amount", in: driver)
        driver.app.buttons.matching(identifier: "ingredient.amount").firstMatch.tap()
        driver.app.buttons["МО"].firstMatch.tap()
        driver.tap("ingredient.save")
        XCTAssertTrue(driver.app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "5000\u{00A0}МО")).firstMatch.waitForExistence(timeout: 5))
    }

    /// Capsules become drops. The plan and the stock are counted in capsules, so the form asks what the numbers mean now.
    func testANewUnitIsAQuestion() {
        let driver = week("form-unit", screen: "productPage")
        driver.tap("product.edit")
        chooseForm("Краплі", in: driver)
        driver.tap("product.save")
        let question = driver.app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1\u{00A0}крапля")).firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        capture("form-unit")
        driver.app.buttons["Це інший препарат"].tap()
        XCTAssertTrue(driver["product.separate"].waitForExistence(timeout: 5))
        driver.expect("product.save", shows: "Зберегти й задати розклад")
    }

    /// Two active substances in one tablet, as printed.
    func testACombinedStrengthIsTypedAsPrinted() {
        let driver = week("form-strength", screen: "productNew")
        chooseForm("Таблетки", in: driver)
        driver.enter("875/", into: "product.strength")
        driver.type("мг", into: "product.strengthUnit")
        driver.expect("product.missing", shows: "875/125")
        XCTAssertFalse(driver["product.save"].isEnabled)
        driver.enter("875/125", into: "product.strength")
        driver.tap("product.save")
        XCTAssertTrue(driver["schedule.save"].waitForExistence(timeout: 8))
    }

    /// A new product is blank. The usual names are offered, except the ones that are here already, and nobody guesses the form.
    func testANewProductStartsBlank() {
        let driver = week("form-blank", screen: "pills")
        driver.tap("pills.add")
        let starters = driver.app.buttons.matching(identifier: "product.starter")
        XCTAssertTrue(starters.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(starters.allElementsBoundByIndex.map(\.label), ["Магній"], "multivitamins and omega-3 are in the list")
        XCTAssertFalse(driver["product.unit"].exists, "nothing is counted before the form is known")
        capture("product-blank")
        starters.firstMatch.tap()
        XCTAssertEqual(driver["product.name"].value as? String, "Магній")
        XCTAssertTrue(driver["product.category.supplement"].isSelected)
        XCTAssertFalse(starters.firstMatch.exists, "the name is there")
        driver.expect("product.missing", shows: "Виберіть форму")
        XCTAssertFalse(driver["product.save"].isEnabled)
        capture("product-without-form")
        chooseForm("Інша форма", in: driver)
        driver.expect("product.missing", shows: "Назвіть одиницю")
        driver.type("ампула", into: "product.customUnit")
        capture("product-own-unit")
        driver.tap("product.save")
        XCTAssertTrue(driver["schedule.save"].waitForExistence(timeout: 8))
    }

    private func chooseForm(_ name: String, in driver: AppDriver) {
        let form = driver.app.buttons["product.form"].firstMatch
        for _ in 0..<4 where !(form.waitForExistence(timeout: 3) && form.isHittable) { driver.app.swipeDown(velocity: .slow) }
        form.tap()
        driver.app.buttons[name].firstMatch.tap()
    }

    private func choose(_ nutrient: String, in driver: AppDriver) {
        driver.tap("ingredient.nutrient")
        driver.tap(nutrient)
    }

    private func type(_ text: String, into identifier: String, in driver: AppDriver) {
        let field = driver.app.textFields.matching(identifier: identifier).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(text)
    }
}
