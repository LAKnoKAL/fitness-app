import XCTest

/// Launches the app with a synthetic, isolated diary and a fixed starting clock.
@MainActor
struct AppDriver {
    let app = XCUIApplication()

    @discardableResult
    func launch(
        store: String, reset: Bool = true, now: String = "2026-12-21T12:30", demo: String? = nil, language: String = "uk",
        extra: [String] = []
    ) -> AppDriver {
        app.launchArguments = ["-uiTestStore", store, "-uiTestReset", reset ? "YES" : "NO", "-uiTestNow", now,
                               "-uiTestLanguage", language] + extra
        if let demo { app.launchArguments += ["-uiTestDemo", demo] }
        app.launch()
        return self
    }

    subscript(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func tap(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = self[identifier]
        find(element)
        XCTAssertTrue(element.waitForExistence(timeout: 8), "\(identifier) did not appear", file: file, line: line)
        if !Self.barItems.contains(identifier) { scrollAboveBar(element) }
        element.tap()
    }

    /// What stands at the bottom of a screen, over the end of its content.
    private static let bars = [
        "outbound.send", "past.add", "past.read", "import.apply", "export.make", "assistant.field", "undo.button", "add.button",
        "quantity.done", "food.save", "label.done", "calories.add", "recipe.save", "yield.done", "move.next", "split.next",
        "assistant.mode.log",
        "goals.save", "dose.save", "entry.save", "ingredient.save", "pause.save", "schedule.save", "product.save", "stock.save", "review.save",
        "onboarding.finish", "quantity.done", "food.save", "label.done", "calories.add", "recipe.save", "yield.done", "move.next", "split.next",
    ]
    private static let barItems = Set(bars + ["quick.field", "quick.send", "today.photo", "assistant.send"])

    /// The bar with "Add" and undo covers the end of a screen, and a tap there would hit the bar.
    private func scrollAboveBar(_ element: XCUIElement) {
        for _ in 0..<5 {
            guard let top = barTop, let frame = try? element.snapshot().frame, frame.maxY > top - 12 else { return }
            guard app.keyboards.count > 0 else { app.swipeUp(velocity: .slow); continue }
            // A swipe over the whole screen would start on the keyboard and move nothing.
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 120, dy: top - 24))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
    }

    /// Found in one look at the whole screen. The undo bar can leave between two questions, and asking for something
    /// that is gone fails the test.
    private var barTop: CGFloat? {
        guard let root = try? app.snapshot() else { return nil }
        var tops: [CGFloat] = [], open = [root as XCUIElementSnapshot]
        while let next = open.popLast() {
            if Self.bars.contains(next.identifier), next.frame.height > 0,
               (root.frame.maxY / 3..<root.frame.maxY).contains(next.frame.minY) { tops.append(next.frame.minY) }
            open += next.children
        }
        return tops.min()
    }

    /// Rows below the fold do not exist until they are scrolled to. A screen on its way in gets its time first.
    private func find(_ element: XCUIElement) {
        guard !element.waitForExistence(timeout: 5) else { return }
        for _ in 0..<12 {
            app.swipeUp(velocity: .slow)
            if element.waitForExistence(timeout: 0.5) { return }
        }
    }

    func tapText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        find(element)
        XCTAssertTrue(element.waitForExistence(timeout: 8), "\(text) did not appear", file: file, line: line)
        scrollAboveBar(element)
        element.tap()
    }

    /// Replaces the content of a number field.
    func enter(_ text: String, into identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = self[identifier]
        find(field)
        XCTAssertTrue(field.waitForExistence(timeout: 8), "\(identifier) did not appear", file: file, line: line)
        if !Self.barItems.contains(identifier) { scrollAboveBar(field) }
        field.tap()
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + text)
    }

    /// Types words into a text field.
    func type(_ text: String, into identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = self[identifier]
        find(field)
        XCTAssertTrue(field.waitForExistence(timeout: 8), "\(identifier) did not appear", file: file, line: line)
        if !Self.barItems.contains(identifier) { scrollAboveBar(field) }
        field.tap()
        field.typeText(text)
    }

    /// Waits until the element's label contains the text. Spaces match any kind of space.
    func expect(
        _ identifier: String, shows text: String, timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line
    ) {
        let element = self[identifier]
        // A row below the fold has to be scrolled to before it says anything.
        find(element)
        let deadline = Date().addingTimeInterval(timeout)
        var label = ""
        repeat {
            if let snapshot = try? element.snapshot() {
                label = snapshot.label.replacingOccurrences(of: "\u{00A0}", with: " ")
                if label.contains(text) { return }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline
        XCTFail("\(identifier) shows “\(label)”, expected “\(text)”", file: file, line: line)
    }

    func tab(_ title: String) { app.tabBars.buttons[title].tap() }
}

extension XCTestCase {
    /// Kept with the result bundle, so each run leaves evidence of the real screens.
    @MainActor
    func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
