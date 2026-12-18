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

    func testEndingNativeEditingKeepsQueryAndDoesNotStealAnotherFieldsFocus() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let root = try XCTUnwrap(window.contentView)
        let search = WorkspaceSearchField.SearchField(frame: CGRect(x: 8, y: 52, width: 236, height: 30))
        let otherField = NSTextField(frame: CGRect(x: 8, y: 8, width: 236, height: 30))
        root.addSubview(search)
        root.addSubview(otherField)
        search.stringValue = "5392"

        XCTAssertTrue(window.makeFirstResponder(search))
        let searchEditor = try XCTUnwrap(search.currentEditor())
        XCTAssertTrue(window.firstResponder === searchEditor)
        search.endKeyboardEditing()
        XCTAssertNil(search.currentEditor())
        XCTAssertEqual(search.stringValue, "5392")

        XCTAssertTrue(window.makeFirstResponder(otherField))
        let otherEditor = try XCTUnwrap(otherField.currentEditor())
        search.endKeyboardEditing()
        XCTAssertTrue(window.firstResponder === otherEditor)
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
