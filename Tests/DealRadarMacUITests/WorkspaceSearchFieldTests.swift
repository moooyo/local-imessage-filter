import AppKit
@testable import DealRadarMacUI
import SwiftUI
import XCTest

@MainActor
final class WorkspaceSearchFieldTests: XCTestCase {
    func testNativeSearchUpdatesAndClearsQuery() {
        var query = ""
        let configuration = WorkspaceSearchField(
            text: Binding(get: { query }, set: { query = $0 }), prompt: "筛选发现…",
            focusRequest: 0, isGlobalSearch: false, onExitGlobalSearch: {}
        )
        let coordinator = configuration.makeCoordinator()
        let field = NSSearchField()
        field.stringValue = "5392"
        coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(query, "5392")

        field.stringValue = ""
        coordinator.updateQuery(field)
        XCTAssertEqual(query, "")
    }

    func testEscapeClearsLocalQueryButExitsGlobalScopeWithQueryIntact() {
        var query = "5392"
        var didExit = false
        let text = Binding(get: { query }, set: { query = $0 })
        let editor = NSTextView()
        editor.string = query
        let field = NSSearchField()
        let escape = #selector(NSResponder.cancelOperation(_:))
        let local = WorkspaceSearchField(text: text, prompt: "筛选发现…", focusRequest: 0,
                                         isGlobalSearch: false, onExitGlobalSearch: { didExit = true }).makeCoordinator()
        XCTAssertTrue(local.control(field, textView: editor, doCommandBy: escape))
        XCTAssertEqual(query, "")
        XCTAssertEqual(editor.string, "")
        XCTAssertFalse(didExit)

        query = "5392"
        let global = WorkspaceSearchField(text: text, prompt: "搜索全部空间…", focusRequest: 1,
                                          isGlobalSearch: true, onExitGlobalSearch: { didExit = true }).makeCoordinator()
        XCTAssertTrue(global.control(field, textView: editor, doCommandBy: escape))
        XCTAssertTrue(didExit)
        XCTAssertEqual(query, "5392")
    }
}
