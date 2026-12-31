import XCTest

/// The optional server, end to end: pairing, consent, the exact preview, the answer and a failure. It needs the backend in
/// mock mode on this Mac, where nothing is analysed and nothing leaves the machine. See `scripts/verify.sh`.
@MainActor
final class CloudTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func connect(_ store: String) throws -> AppDriver {
        guard let code = ProcessInfo.processInfo.environment["FOOD_SERVER_CODE"] else {
            throw XCTSkip("Start the backend in mock mode and pass its pairing code as TEST_RUNNER_FOOD_SERVER_CODE")
        }
        let driver = AppDriver().launch(store: store, demo: "empty", extra: ["-uiTestScreen", "settings"])
        driver.tap("settings.cloud")
        driver.expect("cloud.server", shows: "Вимкнено")
        driver.enter("http://127.0.0.1:8787", into: "cloud.address")
        driver.type(code, into: "cloud.code")
        driver.app.swipeUp()
        driver.tap("cloud.connect")
        driver.app.swipeDown()
        driver.expect("cloud.server", shows: "Зразки")
        capture("m2-cloud-settings")
        driver.app.terminate()
        return driver.launch(store: store, reset: false, extra: ["-uiTestScreen", "photoPlate"])
    }

    /// Nothing is sent before the person has seen what goes, to whom and for how long, and pressed the button.
    func testPlatePhotoAfterConsent() throws {
        let driver = try connect("cloud")
        XCTAssertTrue(driver["picture.img-1"].waitForExistence(timeout: 15))
        driver.tap("assistant.send")
        driver.tap("cloud.ask")
        driver.expect("outbound.recipient", shows: "127.0.0.1")
        XCTAssertTrue(driver["outbound.img-1.picture"].isSelected)
        capture("m2-outbound")
        driver.tap("outbound.send")
        XCTAssertTrue(driver["question.apply"].waitForExistence(timeout: 20))
        // What the picture shows is offered, and counts only when the person says how much of it was eaten.
        driver.expect("question.seen", shows: "250 г, від 200 г до 320 г")
        capture("m2-cloud-answer")
        driver.tap("question.share.1")
        let answered = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Вівсянка", "250")
        XCTAssertTrue(driver.app.descendants(matching: .any).matching(answered).firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(driver["question.seen"].exists)
        capture("m2-cloud-amount")
        driver.tap("add.close")
        // An answer is only a proposal.
        driver.expect("today.energy", shows: "З’їдено —")
    }

    /// S15: a failure changes nothing, and the food can still be written in words.
    func testServerFailureLeavesManualEntry() throws {
        let driver = try connect("cloud2")
        XCTAssertTrue(driver["picture.img-1"].waitForExistence(timeout: 15))
        driver.tap("assistant.send")
        driver.tap("cloud.ask")
        driver.type("mock:refused", into: "outbound.note")
        driver.tap("outbound.send")
        driver.tapText("Модель відмовилася відповідати")
        capture("m2-cloud-refused")
        driver.type("180 г курки і рис 150 г", into: "assistant.field")
        driver.tap("assistant.send")
        XCTAssertTrue(driver["assistant.energy"].waitForExistence(timeout: 8))
    }
}
