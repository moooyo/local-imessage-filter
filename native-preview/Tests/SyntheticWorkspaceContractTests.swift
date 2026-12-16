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
        XCTAssertEqual(metrics.redeemableMiles.minorUnits, 2_864_000)
    }

    func testMacSharedPoolReceiptConfirmationAndDeviceBoundary() throws {
        // iPhone must never expose or accept Mac-only ambiguous receipt confirmations.
        let iphoneStore = SyntheticWorkspaceStore(capabilities: .iphone)
        XCTAssertTrue(iphoneStore.pendingReceipts().isEmpty)
        XCTAssertTrue(iphoneStore.pendingProjection().receipts.isEmpty)
        XCTAssertEqual(iphoneStore.pendingProjection().badgeCount, 5)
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
        XCTAssertEqual(macStore.pendingProjection().badgeCount, 7)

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
        let store = SyntheticWorkspaceStore(capabilities: .mac, container: db)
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
            let store = SyntheticWorkspaceStore(capabilities: .mac, container: db)
            let pending = try XCTUnwrap(store.pendingProjection().receipts.first)
            XCTAssertEqual(pending.pendingFact.candidateEntitlementIds.count, 2)
            let chosen = try XCTUnwrap(wallet.fetchActiveEntitlements().first { ($0.credentialCode == nil) == keepBoth })
            _ = try store.confirmReceipt(receiptId: pending.id, choice: .matchVoucher(entitlementId: chosen.id))
            XCTAssertTrue(store.pendingReceipts().isEmpty)
            XCTAssertEqual(store.walletSummaryMetrics().availableVoucherCount, keepBoth ? 2 : 1)
        }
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
        let storeA = SyntheticWorkspaceStore(capabilities: .mac)
        let storeB = SyntheticWorkspaceStore(capabilities: .mac)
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

        let store = SyntheticWorkspaceStore(capabilities: .mac, container: container)
        XCTAssertEqual(store.pendingProjection().badgeCount, 7)
        XCTAssertEqual(store.pendingProjection().receipts.count, 2)

        // Commit a pending progress review: visible receipts grow to 3, but badgeCount stays at kernel count 7.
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
        XCTAssertEqual(projection.badgeCount, 7)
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
        let soloStore = SyntheticWorkspaceStore(capabilities: .mac, container: soloContainer)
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

        let store = SyntheticWorkspaceStore(capabilities: .mac, container: container)
        XCTAssertEqual(store.pendingProjection().badgeCount, 8)
        XCTAssertEqual(store.pendingReceipts().count, 3)

        _ = try offerRepo.softDeleteOffer(offerId: tempOffer.id, now: "2026-11-01T00:00:00Z")
        let cutoff = try XCTUnwrap(ISO8601Timestamp.date(from: "2026-12-18T02:10:00Z"))
        XCTAssertEqual(try offerRepo.purgeExpiredTrash(olderThan: cutoff, now: "2026-12-18T02:10:00Z"), 1)

        store.reload()
        XCTAssertEqual(store.pendingProjection().badgeCount, 7)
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

        let store = SyntheticWorkspaceStore(capabilities: .mac, container: container)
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

            let store = SyntheticWorkspaceStore(capabilities: .mac, container: db)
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

        let store = SyntheticWorkspaceStore(capabilities: .mac, container: container)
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

        let store = SyntheticWorkspaceStore(capabilities: .mac, container: container)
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
            let store = SyntheticWorkspaceStore(capabilities: .mac, container: db)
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
}
