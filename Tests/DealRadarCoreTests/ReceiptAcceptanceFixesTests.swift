import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Receipt Acceptance Fixes — Attribution, Dismissal, Chronology & Reservation Evidence")
struct ReceiptAcceptanceFixesTests {

    private func makePool(
        id: String,
        issuer: String = "招商银行",
        title: String,
        grantMinorUnits: Int64 = 600,
        unit: MeasureUnit = .count,
        linkedHoldingIds: [String] = [],
        state: EntitlementState = .available,
        createdAt: String = "2026-12-01T00:00:00.000Z"
    ) -> EntitlementRecord {
        EntitlementRecord(
            id: id,
            family: .allowancePool,
            issuer: issuer,
            title: title,
            valueDisplay: ScaledQuantity(minorUnits: grantMinorUnits, unit: unit).formattedString,
            linkedHoldingIds: linkedHoldingIds,
            logs: [
                EntitlementLogEntry(
                    id: "grant-\(id)",
                    originKey: "grant:\(id)",
                    kind: .grant,
                    deltaMinorUnits: grantMinorUnits,
                    unit: unit,
                    effectiveAt: createdAt,
                    origin: .manualMac,
                    createdAt: createdAt
                )
            ],
            state: state,
            createdAt: createdAt,
            systemUpdatedAt: createdAt
        )
    }

    private func makeCard(id: String, institution: String = "招商银行", name: String, last4: String) -> HoldingRecord {
        HoldingRecord(
            id: id,
            kind: .card,
            institution: institution,
            name: name,
            last4: last4,
            active: true,
            createdAt: "2026-12-01T00:00:00.000Z",
            updatedAt: "2026-12-01T00:00:00.000Z"
        )
    }

    private func makeSource(
        id: String,
        text: String,
        receivedAt: String = "2026-12-10T10:00:00.000Z"
    ) -> SourceRecord {
        SourceRecord(
            id: id,
            kind: .messages,
            streamKey: "sms:95555",
            upstreamId: id,
            senderId: "95555",
            receivedAt: receivedAt,
            rawText: text,
            blocks: [SourceBlock(id: "B1", author: "95555", text: text)],
            createdAt: receivedAt,
            updatedAt: receivedAt
        )
    }

    // MARK: - Item 1: Conflicting cardLast4 vs Service Name, Customer-Wide Unlinked Pools & Unrecognized Card

    @Test("Item 1: Conflicting cardLast4 and campaignName stay pending; customer-wide pools stay eligible; unrecognized card never debits another card's pool")
    func testCardAndServiceAttributionConflictAndCustomerWidePool() throws {
        // 1a: Card-linked transfer pool + customer-wide unlinked lounge pool; SMS names card 1111 + campaignName "贵宾厅"
        for reversed in [false, true] {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.saveHolding(makeCard(id: "h-1111", name: "经典白", last4: "1111"))
            let pools = [
                makePool(id: "pool-transfer", title: "机场接送机", linkedHoldingIds: ["h-1111"]),
                makePool(id: "pool-lounge", title: "招行机场贵宾厅", linkedHoldingIds: []),
            ]
            _ = try wallet.grantEntitlements(reversed ? pools.reversed() : pools)

            let src = try sources.captureSource(makeSource(id: "s-1a", text: "【招商银行】您尾号1111信用卡已核销1次贵宾厅服务"))
            let fact = FactReadItem(
                src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
                campaignName: "贵宾厅", summary: "核销贵宾厅1次", amount: 1, unit: .count, cardLast4: "1111"
            )
            let outcome = try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id)
            guard case .applied(let applied) = outcome else {
                Issue.record("Expected customer-wide lounge pool to match uniquely, got \(outcome)")
                return
            }
            #expect(applied.entitlement.id == "pool-lounge")
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-transfer")).logs)?.minorUnits == 600)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-lounge")).logs)?.minorUnits == 500)
        }

        // 1b: Direct conflict (cardLast4=1111 -> transfer vs campaignName="贵宾厅" -> lounge(2222))
        //     Must queue pending with BOTH pools, leave both balances untouched, and allow explicit confirmation onto either pool.
        for targetId in ["pool-lounge", "pool-transfer"] {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.saveHolding(makeCard(id: "h-1111", name: "经典白", last4: "1111"))
            _ = try wallet.saveHolding(makeCard(id: "h-2222", name: "钻石卡", last4: "2222"))
            _ = try wallet.grantEntitlements([
                makePool(id: "pool-transfer", title: "机场接送机", linkedHoldingIds: ["h-1111"]),
                makePool(id: "pool-lounge", title: "招行机场贵宾厅", linkedHoldingIds: ["h-2222"]),
            ])

            let src = try sources.captureSource(makeSource(id: "s-1b", text: "【招商银行】您尾号1111信用卡已核销1次贵宾厅服务"))
            let fact = FactReadItem(
                src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
                campaignName: "贵宾厅", summary: "核销贵宾厅1次", amount: 1, unit: .count, cardLast4: "1111"
            )
            let outcome = try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id)
            guard case .queuedPending(let pending) = outcome else {
                Issue.record("Expected card/service conflict to queue pending, got \(outcome)")
                return
            }
            #expect(pending.candidateEntitlementIds == ["pool-lounge", "pool-transfer"])
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-transfer")).logs)?.minorUnits == 600)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-lounge")).logs)?.minorUnits == 600)

            let confirmed = try sources.receipts.confirmEntitlementReceipt(
                sourceId: src.id,
                pendingFactId: pending.id,
                targetEntitlementId: targetId
            )
            #expect(confirmed.entitlement.id == targetId)
            #expect(confirmed.remainingBalance?.minorUnits == 500)
        }

        // 1c: Generic cardLast4=1111 SMS with card-linked pool + customer-wide unlinked pool -> must queue pending
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.saveHolding(makeCard(id: "h-1111", name: "经典白", last4: "1111"))
            _ = try wallet.grantEntitlements([
                makePool(id: "pool-transfer", title: "机场接送机", linkedHoldingIds: ["h-1111"]),
                makePool(id: "pool-customer", title: "全行通用贵宾厅", linkedHoldingIds: []),
            ])
            let src = try sources.captureSource(makeSource(id: "s-1c", text: "【招商银行】您尾号1111信用卡已核销1次权益"))
            let fact = FactReadItem(
                src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
                campaignName: nil, summary: "核销1次权益", amount: 1, unit: .count, cardLast4: "1111"
            )
            let outcome = try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id)
            guard case .queuedPending(let pending) = outcome else {
                Issue.record("Expected generic cardLast4 + customer-wide pool to queue pending, got \(outcome)")
                return
            }
            #expect(pending.candidateEntitlementIds == ["pool-customer", "pool-transfer"])
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-transfer")).logs)?.minorUnits == 600)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-customer")).logs)?.minorUnits == 600)
        }

        // 1d: Unrecognized cardLast4=9999 must not debit a pool bound exclusively to h-1111
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.saveHolding(makeCard(id: "h-1111", name: "经典白", last4: "1111"))
            _ = try wallet.grantEntitlements([
                makePool(id: "pool-1111-only", title: "经典白贵宾厅", linkedHoldingIds: ["h-1111"]),
            ])
            let src = try sources.captureSource(makeSource(id: "s-1d", text: "【招商银行】您尾号9999信用卡已核销贵宾厅1次"))
            let fact = FactReadItem(
                src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
                campaignName: "贵宾厅", summary: "核销贵宾厅1次", amount: 1, unit: .count, cardLast4: "9999"
            )
            let outcome = try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id)
            #expect(outcome == .rejected(reason: "no_matching_allowance_pool"))
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-1111-only")).logs)?.minorUnits == 600)
        }
    }

    // MARK: - Item 2: Source-Level Dismissal Persistence Across Retries, Pool Expiry & DB Reopen

    @Test("Item 2: Dismissed pending receipt persists across replays, pool expiry, and DB reopen without resurrecting or auto-debiting")
    func testDismissalPersistsAcrossReplayExpiryAndReopen() throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-dismiss-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let dbURL = tmpRoot.appendingPathComponent("mac.sqlite")
        let db = try DatabaseContainer(databaseURL: dbURL)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)

        _ = try wallet.grantEntitlements([
            makePool(id: "pool-a", title: "机场贵宾厅", grantMinorUnits: 600),
            makePool(id: "pool-b", title: "机场接送机", grantMinorUnits: 400),
        ])
        let src = try sources.captureSource(makeSource(id: "s-2", text: "【招商银行】您已核销1次权益，剩余5次"))
        let usageFact = FactReadItem(
            src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
            campaignName: nil, summary: "核销1次权益", amount: 1, unit: .count
        )
        let checkpointFact = FactReadItem(
            src: "B1", category: .balanceCheckpoint, polarity: .confirmed, issuer: "招商银行",
            campaignName: nil, summary: "剩余5次", amount: 5, unit: .count
        )

        guard case .queuedPending(let pendingUsage) = try sources.receipts.ingestEntitlementReceipt(usageFact, sourceId: src.id),
              case .queuedPending(let pendingCheckpoint) = try sources.receipts.ingestEntitlementReceipt(checkpointFact, sourceId: src.id) else {
            Issue.record("Expected both ambiguous facts to queue pending")
            return
        }

        // Dismiss ONLY usageFact
        _ = try sources.receipts.dismissEntitlementReceipt(sourceId: src.id, pendingFactId: pendingUsage.id)
        let remainingPending = try sources.receipts.fetchPendingEntitlementReceipts()
        #expect(remainingPending.map(\.pendingFactId) == [pendingCheckpoint.id])

        // 2a: Re-ingest while both pools remain active -> must NOT resurrect usageFact
        let replayBoth = try sources.receipts.ingestEntitlementReceipt(usageFact, sourceId: src.id)
        #expect(replayBoth == .rejected(reason: "receipt_dismissed"))
        #expect(try sources.receipts.fetchPendingEntitlementReceipts().map(\.pendingFactId) == [pendingCheckpoint.id])

        // 2b: Expire pool-b, reopen DB from disk, then re-ingest -> must NOT auto-debit pool-a
        try db.writer.write { rawDB in
            var b = try #require(try EntitlementRecord.fetchOne(rawDB, key: "pool-b"))
            b.state = .expired
            try b.update(rawDB)
        }

        let reopened = try DatabaseContainer(databaseURL: dbURL)
        let reopenedWallet = WalletRepository(container: reopened)
        let reopenedReceipts = SourceRepository(container: reopened).receipts

        let replayAfterExpire = try reopenedReceipts.ingestEntitlementReceipt(usageFact, sourceId: src.id)
        #expect(replayAfterExpire == .rejected(reason: "receipt_dismissed"))
        #expect(BalanceCalculator.remainingBalance(from: try #require(try reopenedWallet.fetchEntitlement(id: "pool-a")).logs)?.minorUnits == 600)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try reopenedWallet.fetchEntitlement(id: "pool-b")).logs)?.minorUnits == 400)

        // Explicit user reprocess clears the dismissal and re-evaluates against current pools
        let reprocessed = try reopenedReceipts.ingestEntitlementReceipt(usageFact, sourceId: src.id, reprocessDismissed: true)
        guard case .applied(let applied) = reprocessed else {
            Issue.record("Expected explicit reprocessDismissed to apply onto sole remaining pool-a, got \(reprocessed)")
            return
        }
        #expect(applied.entitlement.id == "pool-a")
        #expect(applied.remainingBalance?.minorUnits == 500)
    }

    // MARK: - Item 3: Chronological Timestamp Sorting in BalanceCalculator

    @Test("Item 3: BalanceCalculator orders mixed ISO-8601 precision and timezone offsets by real UTC instant")
    func testBalanceCalculatorMixedTimestampFormats() throws {
        // 3a-i: 10:00:00Z checkpoint followed 500ms later by 10:00:00.500Z independent usage -> 4次
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([makePool(id: "pool-ts1", title: "机场贵宾厅", grantMinorUnits: 600)])

            let s1 = try sources.captureSource(makeSource(id: "s-3a1", text: "【招商银行】贵宾厅剩余5次", receivedAt: "2026-12-10T10:00:00Z"))
            let s2 = try sources.captureSource(makeSource(id: "s-3a2", text: "【招商银行】已核销贵宾厅1次", receivedAt: "2026-12-10T10:00:00.500Z"))
            _ = try sources.receipts.ingestEntitlementReceipt(
                FactReadItem(src: "B1", category: .balanceCheckpoint, polarity: .confirmed, issuer: "招商银行", summary: "剩余5次", amount: 5, unit: .count),
                sourceId: s1.id
            )
            let r2 = try sources.receipts.ingestEntitlementReceipt(
                FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "核销1次", amount: 1, unit: .count),
                sourceId: s2.id
            )
            guard case .applied(let applied) = r2 else {
                Issue.record("Expected applied usage, got \(r2)")
                return
            }
            #expect(applied.remainingBalance?.minorUnits == 400)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-ts1")).logs)?.minorUnits == 400)
        }

        // 3a-ii: 18:00:00+08:00 (=10:00Z) checkpoint followed by 11:00:00Z independent usage -> 4次
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let sources = SourceRepository(container: db)
            _ = try wallet.grantEntitlements([makePool(id: "pool-ts2", title: "机场贵宾厅", grantMinorUnits: 600)])

            let s1 = try sources.captureSource(makeSource(id: "s-3b1", text: "【招商银行】贵宾厅剩余5次", receivedAt: "2026-12-10T18:00:00+08:00"))
            let s2 = try sources.captureSource(makeSource(id: "s-3b2", text: "【招商银行】已核销贵宾厅1次", receivedAt: "2026-12-10T11:00:00Z"))
            _ = try sources.receipts.ingestEntitlementReceipt(
                FactReadItem(src: "B1", category: .balanceCheckpoint, polarity: .confirmed, issuer: "招商银行", summary: "剩余5次", amount: 5, unit: .count),
                sourceId: s1.id
            )
            let r2 = try sources.receipts.ingestEntitlementReceipt(
                FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "核销1次", amount: 1, unit: .count),
                sourceId: s2.id
            )
            guard case .applied(let applied) = r2 else {
                Issue.record("Expected applied usage, got \(r2)")
                return
            }
            #expect(applied.remainingBalance?.minorUnits == 400)
            #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-ts2")).logs)?.minorUnits == 400)
        }

        // Format invariance on ProgressSnapshot headline tie-breaking (same cutoffDate, mixed createdAt formats)
        let earlier = ProgressSnapshot(
            id: "snap-earlier",
            label: "已消费 ¥1,000",
            value: ScaledQuantity(minorUnits: 100_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 10),
            origin: .official,
            createdAt: "2026-12-10T18:00:00+08:00"
        )
        let later = ProgressSnapshot(
            id: "snap-later",
            label: "已消费 ¥2,000",
            value: ScaledQuantity(minorUnits: 200_000, unit: .cny),
            cutoffDate: CivilDate(year: 2026, month: 12, day: 10),
            origin: .official,
            createdAt: "2026-12-10T10:00:00.500Z"
        )
        #expect(BalanceCalculator.headlineProgressSnapshot(from: [earlier, later])?.id == "snap-later")
    }

    // MARK: - Item 4: Reservation / Redemption-Code / Future / Negated Usage Guard

    @Test("Item 4: Reservations with redemption codes, future instructions, or negations are rejected while true completed usage passes")
    func testReservationGuardRequiresCompletedUsageEvidence() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)
        _ = try wallet.grantEntitlements([makePool(id: "pool-res", title: "机场接送机", grantMinorUnits: 600)])

        let blockedTexts: [(String, String)] = [
            ("s-plain", "【招商银行】您的机场接送机预约已确认，请准时出行。"),
            ("s-code", "【招商银行】您的机场接送机预约已确认，请凭核销码883210到店核销，未核销可免费取消。"),
            ("s-future-deduct", "【招商银行】预约成功！核销成功后将扣减1次权益，暂未扣减前可免费取消。"),
            ("s-policy", "【招商银行】您的机场接送机预约已确认，请凭核销码883210到店核销，已核销不可取消。"),
            ("s-cond", "【招商银行】您的接送机预约已确认，如已核销则无法退回。"),
            ("s-code-only", "【招商银行】您的接送机核销码为883210，请到店核销，未核销可免费取消。"),
            ("s-rating", "【招商银行】感谢您使用接送机服务，邀请评价本次体验。"),
        ]

        for (id, text) in blockedTexts {
            let src = try sources.captureSource(makeSource(id: id, text: text))
            let fact = FactReadItem(
                src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行",
                summary: "预约接送机1次", amount: 1, unit: .count
            )
            let outcome = try sources.receipts.ingestEntitlementReceipt(fact, sourceId: src.id)
            #expect(outcome == .rejected(reason: "service_reservation_not_usage"), "Expected rejection for \(id)")
        }
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: "pool-res")).logs)?.minorUnits == 600)

        // Positive control 1: Reservation SMS that explicitly confirms deduction already occurred
        let sDeducted = try sources.captureSource(
            makeSource(id: "s-ok-1", text: "【招商银行】您预约的机场接送机已核销1次，剩余5次。", receivedAt: "2026-12-10T12:00:00.000Z")
        )
        let rOk1 = try sources.receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "预约接送机已核销1次", amount: 1, unit: .count),
            sourceId: sDeducted.id
        )
        if case .applied(let m1) = rOk1 {
            #expect(m1.remainingBalance?.minorUnits == 500)
        } else {
            Issue.record("Expected completed usage on reserved service to apply, got \(rOk1)")
        }

        // Positive control 2: Booking SMS explicitly confirming deduction already taken + card name with "无"
        let sDeductedAtBooking = try sources.captureSource(
            makeSource(id: "s-ok-2", text: "【招商银行】您的无界卡接送机预约已确认，已为您扣减1次权益。", receivedAt: "2026-12-10T13:00:00.000Z")
        )
        let rOk2 = try sources.receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "扣减接送机1次", amount: 1, unit: .count),
            sourceId: sDeductedAtBooking.id
        )
        if case .applied(let m2) = rOk2 {
            #expect(m2.remainingBalance?.minorUnits == 400)
        } else {
            Issue.record("Expected explicit deduction at booking to apply, got \(rOk2)")
        }
    }
}
