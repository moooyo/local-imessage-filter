import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Slice D — Receipt Commit/Replay, Reward Lifecycle, Voucher Groups & Offer Merge/Split")
struct ReceiptAndLifecycleAutomationTests {
    private let t0 = "2026-12-01T09:00:00Z"
    private let t1 = "2026-12-10T09:00:00Z"
    private let t2 = "2026-12-15T09:00:00Z"
    private let t3 = "2026-12-20T09:00:00Z"
    private let period = "2026-12"

    private struct Harness {
        let db: DatabaseContainer
        let offers: OfferRepository
        let wallet: WalletRepository
        let sources: SourceRepository
        let receipts: ReceiptConfirmationService

        init() throws {
            db = try DatabaseContainer(inMemory: true)
            offers = OfferRepository(container: db)
            wallet = WalletRepository(container: db)
            sources = SourceRepository(container: db)
            receipts = ReceiptConfirmationService(container: db)
        }
    }

    private func makeOffer(
        _ h: Harness,
        id: String = "offer-a",
        issuer: String = "招商银行",
        title: String = "冬日达标礼",
        cadence: String? = "monthly",
        deadline: String? = "2026-12-31",
        planningRules: OfferPlanningRules? = nil
    ) throws -> OfferRecord {
        try h.offers.insertOffer(
            OfferRecord(
                id: id,
                issuer: issuer,
                title: title,
                benefit: "¥50",
                category: .taskCampaign,
                cadence: cadence,
                deadline: deadline,
                planningRules: planningRules,
                publishedAt: t0,
                createdAt: t0
            )
        )
    }

    private func makeSource(
        _ h: Harness,
        id: String,
        text: String,
        receivedAt: String? = nil
    ) throws -> SourceRecord {
        try h.sources.captureSource(
            SourceRecord(
                id: id,
                kind: .messages,
                streamKey: "sms:test",
                upstreamId: id,
                receivedAt: receivedAt ?? t1,
                discoverStatus: .done,
                rawText: text
            )
        )
    }

    private func recommit(
        _ h: Harness,
        plans: [SourceRepository.FactPlan],
        source: SourceRecord,
        now: String
    ) throws -> (applied: Int, queued: Int) {
        try h.sources.markSourceLaneStatus(sourceId: source.id, factStatus: .pending)
        return try h.sources.commitFacts(plans, source: source, now: now)
    }

    // MARK: - Defect 1: Points, miles, and cash-credit reversal quantity expansion clamp

    @Test("D1: Points, miles expiry, and cash-credit reversal receipts never expand quantity into multiple units")
    func quantityExpansionClampedForPointsMilesAndReversal() throws {
        let h = try Harness()
        let offer = try makeOffer(h)

        let pointsSrc = try makeSource(h, id: "s-pts", text: "冬日达标礼 已发放500积分")
        let pointsFact = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed,
            issuer: "招行", campaignName: offer.title, summary: "已发放500积分",
            quantity: 500, amount: 500, unit: .points, period: period
        )
        let rPts = try h.sources.commitFacts([.init(fact: pointsFact, target: offer)], source: pointsSrc, now: t1)
        #expect(rPts.applied == 1 && rPts.queued == 0)

        let milesSrc = try makeSource(h, id: "s-miles", text: "中国国航 1000里程将于2026-12-31到期清零")
        let milesFact = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed,
            issuer: "中国国航", summary: "1000里程到期提醒",
            quantity: 1000, amount: 1000, unit: .miles, expiresAt: "2026-12-31"
        )
        let rMiles = try h.sources.commitFacts([.init(fact: milesFact)], source: milesSrc, now: t1)
        #expect(rMiles.applied == 1 && rMiles.queued == 0)

        let revSrc = try makeSource(h, id: "s-rev", text: "冬日达标礼 刷卡金撤销10元")
        let revFact = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .negatedOrFailed,
            issuer: "招行", campaignName: offer.title, summary: "刷卡金撤销10元",
            quantity: 3, amount: 10, unit: .cny, period: period, rewardKind: nil
        )
        let rRev = try h.sources.commitFacts([.init(fact: revFact, target: offer)], source: revSrc, now: t1)
        #expect(rRev.applied == 1 && rRev.queued == 0)

        let entitlements = try h.wallet.fetchActiveEntitlements()
        #expect(entitlements.count == 3)
        let reversal = try #require(entitlements.first { $0.state == .credited })
        #expect(reversal.rewardMetadata.amountMinorUnits == -1000)
        #expect(try h.sources.receiptFacts(for: .source("s-pts")).count == 1)
        #expect(try h.sources.receiptFacts(for: .source("s-miles")).count == 1)
        #expect(try h.sources.receiptFacts(for: .source("s-rev")).count == 1)
    }

    // MARK: - Defect 2: needsCorrection progress tombstone reactivated on confirm + rolling pool synced

    @Test("D2: Re-confirming a needsCorrection progress receipt onto the same participation reactivates the tombstone and resyncs rolling pools")
    func reconfirmingProgressReactivatesTombstoneAndSyncsRollingPool() throws {
        let h = try Harness()
        let card = try h.wallet.saveHolding(
            HoldingRecord(id: "card-citic", kind: .card, institution: "中信银行", name: "中信36+1", last4: nil),
            now: t0
        )
        let offer = try makeOffer(
            h,
            id: "offer-36",
            issuer: "中信银行",
            title: "36+1新生活",
            planningRules: OfferPlanningRules(
                tiers: [
                    SpendTier(
                        threshold: ScaledQuantity(minorUnits: 200_000, unit: .cny),
                        reward: "1点",
                        rewardQuantity: ScaledQuantity(minorUnits: 100, unit: .points)
                    )
                ]
            )
        )
        let pool = EntitlementRecord(
            id: "pool-36",
            family: .allowancePool,
            issuer: "中信银行",
            title: "36+1点数",
            valueDisplay: "0点",
            linkedHoldingIds: [card.id],
            linkedOfferId: offer.id,
            rewardMetadata: RewardMetadata(
                rollingExpiryRule: RollingExpiryRule(
                    grantSchedule: .nextMonthOnDay(1),
                    expirySchedule: .nextMonthDay(5),
                    unit: .points
                )
            ),
            state: .available,
            createdAt: t0
        )
        _ = try h.wallet.grantEntitlements([pool], now: t0)
        _ = try h.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: period, subjectHoldingId: card.id, now: t0)

        let src = try makeSource(h, id: "s-prog", text: "36+1新生活 尾号8888 12月累计消费2000元")
        let initialFact = FactReadItem(
            src: "B1", category: .progress, polarity: .confirmed,
            issuer: "中信银行", campaignName: offer.title, summary: "累计2000元",
            amount: 2000, unit: .cny, progressKind: .total, cutoffDate: "2026-12-10", period: period
        )
        _ = try h.sources.commitFacts([.init(fact: initialFact, target: offer)], source: src, now: t1)
        #expect(try h.wallet.fetchEntitlement(id: pool.id)?.buckets.first?.quantity.minorUnits == 100)

        // Reanalysis identifies cardLast4 = 8888 (not yet on card) -> needsCorrection tombstones log & clears rolling batch.
        let refinedFact = FactReadItem(
            src: "B1", category: .progress, polarity: .confirmed,
            issuer: "中信银行", campaignName: offer.title, summary: "累计2000元",
            amount: 2000, unit: .cny, progressKind: .total, cutoffDate: "2026-12-10", period: period, cardLast4: "8888"
        )
        _ = try recommit(h, plans: [.init(fact: refinedFact, target: offer)], source: src, now: t2)
        let partAfterCorrection = try #require(try h.wallet.fetchParticipation(offerId: offer.id, periodKey: period, subjectHoldingId: card.id))
        #expect(partAfterCorrection.logs.allSatisfy { $0.deletedAt != nil })
        #expect(try h.wallet.fetchEntitlement(id: pool.id)?.buckets.isEmpty == true)

        // User fills card last4 = 8888 and confirms the pending receipt back onto the exact same participation.
        var updatedCard = card
        updatedCard.last4 = "8888"
        _ = try h.wallet.saveHolding(updatedCard, basedOn: card, now: t2)
        let pending = try #require(try h.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        _ = try h.sources.confirmPendingCampaignFact(
            sourceId: src.id, pending: pending, offer: offer, periodKey: period,
            holdingID: card.id, basedOn: partAfterCorrection, now: t3
        )

        let partAfterConfirm = try #require(try h.wallet.fetchParticipation(offerId: offer.id, periodKey: period, subjectHoldingId: card.id))
        let activeLogs = partAfterConfirm.logs.filter { $0.deletedAt == nil }
        #expect(activeLogs.count == 1)
        #expect(activeLogs[0].value?.minorUnits == 200_000)
        #expect(try h.wallet.fetchEntitlement(id: pool.id)?.buckets.first?.quantity.minorUnits == 100)
    }

    // MARK: - Defect 3: Card-network, payment-platform & malformed cardLast4 resolution

    @Test("D3: Malformed cardLast4 does not deadlock review; card-network and payment-platform receipts match bank cards by last4 and network")
    func cardNetworkPaymentPlatformAndMalformedLast4Resolution() throws {
        let h = try Harness()
        let cmbVisa = try h.wallet.saveHolding(
            HoldingRecord(id: "cmb-visa", kind: .card, institution: "招商银行", name: "招行Visa", network: .visa, last4: "6666"),
            now: t0
        )
        let ccbUnion = try h.wallet.saveHolding(
            HoldingRecord(id: "ccb-up", kind: .card, institution: "中国建设银行", name: "建行银联", network: .unionpay, last4: "6666"),
            now: t0
        )
        let icbcCard = try h.wallet.saveHolding(
            HoldingRecord(id: "icbc-7777", kind: .card, institution: "中国工商银行", name: "工行白金", network: .unionpay, last4: "7777"),
            now: t0
        )

        // 1. Non-4-digit cardLast4 ("123") on a pending receipt allows holdingID == nil confirmation without deadlock.
        let malformedOffer = try makeOffer(h, id: "offer-malformed", issuer: "招商银行", title: "残缺尾号活动", cadence: nil)
        let malformedSrc = try makeSource(h, id: "s-mal", text: "残缺尾号活动 报名成功")
        let malformedFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "招行", campaignName: malformedOffer.title, summary: "报名成功",
            period: period, cardLast4: "123"
        )
        _ = try h.sources.commitFacts([.init(fact: malformedFact, unresolved: [malformedOffer])], source: malformedSrc, now: t1)
        let malformedPending = try #require(try h.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        _ = try h.sources.confirmPendingEnrollment(
            sourceId: malformedSrc.id, pending: malformedPending, offer: malformedOffer, periodKey: period, holdingID: nil, now: t1
        )
        #expect(try h.wallet.fetchParticipation(offerId: malformedOffer.id, periodKey: period, subjectHoldingId: nil)?.enrollmentState == .enrolled)

        // 2. Visa receipt with cardLast4 = 6666 auto-matches cmbVisa (not ccbUnion).
        let visaOffer = try makeOffer(h, id: "offer-visa", issuer: "Visa", title: "Visa境外返现")
        let visaSrc = try makeSource(h, id: "s-visa", text: "Visa境外返现 尾号6666 12月报名成功")
        let visaFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "Visa", campaignName: visaOffer.title, summary: "报名成功",
            period: period, cardLast4: "6666"
        )
        let visaRes = try h.sources.commitFacts([.init(fact: visaFact, target: visaOffer)], source: visaSrc, now: t1)
        #expect(visaRes.applied == 1 && visaRes.queued == 0)
        #expect(try h.wallet.fetchParticipation(offerId: visaOffer.id, periodKey: period, subjectHoldingId: cmbVisa.id)?.enrollmentState == .enrolled)
        #expect(try h.wallet.fetchParticipation(offerId: visaOffer.id, periodKey: period, subjectHoldingId: ccbUnion.id) == nil)

        // 3. Payment-platform receipt (云闪付 / 支付宝) matches bank card by last4 in auto-commit AND manual review.
        let cqpOffer = try makeOffer(h, id: "offer-cqp", issuer: "云闪付", title: "云闪付消费礼")
        let cqpSrc = try makeSource(h, id: "s-cqp", text: "云闪付消费礼 尾号7777 12月报名成功")
        let cqpFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "云闪付", campaignName: cqpOffer.title, summary: "报名成功",
            period: period, cardLast4: "7777"
        )
        let cqpRes = try h.sources.commitFacts([.init(fact: cqpFact, target: cqpOffer)], source: cqpSrc, now: t1)
        #expect(cqpRes.applied == 1 && cqpRes.queued == 0)
        #expect(try h.wallet.fetchParticipation(offerId: cqpOffer.id, periodKey: period, subjectHoldingId: icbcCard.id)?.enrollmentState == .enrolled)

        // Ambiguous last4 = 6666 under Alipay queues for review and accepts manual confirmation on either bank card.
        let alipayOffer = try makeOffer(h, id: "offer-ali", issuer: "支付宝", title: "支付宝绑定礼")
        let alipaySrc = try makeSource(h, id: "s-ali", text: "支付宝绑定礼 尾号6666 12月报名成功")
        let alipayFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "支付宝", campaignName: alipayOffer.title, summary: "报名成功",
            period: period, cardLast4: "6666"
        )
        let aliRes = try h.sources.commitFacts([.init(fact: alipayFact, target: alipayOffer)], source: alipaySrc, now: t1)
        #expect(aliRes.queued == 1)
        let aliPending = try #require(try h.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        #expect(aliPending.candidateHoldingIds == [ccbUnion.id, cmbVisa.id])
        _ = try h.sources.confirmPendingEnrollment(
            sourceId: alipaySrc.id, pending: aliPending, offer: alipayOffer, periodKey: period, holdingID: ccbUnion.id, now: t2
        )
        #expect(try h.wallet.fetchParticipation(offerId: alipayOffer.id, periodKey: period, subjectHoldingId: ccbUnion.id)?.enrollmentState == .enrolled)
    }

    // MARK: - Defect 4: undoPendingEnrollment ghost participation, rebound rewards, verifiedEnrollmentCycle

    @Test("D4: undoPendingEnrollment deletes empty ghost participation, reverts verifiedEnrollmentCycle, and unbinds auto-bound rewards")
    func undoPendingEnrollmentCleansGhostCycleAndReboundRewards() throws {
        let h = try Harness()
        let card = try h.wallet.saveHolding(
            HoldingRecord(id: "card-1111", kind: .card, institution: "招商银行", name: "招行白金", last4: "1111"),
            now: t0
        )
        let offer = try makeOffer(h, id: "offer-undo", cadence: "每季有礼", deadline: "2026-12-31", planningRules: nil)

        // Pre-existing unlinked cardless reward in 2026-Q4.
        let reward = EntitlementRecord(
            id: "rew-q4",
            family: .voucherInstance,
            issuer: "招商银行",
            title: offer.title,
            valueDisplay: "¥20",
            credentialCode: "Q4-CODE",
            linkedOfferId: offer.id,
            periodKey: "2026-Q4",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
            state: .available,
            createdAt: t0
        )
        _ = try h.wallet.grantEntitlements([reward], now: t0)

        let src = try makeSource(h, id: "s-undo", text: "冬日达标礼 报名成功")
        let fact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "招行", campaignName: offer.title, summary: "报名成功"
        )
        _ = try h.sources.commitFacts([.init(fact: fact, target: offer)], source: src, now: t1)
        let pending = try #require(try h.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)

        let undo = try h.sources.confirmPendingEnrollment(
            sourceId: src.id, pending: pending, offer: offer, periodKey: "2026-Q4",
            holdingID: card.id, verifiedEnrollmentCycle: .quarterly, now: t1
        )
        let boundReward = try #require(try h.wallet.fetchEntitlement(id: reward.id))
        #expect(boundReward.linkedParticipationId != nil)
        #expect(boundReward.linkedHoldingIds == [card.id])
        #expect(try h.offers.fetchOffer(id: offer.id)?.planningRules?.enrollmentCycle == .quarterly)

        // Undo must delete the empty ghost participation, revert verifiedEnrollmentCycle, and unbind the reward.
        try h.sources.undoPendingEnrollment(undo, now: t2)
        #expect(try h.wallet.fetchParticipations(offerId: offer.id).isEmpty)
        let revertedOffer = try #require(try h.offers.fetchOffer(id: offer.id))
        #expect(revertedOffer.planningRules?.enrollmentCycle == nil)
        #expect(revertedOffer.userFieldTimestamps["planning_json"] == nil)
        #expect(revertedOffer.trackingState == .untracked)
        let unboundReward = try #require(try h.wallet.fetchEntitlement(id: reward.id))
        #expect(unboundReward.linkedParticipationId == nil)
        #expect(unboundReward.linkedHoldingIds.isEmpty)
    }

    // MARK: - Defect 5: Rolling pool SMS unit mismatch & syncRollingPoolExpiry

    @Test("D5: Empty points rolling pool rejects count SMS; auto-use, manual confirm, and undo sync rolling pool expiry")
    func rollingPoolUnitGuardAndExpirySync() throws {
        let h = try Harness()
        let emptyPointsPool = EntitlementRecord(
            id: "pool-empty-pts",
            family: .allowancePool,
            issuer: "中信银行",
            title: "36+1点数",
            valueDisplay: "0点",
            rewardMetadata: RewardMetadata(
                rollingExpiryRule: RollingExpiryRule(
                    grantSchedule: .nextMonthOnDay(1),
                    expirySchedule: .nextMonthDay(5),
                    unit: .points
                )
            ),
            state: .available,
            createdAt: t0
        )
        _ = try h.wallet.grantEntitlements([emptyPointsPool], now: t0)

        // 1. A `.count` usage SMS must NOT match an empty `.points` rolling pool.
        let countSrc = try makeSource(h, id: "s-count", text: "中信银行 贵宾厅已核销1次", receivedAt: t1)
        let countFact = FactReadItem(
            src: "B1", category: .usage, polarity: .confirmed,
            issuer: "中信银行", summary: "已核销1次", amount: 1, unit: .count
        )
        let countOutcome = try h.receipts.ingestEntitlementReceipt(countFact, sourceId: countSrc.id, now: t1)
        #expect(countOutcome == .rejected(reason: "no_matching_allowance_pool"))

        // 2. Seed two rolling batches on pool-empty-pts: Batch 1 (1pt, expires 2027-01-05) & Batch 2 (2pt, expires 2027-02-05).
        _ = try h.wallet.recordRollingBatchGrant(
            entitlementId: emptyPointsPool.id, label: "11月达标",
            quantity: ScaledQuantity(minorUnits: 100, unit: .points),
            availableFrom: CivilDate(year: 2026, month: 12, day: 1),
            expiresAt: CivilDate(year: 2027, month: 1, day: 5),
            batchID: "b1", asOf: CivilDate(year: 2027, month: 1, day: 2), now: "2027-01-02T08:00:00Z"
        )
        _ = try h.wallet.recordRollingBatchGrant(
            entitlementId: emptyPointsPool.id, label: "12月达标",
            quantity: ScaledQuantity(minorUnits: 200, unit: .points),
            availableFrom: CivilDate(year: 2027, month: 1, day: 1),
            expiresAt: CivilDate(year: 2027, month: 2, day: 5),
            batchID: "b2", asOf: CivilDate(year: 2027, month: 1, day: 2), now: "2027-01-02T08:01:00Z"
        )
        #expect(try h.wallet.fetchEntitlement(id: emptyPointsPool.id)?.expiresAt == "2027-01-05")

        // Automatic `.points` usage consuming Batch 1 updates expiresAt -> 2027-02-05; undo restores 2027-01-05.
        let useSrc = try makeSource(h, id: "s-use-pt", text: "中信银行 36+1点数已核销1点", receivedAt: "2027-01-02T09:00:00Z")
        let useFact = FactReadItem(
            src: "B1", category: .usage, polarity: .confirmed,
            issuer: "中信银行", campaignName: "36+1点数", summary: "已核销1点", amount: 1, unit: .points
        )
        let autoOutcome = try h.receipts.ingestEntitlementReceipt(useFact, sourceId: useSrc.id, now: "2027-01-02T09:00:00Z")
        guard case .applied(let autoResult) = autoOutcome else {
            Issue.record("Expected auto-applied points usage, got \(autoOutcome)")
            return
        }
        #expect(autoResult.entitlement.expiresAt == "2027-02-05")
        let undoHandle = try #require(autoResult.undoHandle)
        let undone = try h.receipts.undoEntitlementReceiptConfirmation(undoHandle, now: "2027-01-02T09:05:00Z")
        #expect(undone.entitlement.expiresAt == "2027-01-05")

        // 3. Ambiguous manual confirmation also syncs rolling pool expiry.
        let siblingPool = EntitlementRecord(
            id: "pool-sibling-pts",
            family: .allowancePool,
            issuer: "中信银行",
            title: "备用权益点数",
            valueDisplay: "1点",
            rewardMetadata: RewardMetadata(
                rollingExpiryRule: RollingExpiryRule(
                    grantSchedule: .immediate,
                    expirySchedule: .daysAfterGrant(30),
                    unit: .points
                )
            ),
            state: .available,
            createdAt: t0
        )
        _ = try h.wallet.grantEntitlements([siblingPool], now: t0)
        let ambigSrc = try makeSource(h, id: "s-ambig-pt", text: "中信银行 已扣除1点权益", receivedAt: "2027-01-02T10:00:00Z")
        let ambigFact = FactReadItem(
            src: "B1", category: .usage, polarity: .confirmed,
            issuer: "中信银行", summary: "已扣除1点", amount: 1, unit: .points
        )
        let queued = try h.receipts.ingestEntitlementReceipt(ambigFact, sourceId: ambigSrc.id, now: "2027-01-02T10:00:00Z")
        guard case .queuedPending(let pendingItem) = queued else {
            Issue.record("Expected queued pending across two points pools, got \(queued)")
            return
        }
        let confirmed = try h.receipts.confirmEntitlementReceipt(
            sourceId: ambigSrc.id, pendingFactId: pendingItem.id, targetEntitlementId: emptyPointsPool.id,
            now: "2027-01-02T10:01:00Z"
        )
        #expect(confirmed.entitlement.expiresAt == "2027-02-05")
    }

    // MARK: - Defect 6: needsCorrection auto-tracking revert, pending coded purge retire, reused .used merge, cross-offer confirmVoucherMatch

    @Test("D6: needsCorrection reverts auto-tracking; purging pending coded asset retires it; re-commit merges reused .used voucher; confirmVoucherMatch aligns offer")
    func needsCorrectionAndPendingCodedEdgeCases() throws {
        // 6a: needsCorrection reverting an auto-enrollment reverts automatic tracking on participation and offer.
        do {
            let h = try Harness()
            _ = try h.wallet.saveHolding(HoldingRecord(id: "c1", kind: .card, institution: "招商银行", name: "C1", last4: "1111"), now: t0)
            _ = try h.wallet.saveHolding(HoldingRecord(id: "c2", kind: .card, institution: "招商银行", name: "C2", last4: "2222"), now: t0)
            let offer = try makeOffer(h)
            let src = try makeSource(h, id: "s-auto", text: "冬日达标礼 尾号2222 12月报名成功")
            let noCard = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招行", campaignName: offer.title, summary: "报名成功", period: period)
            _ = try h.sources.commitFacts([.init(fact: noCard, target: offer)], source: src, now: t1)
            #expect(try h.offers.fetchOffer(id: offer.id)?.trackingState == .autoTracked)

            let withCard = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招行", campaignName: offer.title, summary: "报名成功", period: period, cardLast4: "2222")
            _ = try recommit(h, plans: [.init(fact: withCard, target: offer)], source: src, now: t2)
            let revertedPart = try #require(try h.wallet.fetchParticipation(offerId: offer.id, periodKey: period, subjectHoldingId: nil))
            #expect(!revertedPart.trackingEnabled && revertedPart.trackingSource == .none)
            #expect(try h.offers.fetchOffer(id: offer.id)?.trackingState == .untracked)
        }

        // 6b: Purging the sole independently granted entitlement of a .pending coded receipt retires it so replay never resurrects.
        do {
            let h = try Harness()
            let offerA = try makeOffer(h, id: "o-a", title: "活动A")
            let offerB = try makeOffer(h, id: "o-b", title: "活动B")
            let src = try makeSource(h, id: "s-pend-code", text: "活动A 已发券 PURGE-1")
            let fact = FactReadItem(
                src: "B1", category: .awardDelivered, polarity: .confirmed,
                issuer: "招行", campaignName: "活动A", summary: "券 PURGE-1",
                amount: 10, unit: .cny, credentialCode: "PURGE-1", period: period, rewardKind: .voucher
            )
            _ = try h.sources.commitFacts([.init(fact: fact, unresolved: [offerA, offerB])], source: src, now: t1)
            let granted = try #require(try h.wallet.fetchActiveEntitlements().first)
            try h.wallet.purgeEntitlement(id: granted.id, now: t2)

            let rf = try #require(try h.sources.receiptFacts(for: .source(src.id)).first)
            #expect(rf.decision == .retired)
            #expect(try h.sources.fetchSourcesWithPendingFacts().isEmpty)

            _ = try recommit(h, plans: [.init(fact: fact, target: offerA)], source: src, now: t3)
            #expect(try h.wallet.fetchActiveEntitlements().isEmpty)
        }

        // 6c: Re-committing a .pending receipt that reused an already-.used voucher from another source merges into it without duplicating.
        do {
            let h = try Harness()
            _ = try h.wallet.saveHolding(HoldingRecord(id: "c1", kind: .card, institution: "招商银行", name: "C1", last4: "1111"), now: t0)
            let offerA = try makeOffer(h, id: "o-a", title: "活动A")
            let offerB = try makeOffer(h, id: "o-b", title: "活动B")

            let s1 = try makeSource(h, id: "s-1", text: "已发券 USED-DUP")
            let f1 = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", summary: "券", amount: 10, unit: .cny, credentialCode: "USED-DUP", rewardKind: .voucher)
            _ = try h.sources.commitFacts([.init(fact: f1)], source: s1, now: t0)
            let e1 = try #require(try h.wallet.fetchActiveEntitlements().first)
            _ = try h.wallet.recordEntitlementUse(
                entitlementId: e1.id,
                entry: EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t0, origin: .manualMac),
                now: t0
            )

            let s2 = try makeSource(h, id: "s-2", text: "活动A 尾号1111 已发券 USED-DUP")
            let f2Pending = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "活动A", summary: "券", amount: 10, unit: .cny, credentialCode: "USED-DUP", period: period, rewardKind: .voucher)
            _ = try h.sources.commitFacts([.init(fact: f2Pending, unresolved: [offerA, offerB])], source: s2, now: t1)
            #expect(try h.sources.receiptFacts(for: .source(s2.id)).first?.entitlementIDs == [e1.id])

            let f2Resolved = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "活动A", summary: "券", amount: 10, unit: .cny, credentialCode: "USED-DUP", period: period, cardLast4: "1111", rewardKind: .voucher)
            _ = try recommit(h, plans: [.init(fact: f2Resolved, target: offerA)], source: s2, now: t2)

            let all = try h.wallet.fetchActiveEntitlements()
            #expect(all.count == 1)
            #expect(all[0].id == e1.id)
            #expect(all[0].state == .used)
            #expect(all[0].linkedOfferId == offerA.id)
            #expect(all[0].linkedHoldingIds == ["c1"])
        }

        // 6d: confirmVoucherMatch aligns grant linkedOfferId when selecting candidate E2 owned by another offer.
        do {
            let h = try Harness()
            let offerA = try makeOffer(h, id: "o-a", title: "活动A")
            let offerB = try makeOffer(h, id: "o-b", title: "活动B")
            _ = try h.wallet.saveHolding(HoldingRecord(id: "c1", kind: .card, institution: "招商银行", name: "C1", last4: "1111"), now: t0)
            _ = try h.wallet.saveHolding(HoldingRecord(id: "c2", kind: .card, institution: "招商银行", name: "C2", last4: "2222"), now: t0)

            let e1 = EntitlementRecord(id: "e1", family: .voucherInstance, issuer: "招商银行", title: "券", valueDisplay: "¥10", credentialCode: "SAME-X", linkedHoldingIds: ["c1"], state: .available, createdAt: t0)
            var e2 = EntitlementRecord(id: "e2", family: .voucherInstance, issuer: "招商银行", title: "券", valueDisplay: "¥10", credentialCode: "SAME-X", linkedHoldingIds: ["c2"], state: .available, createdAt: t0)
            _ = try h.wallet.grantEntitlements([e1, e2], now: t0)

            let src = try makeSource(h, id: "s-match", text: "活动A 已发券 SAME-X")
            let fact = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "活动A", summary: "券", amount: 10, unit: .cny, credentialCode: "SAME-X", period: period, rewardKind: .voucher)
            _ = try h.sources.commitFacts([.init(fact: fact, target: offerA)], source: src, now: t1)
            let pending = try #require(try h.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
            #expect(pending.candidateEntitlementIds.sorted() == ["e1", "e2"])

            // Before user confirms, E2 is linked to another offer (offerB).
            e2.linkedOfferId = offerB.id
            e2.periodKey = period
            try h.db.writer.write { try e2.update($0) }
            let liveE2 = try #require(try h.wallet.fetchEntitlement(id: "e2"))

            try h.sources.confirmVoucherMatch(pending, basedOn: liveE2, now: t2)
            let rf = try #require(try h.sources.receiptFacts(for: .source(src.id)).first)
            #expect(rf.decision == .applied)
            #expect(rf.entitlementIDs == ["e2"])
            #expect(rf.offerID == offerB.id)
        }
    }

    // MARK: - Defect 7: Negative cash-credit reversal never closes promised/claimable cashback

    @Test("D7: Negative cash-credit reversal never fulfills promised or claimable cashback rewards")
    func negativeCashCreditReversalNeverClosesPromisedReward() throws {
        let h = try Harness()
        let offer = try makeOffer(h)

        let promise = EntitlementRecord(
            id: "prom-cash",
            family: .recurringClaimRight,
            issuer: "招商银行",
            title: offer.title,
            valueDisplay: "¥10",
            linkedOfferId: offer.id,
            periodKey: period,
            rewardMetadata: RewardMetadata(rewardKind: .cashCredit, amountMinorUnits: 1000, amountUnit: .cny),
            state: .promised,
            createdAt: t0
        )
        let reversal = EntitlementRecord(
            id: "rev-cash",
            family: .recurringClaimRight,
            issuer: "招商银行",
            title: "冲回 · \(offer.title)",
            valueDisplay: "-¥10",
            linkedOfferId: offer.id,
            periodKey: period,
            rewardMetadata: RewardMetadata(rewardKind: .cashCredit, amountMinorUnits: -1000, amountUnit: .cny),
            state: .credited,
            createdAt: t1
        )
        _ = try h.wallet.grantEntitlements([promise, reversal], now: t1)
        #expect(try h.wallet.fetchEntitlement(id: promise.id)?.state == .promised)

        // A genuine positive cash credit later closes the promised reward cleanly.
        let positive = EntitlementRecord(
            id: "pos-cash",
            family: .recurringClaimRight,
            issuer: "招商银行",
            title: offer.title,
            valueDisplay: "¥10",
            linkedOfferId: offer.id,
            periodKey: period,
            rewardMetadata: RewardMetadata(rewardKind: .cashCredit, amountMinorUnits: 1000, amountUnit: .cny),
            state: .credited,
            createdAt: t2
        )
        _ = try h.wallet.grantEntitlements([positive], now: t2)
        let closed = try #require(try h.wallet.fetchEntitlement(id: promise.id))
        #expect(closed.state == .fulfilled)
        #expect(closed.rewardMetadata.fulfilledByIds == [positive.id])
    }

    // MARK: - Defect 8: Soft-delete, restore, batch purge, and needsCorrection reopen/reconcile fulfilled rewards

    @Test("D8: Deleting, restoring, purging, or re-scoping a fulfilling voucher reconciles auto-closed rewards cleanly")
    func deleteRestorePurgeAndRescopeReconcilesFulfilledRewards() throws {
        // 8a: softDelete -> reopens claim; restore -> re-closes; softDelete + emptyTrash -> stays reopened.
        do {
            let h = try Harness()
            let offer = try makeOffer(h)
            let claim = EntitlementRecord(
                id: "claim-1", family: .recurringClaimRight, issuer: "招商银行", title: offer.title,
                valueDisplay: "¥20", linkedOfferId: offer.id, periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
                state: .claimable, createdAt: t0
            )
            let voucher = EntitlementRecord(
                id: "vouch-1", family: .voucherInstance, issuer: "招商银行", title: offer.title,
                valueDisplay: "¥20", credentialCode: "V-20", linkedOfferId: offer.id, periodKey: period,
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
                state: .available, createdAt: t1
            )
            _ = try h.wallet.grantEntitlements([claim, voucher], now: t1)
            #expect(try h.wallet.fetchEntitlement(id: claim.id)?.state == .fulfilled)

            _ = try h.wallet.softDeleteEntitlement(id: voucher.id, now: t2)
            let reopened = try #require(try h.wallet.fetchEntitlement(id: claim.id))
            #expect(reopened.state == .claimable)
            #expect(reopened.rewardMetadata.fulfilledByIds == nil)

            _ = try h.wallet.restoreEntitlement(id: voucher.id, now: t2)
            #expect(try h.wallet.fetchEntitlement(id: claim.id)?.state == .fulfilled)

            _ = try h.wallet.softDeleteEntitlement(id: voucher.id, now: t2)
            _ = try h.offers.emptyTrash(now: t3)
            #expect(try h.wallet.fetchEntitlement(id: claim.id)?.state == .claimable)
        }

        // 8b: needsCorrection moving a fulfilling voucher to 2026-11 reopens 2026-12 claim and fulfills 2026-11 claim on confirm.
        do {
            let h = try Harness()
            let offer = try makeOffer(h)
            let claimDec = EntitlementRecord(
                id: "claim-dec", family: .recurringClaimRight, issuer: "招商银行", title: offer.title,
                valueDisplay: "¥20", linkedOfferId: offer.id, periodKey: "2026-12",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
                state: .claimable, createdAt: t0
            )
            _ = try h.wallet.grantEntitlements([claimDec], now: t0)
            _ = try h.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", now: t0)

            let src = try makeSource(h, id: "s-move", text: "冬日达标礼 11月已发放20元券", receivedAt: t1)
            let initial = FactReadItem(
                src: "B1", category: .awardDelivered, polarity: .confirmed,
                issuer: "招行", campaignName: offer.title, summary: "20元券",
                amount: 20, unit: .cny, rewardKind: .voucher
            )
            _ = try h.sources.commitFacts([.init(fact: initial, target: offer)], source: src, now: t1)
            #expect(try h.wallet.fetchEntitlement(id: claimDec.id)?.state == .fulfilled)

            let claimNov = EntitlementRecord(
                id: "claim-nov", family: .recurringClaimRight, issuer: "招商银行", title: offer.title,
                valueDisplay: "¥20", linkedOfferId: offer.id, periodKey: "2026-11",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
                state: .claimable, createdAt: "2026-11-05T09:00:00Z"
            )
            _ = try h.wallet.grantEntitlements([claimNov], now: t1)

            // Reanalysis discovers explicit period 2026-11 -> needsCorrection reopens 2026-12 claim and clears stale fulfillsIds.
            let corrected = FactReadItem(
                src: "B1", category: .awardDelivered, polarity: .confirmed,
                issuer: "招行", campaignName: offer.title, summary: "20元券",
                amount: 20, unit: .cny, period: "2026-11", rewardKind: .voucher
            )
            _ = try recommit(h, plans: [.init(fact: corrected, target: offer)], source: src, now: t2)
            #expect(try h.wallet.fetchEntitlement(id: claimDec.id)?.state == .claimable)

            let pending = try #require(try h.sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
            _ = try h.sources.confirmPendingCampaignFact(
                sourceId: src.id, pending: pending, offer: offer, periodKey: "2026-11", now: t3
            )
            #expect(try h.wallet.fetchEntitlement(id: claimNov.id)?.state == .fulfilled)
            #expect(try h.wallet.fetchEntitlement(id: claimDec.id)?.state == .claimable)
        }
    }

    // MARK: - Defect 9: Multi-card reconcileRewardScope isolation & unlinkedHoldingIds protection

    @Test("D9: Multi-card nil==nil never cross-closes; deleted card's voucher is never hijacked or cross-closed by another card")
    func multiCardAndUnlinkedHoldingProtection() throws {
        let h = try Harness()
        let offer = try makeOffer(h)
        _ = try h.wallet.saveHolding(HoldingRecord(id: "cardA", kind: .card, institution: "招商银行", name: "A", last4: "1111"), now: t0)
        _ = try h.wallet.saveHolding(HoldingRecord(id: "cardB", kind: .card, institution: "招商银行", name: "B", last4: "2222"), now: t0)

        // 9a: Before any participation exists (all linkedParticipationId == nil), D(cardA) + D(cardB) must not close unscoped C.
        let claimUnscoped = EntitlementRecord(
            id: "c-unscoped", family: .recurringClaimRight, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥10", linkedOfferId: offer.id, periodKey: "2026-10",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
            state: .claimable, createdAt: t0
        )
        let dCardA = EntitlementRecord(
            id: "d-cardA", family: .voucherInstance, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥10", credentialCode: "CA-1", linkedHoldingIds: ["cardA"],
            linkedOfferId: offer.id, periodKey: "2026-10",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
            state: .available, createdAt: t1
        )
        let dCardB = EntitlementRecord(
            id: "d-cardB", family: .voucherInstance, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥20", credentialCode: "CB-1", linkedHoldingIds: ["cardB"],
            linkedOfferId: offer.id, periodKey: "2026-10",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 2000, amountUnit: .cny),
            state: .available, createdAt: t1
        )
        _ = try h.wallet.grantEntitlements([claimUnscoped, dCardA, dCardB], now: t1)
        #expect(try h.wallet.fetchEntitlement(id: claimUnscoped.id)?.state == .claimable)

        // 9b + 9c: Card B is deleted (leaving unlinkedHoldingIds = ["cardB"]).
        // Enrolling Card A must NOT hijack Card B's historical voucher or cross-close Card B's historical claim.
        let claimCardB = EntitlementRecord(
            id: "c-hist-B", family: .recurringClaimRight, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥30", linkedHoldingIds: ["cardB"],
            linkedOfferId: offer.id, periodKey: "2026-11",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 3000, amountUnit: .cny),
            state: .claimable, createdAt: t0
        )
        let orphanVoucherB = EntitlementRecord(
            id: "v-hist-B", family: .voucherInstance, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥40", credentialCode: "HIST-B", linkedHoldingIds: ["cardB"],
            linkedOfferId: offer.id, periodKey: "2026-11",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 4000, amountUnit: .cny),
            state: .available, createdAt: t0
        )
        _ = try h.wallet.grantEntitlements([claimCardB, orphanVoucherB], now: t0)
        try h.wallet.deleteHolding(id: "cardB", now: t1)

        _ = try h.wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-11", subjectHoldingId: "cardA", now: t1)
        let deliverCardA = EntitlementRecord(
            id: "d-nov-A", family: .voucherInstance, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥30", credentialCode: "NOV-A", linkedHoldingIds: ["cardA"],
            linkedOfferId: offer.id, periodKey: "2026-11",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 3000, amountUnit: .cny),
            state: .available, createdAt: t2
        )
        _ = try h.wallet.grantEntitlements([deliverCardA], now: t2)

        let reloadedOrphan = try #require(try h.wallet.fetchEntitlement(id: orphanVoucherB.id))
        #expect(reloadedOrphan.linkedParticipationId == nil)
        #expect(reloadedOrphan.linkedHoldingIds.isEmpty)
        #expect(reloadedOrphan.unlinkedHoldingIds == ["cardB"])
        #expect(try h.wallet.fetchEntitlement(id: claimCardB.id)?.state == .claimable)
    }

    // MARK: - Defect 10: Expired voucher preserves closure; untagged e-card never closes cashCredit

    @Test("D10: Expiring a delivered voucher keeps its claim fulfilled; untagged e-card never closes a cashCredit promise")
    func expiredVoucherAndUntaggedECardIsolation() throws {
        let h = try Harness()
        let offer = try makeOffer(h)

        // 10a: Expired delivered voucher still counts as delivered.
        let claim = EntitlementRecord(
            id: "c-exp", family: .recurringClaimRight, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥15", linkedOfferId: offer.id, periodKey: "2026-11",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1500, amountUnit: .cny),
            state: .claimable, createdAt: t0
        )
        let delivered = EntitlementRecord(
            id: "v-exp", family: .voucherInstance, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥15", credentialCode: "EXP-15", linkedOfferId: offer.id, periodKey: "2026-11",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1500, amountUnit: .cny),
            state: .available, createdAt: t1
        )
        _ = try h.wallet.grantEntitlements([claim, delivered], now: t1)
        #expect(try h.wallet.fetchEntitlement(id: claim.id)?.state == .fulfilled)

        let loadedVoucher = try #require(try h.wallet.fetchEntitlement(id: delivered.id))
        _ = try h.wallet.updateEntitlementFields(
            entitlementId: delivered.id, patch: EntitlementFieldPatch(state: .expired), basedOn: loadedVoucher, now: t2
        )
        try h.db.writer.write { db in
            try WalletRepository.reconcileRewards(offerId: offer.id, periodKey: "2026-11", now: t2, in: db)
        }
        #expect(try h.wallet.fetchEntitlement(id: claim.id)?.state == .fulfilled)

        // 10b: Untagged JD E-card (.voucherInstance, rewardKind == nil, credentialCode == nil) never closes .cashCredit promise.
        let cashPromise = EntitlementRecord(
            id: "p-cash", family: .recurringClaimRight, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥50", linkedOfferId: offer.id, periodKey: period,
            rewardMetadata: RewardMetadata(rewardKind: .cashCredit, amountMinorUnits: 5000, amountUnit: .cny),
            state: .promised, createdAt: t0
        )
        let jdECard = EntitlementRecord(
            id: "v-ecard", family: .voucherInstance, issuer: "招商银行", title: "京东E卡",
            valueDisplay: "¥50", linkedOfferId: offer.id, periodKey: period,
            rewardMetadata: RewardMetadata(rewardKind: nil, amountMinorUnits: 5000, amountUnit: .cny),
            state: .available, createdAt: t1
        )
        _ = try h.wallet.grantEntitlements([cashPromise, jdECard], now: t1)
        #expect(try h.wallet.fetchEntitlement(id: cashPromise.id)?.state == .promised)
    }

    // MARK: - Defect 11: Multi-group same-block trash restore isolation

    @Test("D11: Restoring a trashed voucher from one group never overwrites an unrelated voucher group sharing the same issuanceBatchId")
    func multiGroupSameBlockRestorePreservesSiblingGroup() throws {
        let h = try Harness()
        let batch = "src-multi:B1"
        let groupA = RewardMetadata.VoucherGroup(
            revision: 1, members: ["a1", "a2"], codes: ["CA1", "CA2"], assignments: ["a1": "CA1", "a2": "CA2"]
        )
        let groupB = RewardMetadata.VoucherGroup(
            revision: 5, members: ["b1", "b2"], codes: ["CB1", "CB2"], assignments: ["b1": "CB1", "b2": "CB2"]
        )
        var a1 = EntitlementRecord(id: "a1", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "¥10", issuanceBatchId: batch, state: .available, createdAt: t0)
        var a2 = EntitlementRecord(id: "a2", family: .voucherInstance, issuer: "招商银行", title: "咖啡券", valueDisplay: "¥10", issuanceBatchId: batch, state: .available, createdAt: t0)
        var b1 = EntitlementRecord(id: "b1", family: .voucherInstance, issuer: "招商银行", title: "餐饮券", valueDisplay: "¥50", issuanceBatchId: batch, state: .available, createdAt: t0)
        var b2 = EntitlementRecord(id: "b2", family: .voucherInstance, issuer: "招商银行", title: "餐饮券", valueDisplay: "¥50", issuanceBatchId: batch, state: .available, createdAt: t0)
        a1.rewardMetadata.voucherGroup = groupA
        a2.rewardMetadata.voucherGroup = groupA
        b1.rewardMetadata.voucherGroup = groupB
        b2.rewardMetadata.voucherGroup = groupB
        _ = try h.wallet.grantEntitlements([a1, a2, b1, b2], now: t0)

        _ = try h.wallet.softDeleteEntitlement(id: "a1", now: t1)
        _ = try h.wallet.restoreEntitlement(id: "a1", now: t2)

        let active = Dictionary(uniqueKeysWithValues: try h.wallet.fetchActiveEntitlements().map { ($0.id, $0) })
        #expect(active["a1"]?.credentialCode == "CA1")
        #expect(active["a2"]?.credentialCode == "CA2")
        #expect(active["a1"]?.rewardMetadata.voucherGroup?.members == ["a1", "a2"])
        #expect(active["a2"]?.rewardMetadata.voucherGroup?.members == ["a1", "a2"])
        #expect(active["b1"]?.credentialCode == "CB1")
        #expect(active["b2"]?.credentialCode == "CB2")
        #expect(active["b1"]?.rewardMetadata.voucherGroup?.members == ["b1", "b2"])
        #expect(active["b2"]?.rewardMetadata.voucherGroup?.members == ["b1", "b2"])
    }

    // MARK: - Defect 12: Partial delete / purge + replay of ungrouped batch codes preserves Strict 1A

    @Test("D12: Partial soft-delete or purge of an ungrouped 2-voucher batch preserves 1A pairing on 2-code replay", arguments: [false, true])
    func partialDeleteOrPurgeOfUngroupedBatchPreservesStrict1A(_ purge: Bool) throws {
        let h = try Harness()
        let offer = try makeOffer(h)
        let src = try makeSource(h, id: "s-batch2", text: "冬日达标礼 已发放2张10元券，券码CODE_A、CODE_B")
        let batchFact = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed,
            issuer: "招行", campaignName: offer.title, summary: "10元券",
            quantity: 2, amount: 10, unit: .cny, period: period, rewardKind: .voucher
        )
        _ = try h.sources.commitFacts([.init(fact: batchFact, target: offer)], source: src, now: t1)
        let initial = try h.wallet.fetchActiveEntitlements().sorted { $0.id < $1.id }
        #expect(initial.count == 2)

        if purge {
            try h.wallet.purgeEntitlement(id: initial[1].id, now: t2)
        } else {
            _ = try h.wallet.softDeleteEntitlement(id: initial[1].id, now: t2)
        }

        let codePlans = ["CODE_A", "CODE_B"].map { code in
            SourceRepository.FactPlan(
                fact: FactReadItem(
                    src: "B1", category: .awardDelivered, polarity: .confirmed,
                    issuer: "招行", campaignName: offer.title, summary: "10元券",
                    quantity: 1, amount: 10, unit: .cny, credentialCode: code, period: period, rewardKind: .voucher
                ),
                target: offer
            )
        }
        _ = try recommit(h, plans: codePlans, source: src, now: t3)

        let survivors = try h.wallet.fetchActiveEntitlements()
        #expect(survivors.count == 1)
        #expect(survivors[0].id == initial[0].id)
        #expect(survivors[0].credentialCode == nil)
        #expect(survivors[0].rewardMetadata.pairing?.entitlementIDs == [initial[0].id])
        #expect(survivors[0].rewardMetadata.pairing?.codes == ["CODE_A", "CODE_B"])
    }

    // MARK: - Defect 13: retiredVoucherGroupHost scope + non-misbinding + locked state preservation

    @Test("D13: retiredVoucherGroupHost respects period/card scope, retires duplicate SMS cleanly without misbinding, and merge respects locked state")
    func retiredHostScopingNoMisbindAndLockedState() throws {
        let h = try Harness()
        let offer = try makeOffer(h)
        _ = try h.wallet.saveHolding(HoldingRecord(id: "c1", kind: .card, institution: "招商银行", name: "C1", last4: "1111"), now: t0)
        _ = try h.wallet.saveHolding(HoldingRecord(id: "c2", kind: .card, institution: "招商银行", name: "C2", last4: "2222"), now: t0)

        let survivor = EntitlementRecord(
            id: "surv-b", family: .voucherInstance, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥10", linkedHoldingIds: ["c1"], linkedOfferId: offer.id,
            periodKey: "2026-11", issuanceBatchId: "orig:B1",
            rewardMetadata: {
                var meta = RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny)
                meta.voucherGroup = RewardMetadata.VoucherGroup(
                    revision: 2, members: ["surv-b"], codes: ["CODE-B"],
                    assignments: ["surv-b": "CODE-B"], retiredCodes: ["CODE-A"]
                )
                return meta
            }(),
            state: .available, createdAt: t0
        )
        _ = try h.wallet.grantEntitlements([survivor], now: t0)

        // 13a-1: Same retired code on a different period (2026-12) or different card (c2) is allowed!
        let decVoucher = EntitlementRecord(
            originKey: "dec-a", family: .voucherInstance, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥10", credentialCode: "CODE-A", linkedHoldingIds: ["c1"],
            linkedOfferId: offer.id, periodKey: "2026-12", state: .available, createdAt: t1
        )
        let c2Voucher = EntitlementRecord(
            originKey: "nov-c2-a", family: .voucherInstance, issuer: "招商银行", title: offer.title,
            valueDisplay: "¥10", credentialCode: "CODE-A", linkedHoldingIds: ["c2"],
            linkedOfferId: offer.id, periodKey: "2026-11", state: .available, createdAt: t1
        )
        let allowed = try h.wallet.grantEntitlements([decVoucher, c2Voucher], now: t1)
        #expect(allowed.count == 2)

        // 13a-2: Duplicate SMS hitting the retired code in the SAME scope (2026-11, c1) retires cleanly without misbinding to surv-b.
        let dupSrc = try makeSource(h, id: "s-dup-ret", text: "冬日达标礼 尾号1111 11月已发券 CODE-A")
        let dupFact1 = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed,
            issuer: "招行", campaignName: offer.title, summary: "券 CODE-A",
            amount: 10, unit: .cny, credentialCode: "CODE-A", period: "2026-11", cardLast4: "1111", rewardKind: .voucher
        )
        _ = try h.sources.commitFacts([.init(fact: dupFact1, target: offer)], source: dupSrc, now: t1)
        let dupRF = try #require(try h.sources.receiptFacts(for: .source(dupSrc.id)).first)
        #expect(dupRF.decision == .retired)
        #expect(dupRF.entitlementIDs.isEmpty)

        // Replaying dupSrc with new expiry must NOT throw WriteConflict.stale("credential").
        let dupFact2 = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed,
            issuer: "招行", campaignName: offer.title, summary: "券 CODE-A",
            amount: 10, unit: .cny, credentialCode: "CODE-A", expiresAt: "2026-11-30",
            period: "2026-11", cardLast4: "1111", rewardKind: .voucher
        )
        _ = try recommit(h, plans: [.init(fact: dupFact2, target: offer)], source: dupSrc, now: t2)
        #expect(try h.wallet.fetchEntitlement(id: "surv-b")?.credentialCode == "CODE-B")

        // 13b: User-locked .used state with only a tombstoned .use log never regresses to .available on empty-ledger merge.
        let vLock = EntitlementRecord(
            originKey: "v-lock", family: .voucherInstance, issuer: "招商银行", title: "锁态券",
            valueDisplay: "¥10", credentialCode: "LOCK-STATE", state: .available, createdAt: t0
        )
        let savedLock = try #require(try h.wallet.grantEntitlements([vLock], now: t0).first)
        let useEntry = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t0, origin: .manualMac)
        _ = try h.wallet.recordEntitlementUse(entitlementId: savedLock.id, entry: useEntry, now: t0)
        let undoneLock = try h.wallet.softDeleteEntitlementLog(entitlementId: savedLock.id, logId: useEntry.id, now: t1)
        _ = try h.wallet.updateEntitlementFields(
            entitlementId: savedLock.id, patch: EntitlementFieldPatch(state: .used), basedOn: undoneLock, now: t1
        )
        // Re-grant same credential with empty ledger (e.g. duplicate SMS enrichment).
        let incomingEmptyLedger = EntitlementRecord(
            originKey: "v-lock-dup", family: .voucherInstance, issuer: "招商银行", title: "锁态券",
            valueDisplay: "¥10", credentialCode: "LOCK-STATE", expiresAt: "2026-12-31", state: .available, createdAt: t2
        )
        let merged = try #require(try h.wallet.grantEntitlements([incomingEmptyLedger], now: t2).first)
        #expect(merged.id == savedLock.id)
        #expect(merged.state == .used)
        #expect(merged.expiresAt == "2026-12-31")
    }

    // MARK: - Defect 14: Offer merge & split rolling batch migration, full reward reconciliation, pending split check & reassign participationID

    @Test("D14a: mergeOffers migrates rolling spend batches, resyncs consolidated spend, reconciles receipt-less periods, and reassigns participationID accurately")
    func mergeOffersMigratesRollingBatchesReconcilesAndReassigns() throws {
        let h = try Harness()
        let card = try h.wallet.saveHolding(HoldingRecord(id: "c1", kind: .card, institution: "中信银行", name: "中信卡", last4: "1111"), now: t0)
        let tiers = [
            SpendTier(threshold: ScaledQuantity(minorUnits: 200_000, unit: .cny), reward: "1点", rewardQuantity: ScaledQuantity(minorUnits: 100, unit: .points)),
            SpendTier(threshold: ScaledQuantity(minorUnits: 400_000, unit: .cny), reward: "2点", rewardQuantity: ScaledQuantity(minorUnits: 200, unit: .points)),
        ]
        let offerA = try makeOffer(h, id: "offer-m-a", issuer: "中信银行", title: "36+1活动A", planningRules: OfferPlanningRules(tiers: tiers))
        let offerB = try makeOffer(h, id: "offer-m-b", issuer: "中信银行", title: "36+1活动B", planningRules: OfferPlanningRules(tiers: tiers))

        let poolB = EntitlementRecord(
            id: "pool-m-b", family: .allowancePool, issuer: "中信银行", title: "36+1点数", valueDisplay: "0点",
            linkedHoldingIds: [card.id], linkedOfferId: offerB.id,
            rewardMetadata: RewardMetadata(rollingExpiryRule: RollingExpiryRule(grantSchedule: .nextMonthOnDay(1), expirySchedule: .nextMonthDay(5), unit: .points)),
            state: .available, createdAt: t0
        )
        _ = try h.wallet.grantEntitlements([poolB], now: t0)

        let pA = try h.wallet.enableTrackingAndReminders(offerId: offerA.id, periodKey: period, subjectHoldingId: card.id, now: t0)
        _ = try h.wallet.recordManualProgressWithRewards(
            ProgressSnapshot(label: "A baseline", value: ScaledQuantity(minorUnits: 200_000, unit: .cny), progressKind: .total, cutoffDate: CivilDate(year: 2026, month: 12, day: 5), origin: .manualMac, createdAt: t0),
            basedOn: pA, asOf: CivilDate(year: 2026, month: 12, day: 15), now: t1
        )
        var pB = try h.wallet.enableTrackingAndReminders(offerId: offerB.id, periodKey: period, subjectHoldingId: card.id, now: t0)
        pB = try h.wallet.recordManualProgressWithRewards(
            ProgressSnapshot(label: "B baseline", value: ScaledQuantity(minorUnits: 0, unit: .cny), progressKind: .total, cutoffDate: CivilDate(year: 2026, month: 12, day: 1), origin: .manualMac, createdAt: "2026-12-01T08:00:00Z"),
            basedOn: pB, asOf: CivilDate(year: 2026, month: 12, day: 15), now: t0
        ).participation
        pB = try h.wallet.recordManualProgressWithRewards(
            ProgressSnapshot(label: "B delta", value: ScaledQuantity(minorUnits: 200_000, unit: .cny), progressKind: .delta, cutoffDate: CivilDate(year: 2026, month: 12, day: 10), origin: .manualMac, createdAt: t1),
            basedOn: pB, asOf: CivilDate(year: 2026, month: 12, day: 15), now: t1
        ).participation
        #expect(try h.wallet.fetchEntitlement(id: poolB.id)?.buckets.map(\.batchID) == ["spend:\(offerB.id):\(period):\(card.id)"])
        #expect(try h.wallet.fetchEntitlement(id: poolB.id)?.buckets.first?.quantity.minorUnits == 100)

        // Receipt-less claim on offerA and voucher on offerB in 2026-11 -> merge must reconcile 2026-11 even with zero ReceiptFacts!
        let claimNovA = EntitlementRecord(
            id: "c-nov-a", family: .recurringClaimRight, issuer: "中信银行", title: "满额券", valueDisplay: "¥10",
            linkedOfferId: offerA.id, periodKey: "2026-11",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
            state: .claimable, createdAt: t0
        )
        let deliverNovB = EntitlementRecord(
            id: "d-nov-b", family: .voucherInstance, issuer: "中信银行", title: "满额券", valueDisplay: "¥10",
            credentialCode: "NOV-MERGE", linkedOfferId: offerB.id, periodKey: "2026-11",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
            state: .available, createdAt: t1
        )
        _ = try h.wallet.grantEntitlements([claimNovA, deliverNovB], now: t1)

        // ReceiptFact on offerB with participationID == pB.id and empty holdingID == nil.
        let rfSrc = try makeSource(h, id: "s-rf-b", text: "36+1活动B 新增")
        try h.db.writer.write { db in
            var rf = ReceiptFact(
                source: rfSrc,
                review: PendingFactItem(
                    id: "rf-b-no-holding",
                    fact: FactReadItem(src: "B1", category: .progress, polarity: .confirmed, issuer: "中信银行", campaignName: offerB.title, summary: "新增", period: period),
                    createdAt: t1
                )
            )
            rf.decision = .applied
            rf.offerID = offerB.id
            rf.periodKey = period
            rf.holdingID = nil
            rf.participationID = pB.id
            try rf.insert(db)
        }

        _ = try h.offers.mergeOffers(sourceOfferId: offerB.id, into: offerA.id, now: t2)

        // Rolling batch migrated from offerB -> offerA AND consolidated ¥4000 -> 2 points!
        let migratedPool = try #require(try h.wallet.fetchEntitlement(id: poolB.id))
        #expect(migratedPool.buckets.map(\.batchID) == ["spend:\(offerA.id):\(period):\(card.id)"])
        #expect(migratedPool.buckets.first?.quantity.minorUnits == 200)
        #expect(migratedPool.ledger.contains { $0.originKey == "rolling-grant:spend:\(offerA.id):\(period):\(card.id)" && $0.deletedAt == nil })
        #expect(!migratedPool.ledger.contains { $0.originKey == "rolling-grant:spend:\(offerB.id):\(period):\(card.id)" })

        // Receipt-less 2026-11 claim reconciled to .fulfilled!
        #expect(try h.wallet.fetchEntitlement(id: claimNovA.id)?.state == .fulfilled)

        // ReceiptFact reassigned to card-scoped pA.id (NOT cardless participationID)!
        let reassignedRF = try #require(try h.sources.receiptFacts(for: .source(rfSrc.id)).first)
        #expect(reassignedRF.participationID == pA.id)
    }

    @Test("D14b: splitEvidence cleans staying rolling pools, migrates moving rolling batches, reconciles receipt-less periods, and inspects pending receipts")
    func splitEvidenceRollingCleanupReconciliationAndPendingGuard() throws {
        // 1. Staying rolling pool loses stale spend batch when its participation moves on split; receipt-less period reconciles.
        do {
            let h = try Harness()
            let card = try h.wallet.saveHolding(HoldingRecord(id: "c1", kind: .card, institution: "中信银行", name: "中信卡", last4: "1111"), now: t0)
            let tiers = [
                SpendTier(threshold: ScaledQuantity(minorUnits: 200_000, unit: .cny), reward: "1点", rewardQuantity: ScaledQuantity(minorUnits: 100, unit: .points))
            ]
            let origOffer = try h.offers.insertOffer(
                OfferRecord(
                    id: "offer-split-orig", issuer: "中信银行", title: "混合活动", benefit: "点数",
                    category: .taskCampaign, deadline: "2026-12-31",
                    planningRules: OfferPlanningRules(tiers: tiers),
                    evidence: [
                        OfferEvidence(sourceId: "src-stay", kind: .official, note: "中信保留活动", observedAt: t0),
                        OfferEvidence(sourceId: "src-move", kind: .official, note: "拆出活动", observedAt: t1),
                    ],
                    sourceIds: ["src-stay", "src-move"], publishedAt: t0, createdAt: t0
                )
            )
            let stayPool = EntitlementRecord(
                id: "stay-pool", family: .allowancePool, issuer: "中信银行", title: "保留池", valueDisplay: "0点",
                linkedHoldingIds: [card.id], linkedOfferId: origOffer.id,
                rewardMetadata: RewardMetadata(rollingExpiryRule: RollingExpiryRule(grantSchedule: .nextMonthOnDay(1), expirySchedule: .nextMonthDay(5), unit: .points)),
                state: .available, sourceIds: ["src-stay"], createdAt: t0
            )
            _ = try h.wallet.grantEntitlements([stayPool], now: t0)

            // Progress from src-move creates participation on origOffer and syncs spend batch onto stayPool.
            let moveSrc = try makeSource(h, id: "src-move", text: "混合活动 尾号1111 12月累计消费2000元", receivedAt: t1)
            let progFact = FactReadItem(
                src: "B1", category: .progress, polarity: .confirmed,
                issuer: "中信银行", campaignName: origOffer.title, summary: "累计2000",
                amount: 2000, unit: .cny, progressKind: .total, cutoffDate: "2026-12-10", period: period, cardLast4: "1111"
            )
            _ = try h.sources.commitFacts([.init(fact: progFact, target: origOffer)], source: moveSrc, now: t1)
            #expect(try h.wallet.fetchEntitlement(id: stayPool.id)?.buckets.map(\.batchID) == ["spend:\(origOffer.id):\(period):\(card.id)"])

            // Also add a moving rolling pool attributed exclusively to src-move with a spend batch.
            let movePool = EntitlementRecord(
                id: "move-pool", family: .allowancePool, issuer: "中信银行", title: "拆出池", valueDisplay: "1点",
                linkedHoldingIds: [card.id], linkedOfferId: origOffer.id,
                buckets: [
                    EntitlementBucket(
                        label: "12月达标",
                        quantity: ScaledQuantity(minorUnits: 100, unit: .points),
                        availableFrom: CivilDate(year: 2027, month: 1, day: 1),
                        expiresAt: CivilDate(year: 2027, month: 2, day: 5),
                        kind: .redeemableExpiry,
                        batchID: "spend:\(origOffer.id):\(period)"
                    )
                ],
                rewardMetadata: RewardMetadata(rollingExpiryRule: RollingExpiryRule(grantSchedule: .nextMonthOnDay(1), expirySchedule: .nextMonthDay(5), unit: .points)),
                logs: [
                    EntitlementLogEntry(
                        originKey: "rolling-grant:spend:\(origOffer.id):\(period)",
                        kind: .grant, deltaMinorUnits: 100, unit: .points,
                        effectiveAt: "2027-01-01T00:00:00Z", origin: .official, sourceId: "src-move", createdAt: t1
                    )
                ],
                state: .available, sourceIds: ["src-move"], createdAt: t1
            )
            _ = try h.wallet.grantEntitlements([movePool], now: t1)

            // Receipt-less competing claims in 2026-11: staying claim + moving claim + moving delivery.
            // Before split, two different-notification claims with one delivery stay open (ambiguous);
            // after split moves one claim + delivery together (with zero ReceiptFacts), splitOffer must reconcile 2026-11!
            let stayClaimNov = EntitlementRecord(
                id: "stay-claim-nov", family: .recurringClaimRight, issuer: "中信银行", title: "券", valueDisplay: "¥10",
                linkedOfferId: origOffer.id, periodKey: "2026-11", issuanceBatchId: "stay:B1",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .claimable, sourceIds: ["src-stay"], createdAt: "2026-11-01T09:00:00Z"
            )
            let moveClaimNov = EntitlementRecord(
                id: "move-claim-nov", family: .recurringClaimRight, issuer: "中信银行", title: "券", valueDisplay: "¥10",
                linkedOfferId: origOffer.id, periodKey: "2026-11", issuanceBatchId: "move:B1",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .claimable, sourceIds: ["src-move"], createdAt: "2026-11-02T09:00:00Z"
            )
            let moveDeliverNov = EntitlementRecord(
                id: "move-deliv-nov", family: .voucherInstance, issuer: "中信银行", title: "券", valueDisplay: "¥10",
                credentialCode: "SPLIT-NOV", linkedOfferId: origOffer.id, periodKey: "2026-11", issuanceBatchId: "move:B2",
                rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 1000, amountUnit: .cny),
                state: .available, sourceIds: ["src-move"], createdAt: "2026-11-03T09:00:00Z"
            )
            _ = try h.wallet.grantEntitlements([stayClaimNov, moveClaimNov, moveDeliverNov], now: t1)
            #expect(try h.wallet.fetchEntitlement(id: moveClaimNov.id)?.state == .claimable)

            let (_, splitOff) = try h.offers.splitEvidence(from: origOffer.id, sourceIds: ["src-move"], newTitle: "拆出活动", now: t2)

            // Receipt-less 2026-11 claim on splitOff reconciled to .fulfilled while staying claim remains .claimable!
            #expect(try h.wallet.fetchEntitlement(id: moveClaimNov.id)?.state == .fulfilled)
            #expect(try h.wallet.fetchEntitlement(id: stayClaimNov.id)?.state == .claimable)

            // Staying pool's stale spend batch for moved period is cleaned up!
            let refreshedStayPool = try #require(try h.wallet.fetchEntitlement(id: stayPool.id))
            #expect(refreshedStayPool.buckets.isEmpty)
            #expect(refreshedStayPool.ledger.allSatisfy { $0.deletedAt != nil })

            // Moving pool's spend batch is migrated to splitOff.id!
            let refreshedMovePool = try #require(try h.wallet.fetchEntitlement(id: movePool.id))
            #expect(refreshedMovePool.linkedOfferId == splitOff.id)
            #expect(refreshedMovePool.buckets.map(\.batchID) == ["spend:\(splitOff.id):\(period)"])
            #expect(refreshedMovePool.ledger.contains { $0.originKey == "rolling-grant:spend:\(splitOff.id):\(period)" && $0.deletedAt == nil })
        }

        // 2. splitEvidence inspects .pending receipts holding participationID and blocks ambiguous split.
        do {
            let h = try Harness()
            let origOffer = try h.offers.insertOffer(
                OfferRecord(
                    id: "offer-split-pend", issuer: "招商银行", title: "共有活动", benefit: "¥10",
                    category: .taskCampaign, deadline: "2026-12-31",
                    evidence: [
                        OfferEvidence(sourceId: "src-a", kind: .official, note: "源A", observedAt: t0),
                        OfferEvidence(sourceId: "src-b", kind: .official, note: "源B", observedAt: t1),
                    ],
                    sourceIds: ["src-a", "src-b"], publishedAt: t0, createdAt: t0
                )
            )
            let srcA = try makeSource(h, id: "src-a", text: "共有活动 12月报名成功", receivedAt: t0)
            let srcB = try makeSource(h, id: "src-b", text: "共有活动 12月新增100元", receivedAt: t1)
            let enrollA = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招行", campaignName: origOffer.title, summary: "报名", period: period)
            _ = try h.sources.commitFacts([.init(fact: enrollA, target: origOffer)], source: srcA, now: t0)
            let part = try #require(try h.wallet.fetchParticipation(offerId: origOffer.id, periodKey: period))

            // Insert a .pending receipt from src-b holding participationID == part.id (e.g. protected explicitScope correction).
            try h.db.writer.write { db in
                var rf = ReceiptFact(
                    source: srcB,
                    review: PendingFactItem(
                        id: "pending-part-ref",
                        fact: FactReadItem(src: "B1", category: .progress, polarity: .confirmed, issuer: "招行", campaignName: origOffer.title, summary: "新增100", amount: 100, unit: .cny, period: period),
                        candidateOfferIds: [origOffer.id],
                        createdAt: t1
                    )
                )
                rf.decision = .pending
                rf.review.correction = .explicitScope
                rf.offerID = origOffer.id
                rf.periodKey = period
                rf.participationID = part.id
                try rf.insert(db)
            }

            #expect(throws: OfferRepositoryError.splitAmbiguousPersonalEffects(participationIds: [part.id], entitlementIds: [])) {
                try h.offers.splitEvidence(from: origOffer.id, sourceIds: ["src-b"], newTitle: "拆出B", now: t2)
            }
        }
    }
}
