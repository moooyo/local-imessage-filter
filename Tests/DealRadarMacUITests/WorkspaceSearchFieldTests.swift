import AppKit
@testable import DealRadarMacUI
import SwiftUI
import XCTest

@MainActor
final class WorkspaceSearchFieldTests: XCTestCase {
    func testNativeSearchStartsUpdatesAndClearsWithoutExiting() {
        var query: String?
        let coordinator = WorkspaceSearchField(
            query: Binding(get: { query }, set: { query = $0 }), focusRequest: 0
        ).makeCoordinator()
        XCTAssertNil(query)
        coordinator.activateSearch()
        XCTAssertEqual(query, "")

        let field = NSSearchField()
        field.stringValue = "5392"
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(query, "5392")
        coordinator.activateSearch()
        XCTAssertEqual(query, "5392")

        field.stringValue = ""
        coordinator.updateQuery(field)
        XCTAssertEqual(query, "")
    }

    func testSearchActivationClosesToolbarPanelWithoutChangingTheQuery() {
        let ui = PreviewUIActions()
        ui.toolbarPanel = .pending
        var query: String? = "5392"
        let coordinator = WorkspaceSearchField(
            query: Binding(get: { query }, set: { query = $0 }), focusRequest: 0
        ).makeCoordinator()
        coordinator.onActivate = { ui.toolbarPanel = nil }
        coordinator.activateSearch()
        XCTAssertNil(ui.toolbarPanel)
        XCTAssertEqual(query, "5392")
    }

    func testToolbarPanelsAreExclusiveAndOldDismissalDoesNotCloseNewPanel() {
        let ui = PreviewUIActions()
        ui.setToolbarPanel(.pending, presented: true)
        XCTAssertEqual(ui.toolbarPanel, .pending)
        ui.setToolbarPanel(.add, presented: true)
        ui.setToolbarPanel(.pending, presented: false)
        XCTAssertEqual(ui.toolbarPanel, .add)
        ui.closeAllModals()
        XCTAssertNil(ui.toolbarPanel)
    }

    func testEscapeExitsSearchAndLateFieldUpdatesStayClosed() {
        var query: String? = "5392"
        let coordinator = WorkspaceSearchField(
            query: Binding(get: { query }, set: { query = $0 }), focusRequest: 0
        ).makeCoordinator()
        let field = NSSearchField()
        field.stringValue = "5392"
        let editor = NSTextView()
        let escape = #selector(NSResponder.cancelOperation(_:))
        XCTAssertTrue(coordinator.control(field, textView: editor, doCommandBy: escape))
        XCTAssertNil(query)
        coordinator.updateQuery(field)
        XCTAssertNil(query)
        XCTAssertFalse(coordinator.control(field, textView: editor, doCommandBy: escape))
    }
}
