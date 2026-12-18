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

    func testGlobalSearchAutoSelectsFirstMatchInPlaceWithoutMutatingActiveSpace() throws {
        let container = try DatabaseContainer(inMemory: true)
        let now = "2026-12-18T02:00:00Z"
        let offers = OfferRepository(container: container)
        let wallet = WalletRepository(container: container)
        let offer = try offers.insertOffer(OfferRecord(
            id: "search-offer", issuer: "招商银行", title: "周末餐饮奖励",
            benefit: "满 ¥100 减 ¥20", category: .directDiscount, publishedAt: now, createdAt: now
        ))
        let card = try wallet.saveHolding(HoldingRecord(
            id: "search-card", kind: .card, institution: "招商银行", name: "经典白金卡",
            network: .visa, cardType: .credit, last4: "1234", createdAt: now, updatedAt: now
        ), now: now)
        _ = try wallet.grantEntitlements([
            EntitlementRecord(
                id: "search-lounge", family: .allowancePool, issuer: "招商银行",
                title: "机场贵宾厅", valueDisplay: "6 次", linkedHoldingIds: [card.id], createdAt: now
            )
        ], now: now)

        let store = WorkspaceStore(container: container)
        store.openSpace(.tracking)
        XCTAssertEqual(store.activeSpace, .tracking)

        store.globalSearchQuery = "贵宾"
        XCTAssertTrue(store.isGlobalSearch)
        XCTAssertEqual(store.activeSpace, .tracking, "In-place search must not mutate the underlying active space")
        XCTAssertEqual(
            store.effectiveGlobalSearchPreviewTarget,
            .entitlement(id: "search-lounge", contextHoldingId: card.id)
        )

        store.globalSearchQuery = "招商银行"
        XCTAssertEqual(
            store.effectiveGlobalSearchPreviewTarget,
            .entitlement(id: "search-lounge", contextHoldingId: card.id)
        )
        store.globalSearchPreviewTarget = .offer(id: offer.id)
        XCTAssertEqual(store.effectiveGlobalSearchPreviewTarget, .offer(id: offer.id))

        store.endGlobalSearch()
        XCTAssertNil(store.effectiveGlobalSearchPreviewTarget)
        XCTAssertEqual(store.activeSpace, .tracking, "Exiting search must restore the user's original space")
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
