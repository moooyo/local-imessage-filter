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
        coordinator.beginSearch()
        XCTAssertEqual(query, "")

        let field = NSSearchField()
        field.stringValue = "5392"
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(query, "5392")
        coordinator.beginSearch()
        XCTAssertEqual(query, "5392")

        field.stringValue = ""
        coordinator.updateQuery(field)
        XCTAssertEqual(query, "")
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
