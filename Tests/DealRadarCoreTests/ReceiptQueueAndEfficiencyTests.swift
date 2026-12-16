import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Receipt Queue Boundaries, Reprocess Command & Prior-Effect Lookup")
struct ReceiptQueueAndEfficiencyTests {

    private func makePool(
        id: String,
        issuer: String = "招商银行",
        title: String,
        grantMinorUnits: Int64 = 500,
        unit: MeasureUnit = .count,
        state: EntitlementState = .available,
        deletedAt: String? = nil
    ) -> EntitlementRecord {
        EntitlementRecord(
            id: id,
            family: .allowancePool,
            issuer: issuer,
            title: title,
            valueDisplay: ScaledQuantity(minorUnits: grantMinorUnits, unit: unit).formattedString,
            logs: [
                EntitlementLogEntry(
                    id: "grant-\(id)",
                    originKey: "grant:\(id)",
                    kind: .grant,
                    deltaMinorUnits: grantMinorUnits,
                    unit: unit,
                    effectiveAt: "2026-12-01T00:00:00.000Z",
                    origin: .manualMac,
                    createdAt: "2026-12-01T00:00:00.000Z"
                )
            ],
            state: state,
            deletedAt: deletedAt,
            createdAt: "2026-12-01T00:00:00.000Z",
            systemUpdatedAt: "2026-12-01T00:00:00.000Z"
        )
    }

    private func makeVoucher(id: String, issuer: String = "招商银行") -> EntitlementRecord {
        EntitlementRecord(
            id: id,
            family: .voucherInstance,
            issuer: issuer,
            title: "合成测试券 \(id)",
            valueDisplay: "¥10",
            logs: [
                EntitlementLogEntry(
                    id: "grant-\(id)",
                    originKey: "grant:\(id)",
                    kind: .grant,
                    deltaMinorUnits: 100,
                    unit: .count,
                    effectiveAt: "2026-12-01T00:00:00.000Z",
                    origin: .official,
                    createdAt: "2026-12-01T00:00:00.000Z"
                )
            ],
            createdAt: "2026-12-01T00:00:00.000Z",
            systemUpdatedAt: "2026-12-01T00:00:00.000Z"
        )
    }

    private func makeSource(
        id: String,
        text: String,
        receivedAt: String = "2026-12-15T10:00:00.000Z"
    ) -> SourceRecord {
        SourceRecord(
            id: id,
            kind: .messages,
            streamKey: "sms:synthetic",
            upstreamId: id,
            senderId: "95555",
            receivedAt: receivedAt,
            rawText: text,
            blocks: [SourceBlock(id: "B1", author: "95555", text: text)],
            createdAt: receivedAt,
            updatedAt: receivedAt
        )
    }

    @Test("A dismissed campaign stays dismissed on replay and its undo never changes a coexisting pool receipt")
    func testCampaignQueueBoundaryAndCoexistence() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)

        _ = try wallet.grantEntitlements([
            makePool(id: "pool-a", title: "合成权益池A", grantMinorUnits: 500),
            makePool(id: "pool-b", title: "合成权益池B", grantMinorUnits: 500),
        ])

        let src = try sources.captureSource(
            makeSource(id: "src-boundary", text: "【招商银行】已成功核销权益1次，并已报名年末活动")
        )
        let usageFact = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "招商银行",
            summary: "已核销权益1次",
            amount: 1,
            unit: .count
        )
        guard case .queuedPending(let pendingReceipt) = try sources.receipts.ingestEntitlementReceipt(usageFact, sourceId: src.id) else {
            Issue.record("Expected ambiguous usage receipt to queue pending")
            return
        }

        // The campaign command must not accept pool receipts, including a forged category or target list.
        #expect(throws: ReceiptConfirmationError.unsupportedFactCategory(.usage)) {
            try sources.receipts.dismissCampaignFact(sourceId: src.id, pending: pendingReceipt)
        }
        let fact = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed,
                                issuer: "招商银行", campaignName: "年末活动", summary: "已报名", period: "2026-12")
        let forged = PendingFactItem(id: pendingReceipt.id, fact: fact, candidateOfferIds: ["offer-1"])
        #expect(throws: ReceiptConfirmationError.unsupportedFactCategory(.usage)) {
            try sources.receipts.dismissCampaignFact(sourceId: src.id, pending: forged)
        }
        let misrouted = PendingFactItem(id: pendingReceipt.id, fact: fact, candidateEntitlementIds: ["pool-a"])
        #expect(throws: ReceiptConfirmationError.unsupportedFactCategory(.enrollment)) {
            try sources.receipts.dismissCampaignFact(sourceId: src.id, pending: misrouted)
        }

        let target = try OfferRepository(container: db).insertOffer(.init(
            id: "offer-1", issuer: fact.issuer, title: "年末活动", benefit: "10", category: .taskCampaign))
        let plans: [SourceRepository.FactPlan] = [.init(fact: fact, unresolved: [target])]
        _ = try sources.commitFacts(plans, source: src)
        let campaign = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first { $0.fact == fact })
        #expect(throws: ReceiptConfirmationError.unsupportedFactCategory(.enrollment)) {
            try sources.receipts.dismissEntitlementReceipt(sourceId: src.id, pendingFactId: campaign.id)
        }
        let undo = try sources.receipts.dismissCampaignFact(sourceId: src.id, pending: campaign)
        try sources.markSourceLaneStatus(sourceId: src.id, factStatus: .pending)
        let replay = try sources.commitFacts([.init(fact: fact, target: target)], source: src)
        #expect(replay.applied == 0 && replay.queued == 0)
        #expect(try wallet.fetchParticipations().isEmpty)
        #expect(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts == [pendingReceipt])
        try sources.receipts.undoCampaignDismissal(undo)
        #expect(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts == [pendingReceipt, campaign])
        #expect(throws: WriteConflict.stale("receipt")) { try sources.receipts.undoCampaignDismissal(undo) }
        _ = try sources.receipts.dismissEntitlementReceipt(sourceId: src.id, pendingFactId: pendingReceipt.id)
        #expect(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts == [campaign])

        // Expiring pool-b and replaying normal ingest does NOT auto-debit pool-a.
        try db.writer.write { rawDB in
            try rawDB.execute(sql: "UPDATE entitlements SET state = 'expired' WHERE id = 'pool-b'")
        }
        #expect(try sources.receipts.ingestEntitlementReceipt(usageFact, sourceId: src.id) == .rejected(reason: "receipt_dismissed"))
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-a")).logs)?.minorUnits == 500)

        // Explicit reprocessDismissedReceipt clears dismissal and applies to the remaining pool.
        guard case .applied(let applied) = try sources.receipts.reprocessDismissedReceipt(usageFact, sourceId: src.id) else {
            Issue.record("Expected explicit reprocessDismissedReceipt to apply to pool-a")
            return
        }
        #expect(applied.entitlement.id == "pool-a")
        #expect(applied.remainingBalance?.minorUnits == 400)

        // Reprocessing again after apply still honors prior-effect stop-loss.
        #expect(
            try sources.receipts.reprocessDismissedReceipt(usageFact, sourceId: src.id)
                == .alreadyHandled(entitlementId: "pool-a", isTombstoned: false)
        )
    }

    @Test("Prior-effect lookup guards active/tombstoned receipts on deleted, issuer-changed, and JSON-escaped sources amidst unrelated vouchers")
    func testPriorEffectAcrossDeletedIssuerChangedEscapedSourcesAndManyVouchers() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)

        // Seed unrelated vouchers alongside two target allowance pools.
        let vouchers = (0..<200).map { makeVoucher(id: "voucher-\($0)") }
        _ = try wallet.grantEntitlements(vouchers + [
            makePool(id: "pool-1", title: "机场贵宾厅", grantMinorUnits: 600),
            makePool(id: "pool-2", title: "机场接送机", grantMinorUnits: 300),
        ])

        // Source ID with `/` and `"` exercises JSON escaping in logs_json.
        let escapedSourceId = #"sms/2026/"escaped""#
        let src = try sources.captureSource(
            makeSource(id: escapedSourceId, text: "【招商银行】您已成功核销1次白金卡权益")
        )
        let fact = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "招商银行",
            summary: "已核销1次白金卡权益",
            amount: 1,
            unit: .count
        )

        guard case .queuedPending(let pending) = try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id) else {
            Issue.record("Expected ambiguous pending receipt")
            return
        }

        let confirmed = try sources.receipts.confirmEntitlementReceipt(
            sourceId: src.id,
            pendingFactId: pending.id,
            targetEntitlementId: "pool-1"
        )
        let undoHandle = try #require(confirmed.undoHandle)
        #expect(confirmed.remainingBalance?.minorUnits == 500)

        // Soft-delete pool-1 AND change its issuer to another bank: replay and stale confirm on pool-2 must STILL be blocked!
        try db.writer.write { rawDB in
            try rawDB.execute(
                sql: "UPDATE entitlements SET deleted_at = '2026-12-15T11:00:00Z', issuer = '工商银行', canonical_issuer = '中国工商银行' WHERE id = 'pool-1'"
            )
        }
        #expect(
            try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id)
                == .alreadyHandled(entitlementId: "pool-1", isTombstoned: false)
        )
        #expect(throws: ReceiptConfirmationError.alreadyConfirmedOnAnotherEntitlement(pendingFactId: pending.id, existingEntitlementId: "pool-1")) {
            try sources.receipts.confirmEntitlementReceipt(
                sourceId: src.id,
                pendingFactId: pending.id,
                targetEntitlementId: "pool-2"
            )
        }

        // Undo on soft-deleted pool-1 tombstones the log and restores pending; replay MUST still report tombstoned prior effect!
        let undone = try sources.receipts.undoEntitlementReceiptConfirmation(undoHandle, restorePendingFact: true)
        #expect(undone.wasNoOp == false)
        #expect(undone.pendingRestored == true)
        #expect(
            try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id)
                == .alreadyHandled(entitlementId: "pool-1", isTombstoned: true)
        )

        // Re-confirming restored pending onto pool-2 succeeds; subsequent replay prefers active pool-2 over tombstoned pool-1.
        let moved = try sources.receipts.confirmEntitlementReceipt(
            sourceId: src.id,
            pendingFactId: pending.id,
            targetEntitlementId: "pool-2"
        )
        #expect(moved.remainingBalance?.minorUnits == 200)
        #expect(
            try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id)
                == .alreadyHandled(entitlementId: "pool-2", isTombstoned: false)
        )
        let finalUndo = try #require(moved.undoHandle)
        _ = try sources.receipts.undoEntitlementReceiptConfirmation(finalUndo, restorePendingFact: false)
        let retired = try #require(try sources.receiptFacts(for: .source(src.id)).first)
        #expect(retired.decision == .retired && retired.entitlementIDs == ["pool-2"])
        #expect(try sources.receiptFacts(for: .log(finalUndo.logEntryId)) == [retired])
        #expect(try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id)
            == .alreadyHandled(entitlementId: "pool-2", isTombstoned: true))
    }

    @Test("Fresh confirm revalidation rejects mutated source/unit and EvidenceGuard preserves standalone and targeted decisions")
    func testFreshConfirmRevalidationAndGuardCases() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)

        let poolA = makePool(id: "pool-reval-a", title: "贵宾厅A", grantMinorUnits: 400, unit: .count)
        let poolB = makePool(id: "pool-reval-b", title: "贵宾厅B", grantMinorUnits: 400, unit: .count)
        _ = try wallet.grantEntitlements([poolA, poolB])

        let src = try sources.captureSource(
            makeSource(id: "src-reval", text: "【招商银行】已成功核销1次贵宾厅权益")
        )
        let fact = FactReadItem(
            src: "B1",
            category: .usage,
            polarity: .confirmed,
            issuer: "招商银行",
            summary: "已核销1次贵宾厅权益",
            amount: 1,
            unit: .count
        )

        // Existing EvidenceGuard standalone (.appendEntitlementLog) and targeted (.appendTargetedEntitlementLog) cases remain intact.
        if case .appendEntitlementLog(_, let canonical, let entry) = EvidenceGuard.validateFact(fact, source: src) {
            #expect(canonical == "招商银行")
            #expect(entry.deltaMinorUnits == -100)
        } else {
            Issue.record("Expected standalone .appendEntitlementLog when candidateEntitlements is nil")
        }
        if case .appendTargetedEntitlementLog(let targetId, let entry) = EvidenceGuard.validateFact(fact, source: src, candidateEntitlements: [poolA]) {
            #expect(targetId == "pool-reval-a")
            #expect(entry.deltaMinorUnits == -100)
        } else {
            Issue.record("Expected .appendTargetedEntitlementLog for unique pool")
        }

        guard case .queuedPending(let pending) = try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id) else {
            Issue.record("Expected ambiguous pending receipt")
            return
        }

        // Mutate source block to reservation-only text before manual confirm: confirm must revalidate and reject!
        try db.writer.write { rawDB in
            var s = try #require(try SourceRecord.fetchOne(rawDB, key: src.id))
            let updatedText = "【招商银行】您的贵宾厅预约已确认，请凭核销码123456到店核销，未核销可免费取消。"
            s.rawText = updatedText
            s.blocks = [SourceBlock(id: "B1", author: "95555", text: updatedText)]
            try s.update(rawDB)
        }
        #expect(throws: ReceiptConfirmationError.rejectedByEvidenceGuard("service_reservation_not_usage")) {
            try sources.receipts.confirmEntitlementReceipt(
                sourceId: src.id,
                pendingFactId: pending.id,
                targetEntitlementId: "pool-reval-a"
            )
        }
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-reval-a")).logs)?.minorUnits == 400)
    }
}
