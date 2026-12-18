import DealRadarCore
@testable import DealRadarMacUI
import XCTest

@MainActor
final class WorkspaceSearchFieldTests: XCTestCase {
    func testSearchViewOnlyAppearsForNonWhitespaceInput() throws {
        let store = WorkspaceStore(container: try DatabaseContainer(inMemory: true))
        XCTAssertFalse(store.isGlobalSearch)
        XCTAssertEqual(store.currentNavigationTitle(), "发现")

        store.globalSearchQuery = ""
        XCTAssertFalse(store.isGlobalSearch)

        store.globalSearchQuery = "   "
        XCTAssertFalse(store.isGlobalSearch)

        store.globalSearchQuery = "5392"
        XCTAssertTrue(store.isGlobalSearch)

        store.globalSearchQuery = ""
        XCTAssertFalse(store.isGlobalSearch)
        XCTAssertEqual(store.globalSearchQuery, "", "Clearing text keeps the active search session open until dismissed")

        store.endGlobalSearch()
        XCTAssertNil(store.globalSearchQuery)
        XCTAssertFalse(store.isGlobalSearch)
    }

    func testToolbarPanelsAreExclusiveAndOldDismissalDoesNotCloseNewPanel() {
        let ui = PreviewUIActions()
        ui.setToolbarPanel(.pending, presented: true)
        XCTAssertEqual(ui.toolbarPanel, .pending)
        ui.setToolbarPanel(.add, presented: true)
        XCTAssertEqual(ui.toolbarPanel, .add)
        ui.setToolbarPanel(.pending, presented: false)
        XCTAssertEqual(ui.toolbarPanel, .add)
        ui.closeAllModals()
        XCTAssertNil(ui.toolbarPanel)
    }
}
