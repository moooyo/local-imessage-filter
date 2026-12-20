import DealRadarCore
@testable import DealRadarMacUI
import XCTest

@MainActor
final class SyntheticWorkspaceContractTests: XCTestCase {
    func testDiscoveryDefaultHidesIneligibleAndSupportsAliasSearch() {
        let store = SyntheticWorkspaceStore()

        let defaultOffers = store.discoveryOffers(
            scope: .discovery,
            institutionKey: nil,
            includeIneligible: false,
            searchQuery: ""
        )
        XCTAssertFalse(
            defaultOffers.contains(where: { $0.id == SyntheticWorkspaceFixtures.OfferID.apply }),
            "Card-apply / new-member offers must remain excluded from Discovery."
        )

        let withIneligible = store.discoveryOffers(
            scope: .discovery,
            institutionKey: nil,
            includeIneligible: true,
            searchQuery: ""
        )
        XCTAssertFalse(
            withIneligible.contains(where: { $0.id == SyntheticWorkspaceFixtures.OfferID.apply }),
            "Card-apply offers belong exclusively in the dedicated 开卡礼 space even when showing ineligible Discovery offers."
        )

        store.openSpace(.cardApply)
        let cardApplyOffers = store.filteredDiscoveryOffers()
        XCTAssertTrue(
            cardApplyOffers.contains(where: {
                $0.id == SyntheticWorkspaceFixtures.OfferID.apply && $0.fitStatus == .ineligible
            }),
            "The dedicated 开卡礼 space must surface card-apply offers including ineligible ones."
        )
        XCTAssertFalse(
            cardApplyOffers.contains(where: { $0.id == SyntheticWorkspaceFixtures.OfferID.market }),
            "Regular non-card-apply offers must not appear in 开卡礼."
        )
        store.openSpace(.discovery)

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
        // M5 Favorites retains favorited ineligible offers while hiding ended/expired favorited offers.
        XCTAssertEqual(
            Set(favorites.map(\.id)),
            Set([
                SyntheticWorkspaceFixtures.OfferID.dining,
                SyntheticWorkspaceFixtures.OfferID.fly,
                SyntheticWorkspaceFixtures.OfferID.ineligibleFavorite,
            ])
        )
        XCTAssertFalse(favorites.contains(where: { $0.id == SyntheticWorkspaceFixtures.OfferID.endedFavorite }))
    }

    func testInstantTrackingDefaultsRemindersOffAndSupportsUndo() {
        let store = SyntheticWorkspaceStore()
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
        let store = SyntheticWorkspaceStore()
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
        let store = SyntheticWorkspaceStore()
        let groups = store.walletCardGroups()

        let classicGroup = groups.first(where: { $0.id == SyntheticWorkspaceFixtures.HoldingID.cmbClassic })
        let airlineGroup = groups.first(where: { $0.id == SyntheticWorkspaceFixtures.HoldingID.cmbAirline })
        let emptyCardGroup = groups.first(where: { $0.id == SyntheticWorkspaceFixtures.HoldingID.icbcGold })
        let benefitRows = store.benefitGroups(statusFilter: .current, institutionKey: nil).flatMap(\.rows)

        XCTAssertTrue(groups.allSatisfy { $0.holding != nil }, "Wallet card groups must stay pure (actual holdings only).")
        XCTAssertEqual(classicGroup?.rows.first?.entitlement.id, SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)
        XCTAssertEqual(airlineGroup?.rows.first?.entitlement.id, SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)
        XCTAssertEqual(classicGroup?.rows.first?.sharedCardCount, 2)
        XCTAssertEqual(emptyCardGroup?.rows.count, 0, "Empty cards should remain visible inline.")
        XCTAssertTrue(benefitRows.contains(where: { $0.entitlement.id == SyntheticWorkspaceFixtures.EntitlementID.independentCinema }))

        // Shared pool holds 3.50 points (350 minorUnits) counted ONCE across both cards,
        // plus classic-only lounge pool (2.00 points = 200 minorUnits) -> 550 total deduplicated points.
        let metrics = store.walletSummaryMetrics()
        XCTAssertEqual(metrics.deduplicatedPoolPoints.minorUnits, 550)
        XCTAssertEqual(
            store.entitlementDetail(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool, contextHoldingId: nil)?.remainingBalance?.minorUnits,
            350
        )
        XCTAssertEqual(
            store.entitlementDetail(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.classicLoungePool, contextHoldingId: nil)?.remainingBalance?.minorUnits,
            200
        )
        XCTAssertEqual(metrics.availableVoucherCount, 2)
        // Cathay Pacific (28,640 = 2_864_000) + Air China (12,380 = 1_238_000) = 4_102_000.
        XCTAssertEqual(metrics.redeemableMiles.minorUnits, 4_102_000)
    }

    func testMacSharedPoolReceiptConfirmationAndReviewFlow() throws {
        let macStore = SyntheticWorkspaceStore()
        XCTAssertEqual(macStore.pendingReceipts().count, 2)
        XCTAssertEqual(macStore.pendingProjection().badgeCount, 8)

        let poolReceiptId = SyntheticWorkspaceFixtures.ReceiptID.sharedPoolUsage
        let poolReceipt = try XCTUnwrap(macStore.pendingReceipts().first(where: { $0.id == poolReceiptId }))
        XCTAssertEqual(
            Set(poolReceipt.pendingFact.candidateEntitlementIds),
            Set([
                SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool,
                SyntheticWorkspaceFixtures.EntitlementID.classicLoungePool,
            ])
        )
        XCTAssertThrowsError(try macStore.confirmReceipt(
            receiptId: poolReceiptId,
            choice: .applySharedPoolUsage(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.coffeeVoucherA)
        ))
        XCTAssertEqual(macStore.pendingReceipts().count, 2)
        XCTAssertEqual(macStore.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 550)
        let poolReceiptUndo = try XCTUnwrap(macStore.confirmReceipt(
            receiptId: poolReceiptId,
            choice: .applySharedPoolUsage(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool)
        ))
        XCTAssertEqual(macStore.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 500)
        XCTAssertEqual(
            macStore.entitlementDetail(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool, contextHoldingId: nil)?.remainingBalance?.minorUnits,
            300
        )
        XCTAssertEqual(
            macStore.entitlementDetail(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.classicLoungePool, contextHoldingId: nil)?.remainingBalance?.minorUnits,
            200
        )
        XCTAssertEqual(macStore.pendingReceipts().count, 1)

        // Perform an independent subsequent manual deduction of 0.50 points (balance -> 2.50 on shared pool).
        _ = try macStore.deductSharedPool(
            entitlementId: SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool,
            minorUnits: 50
        )
        XCTAssertEqual(macStore.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 450)

        // Undoing ONLY the receipt confirmation must revert the receipt's -0.50 entry while keeping the manual -0.50 entry!
        XCTAssertTrue(macStore.performUndo(poolReceiptUndo))
        XCTAssertEqual(macStore.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 500)
        XCTAssertEqual(
            macStore.entitlementDetail(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool, contextHoldingId: nil)?.remainingBalance?.minorUnits,
            300
        )
        XCTAssertEqual(macStore.pendingReceipts().count, 2)

        // After undo, choosing the alternate candidate pool debits only that pool and supports targeted undo too.
        let alternatePoolUndo = try XCTUnwrap(macStore.confirmReceipt(
            receiptId: poolReceiptId,
            choice: .applySharedPoolUsage(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.classicLoungePool)
        ))
        XCTAssertEqual(
            macStore.entitlementDetail(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool, contextHoldingId: nil)?.remainingBalance?.minorUnits,
            300
        )
        XCTAssertEqual(
            macStore.entitlementDetail(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.classicLoungePool, contextHoldingId: nil)?.remainingBalance?.minorUnits,
            150
        )
        XCTAssertEqual(macStore.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 450)
        XCTAssertTrue(macStore.performUndo(alternatePoolUndo))
        XCTAssertEqual(
            macStore.entitlementDetail(entitlementId: SyntheticWorkspaceFixtures.EntitlementID.classicLoungePool, contextHoldingId: nil)?.remainingBalance?.minorUnits,
            200
        )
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
        let store = SyntheticWorkspaceStore()
        let peer = SyntheticWorkspaceStore()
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

    func testUnpairedCodesStayInWalletUntilUserChooses() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = SourceRepository(container: db), wallet = WalletRepository(container: db)
        let time = "2026-12-11T08:00:00Z"
        let source = try repo.captureSource(.init(id: "pair", kind: .messages, streamKey: "test", receivedAt: time,
                                                  discoverStatus: .done, rawText: "已发放两张10元券，券码AAA和BBB"))
        func plan(_ code: String?) -> SourceRepository.FactPlan {
            .init(fact: .init(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "Bank", summary: "Gift",
                quantity: code == nil ? 2 : 1, amount: 10, unit: .cny, credentialCode: code, rewardKind: .voucher))
        }
        _ = try repo.commitFacts([plan(nil)], source: source)
        let first = try XCTUnwrap(wallet.fetchActiveEntitlements().first)
        _ = try wallet.recordEntitlementUse(entitlementId: first.id, entry: .init(kind: .use, deltaMinorUnits: -100,
            unit: .count, effectiveAt: time, origin: .manualMac))
        try repo.markSourceLaneStatus(sourceId: source.id, factStatus: .pending)
        _ = try repo.commitFacts([plan("BBB"), plan("AAA")], source: source)
        let store = SyntheticWorkspaceStore(container:db)
        XCTAssertEqual(store.walletSummaryMetrics().availableVoucherCount, 1)
        XCTAssertTrue(store.pendingReceipts().isEmpty)
        let id = try XCTUnwrap(wallet.fetchActiveEntitlements().first { $0.state == .available }?.id)
        let available = try XCTUnwrap(store.entitlementDetail(entitlementId: id, contextHoldingId: nil)?.entitlement)
        XCTAssertNil(available.credentialCode)
        XCTAssertEqual(available.rewardMetadata.pairing?.codes, ["AAA", "BBB"])
        try store.pairVoucherCode("BBB", basedOn: available)
        XCTAssertEqual(store.entitlementDetail(entitlementId: id, contextHoldingId: nil)?.entitlement.credentialCode, "BBB")
        XCTAssertEqual(store.walletSummaryMetrics().availableVoucherCount, 1)
    }

    func testLateCredentialConflictCanBeResolvedInThePanel() throws {
        for keepBoth in [false, true] {
            let db = try DatabaseContainer(inMemory: true)
            let repo = SourceRepository(container: db), wallet = WalletRepository(container: db)
            func send(_ sourceId: String, code: String?) throws {
                let source = try repo.captureSource(.init(id: sourceId, kind: .messages, streamKey: "test", upstreamId: sourceId,
                    receivedAt: "2026-12-11T08:00:00Z", discoverStatus: .done, rawText: "已发放10元券，券码AAA"))
                try repo.markSourceLaneStatus(sourceId: sourceId, factStatus: .pending)
                let fact = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "Bank",
                    summary: "Gift", amount: 10, unit: .cny, credentialCode: code, rewardKind: .voucher)
                _ = try repo.commitFacts([.init(fact: fact)], source: source)
            }
            try send("first", code: "AAA")
            try send("second", code: nil)
            try send("second", code: "AAA")
            let store = SyntheticWorkspaceStore(container:db)
            let pending = try XCTUnwrap(store.pendingProjection().receipts.first)
            XCTAssertEqual(pending.pendingFact.candidateEntitlementIds.count, 2)
            let chosen = try XCTUnwrap(wallet.fetchActiveEntitlements().first { ($0.credentialCode == nil) == keepBoth })
            _ = try store.confirmReceipt(receiptId: pending.id, choice: .matchVoucher(entitlementId: chosen.id))
            XCTAssertTrue(store.pendingReceipts().isEmpty)
            XCTAssertEqual(store.walletSummaryMetrics().availableVoucherCount, keepBoth ? 2 : 1)
        }
    }

    func testWalletTargetedUndoPreservesIndependentPeerActions() throws {
        let store = SyntheticWorkspaceStore()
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

        XCTAssertEqual(store.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 500)
        XCTAssertTrue(store.performUndo(undoPool))
        XCTAssertEqual(store.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 550)
        XCTAssertEqual(
            store.entitlementDetail(entitlementId: voucherA, contextHoldingId: nil)?.entitlement.state,
            .used,
            "Targeted undo of a shared-pool log entry must not revert unrelated voucher edits."
        )
    }

    func testCoreGuardsRejectManualOverDeductionAndIsolateResettableMemoryStores() throws {
        let storeA = SyntheticWorkspaceStore()
        let storeB = SyntheticWorkspaceStore()
        let poolId = SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool

        // Real WalletRepository.recordEntitlementUse must reject manual deductions exceeding remaining balance.
        XCTAssertThrowsError(try storeA.deductSharedPool(entitlementId: poolId, minorUnits: 400)) { error in
            guard case WorkspaceWriteError.invalidQuantity = error else {
                return XCTFail("Expected WorkspaceWriteError.invalidQuantity, got \(error)")
            }
        }
        XCTAssertEqual(storeA.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 550)

        // Dismissing the shared-pool receipt uses real ReceiptConfirmationService without mutating pool balance.
        XCTAssertNil(try storeA.confirmReceipt(
            receiptId: SyntheticWorkspaceFixtures.ReceiptID.sharedPoolUsage,
            choice: .ignore
        ))
        XCTAssertNil(storeA.activeToast?.undoToken)
        XCTAssertEqual(storeA.pendingReceipts().count, 1)
        XCTAssertEqual(storeA.walletSummaryMetrics().deduplicatedPoolPoints.minorUnits, 550)

        // Separate store instances keep isolated in-memory containers.
        XCTAssertEqual(storeB.pendingReceipts().count, 2)

        // Reset restores a clean synthetic in-memory container.
        storeA.resetSyntheticLibrary()
        XCTAssertEqual(storeA.pendingReceipts().count, 2)
    }

    func testPendingBadgeMirrorsKernelCountAndProgressReviewKeepsPanelNonEmpty() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        try SyntheticWorkspaceFixtures.seed(offerRepo: offerRepo, walletRepo: walletRepo, sourceRepo: sourceRepo)

        let store = SyntheticWorkspaceStore(container:container)
        XCTAssertEqual(store.pendingProjection().badgeCount, 8)
        XCTAssertEqual(store.pendingProjection().receipts.count, 2)

        // Commit a pending progress review: visible receipts grow to 3, but badgeCount stays at kernel count 8.
        let dining = try XCTUnwrap(try offerRepo.fetchOffer(id: SyntheticWorkspaceFixtures.OfferID.winterDining))
        let travel = try XCTUnwrap(try offerRepo.fetchOffer(id: SyntheticWorkspaceFixtures.OfferID.winterTravel))
        let progressSource = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-progress-review",
                kind: .messages,
                streamKey: "synthetic:messages",
                receivedAt: "2026-12-18T02:00:00Z",
                discoverStatus: .done,
                factStatus: .pending,
                rawText: "【招商银行】冬日加赠活动新增消费 100 元。"
            ),
            now: "2026-12-18T02:00:00Z"
        )
        let progressFact = FactReadItem(
            src: "B1",
            category: .progress,
            polarity: .confirmed,
            issuer: "招商银行",
            campaignName: "冬日加赠",
            summary: "新增消费 100 元",
            amount: 100,
            unit: .cny,
            progressKind: .delta,
            cutoffDate: "2026-12-18",
            period: "2026-12"
        )
        let commit = try sourceRepo.commitFacts(
            [.init(fact: progressFact, unresolved: [dining, travel])],
            source: progressSource,
            now: "2026-12-18T02:00:00Z"
        )
        XCTAssertEqual(commit.queued, 1)
        store.reload()

        let projection = store.pendingProjection()
        XCTAssertEqual(projection.badgeCount, 8)
        XCTAssertEqual(projection.receipts.count, 3)
        XCTAssertFalse(projection.isEmpty)

        // Panel with ONLY a progress review: badgeCount == 0 while isEmpty == false so the review remains visible.
        let soloContainer = try DatabaseContainer(inMemory: true)
        let soloOffers = OfferRepository(container: soloContainer)
        let soloSources = SourceRepository(container: soloContainer)
        let soloOffer = try soloOffers.insertOffer(OfferRecord(
            id: "o-solo-progress", issuer: "招商银行", title: "消费礼", benefit: "50元",
            category: .taskCampaign, deadline: "2026-12-31", publishedAt: "2026-12-18T00:00:00Z"
        ))
        let soloSrc = try soloSources.captureSource(
            SourceRecord(
                id: "src-solo-progress", kind: .messages, streamKey: "synthetic:messages",
                receivedAt: "2026-12-18T02:00:00Z", discoverStatus: .done, factStatus: .pending,
                rawText: "【招商银行】消费礼新增 100 元。"
            ),
            now: "2026-12-18T02:00:00Z"
        )
        _ = try soloSources.commitFacts(
            [.init(fact: progressFact, unresolved: [soloOffer])],
            source: soloSrc,
            now: "2026-12-18T02:00:00Z"
        )
        let soloStore = SyntheticWorkspaceStore(container:soloContainer)
        let soloProjection = soloStore.pendingProjection()
        XCTAssertEqual(soloProjection.badgeCount, 0)
        XCTAssertEqual(soloProjection.receipts.count, 1)
        XCTAssertFalse(soloProjection.isEmpty)
    }

    func testPurgingSoleCandidateClosesPendingAwardReviewAndKeepsIndependentVoucher() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        try SyntheticWorkspaceFixtures.seed(offerRepo: offerRepo, walletRepo: walletRepo, sourceRepo: sourceRepo)

        let tempOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-temp-award", issuer: "招商银行", title: "临时咖啡券活动", benefit: "20元券",
            category: .taskCampaign, cadence: "每月 1 次", deadline: "2026-12-31", publishedAt: "2026-12-18T00:00:00Z"
        ))
        let awardSrc = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-temp-award", kind: .messages, streamKey: "synthetic:messages",
                receivedAt: "2026-12-18T02:05:00Z", discoverStatus: .done, factStatus: .pending,
                rawText: "【招商银行】临时咖啡券活动已发券 TEMP-9988。"
            ),
            now: "2026-12-18T02:05:00Z"
        )
        let awardFact = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招商银行",
            campaignName: "临时咖啡券活动", summary: "已发券 TEMP-9988", amount: 20, unit: .cny,
            credentialCode: "TEMP-9988", rewardKind: .voucher
        )
        let commit = try sourceRepo.commitFacts(
            [.init(fact: awardFact, unresolved: [tempOffer])],
            source: awardSrc,
            now: "2026-12-18T02:05:00Z"
        )
        XCTAssertEqual(commit.queued, 1)

        let store = SyntheticWorkspaceStore(container:container)
        XCTAssertEqual(store.pendingProjection().badgeCount, 9)
        XCTAssertEqual(store.pendingReceipts().count, 3)

        _ = try offerRepo.softDeleteOffer(offerId: tempOffer.id, now: "2026-11-01T00:00:00Z")
        let cutoff = try XCTUnwrap(ISO8601Timestamp.date(from: "2026-12-18T02:10:00Z"))
        XCTAssertEqual(try offerRepo.purgeExpiredTrash(olderThan: cutoff, now: "2026-12-18T02:10:00Z"), 1)

        store.reload()
        XCTAssertEqual(store.pendingProjection().badgeCount, 8)
        XCTAssertEqual(store.pendingReceipts().count, 2)
        XCTAssertTrue(try walletRepo.fetchActiveEntitlements().contains { $0.credentialCode == "TEMP-9988" })
        XCTAssertEqual(try sourceRepo.receiptFacts(for: .source(awardSrc.id)).first?.decision, .applied)
    }

    func testPendingPeriodResolutionAllowsCorrectingInvalidModelPeriodWithoutOverwritingValidOne() throws {
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let sourceRepo = SourceRepository(container: container)
        try SyntheticWorkspaceFixtures.seed(offerRepo: offerRepo, walletRepo: walletRepo, sourceRepo: sourceRepo)

        let dining = try XCTUnwrap(try offerRepo.fetchOffer(id: SyntheticWorkspaceFixtures.OfferID.winterDining))

        // Valid explicit model period cannot be overwritten by manual input.
        let validResolved = CalendarPlanner.resolveReceiptPeriod(
            modelPeriod: "2026-12",
            manualInput: "2026-11",
            for: dining
        )
        XCTAssertFalse(validResolved.needsManualInput)
        XCTAssertEqual(validResolved.effectivePeriod, "2026-12")

        // Invalid model period requires manual input and passes only the corrected period.
        let invalidWithoutManual = CalendarPlanner.resolveReceiptPeriod(
            modelPeriod: "2026-13",
            manualInput: "",
            for: dining
        )
        XCTAssertTrue(invalidWithoutManual.needsManualInput)
        XCTAssertNil(invalidWithoutManual.effectivePeriod)

        let invalidWithCorrection = CalendarPlanner.resolveReceiptPeriod(
            modelPeriod: "2026-13",
            manualInput: " 2026-12 ",
            for: dining
        )
        XCTAssertTrue(invalidWithCorrection.needsManualInput)
        XCTAssertEqual(invalidWithCorrection.effectivePeriod, "2026-12")

        // End-to-end: commit a pending enrollment with invalid period "2026-13", reject blank, accept corrected "2026-12".
        let badSrc = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-bad-period", kind: .messages, streamKey: "synthetic:messages",
                receivedAt: "2026-12-18T02:15:00Z", discoverStatus: .done, factStatus: .pending,
                rawText: "【招商银行】冬日加赠餐饮挑战已成功报名。"
            ),
            now: "2026-12-18T02:15:00Z"
        )
        let badFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招商银行",
            campaignName: "冬日加赠 · 餐饮挑战", summary: "已成功报名", period: "2026-13"
        )
        let badCommit = try sourceRepo.commitFacts(
            [.init(fact: badFact, target: dining)],
            source: badSrc,
            now: "2026-12-18T02:15:00Z"
        )
        XCTAssertEqual(badCommit.queued, 1)

        let store = SyntheticWorkspaceStore(container:container)
        let badReceipt = try XCTUnwrap(store.pendingReceipts().first(where: { $0.pendingFact.fact.period == "2026-13" }))
        XCTAssertThrowsError(try store.confirmReceipt(
            receiptId: badReceipt.id,
            choice: .bindOffer(offerId: dining.id, period: nil)
        ))
        XCTAssertThrowsError(try store.confirmReceipt(
            receiptId: badReceipt.id,
            choice: .bindOffer(offerId: dining.id, period: "2026-13")
        ))
        // Valid explicit model period on winterEnrollment must reject overwriting with another period.
        XCTAssertThrowsError(try store.confirmReceipt(
            receiptId: SyntheticWorkspaceFixtures.ReceiptID.winterEnrollment,
            choice: .bindOffer(offerId: dining.id, period: "2026-11")
        ))
        _ = try store.confirmReceipt(
            receiptId: badReceipt.id,
            choice: .bindOffer(offerId: dining.id, period: "2026-12")
        )
        XCTAssertEqual(store.offerDetail(offerId: dining.id)?.openOccurrence?.enrollmentState, .enrolled)
    }

    func testPoolBalanceCheckpointVsUsageAndRebindCandidateRefresh() throws {
        let t = "2026-12-17T06:15:00Z"
        let bank = "招商银行"

        // 1. Balance checkpoint vs usage project distinct targetKind, button titles, ledger results, and toasts (#13).
        for kind in [FactCategory.balanceCheckpoint, .usage] {
            let db = try DatabaseContainer(inMemory: true)
            let sources = SourceRepository(container: db)
            let wallet = WalletRepository(container: db)
            for id in ["3333", "4444"] {
                try wallet.saveHolding(.init(id: id, kind: .card, institution: bank, name: id, last4: id))
            }
            for service in ["贵宾厅", "专车"] {
                _ = try wallet.grantEntitlements([.init(
                    id: service, family: .allowancePool, issuer: bank, title: service,
                    valueDisplay: "6次", linkedHoldingIds: ["3333"],
                    logs: [.init(kind: .grant, deltaMinorUnits: 600, unit: .count, effectiveAt: "2026-12-01T00:00:00Z", origin: .manualMac)]
                )], now: t)
            }

            let store = SyntheticWorkspaceStore(container:db)
            let text = kind == .usage ? "您尾号3333卡本次已核销2次权益" : "您尾号3333卡本期权益剩余2次"
            let src = try sources.captureSource(.init(
                id: "s-\(kind.rawValue)", kind: .messages, streamKey: "sim", receivedAt: t, discoverStatus: .done, rawText: text
            ))
            let item = FactReadItem(
                src: "B1", category: kind, polarity: .confirmed, issuer: bank,
                summary: text, amount: 2, unit: .count, cardLast4: "3333"
            )
            _ = try sources.commitFacts([.init(fact: item)], source: src, now: t)
            store.reload()

            let view = store.pendingProjection()
            XCTAssertEqual(view.badgeCount, 1)
            let receipt = try XCTUnwrap(view.receipts.first)
            XCTAssertEqual(receipt.pendingFact.candidateEntitlementIds.sorted(), ["专车", "贵宾厅"])

            let expectedQty = ScaledQuantity(minorUnits: 200, unit: .count)
            let buttonTitle = PendingPanelView.poolReceiptButtonTitle(poolTitle: "贵宾厅", target: receipt.targetKind)
            if kind == .balanceCheckpoint {
                XCTAssertEqual(receipt.targetKind, .sharedPoolBalanceCheckpoint(balance: expectedQty))
                XCTAssertTrue(buttonTitle.contains("余额更新为 2次"))
                XCTAssertFalse(buttonTitle.contains("−"))
                XCTAssertFalse(buttonTitle.contains("扣减"))
            } else {
                XCTAssertEqual(receipt.targetKind, .sharedPoolUsage(quantity: expectedQty))
                XCTAssertTrue(buttonTitle.contains("扣减 2次"))

                // 2. Unbind both pools -> rejected click immediately clears stale visible choices (#11).
                for service in ["贵宾厅", "专车"] {
                    try wallet.setHoldingLink(entitlementId: service, holdingId: "3333", linked: false)
                }
                XCTAssertThrowsError(try store.confirmReceipt(
                    receiptId: receipt.id,
                    choice: .applySharedPoolUsage(entitlementId: "贵宾厅")
                ))
                let afterReject = store.pendingProjection()
                XCTAssertEqual(afterReject.badgeCount, 0)
                XCTAssertEqual(afterReject.receipts.first?.pendingFact.candidateEntitlementIds, [])

                // 3. Rebind 贵宾厅 -> reload & replay refresh choices and badge without auto-debiting (#11).
                try wallet.setHoldingLink(entitlementId: "贵宾厅", holdingId: "3333", linked: true)
                store.reload()
                let afterRebind = store.pendingProjection()
                XCTAssertEqual(afterRebind.badgeCount, 1)
                XCTAssertEqual(afterRebind.receipts.first?.pendingFact.candidateEntitlementIds, ["贵宾厅"])
                XCTAssertEqual(
                    BalanceCalculator.remainingBalance(from: try XCTUnwrap(try wallet.fetchEntitlement(id: "贵宾厅")).logs)?.minorUnits,
                    600
                )

                try sources.markSourceLaneStatus(sourceId: src.id, factStatus: .pending)
                _ = try sources.commitFacts([.init(fact: item)], source: src, now: t)
                store.reload()
                let afterReplay = store.pendingProjection()
                XCTAssertEqual(afterReplay.badgeCount, 1)
                XCTAssertEqual(afterReplay.receipts.first?.pendingFact.candidateEntitlementIds, ["贵宾厅"])
                XCTAssertEqual(
                    BalanceCalculator.remainingBalance(from: try XCTUnwrap(try wallet.fetchEntitlement(id: "贵宾厅")).logs)?.minorUnits,
                    600
                )
            }

            _ = try store.confirmReceipt(receiptId: receipt.id, choice: .applySharedPoolUsage(entitlementId: "贵宾厅"))
            let pool = try XCTUnwrap(try wallet.fetchEntitlement(id: "贵宾厅"))
            let finalBalance = BalanceCalculator.remainingBalance(from: pool.logs)?.minorUnits
            let toast = try XCTUnwrap(store.activeToast?.message)
            if kind == .balanceCheckpoint {
                XCTAssertEqual(finalBalance, 200)
                XCTAssertFalse(toast.contains("核销"))
                XCTAssertTrue(toast.contains("余额"))
            } else {
                XCTAssertEqual(finalBalance, 400)
                XCTAssertTrue(toast.contains("核销"))
            }
        }
    }

    func testMacCycleVerificationAndPeriodControlInPendingReview() throws {
        let now = "2026-12-18T02:20:00Z"
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let sourceRepo = SourceRepository(container: container)

        let fuzzyOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-fuzzy-cycle",
            issuer: "招商银行",
            title: "茶饮季享",
            benefit: "达标赠券",
            category: .taskCampaign,
            cadence: "每月有礼",
            deadline: "2026-12-31",
            publishedAt: "2026-10-01T00:00:00Z"
        ))
        let src = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-fuzzy-enroll",
                kind: .messages,
                streamKey: "synthetic:messages",
                receivedAt: now,
                discoverStatus: .done,
                factStatus: .pending,
                rawText: "【招商银行】茶饮季享您已报名本期活动。"
            ),
            now: now
        )
        let fact = FactReadItem(
            src: "B1",
            category: .enrollment,
            polarity: .confirmed,
            issuer: "招商银行",
            campaignName: "茶饮季享",
            summary: "已报名本期活动",
            period: nil
        )
        let commit = try sourceRepo.commitFacts([.init(fact: fact, target: fuzzyOffer)], source: src, now: now)
        XCTAssertEqual(commit.queued, 1)

        // UI state requires verifying the real signup cycle before submitting an undated enrollment.
        let beforeState = CalendarPlanner.resolveReceiptPeriod(
            modelPeriod: nil,
            manualInput: "2026-12",
            for: fuzzyOffer, selectedCycle: nil
        )
        XCTAssertTrue(beforeState.needsCycleVerification)
        XCTAssertTrue(beforeState.needsManualInput)
        XCTAssertFalse(beforeState.isValid)

        // Selecting quarterly validates YYYY-Q# and rejects monthly; selecting one_time resolves "one_time" directly.
        let quarterlyWrong = CalendarPlanner.resolveReceiptPeriod(
            modelPeriod: nil,
            manualInput: "2026-12",
            for: fuzzyOffer, selectedCycle: .quarterly
        )
        XCTAssertFalse(quarterlyWrong.isValid)
        let quarterlyRight = CalendarPlanner.resolveReceiptPeriod(
            modelPeriod: nil,
            manualInput: "2026-Q4",
            for: fuzzyOffer, selectedCycle: .quarterly
        )
        XCTAssertTrue(quarterlyRight.isValid)
        XCTAssertEqual(quarterlyRight.effectivePeriod, "2026-Q4")

        let oneTimeState = CalendarPlanner.resolveReceiptPeriod(
            modelPeriod: nil,
            manualInput: nil,
            for: fuzzyOffer, selectedCycle: .oneTime
        )
        XCTAssertFalse(oneTimeState.needsManualInput)
        XCTAssertEqual(oneTimeState.effectivePeriod, "one_time")
        XCTAssertTrue(oneTimeState.isValid)

        let store = SyntheticWorkspaceStore(container:container)
        let receipt = try XCTUnwrap(store.pendingReceipts().first)

        // Unverified bind is rejected; mismatched cycle+period rolls back cleanly.
        XCTAssertThrowsError(try store.confirmReceipt(
            receiptId: receipt.id,
            choice: .bindOffer(offerId: fuzzyOffer.id, period: "2026-12")
        ))
        XCTAssertThrowsError(try store.confirmReceipt(
            receiptId: receipt.id, choice: .bindOffer(offerId: fuzzyOffer.id, period: "2026-12", verifiedCycle: .quarterly)
        ))
        XCTAssertNil(try offerRepo.fetchOffer(id: fuzzyOffer.id)?.planningRules?.enrollmentCycle)

        // Atomic Mac confirmation with verified quarterly cycle + matching period succeeds and supports undo.
        let undo = try XCTUnwrap(try store.confirmReceipt(
            receiptId: receipt.id, choice: .bindOffer(offerId: fuzzyOffer.id, period: "2026-Q4", verifiedCycle: .quarterly)
        ))
        XCTAssertEqual(try offerRepo.fetchOffer(id: fuzzyOffer.id)?.planningRules?.enrollmentCycle, .quarterly)
        XCTAssertEqual(try walletRepo.fetchParticipations().map(\.periodKey), ["2026-Q4"])
        XCTAssertTrue(store.pendingReceipts().isEmpty)

        XCTAssertTrue(store.performUndo(undo))
        XCTAssertEqual(store.pendingReceipts().count, 1)
        XCTAssertEqual(try offerRepo.fetchOffer(id: fuzzyOffer.id)?.planningRules?.enrollmentCycle, .quarterly)
    }

    func testInvalidModelPeriodCannotBypassMacCycleVerificationInUIOrStore() throws {
        let now = "2026-12-18T02:25:00Z"
        let container = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: container)
        let walletRepo = WalletRepository(container: container)
        let sourceRepo = SourceRepository(container: container)

        let fuzzyOffer = try offerRepo.insertOffer(OfferRecord(
            id: "offer-fuzzy-invalid",
            issuer: "招商银行",
            title: "每月有礼挑战",
            benefit: "达标赠券",
            category: .taskCampaign,
            cadence: "每月有礼",
            deadline: "2026-12-31",
            publishedAt: "2026-10-01T00:00:00Z"
        ))

        // Malformed ("2026-13") and out-of-deadline ("2027-01") model periods must require cycle verification in UI.
        for badPeriod in ["2026-13", "2027-01", "one_time"] {
            let unverifiedState = CalendarPlanner.resolveReceiptPeriod(
                modelPeriod: badPeriod,
                manualInput: "2026",
                for: fuzzyOffer, selectedCycle: nil
            )
            XCTAssertTrue(unverifiedState.needsCycleVerification, "Invalid period \(badPeriod) must require cycle verification")
            XCTAssertTrue(unverifiedState.needsManualInput)
            XCTAssertFalse(unverifiedState.isValid)

            let monthlyWrong = CalendarPlanner.resolveReceiptPeriod(
                modelPeriod: badPeriod,
                manualInput: "2026",
                for: fuzzyOffer, selectedCycle: .monthly
            )
            XCTAssertFalse(monthlyWrong.isValid)

            let monthlyRight = CalendarPlanner.resolveReceiptPeriod(
                modelPeriod: badPeriod,
                manualInput: " 2026-12 ",
                for: fuzzyOffer, selectedCycle: .monthly
            )
            XCTAssertTrue(monthlyRight.isValid)
            XCTAssertEqual(monthlyRight.effectivePeriod, "2026-12")

            let oneTime = CalendarPlanner.resolveReceiptPeriod(
                modelPeriod: badPeriod,
                manualInput: nil,
                for: fuzzyOffer, selectedCycle: .oneTime
            )
            XCTAssertFalse(oneTime.needsManualInput)
            XCTAssertEqual(oneTime.effectivePeriod, "one_time")
            XCTAssertTrue(oneTime.isValid)
        }

        // Valid explicit model period remains valid without cycle verification and is not overwritten by manual input.
        let validExplicit = CalendarPlanner.resolveReceiptPeriod(
            modelPeriod: "2026-12",
            manualInput: "2026",
            for: fuzzyOffer, selectedCycle: nil
        )
        XCTAssertFalse(validExplicit.needsCycleVerification)
        XCTAssertFalse(validExplicit.needsManualInput)
        XCTAssertEqual(validExplicit.effectivePeriod, "2026-12")
        XCTAssertTrue(validExplicit.isValid)

        // End-to-end store confirmation: invalid "2026-13" blocks yearly/monthly without verifiedCycle,
        // rolls back mismatched cycle, and succeeds with verified monthly + "2026-12".
        let src = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-fuzzy-bad-period",
                kind: .messages,
                streamKey: "synthetic:messages",
                receivedAt: now,
                discoverStatus: .done,
                factStatus: .pending,
                rawText: "【招商银行】每月有礼挑战您已报名成功。"
            ),
            now: now
        )
        let badFact = FactReadItem(
            src: "B1",
            category: .enrollment,
            polarity: .confirmed,
            issuer: "招商银行",
            campaignName: "每月有礼挑战",
            summary: "已报名成功",
            period: "2026-13"
        )
        let commit = try sourceRepo.commitFacts([.init(fact: badFact, unresolved: [fuzzyOffer])], source: src, now: now)
        XCTAssertEqual(commit.queued, 1)

        let store = SyntheticWorkspaceStore(container:container)
        let receipt = try XCTUnwrap(store.pendingReceipts().first)

        XCTAssertThrowsError(try store.confirmReceipt(
            receiptId: receipt.id,
            choice: .bindOffer(offerId: fuzzyOffer.id, period: nil)
        ))
        XCTAssertThrowsError(try store.confirmReceipt(
            receiptId: receipt.id,
            choice: .bindOffer(offerId: fuzzyOffer.id, period: "2026")
        ))
        XCTAssertThrowsError(try store.confirmReceipt(
            receiptId: receipt.id,
            choice: .bindOffer(offerId: fuzzyOffer.id, period: "2026-12")
        ))
        XCTAssertThrowsError(try store.confirmReceipt(
            receiptId: receipt.id,
            choice: .bindOffer(offerId: fuzzyOffer.id, period: "2026", verifiedCycle: .monthly)
        ))
        XCTAssertNil(try offerRepo.fetchOffer(id: fuzzyOffer.id)?.planningRules?.enrollmentCycle)
        XCTAssertTrue(try walletRepo.fetchParticipations().isEmpty)

        _ = try store.confirmReceipt(
            receiptId: receipt.id,
            choice: .bindOffer(offerId: fuzzyOffer.id, period: "2026-12", verifiedCycle: .monthly)
        )
        XCTAssertEqual(try offerRepo.fetchOffer(id: fuzzyOffer.id)?.planningRules?.enrollmentCycle, .monthly)
        XCTAssertEqual(try walletRepo.fetchParticipations().map(\.periodKey), ["2026-12"])
        XCTAssertTrue(store.pendingReceipts().isEmpty)
    }

    func testEnrollmentCycleUsesSelectedCardInPreviewAndConfirmation() throws {
        let now = "2026-12-10T01:00:00Z", bank = "招商银行", period = "2026-12"
        for suffix in ["1234", "6789", nil] {
            let db = try DatabaseContainer(inMemory: true)
            let offers = OfferRepository(container: db), wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            let offer = try offers.insertOffer(.init(id: "o", issuer: bank, title: "好礼", benefit: "消费礼",
                category: .taskCampaign, cadence: "每月有礼", deadline: "2026-12-31", publishedAt: now))
            for id in ["1234", "6789"] {
                try wallet.saveHolding(.init(id: id, kind: .card, institution: bank, name: id, last4: id))
            }
            _ = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: period, subjectHoldingId: "1234", now: now)
            let src = try sources.captureSource(.init(id: "s", kind: .messages, streamKey: "x", receivedAt: now,
                discoverStatus: .done, rawText: "好礼活动" + (suffix.map { "尾号" + $0 } ?? "") + "已报名成功"))
            let fact = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: bank,
                campaignName: offer.title, summary: "报名成功", cardLast4: suffix)
            _ = try sources.commitFacts([.init(fact: fact, unresolved: [offer])], source: src, now: now)
            let store = SyntheticWorkspaceStore(container:db)
            let receipt = try XCTUnwrap(store.pendingReceipts().first)
            func scope(_ card: String?) -> (existing: ParticipationRecord?, needsCard: Bool) {
                store.receiptScope(offerId: offer.id, periodKey: period, holdingID: card, for: receipt.pendingFact)
            }
            XCTAssertTrue(scope(nil).needsCard)
            XCTAssertEqual(scope("1234").existing != nil, suffix != "6789")
            XCTAssertNil(scope("6789").existing)
            let card = suffix ?? "6789", same = card == "1234"
            let state = CalendarPlanner.resolveReceiptPeriod(modelPeriod: nil, manualInput: period, for: offer,
                hasExistingParticipation: scope(card).existing != nil)
            XCTAssertEqual(state.needsCycleVerification, !same)
            XCTAssertEqual(state.isValid, same)
            if !same {
                XCTAssertThrowsError(try store.confirmReceipt(receiptId: receipt.id,
                    choice: .bindOffer(offerId: offer.id, period: period, holdingID: card)))
                XCTAssertFalse(try wallet.fetchParticipations().contains { $0.enrollmentState == .enrolled })
            }
            _ = try store.confirmReceipt(receiptId: receipt.id, choice: .bindOffer(offerId: offer.id, period: period,
                holdingID: card, verifiedCycle: same ? nil : .monthly))
            XCTAssertEqual(try offers.fetchOffer(id: offer.id)?.planningRules?.enrollmentCycle, same ? nil : .monthly)
            XCTAssertEqual(try wallet.fetchParticipations().filter { $0.enrollmentState == .enrolled }.map(\.subjectHoldingId), [card])
        }
    }

    // MARK: - Design Parity & M2–M9 + Consumed Messages + AI Recognition Tests

    func testIssuerLogoResourcesResolvesBundledPNGsAndAliases() {
        XCTAssertNotNil(IssuerLogoResources.imageURL(for: "cmb"))
        XCTAssertNotNil(IssuerLogoResources.imageURL(for: "招商银行"))
        XCTAssertEqual(IssuerLogoResources.assetFileKey(for: "bocom"), "bankcomm")
        XCTAssertNotNil(IssuerLogoResources.imageURL(for: "交通银行"))
        XCTAssertEqual(IssuerLogoResources.assetFileKey(for: "pab"), "pingan")
        XCTAssertNotNil(IssuerLogoResources.imageURL(for: "平安银行"))
        XCTAssertEqual(IssuerLogoResources.assetFileKey(for: "scb"), "sc")
        XCTAssertNotNil(IssuerLogoResources.imageURL(for: "渣打银行"))
        XCTAssertNotNil(IssuerLogoResources.imageURL(for: "wechatpay"))
        XCTAssertNotNil(IssuerLogoResources.imageURL(for: "airchina"))
        XCTAssertNotNil(IssuerLogoResources.imageURL(for: "cathaypacific"))
        // Unbundled issuers gracefully return nil so UI falls back to tinted SF Symbol.
        XCTAssertNil(IssuerLogoResources.imageURL(for: "alipayhk"))
        XCTAssertNil(IssuerLogoResources.imageURL(for: "个人记录"))
    }

    func testSidebarGroupsPrimaryPaymentsPlusOtherPaymentsAndGlobalSearchCrossesAllSpaces() {
        let store = SyntheticWorkspaceStore()
        let groups = store.institutionGroups()
        let payments = groups.first(where: { $0.id == "payments" })?.items ?? []
        let airlines = groups.first(where: { $0.id == "airlines" })?.items.map(\.key) ?? []

        XCTAssertEqual(payments.map(\.key), ["wechatpay", "alipay", "cloudquickpass", "otherpay"])
        XCTAssertEqual(payments.last?.name, "其他支付平台")
        XCTAssertEqual(Set(airlines), Set(["cathaypacific", "airchina"]))
        XCTAssertTrue(store.matchesInstitution("Apple Pay", filterKey: "otherpay"))
        XCTAssertTrue(store.matchesInstitution("数字人民币", filterKey: "otherpay"))
        XCTAssertFalse(store.matchesInstitution("支付宝", filterKey: "otherpay"))
        store.openInstitution("otherpay")
        XCTAssertEqual(store.selectedInstitutionName, "其他支付平台")
        store.openSpace(.discovery)

        // In-place Global Search across Offers, Tracking, Wallet Entitlements, and Holdings.
        store.globalSearchQuery = "龙腾"
        let loungeHits = store.globalSearchResults
        XCTAssertTrue(
            loungeHits.entitlements.contains(where: { $0.entitlement.id == SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool }),
            "Global search for 龙腾 must hit lounge entitlements via LocalSearchEngine.searchWorkspace."
        )

        store.globalSearchQuery = "招行"
        let cmbHits = store.globalSearchResults
        XCTAssertFalse(cmbHits.offers.isEmpty)
        XCTAssertFalse(cmbHits.tracking.isEmpty)
        XCTAssertFalse(cmbHits.entitlements.isEmpty)
        XCTAssertFalse(cmbHits.holdings.isEmpty)

        // Entry presentation classification (A+2B): 4 real entry modes without fabricating invalid QR codes.
        XCTAssertEqual(
            EntryPresentationMode.classify(OfferEntry(label: "打开报名页", kind: .url, value: "https://example.invalid/enroll", purpose: .enrollment)),
            .webURL
        )
        XCTAssertEqual(
            EntryPresentationMode.classify(OfferEntry(label: "复制小程序码", kind: .url, value: "#小程序://掌上生活/周三美食/8xK9", purpose: .enrollment)),
            .miniProgramJumpCode
        )
        XCTAssertEqual(
            EntryPresentationMode.classify(OfferEntry(label: "扫码报名", kind: .url, value: "poster-crop", purpose: .enrollment, fromPoster: true)),
            .posterSunCode
        )
        XCTAssertEqual(
            EntryPresentationMode.classify(OfferEntry(label: "复制口令", kind: .passphrase, value: "周五餐饮", purpose: .enrollment)),
            .appPassphrase
        )
    }

    func testPendingFourthSectionActiveProgressDoesNotInflateBadgeCount() {
        let store = SyntheticWorkspaceStore()
        let projection = store.pendingProjection()

        XCTAssertEqual(projection.badgeCount, 8, "Badge count must strictly reflect only the 3 counted sections.")
        XCTAssertFalse(projection.progressItems.isEmpty, "Section 4 (activeProgress) should project tracked progress snapshots.")
        XCTAssertTrue(projection.progressItems.allSatisfy { $0.section == .activeProgress && !$0.section.countsTowardBadge })
    }

    func testMarketCalendarShowsBothVerifiedSignupsAndUpcomingDrop() {
        let store = SyntheticWorkspaceStore()
        let market = SyntheticWorkspaceFixtures.OfferID.market
        let occurrences = store.calendarEvents(year: 2026, month: 12).compactMap { event -> OccurrenceIdentity? in
            guard case .trackedOccurrence(let occurrence) = event.identity, occurrence.offerID == market else { return nil }
            return occurrence
        }
        XCTAssertEqual(occurrences.filter { $0.kind == .enrollmentWindow }.map(\.slotKey),
                       ["2026-12-18@12:00", "2026-12-25@12:00"])
        XCTAssertTrue(occurrences.contains { $0.kind == .timedDrop && $0.slotKey == "2026-12-25@10:00" })
        let upcomingDrop = store.pendingProjection().deadlineItems.contains { item in
            guard case .trackedOccurrence(let id) = item.eventIdentity else { return false }
            return id.offerID == market && id.kind == .timedDrop && id.slotKey == "2026-12-25@10:00"
        }
        XCTAssertTrue(upcomingDrop, "The second week's opening is an additional counted pending item.")
    }

    func testTrackingCalendarLinkedClaimsEstimatedPayoutsAndAdditivePersonalReminders() throws {
        let store = SyntheticWorkspaceStore()
        let decEvents = store.calendarEvents(year: 2026, month: 12)
        let coffee = try XCTUnwrap(store.trackedCampaign(offerId: SyntheticWorkspaceFixtures.OfferID.coffee))
        let claimables = store.linkedEntitlements(offerId: coffee.id, periodKey: coffee.currentParticipation.periodKey)
        XCTAssertTrue(claimables.contains { $0.id == SyntheticWorkspaceFixtures.EntitlementID.coffeeClaimableRight && $0.state == .claimable })

        // Linked claimable reward deadline (coffeeClaimableRight -> Dec 28) & informational estimated payout (tripPromisedAward -> Dec 20).
        XCTAssertTrue(
            decEvents.contains(where: {
                $0.localDate == CivilDate(year: 2026, month: 12, day: 28) && $0.subtitle == "领取截止"
            }),
            "Tracking calendar must include linkedClaimDeadlines."
        )
        XCTAssertTrue(
            decEvents.contains(where: {
                $0.localDate == CivilDate(year: 2026, month: 12, day: 20) && $0.isInformational && $0.subtitle.contains("仅供参考")
            }),
            "Tracking calendar must include informational estimatedPayouts."
        )

        // Opt-in official reminder on fit == .pending offer (M1=B) + independent additive personal reminder.
        let flyId = SyntheticWorkspaceFixtures.OfferID.fly
        XCTAssertEqual(store.offerDetail(offerId: flyId)?.fitStatus, .pending)
        try store.setReminderLevel(offerId: flyId, level: .normal)
        XCTAssertEqual(store.offerDetail(offerId: flyId)?.reminderLevel, .normal)

        let fireDate = try XCTUnwrap(CivilDate(year: 2026, month: 12, day: 21).date(in: "Asia/Shanghai", hour: 9, minute: 30))
        let personal = try store.savePersonalReminder(offerId: flyId, fireAt: fireDate, label: "核实国泰受邀邮件")

        // Turning official reminder off preserves the additive personal reminder and keeps it on calendar!
        try store.setReminderLevel(offerId: flyId, level: .off)
        XCTAssertEqual(store.offerDetail(offerId: flyId)?.reminderLevel, .off)
        XCTAssertEqual(store.offerDetail(offerId: flyId)?.personalReminders.first?.id, personal.id)

        let updatedEvents = store.calendarEvents(year: 2026, month: 12)
        XCTAssertTrue(updatedEvents.contains(where: {
            $0.localDate == CivilDate(year: 2026, month: 12, day: 21) && $0.subtitle == "核实国泰受邀邮件"
        }))

        try store.togglePersonalReminder(offerId: flyId, id: personal.id, enabled: false)
        XCTAssertEqual(store.offerDetail(offerId: flyId)?.personalReminders.first?.enabled, false)
        try store.deletePersonalReminder(offerId: flyId, id: personal.id)
        XCTAssertTrue(store.offerDetail(offerId: flyId)?.personalReminders.isEmpty == true)
    }

    func testWalletByExpirySplitAirlineEventsZeroPointCalibrationMuteAndSoftDelete() throws {
        let store = SyntheticWorkspaceStore()
        let expiryRows = store.walletExpiryRows()

        // Air China has TWO split verified events on the exact same date 2026-12-31:
        // one .redeemableExpiry and one merged .qualification (miles + segments).
        let dec31AirChina = expiryRows.filter {
            $0.entitlementID == SyntheticWorkspaceFixtures.EntitlementID.airChinaMiles
                && $0.localDate == CivilDate(year: 2026, month: 12, day: 31)
        }
        XCTAssertEqual(dec31AirChina.count, 2)
        let airChinaAccount = try XCTUnwrap(store.airlineAccounts(forInstitutionKey: "airchina").first)
        XCTAssertEqual(airChinaAccount.entitlement.airlineMetadata.tierExpiresAt, CivilDate(year: 2027, month: 6, day: 30))

        // Calibrate shared lounge pool down to 0 points — pool remains active and queryable for ledger/re-calibration.
        let poolId = SyntheticWorkspaceFixtures.EntitlementID.sharedLoungePool
        try store.calibrateBalance(entitlementId: poolId, newBalance: 0)
        let zeroPool = try XCTUnwrap(store.entitlementDetail(entitlementId: poolId, contextHoldingId: nil))
        XCTAssertEqual(zeroPool.entitlement.state, .available)
        XCTAssertEqual(zeroPool.remainingBalance?.minorUnits, 0)

        // Mute & soft-delete an independent entitlement with targeted undo.
        let cinemaId = SyntheticWorkspaceFixtures.EntitlementID.independentCinema
        try store.toggleEntitlementMute(id: cinemaId)
        XCTAssertEqual(store.entitlementDetail(entitlementId: cinemaId, contextHoldingId: nil)?.entitlement.muted, true)

        let deleteUndo = try store.softDeleteEntitlement(id: cinemaId)
        XCTAssertNil(store.entitlementDetail(entitlementId: cinemaId, contextHoldingId: nil))
        XCTAssertTrue(store.trashedEntitlements.contains(where: { $0.id == cinemaId }))
        XCTAssertTrue(store.performUndo(deleteUndo))
        XCTAssertNotNil(store.entitlementDetail(entitlementId: cinemaId, contextHoldingId: nil))
    }

    func testSeriesIgnoreManualOfferFieldLockUnlockExportAndFullTrashWorkflow() throws {
        let store = SyntheticWorkspaceStore()

        // Manual offer (`isManual: true`) is immediately visible in default Discovery even for an unheld issuer.
        let manual = try store.createManualOffer(
            issuer: "个人记录",
            title: "本地咖啡馆储值活动",
            benefit: "充 ¥200 送 ¥40",
            category: .directDiscount,
            deadline: "2026-12-31",
            cadence: nil,
            path: nil,
            notes: "楼下精品咖啡"
        )
        XCTAssertTrue(manual.isManual)
        XCTAssertTrue(store.filteredDiscoveryOffers().contains(where: { $0.id == manual.id }))

        // Edit field -> locked; unlock field -> keeps edited text while clearing lock.
        try store.updateOfferFields(offerId: manual.id, patch: OfferFieldPatch(benefit: "充 ¥200 送 ¥50"))
        XCTAssertEqual(store.offerDetail(offerId: manual.id)?.offer.benefit, "充 ¥200 送 ¥50")
        XCTAssertTrue(store.offerDetail(offerId: manual.id)?.lockedFieldKeys.contains("benefit") == true)
        try store.unlockOfferField(offerId: manual.id, fieldKey: "benefit")
        XCTAssertEqual(store.offerDetail(offerId: manual.id)?.offer.benefit, "充 ¥200 送 ¥50")
        XCTAssertFalse(store.offerDetail(offerId: manual.id)?.lockedFieldKeys.contains("benefit") == true)

        // Permanent series ignore hides the offer from Discovery and restores cleanly.
        let diningId = SyntheticWorkspaceFixtures.OfferID.dining
        let ignoreUndo = try store.ignoreSeries(for: diningId)
        XCTAssertFalse(store.filteredDiscoveryOffers().contains(where: { $0.id == diningId }))
        XCTAssertTrue(store.performUndo(ignoreUndo))
        XCTAssertTrue(store.filteredDiscoveryOffers().contains(where: { $0.id == diningId }))

        // F5 Export via real LibraryExporter
        let jsonExport = store.exportLibraryJSON()
        let mdExport = store.exportLibraryMarkdown()
        XCTAssertTrue(jsonExport.contains("本地咖啡馆储值活动"))
        XCTAssertTrue(mdExport.contains("# Rewards Filter Library Export"))
        XCTAssertTrue(mdExport.contains("本地咖啡馆储值活动"))

        // 30-Day Trash: soft-delete both an offer and an entitlement, batch-restore, then soft-delete & purge early.
        _ = try store.softDeleteOffer(id: manual.id)
        _ = try store.softDeleteEntitlement(id: SyntheticWorkspaceFixtures.EntitlementID.independentCinema)
        XCTAssertTrue(store.trashedOffers.contains(where: { $0.id == manual.id }))
        XCTAssertTrue(store.trashedEntitlements.contains(where: { $0.id == SyntheticWorkspaceFixtures.EntitlementID.independentCinema }))

        try store.restoreOffers(ids: [manual.id])
        try store.restoreEntitlements(ids: [SyntheticWorkspaceFixtures.EntitlementID.independentCinema])
        XCTAssertTrue(store.trashedOffers.isEmpty)
        XCTAssertTrue(store.trashedEntitlements.isEmpty)

        _ = try store.softDeleteOffer(id: manual.id)
        try store.purgeOffer(id: manual.id)
        XCTAssertTrue(store.trashedOffers.isEmpty)
        XCTAssertNil(store.offerDetail(offerId: manual.id))
    }

    func testConsumedMessagesChannelSeparationErrorTaggingAndJSONLExport() throws {
        let store = SyntheticWorkspaceStore()
        let smsAll = store.consumedSources(channel: .sms, outcome: nil, flaggedOnly: false)
        let wxAll = store.consumedSources(channel: .wechat, outcome: nil, flaggedOnly: false)

        XCTAssertFalse(smsAll.isEmpty)
        XCTAssertFalse(wxAll.isEmpty)
        XCTAssertTrue(smsAll.allSatisfy { $0.channel == .sms && $0.source.kind == .messages })
        XCTAssertTrue(wxAll.allSatisfy { $0.channel == .wechat && ($0.source.kind == .wxGroup || $0.source.kind == .wxOfficial) })

        // Pre-flagged SMS error case exists out of the box.
        let initialFlags = store.flaggedErrorCounts()
        XCTAssertEqual(initialFlags.sms, 1)
        XCTAssertEqual(initialFlags.wechat, 0)

        // Flag a WeChat source inline, verify JSONL export, then undo cleanly.
        let wxChatId = SyntheticWorkspaceFixtures.SourceID.wxFilteredChat
        let flagUndo = try store.flagSourceError(id: wxChatId, category: .extractionError, note: "测试错例备注")
        XCTAssertEqual(store.flaggedErrorCounts().wechat, 1)
        XCTAssertEqual(store.flaggedErrorCounts().total, 2)

        let wxJSONL = store.exportFlaggedErrorCasesJSONL(channel: .wechat)
        XCTAssertTrue(wxJSONL.contains(wxChatId))
        XCTAssertTrue(wxJSONL.contains("extraction_error"))
        XCTAssertFalse(wxJSONL.contains(SyntheticWorkspaceFixtures.SourceID.smsFlaggedFalseNegative))

        XCTAssertTrue(store.performUndo(flagUndo))
        XCTAssertEqual(store.flaggedErrorCounts().wechat, 0)
        XCTAssertEqual(store.flaggedErrorCounts().total, 1)
    }

    func testAIRecognitionPipelineTextPosterCardCommitAndUndo() throws {
        let store = SyntheticWorkspaceStore()

        // 1. Text sample -> creates new offer & supports targeted undo
        let textDraft = store.sampleDraft(for: .text)
        let textResult = store.runAIRecognition(
            text: textDraft.text,
            imageData: nil,
            imageName: nil,
            sampleKind: .text
        )
        XCTAssertEqual(textResult.kind, .offer)
        XCTAssertEqual(textResult.dedupStatus, .new)
        XCTAssertEqual(textResult.steps.count, 3)

        let offerUndo = try XCTUnwrap(try store.commitAIRecognitionResult(textResult))
        let createdOfferId = try XCTUnwrap(store.selectedOfferId)
        XCTAssertEqual(store.offerDetail(offerId: createdOfferId)?.offer.title, textResult.title)
        XCTAssertTrue(store.performUndo(offerUndo))
        XCTAssertNil(store.offerDetail(offerId: createdOfferId))

        // 2. Poster sample -> detects existing 最红星期五 offer as merge candidate
        let posterDraft = store.sampleDraft(for: .poster)
        let posterResult = store.runAIRecognition(
            text: posterDraft.text,
            imageData: nil,
            imageName: posterDraft.imageName,
            sampleKind: .poster
        )
        if case .merge(let existingId, _) = posterResult.dedupStatus {
            XCTAssertEqual(existingId, SyntheticWorkspaceFixtures.OfferID.market)
        } else {
            XCTFail("Expected poster sample to detect merge with existing market offer, got \(posterResult.dedupStatus)")
        }

        // 3. Card screenshot sample -> creates new card holding & supports targeted undo
        let cardDraft = store.sampleDraft(for: .card)
        let cardResult = store.runAIRecognition(
            text: cardDraft.text,
            imageData: nil,
            imageName: cardDraft.imageName,
            sampleKind: .card
        )
        XCTAssertEqual(cardResult.kind, .card)
        XCTAssertEqual(cardResult.cardLast4, "7419")
        let beforeHoldings = store.holdings.count
        let cardUndo = try XCTUnwrap(try store.commitAIRecognitionResult(cardResult))
        XCTAssertEqual(store.holdings.count, beforeHoldings + 1)
        XCTAssertTrue(store.performUndo(cardUndo))
        XCTAssertEqual(store.holdings.count, beforeHoldings)
    }
}
