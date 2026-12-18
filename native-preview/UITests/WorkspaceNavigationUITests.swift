import XCTest

@MainActor
final class WorkspaceNavigationUITests: XCTestCase {
    func testWorkspaceKeyboardShortcuts() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        assertWorkspaceTitle("发现", in: window)

        app.typeKey("2", modifierFlags: .command)
        assertWorkspaceTitle("跟踪", in: window)

        app.typeKey("3", modifierFlags: .command)
        assertWorkspaceTitle("卡包", in: window)

        app.typeKey("1", modifierFlags: .command)
        assertWorkspaceTitle("发现", in: window)
    }

    func testGlobalSearchShortcutFocusesFieldAndEscapeReturnsInPlace() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        app.typeKey("2", modifierFlags: .command)
        assertWorkspaceTitle("跟踪", in: window)
        let initialWindowCount = app.windows.count

        app.typeKey("k", modifierFlags: .command)
        let resultsHeader = window.staticTexts["workspace.search.results"]
        XCTAssertTrue(resultsHeader.waitForExistence(timeout: 5))
        assertWorkspaceTitle("全局搜索", in: window)
        XCTAssertEqual(app.windows.count, initialWindowCount, "Global search should open in the current window")

        let search = window.descendants(matching: .any)["workspace.search.field"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        // Typing without a click verifies that the shortcut focused the field.
        app.typeText("5392")
        XCTAssertEqual(search.value as? String, "5392")
        let seededCard = window.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "工银金卡 · 5392")).firstMatch
        XCTAssertTrue(seededCard.waitForExistence(timeout: 5))

        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(resultsHeader.waitForNonExistence(timeout: 5))
        assertWorkspaceTitle("跟踪", in: window)
    }

    func testNativeSearchClickOpensGlobalAndExitReturnsToDiscovery() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let search = window.descendants(matching: .any)["workspace.search.field"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.click()
        let resultsHeader = window.staticTexts["workspace.search.results"]
        XCTAssertTrue(resultsHeader.waitForExistence(timeout: 5))
        app.typeText("5392")
        XCTAssertEqual(search.value as? String, "5392")

        window.buttons["workspace.search.exit"].click()
        XCTAssertTrue(resultsHeader.waitForNonExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "")
        assertWorkspaceTitle("发现", in: window)
    }

    func testOpeningAToolbarPanelSuspendsSearchEditingWithoutClearingResults() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let search = window.descendants(matching: .any)["workspace.search.field"]
        let results = window.staticTexts["workspace.search.results"]
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(results.waitForExistence(timeout: 5))
        app.typeText("5392")
        XCTAssertEqual(search.value as? String, "5392")

        for (buttonID, panel) in [("workspace.pending", app.staticTexts["待办汇总"]),
                                  ("workspace.add", app.buttons["workspace.create.ai"])] {
            window.buttons[buttonID].click()
            XCTAssertTrue(panel.waitForExistence(timeout: 5))
            app.typeKey("x", modifierFlags: [])
            XCTAssertEqual(search.value as? String, "5392", "A toolbar panel must not feed typing to the search field")
            app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
            XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
            XCTAssertTrue(results.exists)
            XCTAssertEqual(search.value as? String, "5392")
            app.typeKey("k", modifierFlags: .command)
        }
        app.typeKey("a", modifierFlags: .command)
        app.typeText("539")
        XCTAssertEqual(search.value as? String, "539")
    }

    private func assertWorkspaceTitle(_ title: String, in window: XCUIElement,
                                      file: StaticString = #filePath, line: UInt = #line) {
        let titleText = window.staticTexts["workspace.toolbar.title"]
        // macOS exposes the SwiftUI toolbar text as an accessibility value, not a label.
        let match = window.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND value == %@", "workspace.toolbar.title", title
        )).firstMatch
        let found = match.waitForExistence(timeout: 5)
        XCTAssertTrue(found, "Expected workspace title: \(title); actual value: \(String(describing: titleText.value))",
                      file: file, line: line)
    }
}
