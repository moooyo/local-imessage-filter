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

        let search = window.textFields["workspace.search.field"]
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

    private func assertWorkspaceTitle(_ title: String, in window: XCUIElement,
                                      file: StaticString = #filePath, line: UInt = #line) {
        let titleText = window.staticTexts
            .matching(NSPredicate(format: "identifier == %@ AND label == %@", "workspace.toolbar.title", title))
            .firstMatch
        XCTAssertTrue(titleText.waitForExistence(timeout: 5), "Expected workspace title: \(title)", file: file, line: line)
    }
}
