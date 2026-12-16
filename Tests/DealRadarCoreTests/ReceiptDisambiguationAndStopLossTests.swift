import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("B Step 2 — Receipt Pool Disambiguation, EvidenceGuard Stop-Loss & Atomic Mac Confirmation")
struct ReceiptDisambiguationAndStopLossTests {

    // MARK: - 1. EvidenceGuard Stop-Loss: expectedFuture Never Marks Achieved

    @Test("EvidenceGuard rejects expectedFuture achievement, progress, and claimUnlocked while preserving awardPromised")
    func testExpectedFutureStopLoss() {
        let source = SourceRecord(
            id: "sms-future-1",
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-15T10:00:00Z",
            rawText: "预计本月消费达标，奖励下月发放",
            blocks: [SourceBlock(id: "B1", author: "95555", text: "预计本月消费达标，奖励下月发放")]
        )

        let futureAchievement = FactReadItem(
            src: "B1",
            category: .achievement,
            polarity: .expectedFuture,
            issuer: "招商银行",
            campaignName: "年末消费礼",
            summary: "预计月底达标",
            progressKind: .achieved,
            period: "2026-12"
        )
        if case .rejected = EvidenceGuard.validateFact(futureAchievement, source: source, match: .selected("offer-1")) {
            // expected
        } else {
            Issue.record("expectedFuture achievement must be rejected and never marked achieved")
        }

        let futureProgressAchieved = FactReadItem(
            src: "B1",
            category: .progress,
            polarity: .expectedFuture,
            issuer: "招商银行",
            campaignName: "年末消费礼",
            summary: "预计已达标",
            amount: 3000,
            unit: .cny,
            progressKind: .achieved,
            period: "2026-12"
        )
        if case .rejected = EvidenceGuard.validateFact(futureProgressAchieved, source: source, match: .selected("offer-1")) {
            // expected
        } else {
            Issue.record("expectedFuture progress with achieved kind must be rejected")
        }

        let futureProgressTotal = FactReadItem(
            src: "B1",
            category: .progress,
            polarity: .expectedFuture,
            issuer: "招商银行",
            campaignName: "年末消费礼",
            summary: "预计消费满3000元",
            amount: 3000,
            unit: .cny,
            progressKind: .total,
            period: "2026-12"
        )
        if case .rejected = EvidenceGuard.validateFact(futureProgressTotal, source: source, match: .selected("offer-1")) {
            // expected
        } else {
            Issue.record("expectedFuture progress must be rejected")
        }

        // expectedFuture + multi-offer ambiguity -> rejected before pending routing
        if case .rejected = EvidenceGuard.validateFact(futureAchievement, source: source, match: .unresolved(["offer-1", "offer-2"])) {
            // expected
        } else {
            Issue.record("expectedFuture achievement must be rejected before pending fact routing")
        }

        let futureClaim = FactReadItem(
            src: "B1",
            category: .claimUnlocked,
            polarity: .expectedFuture,
            issuer: "招商银行",
            campaignName: "年末消费礼",
            summary: "预计下周开放领取",
            period: "2026-12"
        )
        if case .rejected = EvidenceGuard.validateFact(futureClaim, source: source, match: .selected("offer-1")) {
            // expected
        } else {
            Issue.record("expectedFuture claimUnlocked must be rejected")
        }

        // expectedFuture + awardPromised -> preserved as .promised
        let promisedAward = FactReadItem(
            src: "B1",
            category: .awardPromised,
            polarity: .expectedFuture,
            issuer: "招商银行",
            campaignName: "年末消费礼",
            summary: "2张25元券预计下周发放",
            quantity: 2,
            amount: 25,
            unit: .cny,
            period: "2026-12"
        )
        if case .grantEntitlements(let records) = EvidenceGuard.validateFact(promisedAward, source: source, match: .selected("offer-1")) {
            #expect(records.count == 2)
            #expect(records.allSatisfy { $0.state == .promised })
        } else {
            Issue.record("expectedFuture awardPromised must still grant .promised entitlements")
        }

        let confirmedAchievement = FactReadItem(
            src: "B1",
            category: .achievement,
            polarity: .confirmed,
            issuer: "招商银行",
            campaignName: "年末消费礼",
            summary: "已达标",
            progressKind: .achieved,
            period: "2026-12"
        )
        if case .recordProgress(let snap) = EvidenceGuard.validateFact(confirmedAchievement, source: source, match: .selected("offer-1")) {
            #expect(snap.isAchieved == true)
        } else {
            Issue.record("confirmed achievement must record achieved progress snapshot")
        }
    }

    // MARK: - 2. Single Stable Identity Independent of Array Index & Pool Mode

    @Test("EvidenceGuard uses one stable identity independent of array index across ambiguous and targeted paths")
    func testStableIDsIgnoreArrayIndexAndMatchAcrossModes() throws {
        let source = SourceRecord(
            id: "sms-stable-1",
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-15T10:00:00Z",
            rawText: "已核销权益1次，剩余5次",
            blocks: [SourceBlock(id: "B1", author: "95588", text: "已核销权益1次，剩余5次")]
        )
        let poolA = EntitlementRecord(id: "pool-a", family: .allowancePool, issuer: "工商银行", title: "机场贵宾厅", valueDisplay: "6次")
        let poolB = EntitlementRecord(id: "pool-b", family: .allowancePool, issuer: "工商银行", title: "机场接送机", valueDisplay: "2次")

        let usage = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "工商银行", summary: "已核销权益1次", amount: 1, unit: .count)
        let ckpt = FactReadItem(src: "B1", category: .balanceCheckpoint, polarity: .confirmed, issuer: "工商银行", summary: "剩余5次", amount: 5, unit: .count)

        let dUsage0 = EvidenceGuard.validateFact(usage, source: source, candidateEntitlements: [poolA, poolB])
        let dUsage4 = EvidenceGuard.validateFact(usage, source: source, candidateEntitlements: [poolB, poolA])
        #expect(dUsage0 == dUsage4)

        guard case .queueAmbiguousPendingFact(let pendingUsage) = dUsage0,
              case .queueAmbiguousPendingFact(let pendingCkpt) = EvidenceGuard.validateFact(ckpt, source: source, candidateEntitlements: [poolA, poolB]),
              case .appendTargetedEntitlementLog(_, let targetedEntry) = EvidenceGuard.validateFact(usage, source: source, candidateEntitlements: [poolA]) else {
            Issue.record("Expected ambiguous pending facts and targeted entry")
            return
        }
        #expect(pendingUsage.id != pendingCkpt.id)
        #expect(pendingUsage.id == EvidenceGuard.ResolvedFact(usage, source: source).key)
        #expect(targetedEntry.originKey == pendingUsage.id)
        #expect(pendingUsage.candidateOfferIds.isEmpty)
        #expect(pendingUsage.candidateEntitlementIds == ["pool-a", "pool-b"])
    }

    // MARK: - 3. R13 Same-Issuer Multi-Pool Disambiguation (Order-Independent)

    @Test("R13: Ambiguous bank-level usage SMS routes to pending only under both normal and reversed pool orders; unique matches auto-target")
    func testSameIssuerMultiPoolDisambiguationOrderIndependent() {
        let loungePool = EntitlementRecord(
            id: "pool-lounge",
            family: .allowancePool,
            issuer: "中国工商银行",
            title: "机场贵宾厅",
            valueDisplay: "6次",
            linkedHoldingIds: ["card-1111"],
            logs: [EntitlementLogEntry(kind: .grant, deltaMinorUnits: 600, unit: .count, effectiveAt: "2026-01-01T00:00:00Z", origin: .official)]
        )
        let transferPool = EntitlementRecord(
            id: "pool-transfer",
            family: .allowancePool,
            issuer: "工行",
            title: "机场接送机",
            valueDisplay: "2次",
            linkedHoldingIds: ["card-2222"],
            logs: [EntitlementLogEntry(kind: .grant, deltaMinorUnits: 200, unit: .count, effectiveAt: "2026-01-01T00:00:00Z", origin: .official)]
        )
        let expiredPool = EntitlementRecord(id: "pool-expired", family: .allowancePool, issuer: "工行", title: "过期权益池", valueDisplay: "1次", state: .expired)
        let deletedPool = EntitlementRecord(id: "pool-deleted", family: .allowancePool, issuer: "工行", title: "已删权益池", valueDisplay: "1次", deletedAt: "2026-12-01T00:00:00Z")
        let otherBankPool = EntitlementRecord(id: "pool-cmb", family: .allowancePool, issuer: "招商银行", title: "招行贵宾厅", valueDisplay: "6次")
        let holdings = [
            HoldingRecord(id: "card-1111", kind: .card, institution: "工商银行", name: "工行白金A", last4: "1111"),
            HoldingRecord(id: "card-2222", kind: .card, institution: "工商银行", name: "工行白金B", last4: "2222"),
        ]

        let ambiguousSource = SourceRecord(
            id: "sms-icbc-ambig",
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-15T10:00:00Z",
            rawText: "【工商银行】您已成功核销使用1次白金卡权益。",
            blocks: [SourceBlock(id: "B1", author: "95588", text: "【工商银行】您已成功核销使用1次白金卡权益。")]
        )
        let ambiguousUsage = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "工行",
            summary: "已核销使用1次白金卡权益",
            amount: 1.0,
            unit: .count
        )

        let forward = [loungePool, transferPool, expiredPool, deletedPool, otherBankPool]
        let reversed = Array(forward.reversed())

        let decisionForward = EvidenceGuard.validateFact(ambiguousUsage, source: ambiguousSource, candidateEntitlements: forward, holdings: holdings)
        let decisionReversed = EvidenceGuard.validateFact(ambiguousUsage, source: ambiguousSource, candidateEntitlements: reversed, holdings: holdings)
        #expect(decisionForward == decisionReversed)

        if case .queueAmbiguousPendingFact(let pending) = decisionForward {
            #expect(pending.isAmbiguousEntitlementPoolReceipt == true)
            #expect(pending.candidateOfferIds.isEmpty)
            #expect(pending.candidateEntitlementIds == ["pool-lounge", "pool-transfer"])
        } else {
            Issue.record("Ambiguous multi-pool receipt must route to pending_facts, got: \(decisionForward)")
        }

        // Uniquely titled SMS -> auto-targets pool-transfer regardless of order
        let transferSource = SourceRecord(
            id: "sms-icbc-transfer",
            kind: .messages,
            streamKey: "messages",
            receivedAt: "2026-12-15T11:00:00Z",
            rawText: "【工商银行】您的机场接送机已核销使用1次。",
            blocks: [SourceBlock(id: "B1", author: "95588", text: "【工商银行】您的机场接送机已核销使用1次。")]
        )
        let transferUsage = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "工行",
            campaignName: "机场接送机",
            summary: "机场接送机已核销使用1次",
            amount: 1.0,
            unit: .count
        )
        let tFwd = EvidenceGuard.validateFact(transferUsage, source: transferSource, candidateEntitlements: forward, holdings: holdings)
        let tRev = EvidenceGuard.validateFact(transferUsage, source: transferSource, candidateEntitlements: reversed, holdings: holdings)
        #expect(tFwd == tRev)
        if case .appendTargetedEntitlementLog(let targetId, let entry) = tFwd {
            #expect(targetId == "pool-transfer")
            #expect(entry.deltaMinorUnits == -100)
        } else {
            Issue.record("Unique title match must auto-target pool-transfer, got: \(tFwd)")
        }

        // Unique cardLast4 match -> auto-targets pool-lounge regardless of order
        let cardSpecificUsage = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "工行",
            summary: "白金卡权益已核销1次",
            amount: 1.0,
            unit: .count,
            cardLast4: "1111"
        )
        let cFwd = EvidenceGuard.validateFact(cardSpecificUsage, source: ambiguousSource, candidateEntitlements: forward, holdings: holdings)
        let cRev = EvidenceGuard.validateFact(cardSpecificUsage, source: ambiguousSource, candidateEntitlements: reversed, holdings: holdings)
        #expect(cFwd == cRev)
        if case .appendTargetedEntitlementLog(let targetId, _) = cFwd {
            #expect(targetId == "pool-lounge")
        } else {
            Issue.record("Unique cardLast4 match must auto-target pool-lounge, got: \(cFwd)")
        }

        // Zero-amount usage rejected; zero-amount checkpoint accepted
        let incompatible = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "工行",
                                        summary: "Points", amount: 1, unit: .points)
        #expect(EvidenceGuard.validateFact(incompatible, source: ambiguousSource, candidateEntitlements: [loungePool])
                == .rejected(reason: "no_matching_allowance_pool"))
        let tiny = FactReadItem(src: "B1", category: .balanceCheckpoint, polarity: .confirmed, issuer: "工行",
                                summary: "Fraction", amount: 0.004, unit: .count)
        #expect(EvidenceGuard.validateFact(tiny, source: ambiguousSource, candidateEntitlements: [loungePool])
                == .rejected(reason: "amount_not_representable_at_scale_two"))

        let zeroUsage = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "工行", summary: "核销0次", amount: 0, unit: .count)
        if case .rejected = EvidenceGuard.validateFact(zeroUsage, source: ambiguousSource, candidateEntitlements: [loungePool]) {
            // expected
        } else {
            Issue.record("Zero-amount usage must be rejected")
        }
        let zeroCkpt = FactReadItem(src: "B1", category: .balanceCheckpoint, polarity: .confirmed, issuer: "工行", summary: "剩余0次", amount: 0, unit: .count)
        if case .appendTargetedEntitlementLog(let targetId, let entry) = EvidenceGuard.validateFact(zeroCkpt, source: ambiguousSource, candidateEntitlements: [loungePool]) {
            #expect(targetId == "pool-lounge")
            #expect(entry.deltaMinorUnits == 0)
        } else {
            Issue.record("Zero-amount balanceCheckpoint must be accepted")
        }
    }

    // MARK: - 4. Atomic Confirm, Failure Rollback, Retry Idempotency, Reopen, SyncApplier & Targeted Undo

    @Test("Explicit Mac confirm is atomic, rolls back on injected write failure, retries idempotently, survives DB reopen, syncs via SyncApplier & supports targeted undo")
    func testAtomicConfirmFailureRetryReopenSyncAndTargetedUndo() throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-receipt-cmd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let macDBURL = tmpRoot.appendingPathComponent("mac.sqlite")
        let iosDBURL = tmpRoot.appendingPathComponent("ios.sqlite")

        let macDB = try DatabaseContainer(databaseURL: macDBURL)
        let iosDB = try DatabaseContainer(databaseURL: iosDBURL)
        let macWallet = WalletRepository(container: macDB)
        let macSources = SourceRepository(container: macDB)
        let macSync = SyncApplier(container: macDB)
        let iosSync = SyncApplier(container: iosDB)
        let iosWallet = WalletRepository(container: iosDB)

        let poolLounge = EntitlementRecord(
            id: "pool-lounge",
            family: .allowancePool,
            issuer: "中国工商银行",
            title: "机场贵宾厅",
            valueDisplay: "6次",
            logs: [EntitlementLogEntry(id: "grant-lounge", kind: .grant, deltaMinorUnits: 600, unit: .count, effectiveAt: "2026-01-01T00:00:00Z", origin: .official, createdAt: "2026-01-01T00:00:00Z")],
            syncDirty: false,
            localRevision: 1
        )
        let poolTransfer = EntitlementRecord(
            id: "pool-transfer",
            family: .allowancePool,
            issuer: "中国工商银行",
            title: "机场接送机",
            valueDisplay: "2次",
            logs: [EntitlementLogEntry(id: "grant-transfer", kind: .grant, deltaMinorUnits: 200, unit: .count, effectiveAt: "2026-01-01T00:00:00Z", origin: .official, createdAt: "2026-01-01T00:00:00Z")],
            syncDirty: false,
            localRevision: 1
        )
        _ = try macWallet.grantEntitlements([poolLounge, poolTransfer], now: "2026-12-01T00:00:00Z")
        let initialMacEnts = try macWallet.fetchActiveEntitlements()
        try iosSync.applyCloudKitBatch(CloudKitInboundBatch(entitlements: initialMacEnts))
        try macSync.markSyncedIfRevisionMatches(acks: initialMacEnts.map {
            SyncedRecordAck(tableName: "entitlements", id: $0.id, sentLocalRevision: $0.localRevision)
        })

        let src = try macSources.captureSource(
            SourceRecord(
                id: "sms-ambig-1",
                kind: .messages,
                streamKey: "messages",
                upstreamId: "guid-ambig-1",
                senderId: "95588",
                receivedAt: "2026-12-15T10:00:00Z",
                rawText: "【工商银行】您已成功核销使用1次白金卡权益。",
                blocks: [SourceBlock(id: "B1", author: "95588", text: "【工商银行】您已成功核销使用1次白金卡权益。")]
            )
        )
        let fact = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "工行",
            summary: "已核销使用1次白金卡权益",
            amount: 1.0,
            unit: .count
        )

        // Single-transaction ingest queues pending fact with dedicated candidateEntitlementIds
        guard case .queuedPending(let pending) = try macSources.receipts.ingestEntitlementReceipt(
            fact,
            sourceId: src.id,
            now: "2026-12-15T10:00:05Z"
        ) else {
            Issue.record("Expected ambiguous pending fact from ingestEntitlementReceipt")
            return
        }
        #expect(pending.candidateOfferIds.isEmpty)
        #expect(pending.candidateEntitlementIds == ["pool-lounge", "pool-transfer"])

        let beforeRev = try #require(try macWallet.fetchEntitlement(id: "pool-lounge")).localRevision

        // 1) Failure injection via SQLite trigger: aborting `sources` update after `entitlements` update
        //    rolls back BOTH writes inside the single GRDB transaction!
        try macDB.writer.write { db in
            try db.execute(sql: """
                CREATE TRIGGER test_abort_sources_update
                BEFORE UPDATE ON sources
                BEGIN
                    SELECT RAISE(ABORT, 'injected_source_update_failure');
                END;
            """)
        }
        #expect(throws: DatabaseError.self) {
            try macSources.receipts.confirmEntitlementReceipt(
                sourceId: src.id,
                pendingFactId: pending.id,
                targetEntitlementId: "pool-lounge",
                now: "2026-12-15T10:01:00Z"
            )
        }
        try macDB.writer.write { db in
            try db.execute(sql: "DROP TRIGGER test_abort_sources_update")
        }

        // Reopen Mac DB after injected failure: zero partial state
        do {
            let reopenedAfterFail = try DatabaseContainer(databaseURL: macDBURL)
            let reopenedLounge = try #require(try WalletRepository(container: reopenedAfterFail).fetchEntitlement(id: "pool-lounge"))
            #expect(reopenedLounge.localRevision == beforeRev)
            #expect(reopenedLounge.syncDirty == false)
            #expect(BalanceCalculator.remainingBalance(from: reopenedLounge.logs)?.minorUnits == 600)
            let reopenedPending = try SourceRepository(container: reopenedAfterFail).receipts.fetchPendingEntitlementReceipts()
            #expect(reopenedPending.count == 1)
            #expect(reopenedPending[0].pendingFactId == pending.id)
            #expect(reopenedPending[0].candidateEntitlementIds == ["pool-lounge", "pool-transfer"])
        }

        // 2) Retry without failure -> commits atomically once
        let confirmed = try macSources.receipts.confirmEntitlementReceipt(
            sourceId: src.id,
            pendingFactId: pending.id,
            targetEntitlementId: "pool-lounge",
            now: "2026-12-15T10:02:00Z"
        )
        let undoHandle = try #require(confirmed.undoHandle)
        #expect(confirmed.wasNoOp == false)
        #expect(confirmed.logEntry.deltaMinorUnits == -100)
        #expect(confirmed.logEntry.originKey == pending.id)
        #expect(confirmed.remainingBalance?.minorUnits == 500)
        #expect(confirmed.entitlement.syncDirty == true)
        #expect(confirmed.entitlement.localRevision == beforeRev + 1)
        #expect(confirmed.entitlement.sourceIds.contains(src.id))
        #expect(try macSources.receipts.fetchPendingEntitlementReceipts().isEmpty)

        // Sibling pool completely untouched
        let siblingAfterConfirm = try #require(try macWallet.fetchEntitlement(id: "pool-transfer"))
        #expect(BalanceCalculator.remainingBalance(from: siblingAfterConfirm.logs)?.minorUnits == 200)
        #expect(siblingAfterConfirm.syncDirty == false)

        // 3) Idempotent retry on same target -> no double debit, no extra revision bump
        let retryConfirm = try macSources.receipts.confirmEntitlementReceipt(
            sourceId: src.id,
            pendingFactId: pending.id,
            targetEntitlementId: "pool-lounge",
            now: "2026-12-15T10:02:30Z"
        )
        #expect(retryConfirm.wasNoOp == true)
        #expect(retryConfirm.logEntry.id == confirmed.logEntry.id)
        #expect(retryConfirm.remainingBalance?.minorUnits == 500)
        #expect(retryConfirm.entitlement.localRevision == confirmed.entitlement.localRevision)

        // 4) Stale confirm onto sibling pool -> blocked with alreadyConfirmedOnAnotherEntitlement
        #expect(throws: ReceiptConfirmationError.alreadyConfirmedOnAnotherEntitlement(pendingFactId: pending.id, existingEntitlementId: "pool-lounge")) {
            try macSources.receipts.confirmEntitlementReceipt(
                sourceId: src.id,
                pendingFactId: pending.id,
                targetEntitlementId: "pool-transfer",
                now: "2026-12-15T10:02:45Z"
            )
        }

        // 5) Reopen Mac DB and sync dirty entitlement to iPhone via existing SyncApplier
        do {
            let reopenedMac = try DatabaseContainer(databaseURL: macDBURL)
            let reopenedSync = SyncApplier(container: reopenedMac)
            let dirty = try reopenedSync.fetchDirtyRecords()
            #expect(dirty.entitlements.map(\.id) == ["pool-lounge"])

            try iosSync.applyCloudKitBatch(CloudKitInboundBatch(entitlements: dirty.entitlements))
            let iosLounge = try #require(try iosWallet.fetchEntitlement(id: "pool-lounge"))
            #expect(BalanceCalculator.remainingBalance(from: iosLounge.logs)?.minorUnits == 500)
            #expect(iosLounge.syncDirty == false)

            try reopenedSync.markSyncedIfRevisionMatches(acks: [
                SyncedRecordAck(tableName: "entitlements", id: "pool-lounge", sentLocalRevision: dirty.entitlements[0].localRevision)
            ])
            #expect(try #require(try WalletRepository(container: reopenedMac).fetchEntitlement(id: "pool-lounge")).syncDirty == false)
        }

        // 6) Concurrent iPhone unrelated edits (mute + manual 0.5-count use) while Mac runs targeted undo
        _ = try iosWallet.setEntitlementMuted(entitlementId: "pool-lounge", muted: true, now: "2026-12-15T10:03:00Z")
        _ = try iosWallet.recordEntitlementUse(
            entitlementId: "pool-lounge",
            entry: EntitlementLogEntry(
                id: "ios-manual-half",
                kind: .use,
                deltaMinorUnits: -50,
                unit: .count,
                effectiveAt: "2026-12-15T10:03:10Z",
                origin: .manualIphone,
                createdAt: "2026-12-15T10:03:10Z"
            ),
            now: "2026-12-15T10:03:10Z"
        )

        // Mac targeted undo with SQLite trigger failure injection first -> rolls back BOTH log tombstone & pending restore
        try macDB.writer.write { db in
            try db.execute(sql: """
                CREATE TRIGGER test_abort_undo_sources_update
                BEFORE UPDATE ON sources
                BEGIN
                    SELECT RAISE(ABORT, 'injected_undo_source_update_failure');
                END;
            """)
        }
        #expect(throws: DatabaseError.self) {
            try macSources.receipts.undoEntitlementReceiptConfirmation(
                undoHandle,
                restorePendingFact: true,
                now: "2026-12-15T10:04:00Z"
            )
        }
        try macDB.writer.write { db in
            try db.execute(sql: "DROP TRIGGER test_abort_undo_sources_update")
        }
        #expect(BalanceCalculator.remainingBalance(from: try #require(try macWallet.fetchEntitlement(id: "pool-lounge")).logs)?.minorUnits == 500)
        #expect(try macSources.receipts.fetchPendingEntitlementReceipts().isEmpty)

        // Mac targeted undo succeeds atomically
        let stalePreUndoRev = try #require(try macWallet.fetchEntitlement(id: "pool-lounge")).localRevision
        let undone = try macSources.receipts.undoEntitlementReceiptConfirmation(
            undoHandle,
            restorePendingFact: true,
            now: "2026-12-15T10:04:05Z"
        )
        #expect(undone.wasNoOp == false)
        #expect(undone.pendingRestored == true)
        #expect(undone.remainingBalance?.minorUnits == 600)
        #expect(undone.entitlement.syncDirty == true)
        #expect(try macSources.receipts.fetchPendingEntitlementReceipts().map(\.pendingFactId) == [pending.id])

        // Stale ack for pre-undo revision must NOT clear syncDirty
        try macSync.markSyncedIfRevisionMatches(acks: [
            SyncedRecordAck(tableName: "entitlements", id: "pool-lounge", sentLocalRevision: stalePreUndoRev)
        ])
        #expect(try #require(try macWallet.fetchEntitlement(id: "pool-lounge")).syncDirty == true)

        // Idempotent undo retry
        let undoAgain = try macSources.receipts.undoEntitlementReceiptConfirmation(
            undoHandle,
            restorePendingFact: true,
            now: "2026-12-15T10:04:10Z"
        )
        #expect(undoAgain.wasNoOp == true)
        #expect(undoAgain.entitlement.localRevision == undone.entitlement.localRevision)

        // Retrying ingest or confirming onto the SAME tombstoned pool never resurrects or mints a second identity
        let ingestAfterUndo = try macSources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id, now: "2026-12-15T10:04:12Z")
        #expect(ingestAfterUndo == .alreadyHandled(entitlementId: "pool-lounge", isTombstoned: true))
        #expect(throws: ReceiptConfirmationError.alreadyUndoneOnTarget(pendingFactId: pending.id, targetEntitlementId: "pool-lounge")) {
            try macSources.receipts.confirmEntitlementReceipt(
                sourceId: src.id,
                pendingFactId: pending.id,
                targetEntitlementId: "pool-lounge",
                now: "2026-12-15T10:04:15Z"
            )
        }

        // 7) Bidirectional sync via existing SyncApplier:
        //    - Undone Mac log stays tombstoned (never resurrects)
        //    - iPhone's mute & manual -0.5 use survive on BOTH devices
        let macDirtyAfterUndo = try macSync.fetchDirtyRecords()
        let iosDirty = try iosSync.fetchDirtyRecords()
        try iosSync.applyCloudKitBatch(CloudKitInboundBatch(entitlements: macDirtyAfterUndo.entitlements))
        try macSync.applyCloudKitBatch(CloudKitInboundBatch(entitlements: iosDirty.entitlements))

        let finalMacLounge = try #require(try macWallet.fetchEntitlement(id: "pool-lounge"))
        let finalIOSLounge = try #require(try iosWallet.fetchEntitlement(id: "pool-lounge"))
        #expect(finalMacLounge.muted == true)
        #expect(finalIOSLounge.muted == true)
        #expect(BalanceCalculator.remainingBalance(from: finalMacLounge.logs)?.minorUnits == 550)
        #expect(BalanceCalculator.remainingBalance(from: finalIOSLounge.logs)?.minorUnits == 550)
        #expect(finalMacLounge.logs.first(where: { $0.id == confirmed.logEntry.id })?.deletedAt != nil)
        #expect(finalIOSLounge.logs.first(where: { $0.id == confirmed.logEntry.id })?.deletedAt != nil)

        // 8) Re-confirm the restored pending receipt onto sibling pool-transfer using the EXACT SAME stable identity
        let reconfirmedTransfer = try macSources.receipts.confirmEntitlementReceipt(
            sourceId: src.id,
            pendingFactId: pending.id,
            targetEntitlementId: "pool-transfer",
            now: "2026-12-15T10:05:00Z"
        )
        #expect(reconfirmedTransfer.wasNoOp == false)
        #expect(reconfirmedTransfer.logEntry.originKey == pending.id)
        #expect(reconfirmedTransfer.logEntry.id == confirmed.logEntry.id)
        #expect(reconfirmedTransfer.remainingBalance?.minorUnits == 100)

        let finalReopen = try DatabaseContainer(databaseURL: macDBURL)
        #expect(try SourceRepository(container: finalReopen).receipts.fetchPendingEntitlementReceipts().isEmpty)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try WalletRepository(container: finalReopen).fetchEntitlement(id: "pool-transfer")).logs)?.minorUnits == 100)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try WalletRepository(container: finalReopen).fetchEntitlement(id: "pool-lounge")).logs)?.minorUnits == 550)
    }

    // MARK: - 5. Prior-Effect Stop-Loss on Pool Availability Changes, Unit Disambiguation & Validation Guards

    @Test("Single-transaction ingest prevents duplicating debit when a new pool appears or prior pool becomes unavailable; validation guards & dismiss hold")
    func testPriorEffectAcrossPoolAvailabilityChangesAndValidationGuards() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)

        let poolA = EntitlementRecord(
            id: "pool-a",
            family: .allowancePool,
            issuer: "中国工商银行",
            title: "机场贵宾厅",
            valueDisplay: "6次",
            logs: [EntitlementLogEntry(id: "g-a", kind: .grant, deltaMinorUnits: 600, unit: .count, effectiveAt: "2026-01-01T00:00:00Z", origin: .official)]
        )
        _ = try wallet.grantEntitlements([poolA])

        let src = try sources.captureSource(
            SourceRecord(
                id: "sms-avail-change",
                kind: .messages,
                streamKey: "messages",
                receivedAt: "2026-12-15T12:00:00Z",
                rawText: "【工商银行】您已核销1次权益",
                blocks: [SourceBlock(id: "B1", author: "95588", text: "【工商银行】您已核销1次权益")]
            )
        )
        let countFact = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "工商银行", summary: "核销1次权益", amount: 1.0, unit: .count)

        // Step A: Initially only pool-a exists -> auto-applied to pool-a
        guard case .applied(let initialApply) = try sources.receipts.ingestEntitlementReceipt(
            countFact,
            sourceId: src.id,
            now: "2026-12-15T12:00:01Z"
        ) else {
            Issue.record("Expected unique auto-apply onto pool-a")
            return
        }
        #expect(initialApply.entitlement.id == "pool-a")
        #expect(initialApply.remainingBalance?.minorUnits == 500)

        // Step B: A new same-issuer pool-b appears later -> replaying ingest must NOT queue pending or debit pool-b!
        let poolB = EntitlementRecord(
            id: "pool-b",
            family: .allowancePool,
            issuer: "中国工商银行",
            title: "机场接送机",
            valueDisplay: "2次",
            logs: [EntitlementLogEntry(id: "g-b", kind: .grant, deltaMinorUnits: 200, unit: .count, effectiveAt: "2026-01-01T00:00:00Z", origin: .official)]
        )
        _ = try wallet.grantEntitlements([poolB])

        let replayWithNewPool = try sources.receipts.ingestEntitlementReceipt(countFact, sourceId: src.id, now: "2026-12-15T12:01:00Z")
        #expect(replayWithNewPool == .alreadyHandled(entitlementId: "pool-a", isTombstoned: false))
        #expect(try sources.receipts.fetchPendingEntitlementReceipts().isEmpty)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-b")).logs)?.minorUnits == 200)

        // Step C: Even if pool-a is soft-deleted (unavailable) leaving only pool-b, replay must NOT debit pool-b!
        try db.writer.write { rawDB in
            try rawDB.execute(sql: "UPDATE entitlements SET deleted_at = '2026-12-15T12:02:00Z' WHERE id = 'pool-a'")
        }
        let replayAfterPoolADeleted = try sources.receipts.ingestEntitlementReceipt(countFact, sourceId: src.id, now: "2026-12-15T12:02:05Z")
        #expect(replayAfterPoolADeleted == .alreadyHandled(entitlementId: "pool-a", isTombstoned: false))
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-b")).logs)?.minorUnits == 200)

        // Restore pool-a and test unit disambiguation, validation guards & dismiss on a second source
        try db.writer.write { rawDB in
            try rawDB.execute(sql: "UPDATE entitlements SET deleted_at = NULL WHERE id = 'pool-a'")
        }
        let pointsPool = EntitlementRecord(
            id: "pool-points",
            family: .allowancePool,
            issuer: "中国工商银行",
            title: "龙腾点数",
            valueDisplay: "6点",
            logs: [EntitlementLogEntry(id: "g-p", kind: .grant, deltaMinorUnits: 600, unit: .points, effectiveAt: "2026-01-01T00:00:00Z", origin: .official)]
        )
        let voucher = EntitlementRecord(id: "voucher-1", family: .voucherInstance, issuer: "中国工商银行", title: "25元立减金", valueDisplay: "¥25")
        let otherBankPool = EntitlementRecord(id: "pool-cmb", family: .allowancePool, issuer: "招商银行", title: "招行贵宾厅", valueDisplay: "4次")
        _ = try wallet.grantEntitlements([pointsPool, voucher, otherBankPool])

        let src2 = try sources.captureSource(
            SourceRecord(
                id: "sms-guards",
                kind: .messages,
                streamKey: "messages",
                receivedAt: "2026-12-15T13:00:00Z",
                rawText: "【工商银行】扣减0.5点；核销1次权益",
                blocks: [SourceBlock(id: "B1", author: "95588", text: "【工商银行】扣减0.5点；核销1次权益")]
            )
        )

        // Unit disambiguation: .points receipt uniquely targets pool-points
        let pointsFact = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "工商银行", summary: "扣减0.5点", amount: 0.5, unit: .points)
        guard case .applied(let pointsApply) = try sources.receipts.ingestEntitlementReceipt(pointsFact, sourceId: src2.id) else {
            Issue.record("Distinct unit (.points) should uniquely narrow to pool-points")
            return
        }
        #expect(pointsApply.entitlement.id == "pool-points")
        #expect(pointsApply.remainingBalance?.minorUnits == 550)

        // Count receipt on src2 is ambiguous between pool-a and pool-b (pool-points excluded by unit)
        guard case .queuedPending(let pending2) = try sources.receipts.ingestEntitlementReceipt(countFact, sourceId: src2.id) else {
            Issue.record("Expected ambiguous count pending fact")
            return
        }
        #expect(pending2.candidateOfferIds.isEmpty)
        #expect(pending2.candidateEntitlementIds == ["pool-a", "pool-b"])

        // Once queued, receipt MUST stay pending even if one candidate pool later disappears (retry refreshes candidates, never bypasses confirmation!)
        try db.writer.write { rawDB in
            try rawDB.execute(sql: "UPDATE entitlements SET deleted_at = '2026-12-15T13:05:00Z' WHERE id = 'pool-b'")
        }
        let retryAfterCandidateDisappears = try sources.receipts.ingestEntitlementReceipt(countFact, sourceId: src2.id)
        let expectedRefreshed = PendingFactItem(
            id: pending2.id,
            fact: pending2.fact,
            candidateEntitlementIds: ["pool-a"],
            createdAt: pending2.createdAt
        )
        #expect(retryAfterCandidateDisappears == .queuedPending(expectedRefreshed))
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-a")).logs)?.minorUnits == 500)
        try db.writer.write { rawDB in
            try rawDB.execute(sql: "UPDATE entitlements SET deleted_at = NULL WHERE id = 'pool-b'")
        }

        #expect(throws: ReceiptConfirmationError.incompatibleEntitlementFamily(.voucherInstance)) {
            try sources.receipts.confirmEntitlementReceipt(sourceId: src2.id, pendingFactId: pending2.id, targetEntitlementId: "voucher-1")
        }
        #expect(throws: ReceiptConfirmationError.issuerMismatch(expected: "中国工商银行", actual: "招商银行")) {
            try sources.receipts.confirmEntitlementReceipt(sourceId: src2.id, pendingFactId: pending2.id, targetEntitlementId: "pool-cmb")
        }
        #expect(throws: ReceiptConfirmationError.targetNotInCandidates(targetId: "pool-points", candidateIds: ["pool-a", "pool-b"])) {
            try sources.receipts.confirmEntitlementReceipt(sourceId: src2.id, pendingFactId: pending2.id, targetEntitlementId: "pool-points")
        }

        // Dismiss removes pending without mutating any pool
        let dismissed = try sources.receipts.dismissEntitlementReceipt(sourceId: src2.id, pendingFactId: pending2.id)
        #expect(dismissed.id == pending2.id)
        #expect(try sources.receipts.fetchPendingEntitlementReceipts().isEmpty)
        #expect(throws: ReceiptConfirmationError.pendingFactNotFound(sourceId: src2.id, pendingFactId: pending2.id)) {
            try sources.receipts.confirmEntitlementReceipt(sourceId: src2.id, pendingFactId: pending2.id, targetEntitlementId: "pool-a")
        }
    }
}
