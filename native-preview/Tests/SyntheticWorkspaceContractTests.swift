import DealRadarCore
import XCTest

@MainActor
final class SyntheticWorkspaceContractTests: XCTestCase {
    func testDiscoveryDefaultHidesIneligibleAndSupportsAliasSearch() {
        let store = SyntheticWorkspaceStore(capabilities: .mac)

        let defaultOffers = store.discoveryOffers(
            scope: .discovery,
            institutionKey: nil,
            includeIneligible: false,
            searchQuery: ""
        )
        XCTAssertFalse(
            defaultOffers.contains(where: { $0.id == SyntheticWorkspaceFixtures.OfferID.apply }),
            "Ineligible offers should remain hidden unless explicitly filtered in."
        )

        let withIneligible = store.discoveryOffers(
            scope: .discovery,
            institutionKey: nil,
            includeIneligible: true,
            searchQuery: ""
        )
        XCTAssertTrue(
            withIneligible.contains(where: {
                $0.id == SyntheticWorkspaceFixtures.OfferID.apply && $0.fitStatus == .ineligible
            })
        )

        let aliasHits = store.discoveryOffers(
            scope: .discovery,
            institutionKey: nil,
            includeIneligible: false,
            searchQuery: "交行"
        )
        XCTAssertEqual(aliasHits.map(\.id), [SyntheticWorkspaceFixtures.OfferID.market])

        let favorites = store.discoveryOffers(
            scope: .favorites,
            institutionKey: nil,
            includeIneligible: false,
            searchQuery: ""
        )
        XCTAssertTrue(favorites.allSatisfy(\.offer.isFavorite))
        XCTAssertEqual(
            Set(favorites.map(\.id)),
            Set([SyntheticWorkspaceFixtures.OfferID.dining, SyntheticWorkspaceFixtures.OfferID.fly])
        )
    }

    func testInstantTrackingDefaultsRemindersOffAndSupportsUndo() {
        let store = SyntheticWorkspaceStore(capabilities: .iphone)
        let targetId = SyntheticWorkspaceFixtures.OfferID.dining

        let token = store.toggleTracking(offerId: targetId)
        XCTAssertNotNil(token)

        let detail = store.offerDetail(offerId: targetId)
        XCTAssertEqual(detail?.isTracked, true)
        XCTAssertEqual(detail?.reminderLevel, .off, "Newly added tracked offers must start with reminders off.")

        let tracked = store.trackedCampaigns(filter: .all)
        XCTAssertEqual(tracked.first?.id, targetId, "Most recently added tracked campaign should appear first.")

        if let token {
            XCTAssertTrue(store.performUndo(token))
        }
        XCTAssertEqual(store.offerDetail(offerId: targetId)?.isTracked, false)
    }

    func testWorkingTrackedActionConfirmOpenOccurrenceAndStaleGuard() throws {
        let store = SyntheticWorkspaceStore(capabilities: .mac)
        let marketId = SyntheticWorkspaceFixtures.OfferID.market

        let openOccurrence = try XCTUnwrap(store.offerDetail(offerId: marketId)?.openOccurrence)
        XCTAssertEqual(openOccurrence.kind, .enrollmentWindow)
        XCTAssertEqual(openOccurrence.slotKey, "2026-12-18@12:00")
        XCTAssertTrue(openOccurrence.stableID.hasPrefix("occ:"))
        XCTAssertTrue(openOccurrence.stableID.hasSuffix(":enrollment:2026-12-18@12:00"))

        let initialPendingDeadlines = store.pendingProjection().deadlineItems
        XCTAssertTrue(initialPendingDeadlines.contains(where: { $0.id == openOccurrence.stableID }))

        let token = try store.confirmOpenOccurrence(identity: openOccurrence.identity)
        XCTAssertEqual(store.offerDetail(offerId: marketId)?.openOccurrence?.enrollmentState, .enrolled)
        XCTAssertFalse(
            store.pendingProjection().deadlineItems.contains(where: { $0.id == openOccurrence.stableID }),
            "Confirmed manual occurrence should clear from pending deadlines."
        )

        // Duplicate confirmation must be rejected as stale state rather than silently overwriting.
        XCTAssertThrowsError(try store.confirmOpenOccurrence(identity: openOccurrence.identity)) { error in
            guard case WorkspaceWriteError.staleState = error else {
                return XCTFail("Expected WorkspaceWriteError.staleState, got \(error)")
            }
        }

        XCTAssertTrue(store.performUndo(token))
        XCTAssertEqual(store.offerDetail(offerId: marketId)?.openOccurrence?.enrollmentState, .notEnrolled)
    }

    func testSharedPoolRepeatedAcrossTwoLinkedCardsAndCountedOnce() {
        let store = SyntheticWorkspaceStore(capabilities: .mac)
        let groups = store.walletCardGroups()

        let classicGroup = groups.first(where: { $0.id == SyntheticWorkspaceFixtures.HoldingID.cmbClassic })
        let airlineGroup = groups.first(where: { $0.id == SyntheticWorkspaceFixtures.HoldingID.cmbAirline })
        let emptyCardGroup = groups.first(where: { $0.id == SyntheticWorkspaceFixtures.HoldingID.icbcGold })
        let independentGroup = groups.first(where: { $0.id == "independent" })

        XCTAssertEqual(classicGroup?.rows.first?.entitlement.id, SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)
        XCTAssertEqual(airlineGroup?.rows.first?.entitlement.id, SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)
        XCTAssertEqual(classicGroup?.rows.first?.sharedCardCount, 2)
        XCTAssertEqual(emptyCardGroup?.rows.count, 0, "Empty cards should remain visible inline.")
        XCTAssertEqual(independentGroup?.rows.first?.entitlement.id, SyntheticWorkspaceFixtures.EntitlementID.independentCinema)

        // Shared pool holds 3.50 points (350 minorUnits) and must be counted ONCE across both cards.
        let metrics = store.walletSummaryMetrics()
        XCTAssertEqual(metrics.deduplicatedPoolPoints.minorUnits, 350)
        XCTAssertEqual(metrics.availableVoucherCount, 2)
        XCTAssertEqual(metrics.redeemableMiles.minorUnits, 2_864_000)
    }

    func testMacSharedPoolReceiptConfirmationAndDeviceBoundary() throws {
        // iPhone must never expose or accept Mac-only ambiguous receipt confirmations.
        let iphoneStore = SyntheticWorkspaceStore(capabilities: .iphone)
        XCTAssertTrue(iphoneStore.pendingReceipts().isEmpty)
        XCTAssertTrue(iphoneStore.pendingProjection().receipts.isEmpty)
        XCTAssertThrowsError(
            try iphoneStore.confirmReceipt(
                receiptId: SyntheticWorkspaceFixtures.ReceiptID.sharedPoolUsage,
                choice: .ignore
            )
        ) { error in
            guard case WorkspaceWriteError.unsupportedOnDevice = error else {
                return XCTFail("Expected WorkspaceWriteError.unsupportedOnDevice, got \(error)")
            }
        }

        // Mac exposes and resolves both shared-pool usage receipt and ambiguous enrollment receipt.
        let macStore = SyntheticWorkspaceStore(capabilities: .mac)
        XCTAssertEqual(macStore.pendingReceipts().count, 2)

        let poolReceiptId = SyntheticWorkspaceFixtures.ReceiptID.sharedPoolUsage
        XCTAssertThrowsError(try macStore.confirmReceipt(
            receiptId: poolReceiptId,
            choice: .applySharedPoolUsage(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.coffeeVoucherA)
        ))
        XCTAssertEqual(macStore.pendingReceipts().count, 2)
        XCTAssertEqual(macStore.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 350)
        let poolReceiptUndo = try XCTUnwrap(macStore.confirmReceipt(
            receiptId: poolReceiptId,
            choice: .applySharedPoolUsage(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)
        ))
        XCTAssertEqual(macStore.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 300)
        XCTAssertEqual(macStore.pendingReceipts().count, 1)

        // Perform an independent subsequent manual deduction of 0.50 points (balance -> 2.50).
        _ = try macStore.deductSharedPool(
            entitlementId: SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool,
            minorUnits: 50
        )
        XCTAssertEqual(macStore.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 250)

        // Undoing ONLY the receipt confirmation must revert the receipt's -0.50 entry while keeping the manual -0.50 entry!
        XCTAssertTrue(macStore.performUndo(poolReceiptUndo))
        XCTAssertEqual(macStore.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 300)
        XCTAssertEqual(macStore.pendingReceipts().count, 2)

        // Confirm ambiguous enrollment receipt onto Winter Dining challenge.
        let enrollUndo = try XCTUnwrap(macStore.confirmReceipt(
            receiptId: SyntheticWorkspaceFixtures.ReceiptID.winterEnrollment,
            choice: .bindOffer(offerId: SyntheticWorkspaceFixtures.OfferID.winterDining)
        ))
        let diningDetail = macStore.offerDetail(offerId: SyntheticWorkspaceFixtures.OfferID.winterDining)
        XCTAssertEqual(diningDetail?.isTracked, true)
        XCTAssertEqual(diningDetail?.openOccurrence?.enrollmentState, .enrolled)

        XCTAssertTrue(macStore.performUndo(enrollUndo))
        XCTAssertEqual(macStore.offerDetail(offerId: SyntheticWorkspaceFixtures.OfferID.winterDining)?.isTracked, false)
    }

    func testIgnoringCampaignCanOnlyRestoreTheReviewedReceiptInItsOwnWorkspace() throws {
        let store = SyntheticWorkspaceStore(capabilities: .mac)
        let peer = SyntheticWorkspaceStore(capabilities: .mac)
        let id = SyntheticWorkspaceFixtures.ReceiptID.winterEnrollment
        let undo = try XCTUnwrap(store.confirmReceipt(receiptId: id, choice: .ignore))
        let otherUndo = try XCTUnwrap(peer.confirmReceipt(receiptId: id, choice: .ignore))
        XCTAssertEqual(store.pendingReceipts().count, 1)
        XCTAssertFalse(peer.performUndo(undo))
        XCTAssertEqual(peer.pendingReceipts().count, 1)
        XCTAssertTrue(store.performUndo(undo))
        XCTAssertEqual(store.pendingReceipts().count, 2)
        XCTAssertFalse(store.performUndo(undo))
        XCTAssertTrue(peer.performUndo(otherUndo))
    }

    func testWalletTargetedUndoPreservesIndependentPeerActions() throws {
        let store = SyntheticWorkspaceStore(capabilities: .iphone)
        let voucherA = SyntheticWorkspaceFixtures.EntitlementID.coffeeVoucherA
        let voucherB = SyntheticWorkspaceFixtures.EntitlementID.coffeeVoucherB
        let poolId = SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool

        // Use two independent equal-value vouchers, then undo ONLY A.
        let undoA = try store.markVoucherUsed(entitlementId: voucherA)
        _ = try store.markVoucherUsed(entitlementId: voucherB)

        XCTAssertEqual(store.entitlementDetail(entitlementId: voucherA, contextHoldingId: nil)?.entitlement.state, .used)
        XCTAssertEqual(store.entitlementDetail(entitlementId: voucherB, contextHoldingId: nil)?.entitlement.state, .used)
        XCTAssertEqual(store.walletSummaryMetrics().availableVoucherCount, 0)

        XCTAssertTrue(store.performUndo(undoA))
        XCTAssertEqual(store.entitlementDetail(entitlementId: voucherA, contextHoldingId: nil)?.entitlement.state, .available)
        XCTAssertEqual(
            store.entitlementDetail(entitlementId: voucherB, contextHoldingId: nil)?.entitlement.state,
            .used,
            "Targeted undo of Voucher A must leave independent Voucher B untouched."
        )
        XCTAssertEqual(store.walletSummaryMetrics().availableVoucherCount, 1)

        // Deduct shared pool, mark Voucher A used again, then undo ONLY the pool deduction.
        let undoPool = try store.deductSharedPool(entitlementId: poolId, minorUnits: 50)
        _ = try store.markVoucherUsed(entitlementId: voucherA)

        XCTAssertEqual(store.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 300)
        XCTAssertTrue(store.performUndo(undoPool))
        XCTAssertEqual(store.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 350)
        XCTAssertEqual(
            store.entitlementDetail(entitlementId: voucherA, contextHoldingId: nil)?.entitlement.state,
            .used,
            "Targeted undo of a shared-pool log entry must not revert unrelated voucher edits."
        )
    }

    func testCoreGuardsRejectManualOverDeductionAndIsolateResettableMemoryStores() throws {
        let storeA = SyntheticWorkspaceStore(capabilities: .mac)
        let storeB = SyntheticWorkspaceStore(capabilities: .mac)
        let poolId = SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool

        // Real WalletRepository.recordEntitlementUse must reject manual deductions exceeding remaining balance.
        XCTAssertThrowsError(try storeA.deductSharedPool(entitlementId: poolId, minorUnits: 400)) { error in
            guard case WorkspaceWriteError.invalidQuantity = error else {
                return XCTFail("Expected WorkspaceWriteError.invalidQuantity, got \(error)")
            }
        }
        XCTAssertEqual(storeA.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 350)

        // Dismissing the shared-pool receipt uses real ReceiptConfirmationService without mutating pool balance.
        XCTAssertNil(try storeA.confirmReceipt(
            receiptId: SyntheticWorkspaceFixtures.ReceiptID.sharedPoolUsage,
            choice: .ignore
        ))
        XCTAssertNil(storeA.activeToast?.undoToken)
        XCTAssertEqual(storeA.pendingReceipts().count, 1)
        XCTAssertEqual(storeA.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 350)

        // Separate store instances keep isolated in-memory containers.
        XCTAssertEqual(storeB.pendingReceipts().count, 2)

        // Reset restores a clean synthetic in-memory container.
        storeA.resetSyntheticLibrary()
        XCTAssertEqual(storeA.pendingReceipts().count, 2)
    }
}
