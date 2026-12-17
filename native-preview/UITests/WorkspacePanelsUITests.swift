import XCTest

@MainActor
final class WorkspacePanelsUITests: XCTestCase {
    private let timeout: TimeInterval = 5

    func testNewShortcutOpensCreatePopoverAndAIIntake() {
        let app = launchPreview()
        defer { app.terminate() }
        let createAI = app.buttons["workspace.create.ai"]
        let closeAI = app.buttons["ai-recognize.close"]

        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(createAI.waitForExistence(timeout: timeout))
        createAI.click()

        XCTAssertTrue(closeAI.waitForExistence(timeout: timeout))
        XCTAssertTrue(app.buttons["选择图片…"].exists)
        XCTAssertFalse(createAI.exists)
        closeAI.click()
        XCTAssertTrue(closeAI.waitForNonExistence(timeout: timeout))
    }

    func testAIAndSettingsShortcutsOpenTheirSheets() {
        let app = launchPreview()
        defer { app.terminate() }
        let closeAI = app.buttons["ai-recognize.close"]
        let closeSettings = app.buttons["settings.close"]

        app.typeKey("i", modifierFlags: .command)
        XCTAssertTrue(closeAI.waitForExistence(timeout: timeout))
        closeAI.click()
        XCTAssertTrue(closeAI.waitForNonExistence(timeout: timeout))

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["Mac 运行与状态"].waitForExistence(timeout: timeout))
        let notifications = app.descendants(matching: .any)["settings.tab.notifications"]
        XCTAssertTrue(notifications.waitForExistence(timeout: timeout))
        notifications.click()
        XCTAssertTrue(app.staticTexts["默认提醒"].waitForExistence(timeout: timeout))
        closeSettings.click()
        XCTAssertTrue(closeSettings.waitForNonExistence(timeout: timeout))
    }

    func testPendingReceiptReviewReturnsWithoutResolvingReceipt() {
        let app = launchPreview()
        defer { app.terminate() }
        let receipts = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pending.receipt."))
        let overview = app.staticTexts["待办汇总"]
        let review = app.staticTexts["核对回执归属"]

        app.buttons["workspace.pending"].click()
        XCTAssertTrue(overview.waitForExistence(timeout: timeout))
        XCTAssertTrue(receipts.firstMatch.waitForExistence(timeout: timeout))
        let receipt = app.buttons[receipts.firstMatch.identifier]
        receipt.click()

        XCTAssertTrue(review.waitForExistence(timeout: timeout))
        XCTAssertTrue(app.buttons["忽略这条回执"].exists)
        app.buttons["pending.back"].click()
        XCTAssertTrue(overview.waitForExistence(timeout: timeout))
        XCTAssertTrue(receipt.waitForExistence(timeout: timeout))
        XCTAssertFalse(review.exists)
    }

    func testEnrollmentQRStaysClosedOnHoverAndShowsOnlyCodeOnClick() {
        let app = launchPreview()
        defer { app.terminate() }
        let trigger = app.buttons["entry.qr"]
        let code = app.images["entry.qr.image"]
        XCTAssertTrue(trigger.waitForExistence(timeout: timeout))
        let anchor = trigger.frame

        trigger.hover()
        XCTAssertFalse(code.waitForExistence(timeout: 1), "Hover must not open the QR popover")
        trigger.click()

        XCTAssertTrue(code.waitForExistence(timeout: timeout))
        let popover = app.popovers.containing(.image, identifier: "entry.qr.image").firstMatch
        XCTAssertTrue(popover.exists)
        XCTAssertEqual(popover.images.count, 1)
        XCTAssertEqual(popover.buttons.count, 0)
        XCTAssertEqual(popover.staticTexts.count, 0)
        // Either vertical placement is valid when the screen does not fit the preferred edge.
        XCTAssertTrue(code.frame.minX <= anchor.midX && anchor.midX <= code.frame.maxX)
        XCTAssertLessThan(abs(code.frame.midY - anchor.midY), code.frame.height / 2 + anchor.height + 48)

        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(code.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(trigger.exists)
    }

    private func launchPreview() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: timeout))
        return app
    }
}
