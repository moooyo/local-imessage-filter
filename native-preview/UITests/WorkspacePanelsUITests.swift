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

    func testAIShortcutOpensIntakeSheet() {
        let app = launchPreview()
        defer { app.terminate() }
        let closeAI = app.buttons["ai-recognize.close"]

        app.typeKey("i", modifierFlags: .command)
        XCTAssertTrue(closeAI.waitForExistence(timeout: timeout))
        closeAI.click()
        XCTAssertTrue(closeAI.waitForNonExistence(timeout: timeout))
    }

    func testSettingsShortcutOpensSeparateWindowWithAllSixDestinations() {
        let app = launchPreview()
        defer { app.terminate() }
        let workspace = app.windows.containing(.button, identifier: "workspace.pending").firstMatch
        let settings = app.windows.containing(.any, identifier: "settings.tab.operations").firstMatch

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settings.waitForExistence(timeout: timeout))
        XCTAssertTrue(workspace.exists)
        assertSettingsPaneTitle("运行与状态", in: settings)
        XCTAssertTrue(settings.buttons["暂停本机识别"].exists)
        for tab in ["operations", "consumed", "sources", "notifications", "walletExport", "hiddenTrash"] {
            XCTAssertTrue(settings.descendants(matching: .any)["settings.tab.\(tab)"].exists)
        }
        XCTAssertFalse(settings.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", "设置", "设置"))
            .firstMatch.exists, "The sidebar should not repeat the settings window label")

        settings.descendants(matching: .any)["settings.tab.consumed"].click()
        assertSettingsPaneTitle("已消费信息", in: settings)
        XCTAssertTrue(settings.buttons["预览 JSONL"].waitForExistence(timeout: timeout))

        settings.descendants(matching: .any)["settings.tab.notifications"].click()
        assertSettingsPaneTitle("提醒与免打扰", in: settings)
        XCTAssertTrue(settings.staticTexts["默认提醒"].waitForExistence(timeout: timeout))
        settings.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(settings.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(workspace.exists)
    }

    func testExportSettingsAndAIActionReturnsToExistingWorkspace() {
        let app = launchPreview()
        defer { app.terminate() }
        let workspaces = app.windows.containing(.button, identifier: "workspace.pending")
        let settings = app.windows.containing(.any, identifier: "settings.tab.operations").firstMatch

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settings.waitForExistence(timeout: timeout))
        settings.descendants(matching: .any)["settings.tab.walletExport"].click()
        XCTAssertTrue(settings.buttons["生成预览"].waitForExistence(timeout: timeout))
        let recognize = settings.buttons["AI 识别银行卡截图"]
        XCTAssertTrue(recognize.waitForExistence(timeout: timeout))
        recognize.click()
        XCTAssertTrue(settings.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(workspaces.firstMatch.buttons["ai-recognize.close"].waitForExistence(timeout: timeout))
        XCTAssertEqual(workspaces.count, 1)
    }

    func testPreviewCommandsStayAvailableWithoutMoreInTheToolbar() {
        let app = launchPreview()
        defer { app.terminate() }
        let workspace = app.windows.containing(.button, identifier: "workspace.pending").firstMatch
        XCTAssertFalse(workspace.descendants(matching: .any)["workspace.more"].exists)

        let menu = app.menuBars.menuBarItems["预览"]
        XCTAssertTrue(menu.waitForExistence(timeout: timeout))
        menu.click()
        menu.menuItems["模拟新活动到达"].click()
        let arrival = workspace.buttons["1 条新活动"]
        XCTAssertTrue(arrival.waitForExistence(timeout: timeout))

        menu.click()
        menu.menuItems["重置示例"].click()
        XCTAssertTrue(arrival.waitForNonExistence(timeout: timeout))
    }

    func testSettingsActionReopensClosedWorkspace() {
        let app = launchPreview()
        defer { app.terminate() }
        let workspace = app.windows.containing(.button, identifier: "workspace.pending").firstMatch
        let settings = app.windows.containing(.any, identifier: "settings.tab.operations").firstMatch

        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settings.waitForExistence(timeout: timeout))
        workspace.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(workspace.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(settings.exists)
        settings.buttons["按日期重新分析…"].click()

        XCTAssertTrue(settings.waitForNonExistence(timeout: timeout))
        XCTAssertTrue(workspace.waitForExistence(timeout: timeout))
        XCTAssertTrue(workspace.buttons["重新排队分析"].waitForExistence(timeout: timeout))
    }

    func testPendingReceiptReviewReturnsWithoutResolvingReceipt() {
        let app = launchPreview()
        defer { app.terminate() }
        let receipts = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pending.receipt."))
        let overview = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "pending.title", "待办汇总"
        )).firstMatch
        let review = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "pending.title", "核对回执归属"
        )).firstMatch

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
        // The default campaign requires qualification review before showing its enrollment link.
        let campaign = app.descendants(matching: .any)["discovery.offer.offer-bocom-market"]
        XCTAssertTrue(campaign.waitForExistence(timeout: timeout))
        campaign.rightClick()
        let qualification = app.menuItems["调整资格判断"]
        XCTAssertTrue(qualification.waitForExistence(timeout: timeout))
        qualification.hover()
        let eligible = app.menuItems["手动标为适用"]
        XCTAssertTrue(eligible.waitForExistence(timeout: timeout))
        eligible.click()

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

    private func assertSettingsPaneTitle(_ expected: String, in settings: XCUIElement,
                                         file: StaticString = #filePath, line: UInt = #line) {
        let title = settings.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND (label == %@ OR value == %@)", "settings.pane.title", expected, expected
        )).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: timeout), "Expected settings title: \(expected)", file: file, line: line)
    }

    private func launchPreview() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: timeout))
        return app
    }
}
