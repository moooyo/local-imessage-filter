import XCTest

@MainActor
final class WorkspaceDetailUITests: XCTestCase {
    func testDiscoveryScheduleReflowsWithoutChangingTheSelectedOffer() {
        let app = launchPreview()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let offer = window.descendants(matching: .any)["discovery.offer.offer-bocom-market"].firstMatch
        let deadline = window.staticTexts["offer.detail.deadline"]
        let cadence = window.staticTexts["offer.detail.cadence"]
        XCTAssertTrue(offer.isSelected)
        XCTAssertTrue(deadline.waitForExistence(timeout: 5))
        XCTAssertTrue(cadence.exists)
        let originalDeadline = deadline.frame
        let originalCadence = cadence.frame

        resizeWorkspaceToMinimumWidth(window)

        XCTAssertTrue(offer.isSelected, "Resizing must not change the selected offer")
        let narrowDeadline = deadline.frame
        let narrowCadence = cadence.frame
        XCTAssertGreaterThanOrEqual(narrowCadence.minY, narrowDeadline.maxY - 1,
                                    "The cadence should use its own line at compact detail widths")
        assertSingleLine(narrowDeadline, comparedWith: originalDeadline, name: "Deadline")
        assertSingleLine(narrowCadence, comparedWith: originalCadence, name: "Cadence")
    }

    func testTrackingDetailRetainsSelectionAndOriginalOfferActionWhenNarrowed() {
        let app = launchPreview()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        app.typeKey("2", modifierFlags: .command)
        let campaign = window.descendants(matching: .any)["tracking.row.offer-cmb-trip"].firstMatch
        XCTAssertTrue(campaign.waitForExistence(timeout: 5))
        campaign.click()
        XCTAssertTrue(campaign.isSelected)

        resizeWorkspaceToMinimumWidth(window)

        XCTAssertTrue(campaign.isSelected, "Resizing must preserve the tracked campaign")
        let original = window.buttons["查看原活动"]
        XCTAssertTrue(original.isHittable)
        original.click()
        let offer = window.descendants(matching: .any)["discovery.offer.offer-cmb-trip"].firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 5))
        XCTAssertTrue(offer.isSelected)
    }

    func testWalletDetailKeepsSharedBalanceAndActionsReadableWhenNarrowed() {
        let app = launchPreview()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        app.typeKey("3", modifierFlags: .command)
        let balance = window.staticTexts["wallet.detail.balance"]
        let shared = window.staticTexts["2 张卡共享"].firstMatch
        XCTAssertTrue(shared.waitForExistence(timeout: 5))
        XCTAssertTrue(balance.exists)
        let originalBalance = balance.frame

        resizeWorkspaceToMinimumWidth(window)

        XCTAssertTrue(shared.exists, "Resizing must preserve the selected shared pool")
        let narrowBalance = balance.frame
        assertSingleLine(narrowBalance, comparedWith: originalBalance, name: "Balance and unit")
        XCTAssertGreaterThanOrEqual(shared.frame.minY, narrowBalance.maxY - 1, "The shared badge should move below the balance")
        XCTAssertTrue(window.buttons["校准余额"].isHittable)
        let recordUse = window.buttons["记录使用"]
        XCTAssertTrue(recordUse.isHittable)
        recordUse.click()
        XCTAssertTrue(app.buttons["确认扣减"].waitForExistence(timeout: 5))
    }

    private func assertSingleLine(_ frame: CGRect, comparedWith original: CGRect, name: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(frame.width, original.width - 2, "\(name) should not be squeezed", file: file, line: line)
        XCTAssertLessThanOrEqual(frame.height, original.height + 2, "\(name) should stay on one line", file: file, line: line)
    }

    private func launchPreview() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        return app
    }
}

@MainActor
func resizeWorkspaceToMinimumWidth(_ window: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    // Drag the native resize border below the toolbar to the window's 760-point minimum width.
    let width = window.frame.width
    if width > 785 {
        let leftEdge = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        let rightEdge = leftEdge.withOffset(CGVector(dx: width - 1, dy: 0))
        rightEdge.click(forDuration: 0.1, thenDragTo: leftEdge.withOffset(CGVector(dx: 750, dy: 0)))
    }
    XCTAssertLessThanOrEqual(window.frame.width, 785, "Native window did not resize to its narrow layout", file: file, line: line)
}
