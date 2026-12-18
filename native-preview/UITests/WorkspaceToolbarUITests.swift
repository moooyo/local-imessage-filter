import XCTest

@MainActor
final class WorkspaceToolbarUITests: XCTestCase {
    private let timeout: TimeInterval = 5

    func testToolbarControlsRemainReachableInNarrowWindow() {
        let app = launchPreview()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        narrow(window)

        let search = window.descendants(matching: .any)["workspace.search.field"]
        let pending = window.buttons["workspace.pending"]
        let add = window.buttons["workspace.add"]
        let results = window.staticTexts["workspace.search.results"]
        let pendingTitle = app.descendants(matching: .any)["pending.title"]
        let createAI = app.buttons["workspace.create.ai"]

        XCTAssertTrue(search.isHittable, "Search must be reachable without toolbar overflow")
        app.activate()
        search.click()
        search.typeText("5392")
        XCTAssertTrue(results.waitForExistence(timeout: timeout))
        XCTAssertEqual(search.value as? String, "5392")

        XCTAssertTrue(pending.isHittable, "Pending must be reachable while searching in a narrow window")
        pending.click()
        XCTAssertTrue(pendingTitle.waitForExistence(timeout: timeout))
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(pendingTitle.waitForNonExistence(timeout: timeout))

        XCTAssertTrue(add.isHittable, "New must be reachable while searching in a narrow window")
        add.click()
        XCTAssertTrue(createAI.waitForExistence(timeout: timeout))
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(createAI.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(results.exists)
        XCTAssertEqual(search.value as? String, "5392", "Dismissing a popover must preserve the search")
    }

    func testAirlineAccountPopoverStaysReachableInNarrowWindow() {
        let app = launchPreview()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        narrow(window)

        window.buttons["国泰航空"].click()
        let account = window.buttons["会员账户"]
        XCTAssertTrue(account.isHittable)
        XCTAssertTrue(window.buttons["workspace.pending"].isHittable)
        XCTAssertTrue(window.buttons["workspace.add"].isHittable)
        XCTAssertTrue(window.descendants(matching: .any)["workspace.search.field"].isHittable)

        account.click()
        let validity = app.buttons["查看全部到期明细"]
        XCTAssertTrue(validity.waitForExistence(timeout: timeout))
        validity.click()
        let details = app.staticTexts["到期明细"]
        XCTAssertTrue(details.waitForExistence(timeout: timeout))
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(details.waitForNonExistence(timeout: timeout))
    }

    func testToolbarExposesAccessibleNamesAndPendingBadgeValue() throws {
        let app = launchPreview()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let search = window.descendants(matching: .any)["workspace.search.field"]
        let add = window.buttons["workspace.add"]
        let pending = window.buttons["workspace.pending"]

        XCTAssertEqual(search.label, "全局搜索")
        XCTAssertEqual(add.label, "新建")
        XCTAssertEqual(pending.label, "待办汇总")
        let badge = try XCTUnwrap(pending.value as? String)
        XCTAssertNotNil(badge.range(of: #"^[1-9][0-9]* 项$"#, options: .regularExpression),
                        "The pending count must be an accessibility value, not just a visual badge: \(badge)")
    }

    func testSidebarExposesSelectionAfterKeyboardNavigation() {
        let app = launchPreview()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let discovery = window.buttons["workspace.sidebar.discovery"]
        let tracking = window.buttons["workspace.sidebar.tracking"]
        let wallet = window.buttons["workspace.sidebar.wallet"]

        XCTAssertTrue(discovery.waitForExistence(timeout: timeout))
        XCTAssertTrue(discovery.isSelected)
        XCTAssertFalse(tracking.isSelected)
        XCTAssertFalse(wallet.isSelected)

        app.typeKey("2", modifierFlags: .command)
        let selected = window.buttons.matching(NSPredicate(format: "identifier == %@ AND selected == YES", tracking.identifier))
        XCTAssertTrue(selected.firstMatch.waitForExistence(timeout: timeout))
        XCTAssertFalse(discovery.isSelected)
        XCTAssertFalse(wallet.isSelected)
    }

    private func launchPreview() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        return app
    }

    private func narrow(_ window: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // Drag the native resize border below the toolbar to the window's 760-point minimum width.
        let width = window.frame.width
        if width > 785 {
            let leftEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            let rightEdge = leftEdge.withOffset(CGVector(dx: width - 1, dy: 0))
            rightEdge.click(forDuration: 0.1, thenDragTo: leftEdge.withOffset(CGVector(dx: 750, dy: 0)))
        }
        XCTAssertLessThanOrEqual(window.frame.width, 785, "Native window did not resize to its narrow layout", file: file, line: line)
    }
}
