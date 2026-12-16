import Foundation
import Testing
@testable import DealRadarCore

@Suite("Allowance Pool Eligibility & Airline Stale Balance Validity Guards (#9, #23)")
struct AllowanceEligibilityAndAirlineBalanceTests {
    private let shanghaiTZ = TimeZone(identifier: "Asia/Shanghai")!

    private func makeSMS(id: String, receivedAt: String, text: String) -> SourceRecord {
        SourceRecord(
            id: id,
            kind: .messages,
            streamKey: "sms:wallet-audit",
            upstreamId: id,
            senderId: "95555",
            receivedAt: receivedAt,
            sourceTimezone: "Asia/Shanghai",
            rawText: text,
            blocks: [SourceBlock(id: "B1", author: "95555", text: text)]
        )
    }

    private func makePool(
        id: String,
        issuer: String = "招商银行",
        title: String,
        visits: Int64 = 6,
        linkedHoldingIds: [String] = [],
        allowanceEligibility: AllowancePoolEligibility? = nil,
        createdAt: String = "2026-06-01T08:00:00.000Z"
    ) -> EntitlementRecord {
        EntitlementRecord(
            id: id,
            family: .allowancePool,
            issuer: issuer,
            title: title,
            valueDisplay: "\(visits)次",
            linkedHoldingIds: linkedHoldingIds,
            allowanceEligibility: allowanceEligibility,
            logs: [
                EntitlementLogEntry(
                    id: "grant-\(id)",
                    kind: .grant,
                    deltaMinorUnits: visits * 100,
                    unit: .count,
                    effectiveAt: createdAt,
                    origin: .manualMac,
                    createdAt: createdAt
                )
            ],
            state: .available,
            createdAt: createdAt
        )
    }

    // MARK: - #9: Allowance Pool Unbind / Delete vs Client-Wide Unrestricted Pools

    @Test("#9: Unbinding the last linked card produces a formerly limited pool that never matches unlinked, unrelated, or swapped cards")
    func testUnbindingLastCardDoesNotWidenPoolEligibility() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)
        let receipts = sources.receipts

        let t0 = "2026-06-01T08:00:00.000Z"
        let card1111 = try wallet.saveHolding(
            HoldingRecord(id: "card-1111", kind: .card, institution: "招商银行", name: "招行经典白", last4: "1111"),
            now: t0
        )
        let card2222 = try wallet.saveHolding(
            HoldingRecord(id: "card-2222", kind: .card, institution: "招商银行", name: "招行自由人生白", last4: "2222"),
            now: t0
        )

        let poolA = makePool(id: "pool-a-classic", title: "经典白贵宾厅", visits: 6, linkedHoldingIds: [card1111.id], createdAt: t0)
        #expect(poolA.allowancePoolEligibility == .limitedToLinkedHoldings)
        #expect(!poolA.isUnrestrictedAllowancePool)
        #expect(!poolA.isFormerlyLimitedAllowancePool)
        _ = try wallet.grantEntitlements([poolA], now: t0)

        // Positive control before unbind: unrelated 2222 rejected, bound 1111 debits Pool A (6 -> 5).
        let srcBefore2222 = try sources.captureSource(
            makeSMS(id: "sms-before-2222", receivedAt: "2026-06-01T09:00:00.000Z", text: "【招商银行】您尾号2222信用卡已核销1次贵宾权益。")
        )
        let outBefore2222 = try receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "已核销1次贵宾权益", amount: 1, unit: .count, cardLast4: "2222"),
            sourceId: srcBefore2222.id,
            now: "2026-06-01T09:00:00.000Z"
        )
        #expect(outBefore2222 == .rejected(reason: "no_matching_allowance_pool"))

        let srcBefore1111 = try sources.captureSource(
            makeSMS(id: "sms-before-1111", receivedAt: "2026-06-01T09:05:00.000Z", text: "【招商银行】您尾号1111信用卡已核销1次贵宾权益。")
        )
        let outBefore1111 = try receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "已核销1次贵宾权益", amount: 1, unit: .count, cardLast4: "1111"),
            sourceId: srcBefore1111.id,
            now: "2026-06-01T09:05:00.000Z"
        )
        guard case .applied(let beforeApplied) = outBefore1111 else {
            Issue.record("Expected bound card 1111 to debit pool-a-classic, got \(outBefore1111)")
            return
        }
        #expect(beforeApplied.entitlement.id == poolA.id)
        #expect(beforeApplied.remainingBalance?.minorUnits == 500)

        // Unbind last card -> formerly limited pool.
        let unlinked = try wallet.setHoldingLink(
            entitlementId: poolA.id,
            holdingId: card1111.id,
            linked: false,
            now: "2026-06-01T10:00:00.000Z"
        )
        #expect(unlinked.linkedHoldingIds.isEmpty)
        #expect(unlinked.allowancePoolEligibility == .limitedToLinkedHoldings)
        #expect(unlinked.isFormerlyLimitedAllowancePool)
        #expect(!unlinked.isUnrestrictedAllowancePool)

        // Previously bound card 1111 must NOT auto-debit Pool A after unbind.
        let srcAfter1111 = try sources.captureSource(
            makeSMS(id: "sms-after-1111", receivedAt: "2026-06-01T10:05:00.000Z", text: "【招商银行】您尾号1111信用卡已核销1次贵宾权益。")
        )
        let outAfter1111 = try receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "已核销1次贵宾权益", amount: 1, unit: .count, cardLast4: "1111"),
            sourceId: srcAfter1111.id,
            now: "2026-06-01T10:05:00.000Z"
        )
        #expect(outAfter1111 == .rejected(reason: "no_matching_allowance_pool"))

        // Unrelated card 2222 must NOT auto-debit Pool A after unbind.
        let srcAfter2222 = try sources.captureSource(
            makeSMS(id: "sms-after-2222", receivedAt: "2026-06-01T10:10:00.000Z", text: "【招商银行】您尾号2222信用卡已核销1次贵宾权益。")
        )
        let outAfter2222 = try receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "已核销1次贵宾权益", amount: 1, unit: .count, cardLast4: "2222"),
            sourceId: srcAfter2222.id,
            now: "2026-06-01T10:10:00.000Z"
        )
        #expect(outAfter2222 == .rejected(reason: "no_matching_allowance_pool"))

        // Generic bank-only SMS without cardLast4 must NOT auto-debit formerly limited Pool A.
        let srcGeneric = try sources.captureSource(
            makeSMS(id: "sms-after-generic", receivedAt: "2026-06-01T10:11:00.000Z", text: "【招商银行】您已成功核销1次贵宾权益。")
        )
        let outGeneric = try receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "已核销1次贵宾权益", amount: 1, unit: .count),
            sourceId: srcGeneric.id,
            now: "2026-06-01T10:11:00.000Z"
        )
        #expect(outGeneric == .rejected(reason: "no_matching_allowance_pool"))
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: poolA.id)).logs)?.minorUnits == 500)

        // Card swap: card 1111 is now linked to Pool B -> Pool A must not pollute pending candidates.
        let poolB = makePool(id: "pool-b-new", title: "新白金贵宾厅", visits: 6, linkedHoldingIds: [card1111.id], createdAt: "2026-06-01T10:12:00.000Z")
        _ = try wallet.grantEntitlements([poolB], now: "2026-06-01T10:12:00.000Z")

        let srcSwap = try sources.captureSource(
            makeSMS(id: "sms-swap-1111", receivedAt: "2026-06-01T10:15:00.000Z", text: "【招商银行】您尾号1111信用卡已核销1次贵宾权益。")
        )
        let outSwap = try receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "已核销1次贵宾权益", amount: 1, unit: .count, cardLast4: "1111"),
            sourceId: srcSwap.id,
            now: "2026-06-01T10:15:00.000Z"
        )
        guard case .applied(let swapApplied) = outSwap else {
            Issue.record("Expected swapped card 1111 to cleanly debit pool-b-new without pool-a-classic pollution, got \(outSwap)")
            return
        }
        #expect(swapApplied.entitlement.id == poolB.id)
        #expect(swapApplied.remainingBalance?.minorUnits == 500)
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: poolA.id)).logs)?.minorUnits == 500)

        // Manual balance use still works on formerly limited Pool A (owned balance preserved).
        let manualUsed = try wallet.recordEntitlementUse(
            entitlementId: poolA.id,
            entry: EntitlementLogEntry(id: "manual-a", kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: "2026-06-01T10:20:00.000Z", origin: .manualMac, createdAt: "2026-06-01T10:20:00.000Z"),
            now: "2026-06-01T10:20:00.000Z"
        )
        #expect(BalanceCalculator.remainingBalance(from: manualUsed.logs)?.minorUnits == 400)

        // Re-linking Pool A to card 2222 restores attribution specifically for card 2222.
        let relinked = try wallet.setHoldingLink(
            entitlementId: poolA.id,
            holdingId: card2222.id,
            linked: true,
            now: "2026-06-01T10:25:00.000Z"
        )
        #expect(relinked.linkedHoldingIds == [card2222.id])
        #expect(!relinked.isFormerlyLimitedAllowancePool)
        #expect(relinked.allowancePoolEligibility == .limitedToLinkedHoldings)

        let srcRelinked2222 = try sources.captureSource(
            makeSMS(id: "sms-relink-2222", receivedAt: "2026-06-01T10:30:00.000Z", text: "【招商银行】您尾号2222信用卡已核销1次贵宾权益。")
        )
        let outRelinked2222 = try receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "已核销1次贵宾权益", amount: 1, unit: .count, cardLast4: "2222"),
            sourceId: srcRelinked2222.id,
            now: "2026-06-01T10:30:00.000Z"
        )
        guard case .applied(let relinkedApplied) = outRelinked2222 else {
            Issue.record("Expected re-linked card 2222 to debit pool-a-classic, got \(outRelinked2222)")
            return
        }
        #expect(relinkedApplied.entitlement.id == poolA.id)
        #expect(relinkedApplied.remainingBalance?.minorUnits == 300)
    }

    @Test("#9: Deleting the sole linked holding keeps the pool formerly limited and blocks unregistered or unrelated cards")
    func testDeleteHoldingLeavesPoolFormerlyLimited() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let sources = SourceRepository(container: db)
        let t0 = "2026-06-01T08:00:00.000Z"

        let card2222 = try wallet.saveHolding(
            HoldingRecord(id: "card-2222", kind: .card, institution: "招商银行", name: "招行自由人生白", last4: "2222"),
            now: t0
        )
        let poolDel = makePool(id: "pool-del-2222", title: "自由白专属接送机", visits: 4, linkedHoldingIds: [card2222.id], createdAt: t0)
        _ = try wallet.grantEntitlements([poolDel], now: t0)

        try wallet.deleteHolding(id: card2222.id, now: "2026-06-01T09:00:00.000Z")
        let afterDel = try #require(try wallet.fetchEntitlement(id: poolDel.id))
        #expect(afterDel.linkedHoldingIds.isEmpty)
        #expect(afterDel.isFormerlyLimitedAllowancePool)
        #expect(BalanceCalculator.remainingBalance(from: afterDel.logs)?.minorUnits == 400)

        let src9999 = try sources.captureSource(
            makeSMS(id: "sms-del-9999", receivedAt: "2026-06-01T09:05:00.000Z", text: "【招商银行】您尾号9999信用卡已核销1次出行权益。")
        )
        let out9999 = try sources.receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", summary: "已核销1次出行权益", amount: 1, unit: .count, cardLast4: "9999"),
            sourceId: src9999.id,
            now: "2026-06-01T09:05:00.000Z"
        )
        #expect(out9999 == .rejected(reason: "no_matching_allowance_pool"))
        #expect(BalanceCalculator.remainingBalance(from: try #require(try wallet.fetchEntitlement(id: poolDel.id)).logs)?.minorUnits == 400)
    }

    @Test("#9: Client-wide unrestricted pools stay eligible and explicit scope switch works")
    func testClientWideUnrestrictedPoolAndExplicitScopeSwitch() throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let macWallet = WalletRepository(container: macDB)
        let macSources = SourceRepository(container: macDB)

        let t0 = "2026-06-01T08:00:00.000Z"
        let t1 = "2026-06-01T09:00:00.000Z"
        let t3 = "2026-06-01T11:00:00.000Z"

        let card1111 = try macWallet.saveHolding(
            HoldingRecord(id: "card-1111", kind: .card, institution: "招商银行", name: "经典白", last4: "1111"),
            now: t0
        )

        // 1. Never-limited client-wide pool remains unrestricted and matches any card (even unregistered 9999).
        let clientWide = makePool(id: "pool-client-wide", title: "全行通用贵宾厅", visits: 4, linkedHoldingIds: [], createdAt: t0)
        #expect(clientWide.isUnrestrictedAllowancePool)
        #expect(!clientWide.isFormerlyLimitedAllowancePool)
        _ = try macWallet.grantEntitlements([clientWide], now: t0)

        let srcWide = try macSources.captureSource(
            makeSMS(id: "sms-wide-9999", receivedAt: t1, text: "【招商银行】您尾号9999信用卡已核销1次全行通用贵宾厅。")
        )
        let outWide = try macSources.receipts.ingestEntitlementReceipt(
            FactReadItem(src: "B1", category: .usage, polarity: .confirmed, issuer: "招商银行", campaignName: "全行通用贵宾厅", summary: "已核销1次", amount: 1, unit: .count, cardLast4: "9999"),
            sourceId: srcWide.id,
            now: t1
        )
        guard case .applied(let wideApplied) = outWide else {
            Issue.record("Expected client-wide pool to remain eligible, got \(outWide)")
            return
        }
        #expect(wideApplied.entitlement.id == clientWide.id)
        #expect(wideApplied.remainingBalance?.minorUnits == 300)

        // 2. Unlinked card-limited pool becomes formerly limited, then explicit switch restores client-wide unrestricted scope.
        let limited = makePool(id: "pool-limited", title: "经典白专享", visits: 3, linkedHoldingIds: [card1111.id], createdAt: t0)
        _ = try macWallet.grantEntitlements([limited], now: t0)

        let unlinked = try macWallet.setHoldingLink(entitlementId: limited.id, holdingId: card1111.id, linked: false, now: t1)
        #expect(unlinked.linkedHoldingIds.isEmpty)
        #expect(unlinked.isFormerlyLimitedAllowancePool)
        #expect(!unlinked.isUnrestrictedAllowancePool)

        let reopened = try macWallet.setAllowancePoolEligibility(entitlementId: limited.id, eligibility: .unrestricted, now: t3)
        #expect(reopened.isUnrestrictedAllowancePool)
        #expect(!reopened.isFormerlyLimitedAllowancePool)
        try macWallet.deleteHolding(id: card1111.id, now: t3)
        let afterDelete = try #require(try macWallet.fetchEntitlement(id: limited.id))
        #expect(afterDelete.allowancePoolEligibility == .unrestricted)
        #expect(afterDelete.isUnrestrictedAllowancePool)

        // 3. Restricted row with link tombstone in userFieldTimestamps and empty metadataJSON is treated as formerly limited.
        var restricted = EntitlementRecord(
            id: "pool-restricted-unlinked",
            family: .allowancePool,
            issuer: "招商银行",
            title: "旧版解绑池",
            valueDisplay: "2次",
            linkedHoldingIds: [],
            userFieldTs: ["link:card-old": t1]
        )
        restricted.metadataJSON = "{}"
        #expect(restricted.isFormerlyLimitedAllowancePool)
        #expect(!restricted.isUnrestrictedAllowancePool)
    }

    // MARK: - #23: Airline Zero / Lower Balance vs Stale Redeemable Expiry Batches

    @Test("#23: Partial official refresh with zero or lower balance suppresses disproved redeemable batches across Calendar, Pending Actions, and Reminders while preserving qualifying events")
    func testAirlineZeroAndReducedBalanceSuppressesStaleRedeemableBatchesOnly() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let profile = UserProfileRecord(daytimeReminderHour: 9)
        let nowDate = try #require(ISO8601Timestamp.date(from: "2026-06-05T02:00:00.000Z")) // 2026-06-05 10:00 CST
        let expDate = CivilDate(year: 2026, month: 6, day: 10)
        let cutoffDate = CivilDate(year: 2026, month: 6, day: 15)

        let baseMeta = AirlineMetadata(
            programName: "凤凰知音",
            eliteTier: "银卡",
            qualifyingMiles: ScaledQuantity(decimal: 8600, unit: .miles),
            qualifyingSegments: ScaledQuantity(decimal: 9.5, unit: .count),
            qualifyingEvaluationCutoff: cutoffDate,
            accountTimeZone: "Asia/Shanghai"
        )
        let initialAir = EntitlementRecord(
            id: "air-ca-audit",
            family: .pointsMilesAccount,
            issuer: "中国国航",
            title: "凤凰知音",
            valueDisplay: "10000里程",
            buckets: [
                EntitlementBucket(
                    label: "定级里程滚动",
                    quantity: ScaledQuantity(decimal: 800, unit: .miles),
                    expiresAt: expDate,
                    kind: .qualifyingMilesRolloff
                ),
                EntitlementBucket(
                    label: "定级航段滚动",
                    quantity: ScaledQuantity(decimal: 1.5, unit: .count),
                    expiresAt: expDate,
                    kind: .qualifyingSegmentsRolloff
                ),
            ],
            airlineMetadata: baseMeta,
            state: .available,
            createdAt: "2026-06-01T08:00:00.000Z"
        )
        _ = try wallet.grantEntitlements([initialAir], now: "2026-06-01T08:00:00.000Z")

        // 1. Verified full refresh: 10,000 balance + 10,000 expiring redeemable batch + qualifying events.
        let verifiedAir = try wallet.recordAirlineRefresh(
            basedOn: try #require(try wallet.fetchEntitlement(id: initialAir.id)),
            verifiedMetadata: baseMeta,
            redeemableBatches: [
                EntitlementBucket(
                    label: "2026年6月到期批次",
                    quantity: ScaledQuantity(minorUnits: 1_000_000, unit: .miles),
                    expiresAt: expDate,
                    kind: .redeemableExpiry,
                    batchID: "b-2026-06"
                )
            ],
            availableMiles: ScaledQuantity(minorUnits: 1_000_000, unit: .miles),
            now: "2026-06-01T10:00:00.000Z"
        )
        let verifiedEvents = CalendarPlanner.planAirlineValidityEvents(entitlements: [verifiedAir], localTimeZone: shanghaiTZ)
        #expect(verifiedEvents.count == 3) // 1 redeemable (6/10) + 1 merged qualifying roll-off (6/10) + 1 cutoff (6/15)
        #expect(verifiedEvents.contains { $0.kind == .redeemableExpiry && $0.redeemableMiles?.minorUnits == 1_000_000 })

        // 2. Stale session (reauth) still suppresses ALL events (both redeemable and qualifying).
        let staleAir = try wallet.recordAirlineRefresh(
            basedOn: verifiedAir,
            verifiedMetadata: nil,
            now: "2026-06-02T10:00:00.000Z"
        )
        #expect(staleAir.airlineMetadata.sessionNeedsReauth)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [staleAir], localTimeZone: shanghaiTZ).isEmpty)

        // 3. Partial official refresh recovers session with balance = 0 and redeemableBatches = nil.
        let zeroAir = try wallet.recordAirlineRefresh(
            basedOn: staleAir,
            verifiedMetadata: baseMeta,
            redeemableBatches: nil,
            availableMiles: ScaledQuantity(minorUnits: 0, unit: .miles),
            now: "2026-06-04T10:00:00.000Z"
        )
        #expect(BalanceCalculator.remainingBalance(from: zeroAir.logs)?.minorUnits == 0)
        #expect(!zeroAir.airlineMetadata.sessionNeedsReauth)
        #expect(zeroAir.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(zeroAir.hasDisprovedRedeemableExpiryBatches)
        #expect(zeroAir.airlineMetadata.qualifyingMiles?.minorUnits == 860_000)
        #expect(zeroAir.airlineMetadata.qualifyingSegments?.minorUnits == 950)

        let zeroEvents = CalendarPlanner.planAirlineValidityEvents(entitlements: [zeroAir], localTimeZone: shanghaiTZ)
        #expect(zeroEvents.filter { $0.kind == .redeemableExpiry }.isEmpty)
        #expect(zeroEvents.count == 2) // Qualifying events on 6/10 and 6/15 remain intact!
        let qualOnExp = try #require(zeroEvents.first { $0.localDate == expDate && $0.kind == .qualification })
        #expect(qualOnExp.qualifyingMilesRolloff?.minorUnits == 80_000)
        #expect(qualOnExp.qualifyingSegmentsRolloff?.minorUnits == 150)

        // Verify Calendar, Pending Actions, and Reminders contain ZERO redeemable expiry items.
        let zeroPending = PendingActionPlanner.plan(
            offers: [], participations: [], entitlements: [zeroAir],
            profile: profile, now: nowDate, localTimeZone: shanghaiTZ
        )
        #expect(zeroPending.items.allSatisfy { item in
            if case .airlineValidity(let id) = item.identity { return id.kind == .qualification }
            return true
        })
        let zeroReminders = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [zeroAir],
            profile: profile, now: nowDate, localTimeZone: shanghaiTZ
        )
        #expect(zeroReminders.allSatisfy { !$0.stableID.contains("redeemable_expiry") })
        let zeroCal = CalendarPlanner.planCalendarEvents(
            offers: [], participations: [], entitlements: [zeroAir],
            profile: profile, year: 2026, month: 6, localTimeZone: shanghaiTZ
        )
        #expect(zeroCal.allSatisfy { !$0.title.contains("可兑换") && !$0.subtitle.contains("可兑换") })

        // 4. Partial official refresh reports balance = 3,000 (< stale 10,000 batch), redeemableBatches = nil.
        let partialAir = try wallet.recordAirlineRefresh(
            basedOn: zeroAir,
            verifiedMetadata: baseMeta,
            redeemableBatches: nil,
            availableMiles: ScaledQuantity(minorUnits: 300_000, unit: .miles),
            now: "2026-06-04T11:00:00.000Z"
        )
        #expect(BalanceCalculator.remainingBalance(from: partialAir.logs)?.minorUnits == 300_000)
        #expect(partialAir.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(partialAir.hasDisprovedRedeemableExpiryBatches)
        let partialEvents = CalendarPlanner.planAirlineValidityEvents(entitlements: [partialAir], localTimeZone: shanghaiTZ)
        #expect(partialEvents.filter { $0.kind == .redeemableExpiry }.isEmpty)
        #expect(partialEvents.count == 2)

        // 5. Subsequent full verified refresh supplies fresh 3,000-mile batch -> redeemable expiry resumes cleanly.
        let reverified = try wallet.recordAirlineRefresh(
            basedOn: partialAir,
            verifiedMetadata: baseMeta,
            redeemableBatches: [
                EntitlementBucket(
                    label: "2026年6月更新批次",
                    quantity: ScaledQuantity(minorUnits: 300_000, unit: .miles),
                    expiresAt: expDate,
                    kind: .redeemableExpiry,
                    batchID: "b-2026-06"
                )
            ],
            availableMiles: ScaledQuantity(minorUnits: 300_000, unit: .miles),
            now: "2026-06-04T12:00:00.000Z"
        )
        #expect(!reverified.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(!reverified.hasDisprovedRedeemableExpiryBatches)
        let reverifiedEvents = CalendarPlanner.planAirlineValidityEvents(entitlements: [reverified], localTimeZone: shanghaiTZ)
        let freshRedeem = try #require(reverifiedEvents.first { $0.kind == .redeemableExpiry })
        #expect(freshRedeem.redeemableMiles?.minorUnits == 300_000)
        #expect(reverifiedEvents.filter { $0.kind == .qualification }.count == 2)
    }

    @Test("#23: Lowered partial balance, multi-batch sum overflow, contradictory refresh, and unflagged snapshots never project disproved batches")
    func testAirlineLoweredBalanceMultiBatchAndDefenseInDepth() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let exp1 = CivilDate(year: 2026, month: 6, day: 10)
        let exp2 = CivilDate(year: 2026, month: 7, day: 10)
        let meta = AirlineMetadata(programName: "明珠俱乐部", accountTimeZone: "Asia/Shanghai")

        let account = EntitlementRecord(
            id: "air-cz-lower",
            family: .pointsMilesAccount,
            issuer: "中国南方航空",
            title: "明珠里程",
            valueDisplay: "10000里程",
            airlineMetadata: meta,
            createdAt: "2026-06-01T08:00:00.000Z"
        )
        _ = try wallet.grantEntitlements([account], now: "2026-06-01T08:00:00.000Z")

        let verified = try wallet.recordAirlineRefresh(
            basedOn: try #require(try wallet.fetchEntitlement(id: account.id)),
            verifiedMetadata: meta,
            redeemableBatches: [
                EntitlementBucket(label: "6月批次", quantity: ScaledQuantity(minorUnits: 400_000, unit: .miles), expiresAt: exp1, kind: .redeemableExpiry)
            ],
            availableMiles: ScaledQuantity(minorUnits: 1_000_000, unit: .miles),
            now: "2026-06-01T09:00:00.000Z"
        )

        // 1. Partial refresh with HIGHER balance (10,000 -> 12,000) keeps verified 4,000 batch active.
        let increased = try wallet.recordAirlineRefresh(
            basedOn: verified,
            verifiedMetadata: meta,
            redeemableBatches: nil,
            availableMiles: ScaledQuantity(minorUnits: 1_200_000, unit: .miles),
            now: "2026-06-02T09:00:00.000Z"
        )
        #expect(!increased.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [increased], localTimeZone: shanghaiTZ).count == 1)

        // 2. Partial refresh with LOWER balance (12,000 -> 7,000, even though 4,000 <= 7,000) invalidates unrefreshed batch.
        let lowered = try wallet.recordAirlineRefresh(
            basedOn: increased,
            verifiedMetadata: meta,
            redeemableBatches: nil,
            availableMiles: ScaledQuantity(minorUnits: 700_000, unit: .miles),
            now: "2026-06-03T09:00:00.000Z"
        )
        #expect(lowered.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [lowered], localTimeZone: shanghaiTZ).isEmpty)

        // 3. Contradictory full refresh (balance 2,000 vs batch 5,000) stays pending verification and suppresses batch.
        let contradictory = try wallet.recordAirlineRefresh(
            basedOn: lowered,
            verifiedMetadata: meta,
            redeemableBatches: [
                EntitlementBucket(label: "冲突批次", quantity: ScaledQuantity(minorUnits: 500_000, unit: .miles), expiresAt: exp1, kind: .redeemableExpiry)
            ],
            availableMiles: ScaledQuantity(minorUnits: 200_000, unit: .miles),
            now: "2026-06-04T09:00:00.000Z"
        )
        #expect(contradictory.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(contradictory.hasDisprovedRedeemableExpiryBatches)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [contradictory], localTimeZone: shanghaiTZ).isEmpty)

        // 4. Defense-in-depth: unflagged snapshot where multi-batch sum (2,000 + 2,000 = 4,000) exceeds balance (3,000).
        let unflaggedMultiBatch = EntitlementRecord(
            id: "air-unflagged-multi",
            family: .pointsMilesAccount,
            issuer: "中国南方航空",
            title: "多批次冲突",
            valueDisplay: "3000里程",
            buckets: [
                EntitlementBucket(label: "A", quantity: ScaledQuantity(minorUnits: 200_000, unit: .miles), expiresAt: exp1, kind: .redeemableExpiry, batchID: "a"),
                EntitlementBucket(label: "B", quantity: ScaledQuantity(minorUnits: 200_000, unit: .miles), expiresAt: exp2, kind: .redeemableExpiry, batchID: "b"),
                EntitlementBucket(label: "定级", quantity: ScaledQuantity(minorUnits: 100_000, unit: .miles), expiresAt: exp1, kind: .qualifyingMilesRolloff),
            ],
            airlineMetadata: AirlineMetadata(programName: "明珠俱乐部", redeemableBatchesPendingVerification: false, accountTimeZone: "Asia/Shanghai"),
            logs: [
                EntitlementLogEntry(id: "ck-3000", kind: .balanceCheckpoint, deltaMinorUnits: 300_000, unit: .miles, effectiveAt: "2026-06-04T09:00:00.000Z", origin: .airlineAPI, createdAt: "2026-06-04T09:00:00.000Z")
            ]
        )
        #expect(unflaggedMultiBatch.hasDisprovedRedeemableExpiryBatches)
        let multiEvents = CalendarPlanner.planAirlineValidityEvents(entitlements: [unflaggedMultiBatch], localTimeZone: shanghaiTZ)
        #expect(multiEvents.count == 1)
        #expect(multiEvents[0].kind == .qualification)

        // 5. Missing ledger balance (logs == []) is NOT treated as zero.
        var noLogsAccount = unflaggedMultiBatch
        noLogsAccount.id = "air-no-logs"
        noLogsAccount.logs = []
        #expect(!noLogsAccount.hasDisprovedRedeemableExpiryBatches)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [noLogsAccount], localTimeZone: shanghaiTZ).count == 3)
    }

    @Test("#23: Undoing a manual calibration never resurrects balance-invalidated redeemable batches")
    func testCalibrationUndoNeverResurrectsInvalidatedAirlineBatches() throws {
        let macDB = try DatabaseContainer(inMemory: true)
        let macWallet = WalletRepository(container: macDB)

        let t0 = "2026-06-01T08:00:00.000Z"
        let t1 = "2026-06-01T09:00:00.000Z"
        let t2 = "2026-06-02T09:00:00.000Z"
        let t3 = "2026-06-03T09:00:00.000Z"
        let t4 = "2026-06-04T09:00:00.000Z"
        let t5 = "2026-06-05T09:00:00.000Z"
        let expDate = CivilDate(year: 2026, month: 6, day: 10)
        let meta = AirlineMetadata(programName: "凤凰知音", accountTimeZone: "Asia/Shanghai")

        let base = EntitlementRecord(
            id: "air-sync-inv",
            family: .pointsMilesAccount,
            issuer: "中国国航",
            title: "凤凰知音",
            valueDisplay: "10000里程",
            airlineMetadata: meta,
            createdAt: t0
        )
        _ = try macWallet.grantEntitlements([base], now: t0)
        let verified = try macWallet.recordAirlineRefresh(
            basedOn: try #require(try macWallet.fetchEntitlement(id: base.id)),
            verifiedMetadata: meta,
            redeemableBatches: [
                EntitlementBucket(label: "6月到期", quantity: ScaledQuantity(minorUnits: 1_000_000, unit: .miles), expiresAt: expDate, kind: .redeemableExpiry)
            ],
            availableMiles: ScaledQuantity(minorUnits: 1_000_000, unit: .miles),
            now: t1
        )

        // Mac receives partial refresh -> 0 miles at t2.
        let macZero = try macWallet.recordAirlineRefresh(
            basedOn: verified,
            verifiedMetadata: meta,
            redeemableBatches: nil,
            availableMiles: ScaledQuantity(minorUnits: 0, unit: .miles),
            now: t2
        )
        #expect(macZero.airlineMetadata.redeemableBatchesPendingVerification)

        // Local calibration + undo directly on top of macZero stays pending verification.
        let localCal = EntitlementLogEntry(
            id: "cal-local",
            kind: .calibration,
            deltaMinorUnits: 50_000,
            unit: .miles,
            effectiveAt: t3,
            origin: .manualMac,
            createdAt: t3
        )
        _ = try macWallet.recordBalanceCheckpoint(entitlementId: base.id, checkpoint: localCal, basedOn: macZero, now: t3)
        let macUndo = try macWallet.softDeleteEntitlementLog(entitlementId: base.id, logId: localCal.id, now: t4)
        #expect(BalanceCalculator.remainingBalance(from: macUndo.logs)?.minorUnits == 0)
        #expect(macUndo.airlineMetadata.calibratedAt == nil)
        #expect(macUndo.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [macUndo], localTimeZone: shanghaiTZ).isEmpty)

        // Full verified refresh at t5 with empty redeemable batches clears pendingVerification cleanly.
        let macCleared = try macWallet.recordAirlineRefresh(
            basedOn: macUndo,
            verifiedMetadata: meta,
            redeemableBatches: [],
            availableMiles: ScaledQuantity(minorUnits: 0, unit: .miles),
            now: t5
        )
        #expect(!macCleared.airlineMetadata.redeemableBatchesPendingVerification)
        #expect(CalendarPlanner.planAirlineValidityEvents(entitlements: [macCleared], localTimeZone: shanghaiTZ).isEmpty)
    }

    // MARK: - #20: Shared Pool Eligibility Single Authority

    @Test("#20: Non-member unlink and AI re-grant respect single-authority pool eligibility")
    func testSharedPoolEligibilitySingleAuthority() throws {
        let t1 = "2026-05-01T10:00:00Z"
        let t2 = "2026-05-02T10:00:00Z"
        let t3 = "2026-05-03T10:00:00Z"

        func card(_ id: String, _ last4: String) -> HoldingRecord {
            HoldingRecord(id: id, kind: .card, institution: "招商银行", name: "卡\(last4)", network: .unionpay, tier: .platinum, cardType: .credit, last4: last4)
        }

        // 1. Unlinking a non-member card on an implicit or explicit unrestricted pool is a no-op.
        for explicitEligibility in [nil, AllowancePoolEligibility.unrestricted] as [AllowancePoolEligibility?] {
            let dbA = try DatabaseContainer(inMemory: true)
            let walletA = WalletRepository(container: dbA)
            let cardA = try walletA.saveHolding(card("card-a", "1111"), now: t1)
            let pool = try walletA.grantEntitlements([
                makePool(id: "pool-unr-\(explicitEligibility?.rawValue ?? "nil")", title: "招行贵宾厅", linkedHoldingIds: [], allowanceEligibility: explicitEligibility, createdAt: t1)
            ], now: t1)[0]

            let afterUnlink = try walletA.setHoldingLink(entitlementId: pool.id, holdingId: cardA.id, linked: false, now: t2)
            #expect(afterUnlink.allowancePoolEligibility == .unrestricted)
            #expect(afterUnlink.isUnrestrictedAllowancePool)
            #expect(!afterUnlink.isFormerlyLimitedAllowancePool)
            #expect(afterUnlink.userFieldTimestamps["link:card-a"] == nil)
        }

        // 2. Explicit .unrestricted survives AI re-grant carrying either the old card or another card.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let cardA = try wallet.saveHolding(card("card-a", "1111"), now: t1)
            let cardB = try wallet.saveHolding(card("card-b", "2222"), now: t1)
            let origin = "pool:cmb:lounge:regrant"
            let initial = EntitlementRecord(
                originKey: origin, family: .allowancePool, issuer: "招商银行", title: "招行贵宾厅",
                valueDisplay: "6次", linkedHoldingIds: [cardA.id], createdAt: t1
            )
            let pool = try wallet.grantEntitlements([initial], now: t1)[0]
            let unrestricted = try wallet.setAllowancePoolEligibility(entitlementId: pool.id, eligibility: .unrestricted, now: t2)
            #expect(unrestricted.isUnrestrictedAllowancePool)

            for holdingId in [cardA.id, cardB.id] {
                let regranted = try wallet.grantEntitlements([
                    EntitlementRecord(
                        originKey: origin, family: .allowancePool, issuer: "招商银行", title: "招行贵宾厅",
                        valueDisplay: "6次", linkedHoldingIds: [holdingId], createdAt: t3
                    )
                ], now: t3)[0]
                #expect(regranted.allowancePoolEligibility == .unrestricted)
                #expect(regranted.isUnrestrictedAllowancePool)
                #expect(regranted.linkedHoldingIds.isEmpty)
            }
        }
    }

    // MARK: - #21: Voucher Credential Dedup After deleteHolding & Exact-First Matching

    @Test("#21: Same-code vouchers preserve historical card scope after deleteHolding, prefer exact matches, and avoid swallowing into used vouchers")
    func testVoucherCredentialDedupAfterDeleteHoldingAndExactFirst() throws {
        let t1 = "2026-05-01T10:00:00Z"
        let t2 = "2026-05-02T10:00:00Z"
        let t3 = "2026-05-03T10:00:00Z"
        let t4 = "2026-05-04T10:00:00Z"

        func card(_ id: String, _ last4: String) -> HoldingRecord {
            HoldingRecord(id: id, kind: .card, institution: "招商银行", name: "卡\(last4)", network: .unionpay, tier: .platinum, cardType: .credit, last4: last4)
        }
        func voucher(_ originKey: String, code: String, holdings: [String], now: String) -> EntitlementRecord {
            EntitlementRecord(
                originKey: originKey, family: .voucherInstance, issuer: "招商银行",
                title: "星巴克大杯券", valueDisplay: "1张", credentialCode: code,
                linkedHoldingIds: holdings,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 3500, amountUnit: .cny),
                createdAt: now
            )
        }

        // 1. After deleting cardA from a used voucher, cardB's same-code voucher stays an independent .available voucher,
        //    while replaying cardA's own voucher merges into v1 without restoring the deleted card link.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let cardA = try wallet.saveHolding(card("card-a", "1111"), now: t1)
            let cardB = try wallet.saveHolding(card("card-b", "2222"), now: t1)
            let v1 = try wallet.grantEntitlements([voucher("sms:a:1", code: "CMB-PROMO-88", holdings: [cardA.id], now: t1)], now: t1)[0]
            _ = try wallet.recordEntitlementUse(
                entitlementId: v1.id,
                entry: EntitlementLogEntry(id: "use-v1", kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t2, origin: .manualMac, createdAt: t2),
                now: t2
            )
            try wallet.deleteHolding(id: cardA.id, now: t3)

            let v2 = try wallet.grantEntitlements([voucher("sms:b:1", code: "CMB-PROMO-88", holdings: [cardB.id], now: t4)], now: t4)[0]
            #expect(v2.id != v1.id)
            #expect(v2.state == .available)
            #expect(v2.linkedHoldingIds == [cardB.id])
            let reloadedV1 = try #require(try wallet.fetchEntitlement(id: v1.id))
            #expect(reloadedV1.state == .used)
            #expect(reloadedV1.linkedHoldingIds.isEmpty)
            #expect(try wallet.fetchActiveEntitlements().count == 2)

            let replayA = try wallet.grantEntitlements([voucher("img:a:2", code: "CMB-PROMO-88", holdings: [cardA.id], now: t4)], now: t4)[0]
            #expect(replayA.id == v1.id)
            #expect(replayA.linkedHoldingIds.isEmpty)
            #expect(try wallet.fetchActiveEntitlements().count == 2)
        }

        // 2. Coexisting v1(cardA) + v2(cardB) -> deleteHolding(cardA) -> batch with unrelated + dupB succeeds cleanly.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let cardA = try wallet.saveHolding(card("card-a", "1111"), now: t1)
            let cardB = try wallet.saveHolding(card("card-b", "2222"), now: t1)
            let initial = try wallet.grantEntitlements([
                voucher("sms:a:1", code: "CMB-PROMO-88", holdings: [cardA.id], now: t1),
                voucher("sms:b:1", code: "CMB-PROMO-88", holdings: [cardB.id], now: t1),
            ], now: t1)
            try wallet.deleteHolding(id: cardA.id, now: t2)

            let batch = try wallet.grantEntitlements([
                voucher("sms:other:1", code: "OTHER-999", holdings: [cardB.id], now: t3),
                voucher("img:b:2", code: "CMB-PROMO-88", holdings: [cardB.id], now: t3),
            ], now: t3)
            #expect(batch.count == 2)
            #expect(batch[1].id == initial[1].id)
            let active = try wallet.fetchActiveEntitlements()
            #expect(active.count == 3)
            #expect(active.contains { $0.credentialCode == "OTHER-999" })
        }

        // 3. Exact-first matching prefers cardB's voucher over an unscoped voucher, and never swallows cardB into an unscoped used voucher.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let cardB = try wallet.saveHolding(card("card-b", "2222"), now: t1)
            let unscopedUsed = try wallet.grantEntitlements([voucher("sms:u:1", code: "PROMO-U", holdings: [], now: t1)], now: t1)[0]
            _ = try wallet.recordEntitlementUse(
                entitlementId: unscopedUsed.id,
                entry: EntitlementLogEntry(id: "use-u", kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t2, origin: .manualMac, createdAt: t2),
                now: t2
            )
            let scopedNew = try wallet.grantEntitlements([voucher("sms:b:new", code: "PROMO-U", holdings: [cardB.id], now: t3)], now: t3)[0]
            #expect(scopedNew.id != unscopedUsed.id)
            #expect(scopedNew.state == .available)

            let unscopedAvail = try wallet.grantEntitlements([voucher("sms:u:2", code: "PROMO-EXACT", holdings: [], now: t1)], now: t1)[0]
            let scopedAvail = try wallet.grantEntitlements([voucher("sms:b:2", code: "PROMO-EXACT", holdings: [cardB.id], now: t2)], now: t2)[0]
            #expect(scopedAvail.id == unscopedAvail.id) // Enriches sole available unscoped voucher.
            // Seed a second truly unscoped available voucher with same code directly to verify exact-first disambiguation.
            let extraUnscoped = voucher("sms:u:3", code: "PROMO-EXACT", holdings: [], now: t2)
            try db.writer.write { db in try extraUnscoped.insert(db) }
            let dupB = try wallet.grantEntitlements([voucher("img:b:3", code: "PROMO-EXACT", holdings: [cardB.id], now: t3)], now: t3)[0]
            #expect(dupB.id == scopedAvail.id)
        }
    }

    // MARK: - #22: Airline Balance Invalidation Relative to Verification Point

    @Test("#22: Airline redeemable expiry invalidation is consistent across official refresh, calibration undo, and manual use")
    func testAirlineBalanceInvalidationRelativeToVerificationPoint() throws {
        let t1 = "2026-05-01T10:00:00Z"
        let t2 = "2026-05-02T10:00:00Z"
        let t3 = "2026-05-03T10:00:00Z"
        let t4 = "2026-05-04T10:00:00Z"
        let expDate = CivilDate(year: 2026, month: 12, day: 31)
        let batch4000 = [
            EntitlementBucket(
                label: "2026年底到期里程",
                quantity: ScaledQuantity(minorUnits: 400_000, unit: .miles),
                expiresAt: expDate,
                kind: .redeemableExpiry,
                batchID: "b-2026-12"
            )
        ]
        func makeAccount(_ originKey: String) -> EntitlementRecord {
            EntitlementRecord(
                originKey: originKey, family: .pointsMilesAccount, issuer: "中国东方航空",
                title: "东航万里行", valueDisplay: "10000 里程",
                airlineMetadata: AirlineMetadata(programName: "东方万里行", accountTimeZone: "Asia/Shanghai"),
                createdAt: t1
            )
        }
        func redeemCount(_ ent: EntitlementRecord) -> Int {
            CalendarPlanner.planAirlineValidityEvents(entitlements: [ent], localTimeZone: shanghaiTZ)
                .filter { $0.identity.kind == .redeemableExpiry }
                .count
        }

        // 1. Calibration low (3,000) -> official refresh (7,000, down from verified 10,000) -> undo calibration: stays invalidated.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let acc = try wallet.grantEntitlements([makeAccount("air:mu:cal-low")], now: t1)[0]
            let r1 = try wallet.recordAirlineRefresh(
                basedOn: acc, verifiedMetadata: acc.airlineMetadata,
                redeemableBatches: batch4000, availableMiles: ScaledQuantity(minorUnits: 1_000_000, unit: .miles), now: t1
            )
            let cal = EntitlementLogEntry(id: "cal-low", kind: .calibration, deltaMinorUnits: 300_000, unit: .miles, effectiveAt: t2, origin: .manualMac, createdAt: t2)
            let r2 = try wallet.recordBalanceCheckpoint(entitlementId: r1.id, checkpoint: cal, basedOn: r1, now: t2)
            let r3 = try wallet.recordAirlineRefresh(
                basedOn: r2, verifiedMetadata: r2.airlineMetadata,
                redeemableBatches: nil, availableMiles: ScaledQuantity(minorUnits: 700_000, unit: .miles), now: t3
            )
            #expect(r3.airlineMetadata.redeemableInvalidatedAt == t3)
            #expect(r3.airlineMetadata.redeemableBatchesPendingVerification)

            let r4 = try wallet.softDeleteEntitlementLog(entitlementId: r3.id, logId: cal.id, now: t4)
            #expect(BalanceCalculator.remainingBalance(from: r4.logs)?.minorUnits == 700_000)
            #expect(r4.airlineMetadata.calibratedAt == nil)
            #expect(r4.airlineMetadata.redeemableInvalidatedAt == t3)
            #expect(r4.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(redeemCount(r4) == 0)
        }

        // 2. Calibration high (15,000) -> official refresh (10,000, unchanged from verified 10,000) -> undo calibration: restored cleanly.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let acc = try wallet.grantEntitlements([makeAccount("air:mu:cal-high")], now: t1)[0]
            let r1 = try wallet.recordAirlineRefresh(
                basedOn: acc, verifiedMetadata: acc.airlineMetadata,
                redeemableBatches: batch4000, availableMiles: ScaledQuantity(minorUnits: 1_000_000, unit: .miles), now: t1
            )
            let cal = EntitlementLogEntry(id: "cal-high", kind: .calibration, deltaMinorUnits: 1_500_000, unit: .miles, effectiveAt: t2, origin: .manualMac, createdAt: t2)
            let r2 = try wallet.recordBalanceCheckpoint(entitlementId: r1.id, checkpoint: cal, basedOn: r1, now: t2)
            let r3 = try wallet.recordAirlineRefresh(
                basedOn: r2, verifiedMetadata: r2.airlineMetadata,
                redeemableBatches: nil, availableMiles: ScaledQuantity(minorUnits: 1_000_000, unit: .miles), now: t3
            )
            #expect(r3.airlineMetadata.redeemableInvalidatedAt == nil)
            let r4 = try wallet.softDeleteEntitlementLog(entitlementId: r3.id, logId: cal.id, now: t4)
            #expect(r4.airlineMetadata.calibratedAt == nil)
            #expect(!r4.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(redeemCount(r4) == 1)
        }

        // 3. Manual use (-3,000) pauses batch immediately; undo before refresh restores it;
        //    official refresh (7,000) confirms invalidation even if manual use is later undone.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let acc = try wallet.grantEntitlements([makeAccount("air:mu:manual-use")], now: t1)[0]
            let r1 = try wallet.recordAirlineRefresh(
                basedOn: acc, verifiedMetadata: acc.airlineMetadata,
                redeemableBatches: batch4000, availableMiles: ScaledQuantity(minorUnits: 1_000_000, unit: .miles), now: t1
            )
            let use1 = EntitlementLogEntry(id: "use-1", kind: .use, deltaMinorUnits: -300_000, unit: .miles, effectiveAt: t2, origin: .manualMac, createdAt: t2)
            let r2 = try wallet.recordEntitlementUse(entitlementId: r1.id, entry: use1, now: t2)
            #expect(r2.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(r2.airlineMetadata.redeemableInvalidatedAt == nil)
            #expect(redeemCount(r2) == 0)

            let r2Undone = try wallet.softDeleteEntitlementLog(entitlementId: r2.id, logId: use1.id, now: t2)
            #expect(!r2Undone.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(redeemCount(r2Undone) == 1)

            let use2 = EntitlementLogEntry(id: "use-2", kind: .use, deltaMinorUnits: -300_000, unit: .miles, effectiveAt: t2, origin: .manualMac, createdAt: t2)
            let r2b = try wallet.recordEntitlementUse(entitlementId: r2Undone.id, entry: use2, now: t2)
            let r3 = try wallet.recordAirlineRefresh(
                basedOn: r2b, verifiedMetadata: r2b.airlineMetadata,
                redeemableBatches: nil, availableMiles: ScaledQuantity(minorUnits: 700_000, unit: .miles), now: t3
            )
            #expect(BalanceCalculator.remainingBalance(from: r3.logs)?.minorUnits == 700_000)
            #expect(r3.airlineMetadata.redeemableInvalidatedAt == t3)
            #expect(r3.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(redeemCount(r3) == 0)

            let r4 = try wallet.softDeleteEntitlementLog(entitlementId: r3.id, logId: use2.id, now: t4)
            #expect(r4.airlineMetadata.redeemableInvalidatedAt == t3)
            #expect(r4.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(redeemCount(r4) == 0)
        }
    }

    // MARK: - #15: Strict Evidence-Superset Credential Matching (No Field-Order Ranking)

    @Test("#15: Credential matching requires a unique strict evidence superset and rejects incomparable candidates")
    func testCredentialMatchingStrictEvidenceSuperset() throws {
        let t0 = "2026-06-01T10:00:00.000Z"
        let t1 = "2026-06-01T10:01:00.000Z"

        func seedDirectly(_ records: [EntitlementRecord], in db: DatabaseContainer) throws {
            try db.writer.write { rawDB in
                for rec in records {
                    try rec.insert(rawDB)
                }
            }
        }

        // 1. Positive control: full-scope candidate strictly dominates pure wildcard candidate.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let exact = EntitlementRecord(
                id: "v-exact", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "VIP99", linkedHoldingIds: ["card-a"], linkedOfferId: "offer-1", periodKey: "2026-06",
                createdAt: t0
            )
            let wild = EntitlementRecord(
                id: "v-wild", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "VIP99", createdAt: t0
            )
            try seedDirectly([exact, wild], in: db)
            let incoming = EntitlementRecord(
                originKey: "inc-pos", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "VIP99", linkedHoldingIds: ["card-a"], linkedOfferId: "offer-1", periodKey: "2026-06",
                createdAt: t1
            )
            let res = try wallet.grantEntitlements([incoming], now: t1)[0]
            #expect(res.id == "v-exact")
        }

        // 2. Holding-only vs offer+period+participation are incomparable -> must not rank holding over scope.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let candHoldingOnly = EntitlementRecord(
                id: "v-holding-only", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "VIP99", linkedHoldingIds: ["card-a"], createdAt: t0
            )
            let candScopeOnly = EntitlementRecord(
                id: "v-offer-period-part", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "VIP99", linkedOfferId: "offer-1", linkedParticipationId: "part-1", periodKey: "2026-06",
                createdAt: t0
            )
            try seedDirectly([candHoldingOnly, candScopeOnly], in: db)
            let incoming = EntitlementRecord(
                originKey: "inc-neg-2a", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "VIP99", linkedHoldingIds: ["card-a"], linkedOfferId: "offer-1", linkedParticipationId: "part-1", periodKey: "2026-06",
                createdAt: t1
            )
            #expect(throws: WriteConflict.stale("credential")) {
                _ = try wallet.grantEntitlements([incoming], now: t1)
            }
        }

        // 3. Offer-only vs period-only are incomparable regardless of candidate used/available state.
        for state in [EntitlementState.used, .available] {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let candOfferOnly = EntitlementRecord(
                id: "v-offer-only", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "VIP88", linkedOfferId: "offer-1", state: state, createdAt: t0
            )
            let candPeriodOnly = EntitlementRecord(
                id: "v-period-only", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "VIP88", periodKey: "2026-06", createdAt: t0
            )
            try seedDirectly([candOfferOnly, candPeriodOnly], in: db)
            let incoming = EntitlementRecord(
                originKey: "inc-neg-2b", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "VIP88", linkedOfferId: "offer-1", periodKey: "2026-06",
                createdAt: t1
            )
            #expect(throws: WriteConflict.stale("credential")) {
                _ = try wallet.grantEntitlements([incoming], now: t1)
            }
        }

        // 4. Preflight matcher, late-code rules (#10), and non-throwing batch grant resolution.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            _ = try wallet.saveHolding(HoldingRecord(id: "card-1234", kind: .card, institution: "招商银行", name: "卡1234", last4: "1234"), now: t0)
            _ = try wallet.saveHolding(HoldingRecord(id: "card-6789", kind: .card, institution: "招商银行", name: "卡6789", last4: "6789"), now: t0)

            let candOfferOnly = EntitlementRecord(
                id: "v-preflight-offer", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "AMBIG-1", linkedOfferId: "offer-1", createdAt: t0
            )
            let candPeriodOnly = EntitlementRecord(
                id: "v-preflight-period", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "AMBIG-1", periodKey: "2026-06", createdAt: t0
            )
            let card6789Coded = EntitlementRecord(
                id: "v-card-6789", originKey: "origin-6789", family: .voucherInstance, issuer: "招商银行", title: "茶饮券", valueDisplay: "¥30",
                credentialCode: "SHARED-X", linkedHoldingIds: ["card-6789"], linkedOfferId: "offer-tea", periodKey: "2026-12",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 3000, amountUnit: .cny),
                createdAt: t0
            )
            let card1234Codeless = EntitlementRecord(
                id: "v-card-1234", originKey: "origin-1234", family: .voucherInstance, issuer: "招商银行", title: "茶饮券", valueDisplay: "¥10",
                credentialCode: nil, linkedHoldingIds: ["card-1234"], linkedOfferId: "offer-tea", periodKey: "2026-12",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                createdAt: t0
            )
            let card6789SameScopeCodeless = EntitlementRecord(
                id: "v-card-6789-dup", originKey: "origin-6789-dup", family: .voucherInstance, issuer: "招商银行", title: "茶饮券", valueDisplay: "¥30",
                credentialCode: nil, linkedHoldingIds: ["card-6789"], linkedOfferId: "offer-tea", periodKey: "2026-12",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 3000, amountUnit: .cny),
                createdAt: t0
            )
            try seedDirectly([candOfferOnly, candPeriodOnly, card6789Coded, card1234Codeless, card6789SameScopeCodeless], in: db)

            // 4a. Matcher detects incomparable candidates without mutating DB.
            let ambigIncoming = EntitlementRecord(
                originKey: "inc-ambig", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "30元",
                credentialCode: "AMBIG-1", linkedOfferId: "offer-1", periodKey: "2026-06",
                createdAt: t1
            )
            let directMatch = try db.writer.read { rawDB in
                try WalletRepository.matchCredentialEntitlement(for: ambigIncoming, in: rawDB)
            }
            guard case .ambiguous(let matchedCandidates) = directMatch else {
                Issue.record("Expected direct matcher .ambiguous, got \(directMatch)")
                return
            }
            #expect(matchedCandidates.map(\.id) == ["v-preflight-offer", "v-preflight-period"])

            // 4b. #10 late code: different card + same code is legal (.none), same card + same amount + same code conflicts (.unique).
            let lateFor1234 = EntitlementRecord(
                originKey: "origin-1234", family: .voucherInstance, issuer: "招商银行", title: "茶饮券", valueDisplay: "¥10",
                credentialCode: "SHARED-X", linkedHoldingIds: ["card-1234"], linkedOfferId: "offer-tea", periodKey: "2026-12",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                createdAt: t1
            )
            let lateFor6789Dup = EntitlementRecord(
                originKey: "origin-6789-dup", family: .voucherInstance, issuer: "招商银行", title: "茶饮券", valueDisplay: "¥30",
                credentialCode: "SHARED-X", linkedHoldingIds: ["card-6789"], linkedOfferId: "offer-tea", periodKey: "2026-12",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 3000, amountUnit: .cny),
                createdAt: t1
            )
            try db.writer.read { rawDB in
                let legal = try WalletRepository.lateCredentialMatch(applying: lateFor1234, to: card1234Codeless, in: rawDB)
                #expect(legal == .none)
                let conflict = try WalletRepository.lateCredentialMatch(applying: lateFor6789Dup, to: card6789SameScopeCodeless, in: rawDB)
                guard case .unique(let conflicting) = conflict else {
                    Issue.record("Expected same-scope late code conflict with v-card-6789, got \(conflict)")
                    return
                }
                #expect(conflicting.id == "v-card-6789")
            }

            // 4c. Non-throwing batch grant applies valid grants (including #10 late code) and returns .ambiguous for conflicts without rolling back.
            let cleanNew = EntitlementRecord(
                originKey: "inc-clean", family: .voucherInstance, issuer: "招商银行", title: "新券", valueDisplay: "¥20",
                credentialCode: "CLEAN-99", linkedHoldingIds: ["card-1234"], createdAt: t1
            )
            let outcomes = try db.writer.write { rawDB in
                try WalletRepository.grantEntitlementsResolvingAmbiguity(
                    [ambigIncoming, lateFor1234, lateFor6789Dup, cleanNew],
                    in: rawDB,
                    now: t1
                )
            }
            #expect(outcomes.count == 4)
            guard case .ambiguous(let ambig0) = outcomes[0] else {
                Issue.record("Expected outcomes[0] .ambiguous, got \(outcomes[0])")
                return
            }
            #expect(ambig0.map(\.id) == ["v-preflight-offer", "v-preflight-period"])
            guard case .applied(let applied1234) = outcomes[1] else {
                Issue.record("Expected outcomes[1] .applied for #10 different-card late code, got \(outcomes[1])")
                return
            }
            #expect(applied1234.id == "v-card-1234")
            #expect(applied1234.credentialCode == "SHARED-X")
            guard case .ambiguous(let ambig2) = outcomes[2] else {
                Issue.record("Expected outcomes[2] .ambiguous for same-scope late code conflict, got \(outcomes[2])")
                return
            }
            #expect(ambig2.map(\.id) == ["v-card-6789", "v-card-6789-dup"])
            guard case .applied(let appliedClean) = outcomes[3] else {
                Issue.record("Expected outcomes[3] .applied, got \(outcomes[3])")
                return
            }
            #expect(appliedClean.credentialCode == "CLEAN-99")
            #expect(try wallet.fetchEntitlement(id: "v-card-1234")?.credentialCode == "SHARED-X")
            #expect(try wallet.fetchEntitlement(id: "v-card-6789-dup")?.credentialCode == nil)
            #expect(try wallet.fetchEntitlement(id: appliedClean.id)?.credentialCode == "CLEAN-99")
        }
    }

    // MARK: - #16: Airline Balance Recompute Across Grants, Unified Observation Clock, and Seeded Use

    @Test("#16: Airline redeemable batches invalidate across grant+drop, sub-millisecond clock skew, and unverified use")
    func testAirlineRedeemableInvalidationAcrossGrantsClockSkewAndSeededUse() throws {
        let t0 = "2026-06-01T10:00:00.000Z"
        let t1 = "2026-06-01T10:01:00.000Z"
        let t2 = "2026-06-01T10:02:00.000Z"
        let t3 = "2026-06-01T10:03:00.000Z"
        let expDate = CivilDate(year: 2026, month: 12, day: 31)
        let batch10k = [EntitlementBucket(label: "年底过期", quantity: ScaledQuantity(minorUnits: 1_000_000, unit: .miles), expiresAt: expDate, kind: .redeemableExpiry)]

        func redeemEventCount(_ ent: EntitlementRecord) -> Int {
            CalendarPlanner.planAirlineValidityEvents(entitlements: [ent], localTimeZone: shanghaiTZ)
                .filter { $0.kind == .redeemableExpiry }
                .count
        }

        // 3A: Verified 50k + [10k] -> official .grant(+20k) => 70k -> balance-only refresh 55k (dropped 15k) => pending=true, events=0.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            var ent = try wallet.grantEntitlements([
                EntitlementRecord(
                    originKey: "air-3a", family: .pointsMilesAccount, issuer: "国航", title: "凤凰知音",
                    valueDisplay: "50000", airlineMetadata: AirlineMetadata(programName: "凤凰知音"),
                    createdAt: t0
                )
            ], now: t0)[0]
            ent = try wallet.recordAirlineRefresh(
                basedOn: ent, verifiedMetadata: AirlineMetadata(programName: "凤凰知音"),
                redeemableBatches: batch10k, availableMiles: ScaledQuantity(minorUnits: 5_000_000, unit: .miles), now: t1
            )
            ent = try wallet.grantEntitlements([
                EntitlementRecord(
                    originKey: "air-3a", family: .pointsMilesAccount, issuer: "国航", title: "凤凰知音", valueDisplay: "70000",
                    logs: [EntitlementLogEntry(originKey: "flight-grant", kind: .grant, deltaMinorUnits: 2_000_000, unit: .miles, effectiveAt: t2, origin: .official, createdAt: t2)],
                    createdAt: t0
                )
            ], now: t2)[0]
            #expect(BalanceCalculator.remainingBalance(from: ent.logs)?.minorUnits == 7_000_000)
            ent = try wallet.recordAirlineRefresh(
                basedOn: ent, verifiedMetadata: AirlineMetadata(programName: "凤凰知音"),
                redeemableBatches: nil, availableMiles: ScaledQuantity(minorUnits: 5_500_000, unit: .miles), now: t3
            )
            #expect(BalanceCalculator.remainingBalance(from: ent.logs)?.minorUnits == 5_500_000)
            #expect(ent.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(redeemEventCount(ent) == 0)
        }

        // 3B: Reauth failure at tsA -> verified refresh at tsA -> balance-only drop at tsB (tsA+1ms) => pending=true, events=0.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            let tsA = "2026-06-01T10:00:00.000Z"
            let tsB = "2026-06-01T10:00:00.001Z"
            var ent = try wallet.grantEntitlements([
                EntitlementRecord(
                    originKey: "air-3b", family: .pointsMilesAccount, issuer: "国航", title: "凤凰知音",
                    valueDisplay: "50000", airlineMetadata: AirlineMetadata(programName: "凤凰知音"),
                    createdAt: t0
                )
            ], now: t0)[0]
            ent = try wallet.recordAirlineRefresh(basedOn: ent, verifiedMetadata: nil, now: tsA)
            ent = try wallet.recordAirlineRefresh(
                basedOn: ent, verifiedMetadata: AirlineMetadata(programName: "凤凰知音"),
                redeemableBatches: batch10k, availableMiles: ScaledQuantity(minorUnits: 5_000_000, unit: .miles), now: tsA
            )
            ent = try wallet.recordAirlineRefresh(
                basedOn: ent, verifiedMetadata: AirlineMetadata(programName: "凤凰知音"),
                redeemableBatches: nil, availableMiles: ScaledQuantity(minorUnits: 4_000_000, unit: .miles), now: tsB
            )
            #expect(ent.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(redeemEventCount(ent) == 0)
        }

        // 3C: Seeded account with redeemableVerifiedAt == nil, then manual use (-15k) => pending=true, events=0; undo restores.
        do {
            let db = try DatabaseContainer(inMemory: true)
            let wallet = WalletRepository(container: db)
            var ent = try wallet.grantEntitlements([
                EntitlementRecord(
                    originKey: "air-3c", family: .pointsMilesAccount, issuer: "国航", title: "凤凰知音", valueDisplay: "50000",
                    buckets: batch10k,
                    airlineMetadata: AirlineMetadata(programName: "凤凰知音", lastRefreshedAt: t0),
                    logs: [EntitlementLogEntry(originKey: "init-cp", kind: .balanceCheckpoint, deltaMinorUnits: 5_000_000, unit: .miles, effectiveAt: t0, origin: .airlineAPI, createdAt: t0)],
                    createdAt: t0
                )
            ], now: t0)[0]
            let useEntry = EntitlementLogEntry(id: "use-15k", originKey: "use-15k", kind: .use, deltaMinorUnits: -1_500_000, unit: .miles, effectiveAt: t1, origin: .manualMac, createdAt: t1)
            ent = try wallet.recordEntitlementUse(entitlementId: ent.id, entry: useEntry, now: t1)
            #expect(ent.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(redeemEventCount(ent) == 0)
            ent = try wallet.softDeleteEntitlementLog(entitlementId: ent.id, logId: useEntry.id, now: t2)
            #expect(!ent.airlineMetadata.redeemableBatchesPendingVerification)
            #expect(redeemEventCount(ent) == 1)
        }
    }
}
