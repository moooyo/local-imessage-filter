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
        assertWorkspaceTitle("跟踪", in: window)
        XCTAssertFalse(resultsHeader.exists, "Focusing an empty search must not replace the workspace")

        let search = window.descendants(matching: .any)["workspace.search.field"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        // Typing without a click verifies that the shortcut focused the field.
        app.typeText("5392")
        XCTAssertTrue(resultsHeader.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "5392")
        assertWorkspaceTitle("全局搜索", in: window)
        XCTAssertEqual(app.windows.count, initialWindowCount, "Global search should open in the current window")
        let seededCard = window.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "工银金卡 · 5392")).firstMatch
        XCTAssertTrue(seededCard.waitForExistence(timeout: 5))

        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(resultsHeader.waitForNonExistence(timeout: 5))
        assertWorkspaceTitle("跟踪", in: window)
    }

    func testSearchClickAndWhitespaceKeepWorkspaceUntilTypingAKeyword() {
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
        XCTAssertFalse(resultsHeader.exists)
        assertWorkspaceTitle("发现", in: window)
        app.typeText("  ")
        XCTAssertFalse(resultsHeader.exists)
        app.typeKey("a", modifierFlags: .command)
        app.typeText("5392")
        XCTAssertTrue(resultsHeader.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "5392")

        let title = window.staticTexts["workspace.toolbar.title"]
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        app.typeKey("x", modifierFlags: [])
        XCTAssertTrue(resultsHeader.exists)
        XCTAssertEqual(search.value as? String, "5392", "A click outside the field should end editing")

        search.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        XCTAssertTrue(resultsHeader.waitForNonExistence(timeout: 5))
        assertWorkspaceTitle("发现", in: window)
        app.typeText("5392")
        XCTAssertTrue(resultsHeader.waitForExistence(timeout: 5), "Clearing should leave the editor ready to type")
        window.buttons["workspace.search.exit"].click()
        XCTAssertTrue(resultsHeader.waitForNonExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "")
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
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        app.typeText("5392")
        XCTAssertTrue(results.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "5392")

        for (buttonID, panel) in [("workspace.pending", app.descendants(matching: .any)["pending.title"]),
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

    func testTrackingRowsHaveEqualHeightAndStayStableWhenSelectionMoves() {
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        app.typeKey("2", modifierFlags: .command)
        assertWorkspaceTitle("跟踪", in: window)

        let rows = ["offer-bocom-market", "offer-cmb-trip", "offer-ccb-coffee"].map { id in
            window.descendants(matching: .any)["tracking.row.\(id)"].firstMatch
        }
        XCTAssertTrue(rows[2].waitForExistence(timeout: 5))
        XCTAssertTrue(rows[1].buttons["tracking.prior-period"].exists)
        XCTAssertFalse(rows[0].buttons["tracking.prior-period"].exists)
        for row in rows.dropFirst() {
            XCTAssertEqual(row.frame.height, rows[0].frame.height, accuracy: 0.1)
        }
        assertRowFramesStayStable(rows)
    }

    func testDiscoveryRowFramesStayStableWhenSelectionMoves() {
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))

        let rows = ["offer-cathay-fly", "offer-cmb-trip"].map { id in
            window.descendants(matching: .any)["discovery.offer.\(id)"].firstMatch
        }
        assertRowFramesStayStable(rows)
    }

    private func assertRowFramesStayStable(_ rows: [XCUIElement]) {
        continueAfterFailure = false
        for row in rows { XCTAssertTrue(row.waitForExistence(timeout: 5)) }
        let before = rows.map(\.frame)
        for row in rows {
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.2)).click()
            XCTAssertTrue(row.isSelected)
            XCTAssertEqual(rows.map(\.frame), before, "Selection should repaint rows without moving or resizing them")
        }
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
