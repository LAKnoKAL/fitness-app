import XCTest

/// Labels read by the phone's own text recognition. The pictures are drawn by the app, so no real photo is needed.
@MainActor
final class PictureTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Front and back of one 500 g pack and the words "200 г" are one entry of 260 kcal. The next time the draft is gone
    /// and the product is known by name.
    func testLabelAndNoteBecomeOneEntry() {
        let driver = AppDriver().launch(store: "label", demo: "empty", extra: ["-uiTestScreen", "photoLabel"])
        XCTAssertTrue(driver["picture.img-2"].waitForExistence(timeout: 15))
        driver.tap("assistant.send")
        driver.expect("label.summary", shows: "130 ккал", timeout: 40)
        driver.expect("assistant.energy", shows: "260")
        capture("m2-label")
        // The printed weight of the pack is shown, and it is not what was eaten.
        driver.tap("label.all")
        driver.expect("label.netContent", shows: "500 г")
        capture("m2-label-values")
        driver.tap("label.onePack")
        driver.expect("assistant.energy", shows: "260")
        driver.tap("assistant.save")
        driver.expect("assistant.outcome", shows: "260 ккал")
        driver.tap("add.close")

        driver.expect("today.energy", shows: "З’їдено 260")
        XCTAssertFalse(driver["draft.row"].exists)
        XCTAssertEqual(driver.app.descendants(matching: .any).matching(identifier: "meal.row").count, 1)

        driver.type("риба в томатному соусі 100 г", into: "quick.field")
        driver.tap("quick.send")
        driver.expect("assistant.energy", shows: "130")
    }

    /// Without words the amount stays open, and part of the pack is one tap.
    func testLabelAsksOneQuestionAboutTheAmount() {
        let driver = AppDriver().launch(store: "label2", demo: "empty", extra: ["-uiTestScreen", "photoLabelOpen"])
        XCTAssertTrue(driver["picture.img-2"].waitForExistence(timeout: 15))
        driver.tap("assistant.send")
        XCTAssertTrue(driver["question.share.0.5"].waitForExistence(timeout: 40))
        XCTAssertFalse(driver["assistant.energy"].exists, "Nothing is counted before the amount is known")
        driver.tap("question.share.0.5")
        driver.expect("assistant.energy", shows: "325")
        // Follow-up words change the same review.
        driver.type("третину", into: "assistant.field")
        driver.tap("assistant.send")
        driver.expect("assistant.energy", shows: "217")
        capture("m2-label-third")
    }

    /// A number that looks misread is asked about, with the likely value filled in.
    func testMisreadNumberIsAskedAbout() {
        let driver = AppDriver().launch(store: "label3", demo: "empty", extra: ["-uiTestScreen", "photoHard"])
        XCTAssertTrue(driver["picture.img-1"].waitForExistence(timeout: 15))
        driver.tap("assistant.send")
        XCTAssertTrue(driver["label.apply"].waitForExistence(timeout: 40))
        XCTAssertEqual(driver["label.answer"].value as? String, "3,2")
        capture("m2-misread")
        driver.tap("label.apply")
        XCTAssertFalse(driver["label.apply"].waitForExistence(timeout: 1))
        driver.tap("label.all")
        driver.expect("label.sugars", shows: "3,2 г")
    }

    /// S01 and S02: three overlapping screenshots give one order and no entry. What the kitchen refuses is gone, and only
    /// the dish the person names is counted, once.
    func testMenuAdviceRefusalAndOneDish() {
        let driver = AppDriver().launch(store: "menu", demo: "empty", extra: ["-uiTestScreen", "photoMenu"])
        XCTAssertTrue(driver["picture.img-3"].waitForExistence(timeout: 15))
        driver.tap("assistant.send")
        driver.expect("order.name", shows: "Подвійна курка з рисом", timeout: 60)
        driver.expect("order.price", shows: "520 г, 345 ₴")
        capture("m2-menu")

        driver.type("Подвійну курку відмовили", into: "assistant.field")
        driver.tap("assistant.send")
        driver.expect("order.name", shows: "Скляна курка")
        driver.tap("order.leftOut")
        driver.expect("order.why.Борщ український", shows: "Немає в наявності")
        capture("m2-menu-refused")

        driver.type("Порахуй тільки скляну курку всю порцію", into: "assistant.field")
        driver.tap("assistant.send")
        XCTAssertTrue(driver["order.eatenAlready"].waitForExistence(timeout: 8))
        XCTAssertTrue(driver["order.eatenAlready"].isSelected)
        capture("m2-menu-chosen")
        driver.tap("assistant.save")
        driver.expect("assistant.outcome", shows: "Скляна курка")
        driver.tap("add.close")
        XCTAssertTrue(driver["meal.row"].waitForExistence(timeout: 8))
        XCTAssertEqual(driver.app.descendants(matching: .any).matching(identifier: "meal.row").count, 1)
        XCTAssertFalse(driver["draft.row"].exists)
        capture("m2-menu-today")
    }

    /// Closing the app in the middle loses nothing. The draft counts as nothing and can be thrown away.
    func testDraftSurvivesARelaunch() {
        let driver = AppDriver().launch(store: "draft", demo: "empty", extra: ["-uiTestScreen", "photoDraft"])
        XCTAssertTrue(driver["draft.row"].waitForExistence(timeout: 15))
        driver.app.terminate()
        driver.launch(store: "draft", reset: false)
        driver.expect("today.energy", shows: "З’їдено —")
        capture("m2-draft")
        driver.tap("draft.row")
        XCTAssertTrue(driver["picture.img-1"].waitForExistence(timeout: 8))
        driver.tap("picture.img-1")
        driver.tap("picture.remove")
        driver.tap("add.close")
        XCTAssertFalse(driver["draft.row"].waitForExistence(timeout: 2))
    }

    /// The sentence under the photo that is sent says to tap it.
    func testPhotoThatIsSentOpensTheEditor() {
        let driver = AppDriver().launch(store: "outbound", demo: "empty", extra: ["-uiTestScreen", "photoOutbound"])
        driver.tap("outbound.picture")
        XCTAssertTrue(driver["picture.cover"].waitForExistence(timeout: 8))
        driver.tap("picture.close")
        XCTAssertTrue(driver["outbound.send"].waitForExistence(timeout: 8))
    }

    /// Digits typed from the pack: a wrong digit is refused, an unknown product asks for its table.
    func testBarcodeDigits() {
        let driver = AppDriver().launch(store: "barcode", demo: "empty")
        driver.tap("today.photo")
        driver.tap("picture.barcode")
        driver.enter("4820000000018", into: "barcode.field")
        driver.tap("barcode.find")
        driver.tapText("Такого штрихкоду не буває")
        driver.tap("picture.barcode")
        driver.enter("4820000000017", into: "barcode.field")
        driver.tap("barcode.find")
        driver.tapText("Цього продукту ще немає")
        capture("m2-barcode")
    }
}
