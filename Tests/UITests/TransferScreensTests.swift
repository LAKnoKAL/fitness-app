import XCTest

/// What the export and import screens say has to be what happens.
@MainActor
final class TransferScreensTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// A sheet needs a way out for people who cannot swipe. In Settings the screen has the usual one back.
    func testExportSaysWhatIsLeftOutAndCloses() {
        let driver = AppDriver().launch(store: "transfer-export", now: "2026-12-21T19:40", demo: "week")
        driver.tab("Звіти")
        driver.tap("report.previous")
        driver.tap("report.export")
        driver.expect("export.missing", shows: "Ліки й вітаміни до файлу не входять")
        capture("export-without-doses")
        flip("export.part.doses", in: driver)
        driver.app.swipeUp(velocity: .slow)
        let doses = driver.app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Прийоми ліків і вітамінів")).firstMatch
        XCTAssertTrue(doses.waitForExistence(timeout: 8), "The preview follows the switch")
        XCTAssertFalse(driver["export.missing"].exists)
        capture("export-with-doses")
        driver.tap("export.close")
        XCTAssertTrue(driver["report.export"].waitForExistence(timeout: 8))
        XCTAssertFalse(driver["export.make"].exists)
    }

    /// Schedules come in with the rest, and this phone starts to remind only when somebody asks for it.
    func testImportedSchedulesStaySilentUntilAsked() {
        let driver = AppDriver().launch(
            store: "transfer-import", now: "2026-12-21T19:40", demo: "week",
            extra: ["-uiTestScreen", "importReview", "-uiTestReminders", "notDetermined"]
        )
        // The archive of the other phone is made first, which takes its time.
        XCTAssertTrue(driver["import.count"].waitForExistence(timeout: 30))
        driver.expect("import.count", shows: "10 записів")
        let remind = driver.app.switches["import.remind"].firstMatch
        XCTAssertTrue(remind.waitForExistence(timeout: 8))
        XCTAssertEqual(remind.value as? String, "0")
        capture("import-silent")

        // Without its product a schedule has nothing to remind about, so both stay out and the question goes too.
        flip("import.new.products", in: driver)
        driver.expect("import.new.schedules", shows: "0 записів з 1")
        driver.expect("import.count", shows: "8 записів")
        XCTAssertFalse(remind.exists)
        capture("import-held-back")
        flip("import.new.products", in: driver)
        driver.expect("import.count", shows: "10 записів")

        flip("import.remind", in: driver)
        driver.tap("import.apply")
        XCTAssertTrue(driver["import.undo"].waitForExistence(timeout: 20))
        capture("import-done")
        driver.tap("import.undo")
        XCTAssertTrue(driver.app.staticTexts["Імпорт скасовано"].waitForExistence(timeout: 8))
    }

    /// A tap in the middle of a switch row lands on its words, so this one goes to the switch. Behind the button at the
    /// bottom or under a pinned title it would miss as well, so the row comes to the middle of the screen first.
    private func flip(_ identifier: String, in driver: AppDriver) {
        let row = driver.app.switches[identifier].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), "\(identifier) did not appear")
        let height = driver.app.frame.height
        for _ in 0..<5 where !(0.25...0.75).contains(row.frame.midY / height) {
            let end = row.frame.midY > height / 2 ? 0.25 : 0.75
            // Without a pause at the end the list goes on moving, and the next tap only stops it.
            driver.app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).press(
                forDuration: 0.05, thenDragTo: driver.app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: end)),
                withVelocity: .slow, thenHoldForDuration: 0.2
            )
        }
        let before = row.value as? String ?? ""
        // A busy Mac can lose a tap.
        for _ in 0..<3 {
            row.switches.firstMatch.tap()
            let change = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", before), object: row)
            if XCTWaiter().wait(for: [change], timeout: 4) == .completed { return }
        }
        XCTFail("\(identifier) stayed as it was")
    }
}
