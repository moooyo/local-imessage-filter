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
        #expect(throws: ReceiptConfirmationError.unsupportedFactCategory(.usage)) {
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

    @Test("Usage service narrowing ignores trailing ads, balance notes, and future-tense clauses while honoring direct usage evidence")
    func testUsageServiceMatchingIgnoresAdsBalanceAndFutureClauses() throws {
        let nonActionTexts = [
            "【招商银行】您已核销1次权益，机场接送本月限时加赠。",
            "【招商银行】您已核销1次权益，机场接送剩余4次。",
            "【招商银行】您已核销1次权益，下月将扣减机场接送1次。",
        ]
        for (idx, text) in nonActionTexts.enumerated() {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([
                makePool(id: "lounge", title: "贵宾厅", grantMinorUnits: 500),
                makePool(id: "ride", title: "机场接送", grantMinorUnits: 500),
            ])
            let src = try sources.captureSource(makeSource(id: "src-ad-\(idx)", text: text))
            let fact = FactReadItem(
                src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
                campaignName: idx == 0 ? "机场接送" : nil, summary: "您已核销1次权益", amount: 1, unit: .count
            )
            guard case .queuedPending(let pending) = try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id) else {
                Issue.record("Expected non-action clause not to narrow candidates for: \(text)")
                continue
            }
            #expect(pending.candidateEntitlementIds == ["lounge", "ride"])
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "lounge")).logs)?.minorUnits == 500)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "ride")).logs)?.minorUnits == 500)
        }

        // Positive control: service named inside the completed usage clause still narrows cleanly despite trailing ad.
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)
        _ = try wallet.grantEntitlements([
            makePool(id: "lounge", title: "贵宾厅", grantMinorUnits: 500),
            makePool(id: "ride", title: "机场接送", grantMinorUnits: 500),
        ])
        let posSrc = try sources.captureSource(makeSource(id: "src-pos-ad", text: "【招商银行】您已核销1次贵宾厅，机场接送本月限时加赠。"))
        let posFact = FactReadItem(
            src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
            summary: "您已核销1次权益", amount: 1, unit: .count
        )
        guard case .applied(let applied) = try sources.receipts.ingestEntitlementReceipt(posFact, sourceId: posSrc.id) else {
            Issue.record("Expected direct usage-clause service name to narrow to lounge")
            return
        }
        #expect(applied.entitlement.id == "lounge")
        #expect(applied.remainingBalance?.minorUnits == 400)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "ride")).logs)?.minorUnits == 500)
    }

    @Test("Confirm revalidates current card-pool membership, refreshes stale candidates, and preserves genuine conflict resolution")
    func testConfirmRevalidatesCurrentPoolMembershipAndRefreshesCandidates() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)

        for id in ["1111", "2222"] {
            _ = try wallet.saveHolding(HoldingRecord(id: id, kind: .card, institution: "招商银行", name: id, last4: id))
        }
        var poolA = makePool(id: "a", title: "贵宾厅", grantMinorUnits: 500)
        poolA.linkedHoldingIds = ["1111", "2222"]
        var poolB = makePool(id: "b", title: "贵宾厅", grantMinorUnits: 500)
        poolB.linkedHoldingIds = ["1111", "2222"]
        _ = try wallet.grantEntitlements([poolA, poolB])

        let src = try sources.captureSource(makeSource(id: "src-unbind", text: "【招商银行】尾号1111已核销1次贵宾厅。"))
        let fact = FactReadItem(
            src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
            campaignName: "贵宾厅", summary: "核销1次", amount: 1, unit: .count, cardLast4: "1111"
        )
        guard case .queuedPending(let pending) = try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id) else {
            Issue.record("Expected ambiguous pending receipt across pools a and b")
            return
        }
        #expect(pending.candidateEntitlementIds == ["a", "b"])

        // Unbind card 1111 from pool a while keeping card 2222 bound: pool a loses eligibility for card 1111.
        _ = try wallet.setHoldingLink(entitlementId: "a", holdingId: "1111", linked: false)

        #expect(throws: ReceiptConfirmationError.targetNotInCandidates(targetId: "a", candidateIds: ["b"])) {
            try sources.receipts.confirmEntitlementReceipt(sourceId: src.id, pendingFactId: pending.id, targetEntitlementId: "a")
        }
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "a")).logs)?.minorUnits == 500)
        #expect(try sources.receipts.fetchPendingEntitlementReceipts().first?.candidateEntitlementIds == ["b"])

        let retargeted = try sources.receipts.confirmEntitlementReceipt(sourceId: src.id, pendingFactId: pending.id, targetEntitlementId: "b")
        #expect(retargeted.entitlement.id == "b")
        #expect(retargeted.remainingBalance?.minorUnits == 400)

        // Genuine conflict (card 1111 on transfer pool vs service "贵宾厅" on card 2222 pool) remains manually confirmable.
        var transfer = makePool(id: "pool-transfer", title: "机场接送", grantMinorUnits: 500)
        transfer.linkedHoldingIds = ["1111"]
        var lounge2222 = makePool(id: "pool-lounge-2222", title: "招行贵宾厅", grantMinorUnits: 500)
        lounge2222.linkedHoldingIds = ["2222"]
        let conflictDB = try DatabaseContainer(inMemory: true)
        let cw = WalletRepository(container: conflictDB), cs = SourceRepository(container: conflictDB)
        for id in ["1111", "2222"] { _ = try cw.saveHolding(HoldingRecord(id: id, kind: .card, institution: "招商银行", name: id, last4: id)) }
        _ = try cw.grantEntitlements([transfer, lounge2222])
        let cSrc = try cs.captureSource(makeSource(id: "src-conflict", text: "【招商银行】尾号1111已核销1次贵宾厅。"))
        guard case .queuedPending(let cPending) = try cs.receipts.ingestEntitlementReceipt(fact, sourceId: cSrc.id) else {
            Issue.record("Expected genuine card/service conflict to queue pending")
            return
        }
        #expect(cPending.candidateEntitlementIds == ["pool-lounge-2222", "pool-transfer"])
        let resolved = try cs.receipts.confirmEntitlementReceipt(sourceId: cSrc.id, pendingFactId: cPending.id, targetEntitlementId: "pool-lounge-2222")
        #expect(resolved.remainingBalance?.minorUnits == 400)
    }

    @Test("Cross-issuer prior-effect dedup holds without local receipt_facts even across unicode-escaped JSON and other-bank pools")
    func testCrossIssuerPriorEffectWithoutLocalFactAndUnicodeEscape() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)

        // Seed unrelated other-bank allowance pools with non-empty logs plus two CMB pools.
        let otherPools = (0..<20).map { makePool(id: "icbc-\($0)", issuer: "中国工商银行", title: "他行池\($0)", grantMinorUnits: 500) }
        _ = try wallet.grantEntitlements(otherPools + [
            makePool(id: "cmb-1", title: "贵宾厅A", grantMinorUnits: 500),
            makePool(id: "cmb-2", title: "贵宾厅B", grantMinorUnits: 500),
        ])

        let src = try sources.captureSource(makeSource(id: #"sms/cross/"1""#, text: "【招商银行】您已核销1次权益。"))
        let fact = FactReadItem(
            src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
            summary: "核销1次权益", amount: 1, unit: .count
        )
        guard case .queuedPending(let pending) = try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id) else {
            Issue.record("Expected pending receipt")
            return
        }
        _ = try sources.receipts.confirmEntitlementReceipt(sourceId: src.id, pendingFactId: pending.id, targetEntitlementId: "cmb-1")

        // Delete local receipt_facts (simulating synced entitlement without Mac-local fact), soft-delete cmb-1,
        // move it to another bank, and encode part of its originKey with `\u` escaping in logs_json.
        try db.writer.write { rawDB in
            try rawDB.execute(sql: "DELETE FROM receipt_facts")
            let rawLogs = try #require(try String.fetchOne(rawDB, sql: "SELECT logs_json FROM entitlements WHERE id = 'cmb-1'"))
            let escapedLogs = rawLogs.replacingOccurrences(of: ":usage:", with: "\\u003ausage\\u003a")
            try rawDB.execute(
                sql: "UPDATE entitlements SET deleted_at = '2026-12-16T00:00:00Z', issuer = '中国建设银行', canonical_issuer = '中国建设银行', logs_json = ? WHERE id = 'cmb-1'",
                arguments: [escapedLogs]
            )
        }

        // Replaying with no local ReceiptFact must still detect the prior effect and never debit cmb-2.
        #expect(
            try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id)
                == .alreadyHandled(entitlementId: "cmb-1", isTombstoned: false)
        )
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "cmb-2")).logs)?.minorUnits == 500)
    }

    // MARK: - #5: Paraphrased Single Usage with Balance/Limit Trailing Clause vs Distinct Dated Uses

    @Test("#5: Single usage paraphrased across clauses with trailing balance or limit never double-debits, while distinct dated uses still debit twice")
    func testParaphrasedUsageWithTrailingBalanceOrLimitVsDistinctDates() throws {
        let bank = "招商银行"
        let now = "2026-12-10T00:00:00Z"

        // 1. Paraphrased single usage followed by balance or monthly limit must stay 1 debit (6 -> 5).
        let a = "贵宾厅核销成功"
        let b = "本次已使用1次"
        for trailing in ["。", "，剩余5次。", "，本月限3次。"] {
            for secondQuote in [a, b] {
                let db = try DatabaseContainer(inMemory: true)
                let wallet = WalletRepository(container: db)
                let sources = SourceRepository(container: db)
                _ = try wallet.grantEntitlements([makePool(id: "lounge", title: "贵宾厅", grantMinorUnits: 600)])
                let msg = try sources.captureSource(makeSource(id: "src", text: "【\(bank)】\(a)，\(b)\(trailing)", receivedAt: now))

                let first = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: "贵宾服务使用记录", amount: 1, unit: .count, evidenceQuote: a)
                let second = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: "贵宾服务使用记录", amount: 1, unit: .count, evidenceQuote: secondQuote)

                try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
                _ = try sources.commitFacts([.init(fact: first)], source: msg, now: now)
                try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
                _ = try sources.commitFacts([.init(fact: second)], source: msg, now: now)

                let pool = try #require(try wallet.fetchEntitlement(id: "lounge"))
                #expect(BalanceCalculator.remainingBalance(from: pool.logs)?.minorUnits == 500, "Failed for trailing=\(trailing) secondQuote=\(secondQuote)")
                #expect(try sources.receiptFacts(for: .source(msg.id)).count == 1)
            }
        }

        // 2. Same verb paraphrased with "本次" + trailing balance still stays 1 debit (6 -> 5).
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([makePool(id: "lounge", title: "贵宾厅", grantMinorUnits: 600)])
            let q1 = "贵宾厅核销成功"
            let q2 = "本次已核销1次"
            let msg = try sources.captureSource(makeSource(id: "src-same-verb", text: "【\(bank)】\(q1)，\(q2)，剩余5次。", receivedAt: now))

            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts([.init(fact: FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: q1, amount: 1, unit: .count, evidenceQuote: q1))], source: msg, now: now)
            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts([.init(fact: FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: q2, amount: 1, unit: .count, evidenceQuote: q2))], source: msg, now: now)

            let pool = try #require(try wallet.fetchEntitlement(id: "lounge"))
            #expect(BalanceCalculator.remainingBalance(from: pool.logs)?.minorUnits == 500)
            #expect(try sources.receiptFacts(for: .source(msg.id)).count == 1)
        }

        // 3. Two genuine uses on different dates with trailing balance must BOTH debit (6 -> 4) and stay idempotent on replay.
        for rawPair in [
            ("12月10日贵宾厅已核销1次", "12月11日贵宾厅已使用1次", "，剩余4次。"),
            ("12月10日贵宾厅核销成功", "12月11日贵宾厅已使用1次", "。"),
            ("贵宾厅核销成功", "下午另核销1次贵宾厅", "。"),
        ] {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([makePool(id: "lounge", title: "贵宾厅", grantMinorUnits: 600)])
            let msg = try sources.captureSource(makeSource(id: "src-dates", text: "【\(bank)】\(rawPair.0)，\(rawPair.1)\(rawPair.2)", receivedAt: now))
            let f1 = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: rawPair.0, amount: 1, unit: .count, evidenceQuote: rawPair.0)
            let f2 = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: rawPair.1, amount: 1, unit: .count, evidenceQuote: rawPair.1)

            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts([.init(fact: f1), .init(fact: f2)], source: msg, now: now)
            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts([.init(fact: f2), .init(fact: f1)], source: msg, now: now)

            let pool = try #require(try wallet.fetchEntitlement(id: "lounge"))
            #expect(BalanceCalculator.remainingBalance(from: pool.logs)?.minorUnits == 400)
            #expect(try sources.receiptFacts(for: .source(msg.id)).count == 2)
        }
    }

    // MARK: - #11: Candidate Refresh on Load / Rebind / Replay Without Auto-Charging

    @Test("#11: Rebinding a card refreshes pending pool candidates on load, planner, and replay without auto-charging")
    func testRebindingCardRefreshesPendingPoolCandidatesWithoutAutoCharging() throws {
        let bank = "招商银行"
        let now = "2026-12-10T00:00:00Z"
        let nowDate = try #require(ISO8601Timestamp.date(from: now))
        let shanghaiTZ = TimeZone(identifier: "Asia/Shanghai")!

        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)

        for id in ["3333", "4444"] {
            _ = try wallet.saveHolding(HoldingRecord(id: id, kind: .card, institution: bank, name: id, last4: id))
        }
        for title in ["贵宾厅", "机场专车"] {
            var pool = makePool(id: title, title: title, grantMinorUnits: 600)
            pool.linkedHoldingIds = ["3333"]
            _ = try wallet.grantEntitlements([pool])
        }

        let msg = try sources.captureSource(makeSource(id: "src-rebind", text: "【\(bank)】尾号3333已核销1次权益", receivedAt: now))
        let fact = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: "贵宾服务使用记录", amount: 1, unit: .count, cardLast4: "3333")
        try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
        _ = try sources.commitFacts([.init(fact: fact)], source: msg, now: now)

        let initialPending = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        #expect(initialPending.candidateEntitlementIds == ["机场专车", "贵宾厅"])

        // Unbind card 3333 from BOTH pools: load queries and planner immediately reflect 0 eligible candidates.
        for title in ["贵宾厅", "机场专车"] {
            _ = try wallet.setHoldingLink(entitlementId: title, holdingId: "3333", linked: false)
        }
        #expect(try sources.receipts.fetchPendingEntitlementReceipts().first?.candidateEntitlementIds == [])
        #expect(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first?.candidateEntitlementIds == [])
        let emptyPlan = PendingActionPlanner.plan(
            offers: [], participations: [],
            entitlements: try wallet.fetchActiveEntitlements(),
            sourcesWithPendingFacts: try sources.fetchSourcesWithPendingFacts(),
            holdings: try wallet.fetchHoldings(activeOnly: true),
            device: .mac, now: nowDate, localTimeZone: shanghaiTZ
        )
        #expect(emptyPlan.badgeCount == 0)

        // Clicking an ineligible pool is rejected and persists empty candidates.
        #expect(throws: ReceiptConfirmationError.rejectedByEvidenceGuard("no_matching_allowance_pool")) {
            try sources.receipts.confirmEntitlementReceipt(sourceId: msg.id, pendingFactId: initialPending.id, targetEntitlementId: "贵宾厅")
        }

        // Rebind card 3333 to 机场专车 ONLY: load queries and planner immediately show ["机场专车"] without replay or auto-debit.
        _ = try wallet.setHoldingLink(entitlementId: "机场专车", holdingId: "3333", linked: true)
        #expect(try sources.receipts.fetchPendingEntitlementReceipts().first?.candidateEntitlementIds == ["机场专车"])
        #expect(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first?.candidateEntitlementIds == ["机场专车"])
        let reopenedPlan = PendingActionPlanner.plan(
            offers: [], participations: [],
            entitlements: try wallet.fetchActiveEntitlements(),
            sourcesWithPendingFacts: try sources.fetchSourcesWithPendingFacts(),
            holdings: try wallet.fetchHoldings(activeOnly: true),
            device: .mac, now: nowDate, localTimeZone: shanghaiTZ
        )
        #expect(reopenedPlan.badgeCount == 1)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "机场专车")).logs)?.minorUnits == 600)

        // Even after replaying the same source, it refreshes candidates and stays pending (never auto-debits after manual review).
        try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
        let replay = try sources.commitFacts([.init(fact: fact)], source: msg, now: now)
        #expect(replay.applied == 0 && replay.queued == 1)
        #expect(try sources.receiptFacts(for: .source(msg.id)).first?.review.candidateEntitlementIds == ["机场专车"])
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "机场专车")).logs)?.minorUnits == 600)

        // Manual confirm onto 机场专车 now succeeds cleanly.
        let confirmed = try sources.receipts.confirmEntitlementReceipt(
            sourceId: msg.id, pendingFactId: initialPending.id, targetEntitlementId: "机场专车"
        )
        #expect(confirmed.remainingBalance?.minorUnits == 500)
        #expect(try sources.receipts.fetchPendingEntitlementReceipts().isEmpty)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "贵宾厅")).logs)?.minorUnits == 600)
    }

    // MARK: - #12: Per-Action Clause Scoping for Multi-Pool Receipts (Usage, Card, Balance, Late Quotes)

    @Test("#12: Multi-action blocks narrow service and card scope per located clause, including generic quotes, late replay, and balance checkpoints")
    func testMultiActionBlockNarrowsServiceAndCardPerClause() throws {
        let bank = "招商银行"
        let now = "2026-12-10T00:00:00Z"
        let a = "周五贵宾厅已核销1次"
        let b = "周六机场专车已核销1次"

        // 1. Two distinct actions with verbatim quotes and nil campaignName auto-debit their respective pools.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([
                makePool(id: "贵宾厅", title: "贵宾厅", grantMinorUnits: 600),
                makePool(id: "机场专车", title: "机场专车", grantMinorUnits: 600),
            ])
            let msg = try sources.captureSource(makeSource(id: "src-two-generic", text: "【\(bank)】\(a)；\(b)", receivedAt: now))
            let fA = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: "贵宾服务使用记录", amount: 1, unit: .count, evidenceQuote: a)
            let fB = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: "贵宾服务使用记录", amount: 1, unit: .count, evidenceQuote: b)
            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts([.init(fact: fA), .init(fact: fB)], source: msg, now: now)

            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "贵宾厅")).logs)?.minorUnits == 500)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "机场专车")).logs)?.minorUnits == 500)
            #expect(try sources.receiptFacts(for: .source(msg.id)).count == 2)
            #expect(try sources.receipts.fetchPendingEntitlementReceipts().isEmpty)
        }

        // 2. Late replay after an initial vague pending fact resolves both pools symmetrically in either order.
        for reversed in [false, true] {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([
                makePool(id: "贵宾厅", title: "贵宾厅", grantMinorUnits: 600),
                makePool(id: "机场专车", title: "机场专车", grantMinorUnits: 600),
            ])
            let msg = try sources.captureSource(makeSource(id: "src-two-late-\(reversed)", text: "【\(bank)】\(a)；\(b)", receivedAt: now))
            let vague = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: "贵宾服务使用记录", amount: 1, unit: .count)
            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts([.init(fact: vague)], source: msg, now: now)
            #expect(try sources.receipts.fetchPendingEntitlementReceipts().count == 1)

            let fA = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, campaignName: "贵宾厅", summary: a, amount: 1, unit: .count, evidenceQuote: a)
            let fB = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, campaignName: "机场专车", summary: b, amount: 1, unit: .count, evidenceQuote: b)
            let secondBatch = reversed ? [fB, fA] : [fA, fB]
            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts(secondBatch.map { .init(fact: $0) }, source: msg, now: now)

            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "贵宾厅")).logs)?.minorUnits == 500)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "机场专车")).logs)?.minorUnits == 500)
            #expect(try sources.receiptFacts(for: .source(msg.id)).count == 2)
            #expect(try sources.receipts.fetchPendingEntitlementReceipts().isEmpty)

            // Replaying the accurate batch or vague summary again must never double-debit.
            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts([.init(fact: fA), .init(fact: fB), .init(fact: vague)], source: msg, now: now)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "贵宾厅")).logs)?.minorUnits == 500)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "机场专车")).logs)?.minorUnits == 500)
        }

        // 3. Two pools differentiated only by cardLast4 inside each located clause (cardLast4 omitted on FactReadItem).
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.saveHolding(HoldingRecord(id: "h-1111", kind: .card, institution: bank, name: "经典白", last4: "1111"))
            _ = try wallet.saveHolding(HoldingRecord(id: "h-2222", kind: .card, institution: bank, name: "钻石卡", last4: "2222"))
            var p1 = makePool(id: "pool-1111", title: "贵宾权益", grantMinorUnits: 600); p1.linkedHoldingIds = ["h-1111"]
            var p2 = makePool(id: "pool-2222", title: "贵宾权益", grantMinorUnits: 600); p2.linkedHoldingIds = ["h-2222"]
            _ = try wallet.grantEntitlements([p1, p2])

            let c1 = "尾号1111已核销1次权益"
            let c2 = "尾号2222已核销1次权益"
            let msg = try sources.captureSource(makeSource(id: "src-two-cards", text: "【\(bank)】\(c1)；\(c2)", receivedAt: now))
            let f1 = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: "权益核销", amount: 1, unit: .count, evidenceQuote: c1)
            let f2 = FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: "权益核销", amount: 1, unit: .count, evidenceQuote: c2)
            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts([.init(fact: f1), .init(fact: f2)], source: msg, now: now)

            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-1111")).logs)?.minorUnits == 500)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-2222")).logs)?.minorUnits == 500)
            #expect(try sources.receipts.fetchPendingEntitlementReceipts().isEmpty)
        }

        // 4. Two balance checkpoints in one block with verbatim quotes and nil campaignName update their respective pools.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([
                makePool(id: "贵宾厅", title: "贵宾厅", grantMinorUnits: 600),
                makePool(id: "机场专车", title: "机场专车", grantMinorUnits: 600),
            ])
            let b1 = "贵宾厅剩余3次"
            let b2 = "机场专车剩余2次"
            let msg = try sources.captureSource(makeSource(id: "src-two-bal", text: "【\(bank)】\(b1)；\(b2)", receivedAt: now))
            let f1 = FactReadItem(src: "B1", category: .balanceCheckpoint, polarity: .confirmed, issuer: bank, summary: "余额更新", amount: 3, unit: .count, evidenceQuote: b1)
            let f2 = FactReadItem(src: "B1", category: .balanceCheckpoint, polarity: .confirmed, issuer: bank, summary: "余额更新", amount: 2, unit: .count, evidenceQuote: b2)
            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts([.init(fact: f1), .init(fact: f2)], source: msg, now: now)

            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "贵宾厅")).logs)?.minorUnits == 300)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "机场专车")).logs)?.minorUnits == 200)
            #expect(try sources.receipts.fetchPendingEntitlementReceipts().isEmpty)
        }
    }

    @Test("Review #3: Attachment replay upgrades unlocated multi-action pending stub while protecting manual review, dismiss, and undo")
    func testAttachmentReplayUpgradesUnlocatedMultiActionPendingWhileProtectingManualDecisions() throws {
        let bank = "招商银行"
        let now = "2026-12-10T01:00:00Z"
        let a = "周五贵宾厅已核销1次"
        let b = "周六机场专车已核销1次"

        func makeFact(_ quote: String?) -> SourceRepository.FactPlan {
            .init(fact: FactReadItem(
                src: "B1", category: .usage, polarity: .confirmed, issuer: bank,
                summary: "使用记录", amount: 1, unit: .count, evidenceQuote: quote
            ))
        }

        // 1. All four attachment / retry orderings converge symmetrically on two debits and stay idempotent on reverse replay.
        for phase in ["direct", "retry", "before", "after"] {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([
                makePool(id: "贵宾厅", title: "贵宾厅", grantMinorUnits: 600),
                makePool(id: "机场专车", title: "机场专车", grantMinorUnits: 600),
            ])
            var src = try sources.captureSource(makeSource(id: "src-\(phase)", text: "\(a)；\(b)", receivedAt: now))
            func attach() throws {
                src = try sources.updateAttachmentRetry(sourceId: src.id, materializedHashes: ["synthetic-poster"], now: now)
            }
            func run(_ plans: [SourceRepository.FactPlan]) throws {
                try sources.markSourceLaneStatus(sourceId: src.id, discoverStatus: .done, factStatus: .pending, now: now)
                _ = try sources.commitFacts(plans, source: src, now: now)
            }

            if phase == "before" { try attach() }
            try run([makeFact(nil)])
            if phase == "after" { try attach() }
            if phase == "retry" { try run([makeFact(nil)]) }

            try run([makeFact(a), makeFact(b)])
            try run([makeFact(b), makeFact(a)])

            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "贵宾厅")).logs)?.minorUnits == 500, "phase=\(phase)")
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "机场专车")).logs)?.minorUnits == 500, "phase=\(phase)")
            let facts = try sources.receiptFacts(for: .source(src.id))
            #expect(facts.map(\.decision) == [.applied, .applied], "phase=\(phase)")
            #expect(try sources.receipts.fetchPendingEntitlementReceipts().isEmpty, "phase=\(phase)")
        }

        // 2. Manual confirm followed by undo (restoring pending) must never auto-debit on later located replay.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([
                makePool(id: "贵宾厅", title: "贵宾厅", grantMinorUnits: 600),
                makePool(id: "机场专车", title: "机场专车", grantMinorUnits: 600),
            ])
            let src = try sources.captureSource(makeSource(id: "src-undo", text: "\(a)；\(b)", receivedAt: now))
            try sources.markSourceLaneStatus(sourceId: src.id, factStatus: .pending, now: now)
            _ = try sources.commitFacts([makeFact(nil)], source: src, now: now)
            let pending = try #require(try sources.receipts.fetchPendingEntitlementReceipts().first)
            let confirmed = try sources.receipts.confirmEntitlementReceipt(
                sourceId: src.id, pendingFactId: pending.pendingFactId, targetEntitlementId: "贵宾厅", now: now
            )
            let handle = try #require(confirmed.undoHandle)
            _ = try sources.receipts.undoEntitlementReceiptConfirmation(handle, restorePendingFact: true, now: now)

            try sources.markSourceLaneStatus(sourceId: src.id, factStatus: .pending, now: now)
            _ = try sources.commitFacts([makeFact(a), makeFact(b)], source: src, now: now)

            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "贵宾厅")).logs)?.minorUnits == 600)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "机场专车")).logs)?.minorUnits == 600)
        }

        // 3. Manual dismissal must never auto-debit on later located replay.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([
                makePool(id: "贵宾厅", title: "贵宾厅", grantMinorUnits: 600),
                makePool(id: "机场专车", title: "机场专车", grantMinorUnits: 600),
            ])
            let src = try sources.captureSource(makeSource(id: "src-dismiss", text: "\(a)；\(b)", receivedAt: now))
            try sources.markSourceLaneStatus(sourceId: src.id, factStatus: .pending, now: now)
            _ = try sources.commitFacts([makeFact(nil)], source: src, now: now)
            let pending = try #require(try sources.receipts.fetchPendingEntitlementReceipts().first)
            _ = try sources.receipts.dismissEntitlementReceipt(sourceId: src.id, pendingFactId: pending.pendingFactId, now: now)

            try sources.markSourceLaneStatus(sourceId: src.id, factStatus: .pending, now: now)
            _ = try sources.commitFacts([makeFact(a), makeFact(b)], source: src, now: now)

            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "贵宾厅")).logs)?.minorUnits == 600)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "机场专车")).logs)?.minorUnits == 600)
            #expect(try sources.receiptFacts(for: .source(src.id)).map(\.decision) == [.dismissed])
        }

        // 4. An already-located ambiguous pool receipt whose candidate count drops to 1 must stay pending, never auto-debit.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.saveHolding(HoldingRecord(id: "1111", kind: .card, institution: bank, name: "1111", last4: "1111"))
            _ = try wallet.saveHolding(HoldingRecord(id: "2222", kind: .card, institution: bank, name: "2222", last4: "2222"))
            var p1 = makePool(id: "lounge-1", title: "贵宾厅", grantMinorUnits: 600); p1.linkedHoldingIds = ["1111", "2222"]
            var p2 = makePool(id: "lounge-2", title: "贵宾厅", grantMinorUnits: 600); p2.linkedHoldingIds = ["1111", "2222"]
            _ = try wallet.grantEntitlements([p1, p2, makePool(id: "car", title: "机场专车", grantMinorUnits: 600)])

            let clauseA = "周五尾号1111贵宾厅已核销1次"
            let src = try sources.captureSource(makeSource(id: "src-located-shrink", text: "\(clauseA)；\(b)", receivedAt: now))
            try sources.markSourceLaneStatus(sourceId: src.id, factStatus: .pending, now: now)
            _ = try sources.commitFacts([makeFact(clauseA), makeFact(b)], source: src, now: now)
            #expect(try sources.receipts.fetchPendingEntitlementReceipts().first?.candidateEntitlementIds == ["lounge-1", "lounge-2"])

            _ = try wallet.setHoldingLink(entitlementId: "lounge-1", holdingId: "1111", linked: false)
            try sources.markSourceLaneStatus(sourceId: src.id, factStatus: .pending, now: now)
            _ = try sources.commitFacts([makeFact(clauseA)], source: src, now: now)

            #expect(try sources.receipts.fetchPendingEntitlementReceipts().first?.candidateEntitlementIds == ["lounge-2"])
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "lounge-2")).logs)?.minorUnits == 600)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "car")).logs)?.minorUnits == 500)
        }
    }

    @Test("Review #6: Pending snapshot projects stale pool candidates cheaply while confirm tap still revalidates")
    func testPendingSnapshotProjectsStalePoolCandidatesCheaplyWhileTapRevalidates() throws {
        let bank = "招商银行"
        let now = "2026-12-10T01:00:00Z"
        let nowDate = try #require(ISO8601Timestamp.date(from: now))
        let tz = TimeZone(identifier: "Asia/Shanghai")!

        // Stale manually-constructed pending pool references to deleted, expired, or formerly-limited pools are excluded from badgeCount.
        var deletedPool = makePool(id: "p-del", title: "贵宾厅", grantMinorUnits: 500)
        deletedPool.deletedAt = now
        var expiredPool = makePool(id: "p-exp", title: "专车", grantMinorUnits: 500)
        expiredPool.state = .expired
        var formerlyLimited = makePool(id: "p-lim", title: "接送", grantMinorUnits: 500)
        formerlyLimited.linkedHoldingIds = ["h1"]
        formerlyLimited.linkedHoldingIds = []
        let activePool = makePool(id: "p-ok", title: "贵宾厅", grantMinorUnits: 500)

        var staleSource = makeSource(id: "s-stale", text: "本次已核销1次权益", receivedAt: now)
        staleSource.pendingFacts = [
            PendingFactItem(
                id: "pf-dead",
                fact: FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: "核销1次", amount: 1, unit: .count),
                candidateEntitlementIds: ["p-del", "p-exp", "p-lim"],
                createdAt: now
            ),
            PendingFactItem(
                id: "pf-live",
                fact: FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: bank, summary: "核销1次", amount: 1, unit: .count),
                candidateEntitlementIds: ["p-del", "p-ok"],
                createdAt: now
            ),
        ]

        let plan = PendingActionPlanner.plan(
            offers: [], participations: [],
            entitlements: [deletedPool, expiredPool, formerlyLimited, activePool],
            sourcesWithPendingFacts: [staleSource],
            device: .mac, now: nowDate, localTimeZone: tz
        )
        #expect(plan.badgeCount == 1)
        #expect(plan.items.map(\.identity) == [.pendingFactConfirmation(sourceID: "s-stale", pendingFactID: "pf-live")])
    }
}
