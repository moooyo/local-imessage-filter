import Foundation
import Testing
@testable import DealRadarCore

@Suite("Reward lifecycle closure, cash credit non-voucher, idempotency, and progress separation")
struct RewardLifecycleAndProgressTests {
    private let t0 = "2026-12-01T00:00:00Z"
    private let t1 = "2026-12-18T01:00:00Z"
    private let t2 = "2026-12-19T10:00:00Z"
    private let tz = TimeZone(identifier: "Asia/Shanghai")!

    private func makeSource(id: String, text: String, receivedAt: String = "2026-12-18T10:00:00Z") -> SourceRecord {
        SourceRecord(
            id: id,
            kind: .messages,
            streamKey: "synthetic",
            upstreamId: id,
            receivedAt: receivedAt,
            rawText: text,
            blocks: [SourceBlock(id: "B1", author: "bank", text: text)]
        )
    }

    private func seedOffer(_ repo: OfferRepository, id: String = "offer-a", title: String = "Coffee") throws {
        try repo.insertOffer(
            OfferRecord(
                id: id,
                issuer: "招商银行",
                title: title,
                benefit: "¥10",
                category: .taskCampaign,
                deadline: "2026-12-31",
                publishedAt: t0,
                createdAt: t0,
                aiUpdatedAt: t0
            )
        )
    }

    @Test("Reworded summary on same anchor stays idempotent; distinct codes stay separate; repeated unique code merges safely")
    func testIdempotencyDistinctCodesAndUniqueCredentialDedup() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)
        try seedOffer(offerRepo)
        try seedOffer(offerRepo, id: "offer-b", title: "Cinema")

        let source = makeSource(id: "s-reword", text: "Coffee 新增消费 500 元。已到账一张10元券")

        // 1. Reworded progress & uncoded voucher on the same (sourceId, anchor) produce identical origin keys.
        let p1 = FactReadItem(src: "B1", category: .progress, polarity: .confirmed, issuer: "招行", campaignName: "Coffee", summary: "Coffee 新增消费 500 元", amount: 500, unit: .cny, progressKind: .delta, period: "2026-12")
        let p2 = FactReadItem(src: "B1", category: .progress, polarity: .confirmed, issuer: "招行", campaignName: "Coffee", summary: "Coffee 本次累计新增 500 元", amount: 500, unit: .cny, progressKind: .delta, period: "2026-12")
        guard case .recordProgress(let snap1) = EvidenceGuard.validateFact(p1, source: source, match: .selected("offer-a")),
              case .recordProgress(let snap2) = EvidenceGuard.validateFact(p2, source: source, match: .selected("offer-a")) else {
            Issue.record("Expected progress decisions")
            return
        }
        #expect(snap1.originKey == snap2.originKey)
        #expect(snap1.id == snap2.id)
        let sources = SourceRepository(container: db)
        let msg = try sources.captureSource(source)
        let campaign = try #require(try offerRepo.fetchOffer(id: "offer-a"))
        _ = try sources.commitFacts([.init(fact: p1, target: campaign), .init(fact: p2, target: campaign)],
                                     source: msg, now: t1)
        let part = try #require(try wallet.fetchParticipation(offerId: campaign.id, periodKey: "2026-12"))
        #expect(part.logs.count == 1)

        let v1 = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "Coffee", summary: "Coffee 已到账一张10元券", quantity: 1, amount: 10, unit: .cny, period: "2026-12")
        let v2 = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "Coffee", summary: "Coffee 发放10元代金券", quantity: nil, amount: 10, unit: .cny, period: "2026-12")
        guard case .grantEntitlements(let g1) = EvidenceGuard.validateFact(v1, source: source, match: .selected("offer-a")),
              case .grantEntitlements(let g2) = EvidenceGuard.validateFact(v2, source: source, match: .selected("offer-a")) else {
            Issue.record("Expected voucher grants")
            return
        }
        #expect(g1.map(\.originKey) == g2.map(\.originKey))
        _ = try wallet.grantEntitlements(g1, now: t1)
        _ = try wallet.grantEntitlements(g2, now: t1)
        #expect(try wallet.fetchActiveEntitlements().count == 1)

        // 2. Two distinct credential codes in one source remain independent.
        let codeSrc = makeSource(id: "s-codes", text: "Coffee 已发放两张券 SYN-1 和 SYN-2")
        let c1 = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "Coffee", summary: "券1", amount: 10, unit: .cny, credentialCode: "SYN-1", period: "2026-12")
        let c2 = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "Coffee", summary: "券2", amount: 10, unit: .cny, credentialCode: "SYN-2", period: "2026-12")
        guard case .grantEntitlements(let cg1) = EvidenceGuard.validateFact(c1, source: codeSrc, match: .selected("offer-a")),
              case .grantEntitlements(let cg2) = EvidenceGuard.validateFact(c2, source: codeSrc, match: .selected("offer-a")) else {
            Issue.record("Expected distinct coded grants")
            return
        }
        let granted1 = try wallet.grantEntitlements(cg1 + cg2, now: t1)
        #expect(granted1.count == 2)

        // Mark SYN-1 used, then replay the exact same unique credential from a second source.
        let usedEntry = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t1, origin: .manualMac, createdAt: t1)
        _ = try wallet.recordEntitlementUse(entitlementId: granted1[0].id, entry: usedEntry, now: t1)

        let repeatSrc = makeSource(id: "s-codes-repeat", text: "提醒：您的Coffee券码 SYN-1 已发放", receivedAt: t2)
        guard case .grantEntitlements(let repeatGrant) = EvidenceGuard.validateFact(c1, source: repeatSrc, match: .selected("offer-a")) else {
            Issue.record("Expected repeat coded grant")
            return
        }
        let merged = try wallet.grantEntitlements(repeatGrant, now: t2)
        #expect(merged.count == 1)
        #expect(merged[0].id == granted1[0].id)
        #expect(merged[0].state == .used)
        #expect(merged[0].sourceIds == ["s-codes", "s-codes-repeat"])
        #expect(try wallet.fetchActiveEntitlements().filter { $0.credentialCode == "SYN-1" }.count == 1)

        // 3. Same code on a conflicting offer is NOT silently merged (conservative handling).
        let conflictSrc = makeSource(id: "s-conflict", text: "Cinema 券码 SYN-2")
        let conflictFact = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "Cinema", summary: "Cinema券", amount: 10, unit: .cny, credentialCode: "SYN-2", period: "2026-12")
        guard case .grantEntitlements(let conflictGrant) = EvidenceGuard.validateFact(conflictFact, source: conflictSrc, match: .selected("offer-b")) else {
            Issue.record("Expected conflict grant")
            return
        }
        let conflictPersisted = try wallet.grantEntitlements(conflictGrant, now: t2)
        #expect(conflictPersisted[0].id != granted1[1].id)
    }

    @Test("Confirmed cash credit records historical credited outcome with zero vouchers and cannot be redeemed")
    func testCashCreditIsNotAVoucher() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)
        try seedOffer(offerRepo)

        // Promised cashback followed by confirmed cash credit (without explicit rewardKind on the delivery fact).
        let promiseSrc = makeSource(id: "s-cash-p", text: "Coffee 现金返还10元，最迟2026-12-22入账")
        let promiseFact = FactReadItem(
            src: "B1", category: .awardPromised, polarity: .expectedFuture,
            issuer: "招行", campaignName: "Coffee", summary: "Coffee 现金返还10元，最迟12月22日入账",
            amount: 10, unit: .cny, period: "2026-12", rewardKind: .cashCredit, payoutDeadline: "2026-12-22"
        )
        guard case .grantEntitlements(let promised) = EvidenceGuard.validateFact(promiseFact, source: promiseSrc, match: .selected("offer-a")) else {
            Issue.record("Expected promised cash credit")
            return
        }
        let savedPromise = try wallet.grantEntitlements(promised, now: t1)
        #expect(savedPromise[0].expectedPayoutDeadline == "2026-12-22")

        let creditSrc = makeSource(id: "s-cash-d", text: "Coffee 现金返还10元，已入信用卡账户", receivedAt: t2)
        let creditFact = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed,
            issuer: "招行", campaignName: "Coffee", summary: "Coffee 现金返还10元，已入信用卡账户",
            amount: 10, unit: .cny, period: "2026-12"
        )
        guard case .grantEntitlements(let credited) = EvidenceGuard.validateFact(creditFact, source: creditSrc, match: .selected("offer-a")) else {
            Issue.record("Expected cash credit record")
            return
        }
        let savedCredit = try wallet.grantEntitlements(credited, now: t2)
        #expect(savedCredit.count == 1)
        #expect(savedCredit[0].state == .credited)
        #expect(savedCredit[0].family != .voucherInstance)
        #expect(savedCredit[0].isCashCredit)
        #expect(!savedCredit[0].isRedeemableVoucher)
        #expect(savedCredit[0].expiresAt == nil)

        // Prior promised cashback is closed; zero vouchers, zero pending actions, zero reminders.
        let all = try wallet.fetchActiveEntitlements()
        #expect(all.filter { $0.family == .voucherInstance }.isEmpty)
        #expect(all.first(where: { $0.id == savedPromise[0].id })?.state == .fulfilled)
        let asof = ISO8601Timestamp.date(from: t1)!
        #expect(PendingActionPlanner.plan(offers: [], participations: [], entitlements: all, device: .mac, now: asof, localTimeZone: tz).items.isEmpty)
        #expect(CalendarPlanner.planReminders(offers: [], participations: [], entitlements: all, profile: UserProfileRecord(primaryReminderDevice: .both), device: .mac, syncEnabled: false, now: asof, localTimeZone: tz).isEmpty)

        // Cash credit cannot be redeemed via voucher use command.
        let useAttempt = EntitlementLogEntry(kind: .use, deltaMinorUnits: -100, unit: .count, effectiveAt: t2, origin: .manualMac, createdAt: t2)
        #expect(throws: WriteConflict.inactive) {
            try wallet.recordEntitlementUse(entitlementId: savedCredit[0].id, entry: useAttempt, now: t2)
        }

        // Contradictory cash_credit + credentialCode is conservatively rejected.
        let contradictory = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed,
            issuer: "招行", campaignName: "Coffee", summary: "返现",
            amount: 10, unit: .cny, credentialCode: "BAD-CODE", period: "2026-12", rewardKind: .cashCredit
        )
        if case .rejected(let reason) = EvidenceGuard.validateFact(contradictory, source: creditSrc, match: .selected("offer-a")) {
            #expect(reason == "ambiguous_cash_credit_with_credential_code")
        } else {
            Issue.record("Contradictory cash credit with credential code must be rejected")
        }
    }

    @Test("Reward stage loop closes claimable and promised stages, distinguishes official deadline from estimate, and stays conservative on ambiguity")
    func testRewardLifecycleClosurePayoutDeadlineAndConservativeIsolation() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)
        try seedOffer(offerRepo)

        let asof = ISO8601Timestamp.date(from: t1)!
        let profile = UserProfileRecord(primaryReminderDevice: .both)

        // 1. Claimable -> Promised (legacy expiresAt with explicit "最迟") -> Delivered.
        let claimSrc = makeSource(id: "s0", text: "Coffee 10元券可领取")
        let claimFact = FactReadItem(src: "B1", category: .claimUnlocked, polarity: .confirmed, issuer: "招行", campaignName: "Coffee", summary: "Coffee 10元券可领取", amount: 10, unit: .cny, expiresAt: "2026-12-24", period: "2026-12")
        guard case .grantEntitlements(let claimRecs) = EvidenceGuard.validateFact(claimFact, source: claimSrc, match: .selected("offer-a")) else {
            Issue.record("Expected claimable grant"); return
        }
        let savedClaim = try wallet.grantEntitlements(claimRecs, now: t1)
        let rowsAfterClaim = try wallet.fetchActiveEntitlements()
        #expect(PendingActionPlanner.plan(offers: [], participations: [], entitlements: rowsAfterClaim, device: .mac, now: asof, localTimeZone: tz).items.count == 1)

        // Add a second distinct ¥50 tier claimable right in the same period to verify tier isolation.
        let tier50 = EntitlementRecord(
            originKey: "s-tier50:B1:grant:claim_unlocked:tier50:0",
            family: .recurringClaimRight,
            issuer: "招商银行",
            title: "Coffee",
            valueDisplay: "¥50",
            linkedOfferId: "offer-a",
            periodKey: "2026-12",
            expiresAt: "2026-12-25",
            rewardMetadata: RewardMetadata(rewardKind: .voucher, amountMinorUnits: 5000, amountUnit: .cny),
            state: .claimable,
            sourceIds: ["s-tier50"],
            createdAt: t1,
            systemUpdatedAt: t1
        )
        _ = try wallet.grantEntitlements([tier50], now: t1)

        let promiseSrc = makeSource(id: "s1", text: "Coffee 10元券已领，最迟12月22日发放")
        let promiseFact = FactReadItem(src: "B1", category: .awardPromised, polarity: .expectedFuture, issuer: "招行", campaignName: "Coffee", summary: "Coffee 10元券已领，最迟12月22日发放", amount: 10, unit: .cny, expiresAt: "2026-12-22", period: "2026-12")
        guard case .grantEntitlements(let promiseRecs) = EvidenceGuard.validateFact(promiseFact, source: promiseSrc, match: .selected("offer-a")) else {
            Issue.record("Expected promised grant"); return
        }
        #expect(promiseRecs[0].expectedPayoutDeadline == "2026-12-22")
        #expect(promiseRecs[0].expiresAt == nil)
        let savedPromise = try wallet.grantEntitlements(promiseRecs, now: t1)

        #expect(try wallet.fetchEntitlement(id: savedClaim[0].id)?.state == .fulfilled)
        #expect(try wallet.fetchEntitlement(id: tier50.id)?.state == .claimable) // ¥50 tier untouched!
        let promiseReminders = CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: [savedPromise[0]],
            profile: profile, device: .mac, syncEnabled: false, now: asof, localTimeZone: tz
        ).map(\.offsetLabel).sorted()
        #expect(promiseReminders == ["d+1", "d+8"])

        let deliverSrc = makeSource(id: "s2", text: "Coffee 10元券已发放", receivedAt: t2)
        let deliverFact = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "Coffee", summary: "Coffee 10元券已发放", amount: 10, unit: .cny, credentialCode: "DEMO-1", expiresAt: "2027-01-20", period: "2026-12")
        guard case .grantEntitlements(let deliverRecs) = EvidenceGuard.validateFact(deliverFact, source: deliverSrc, match: .selected("offer-a")) else {
            Issue.record("Expected delivered grant"); return
        }
        _ = try wallet.grantEntitlements(deliverRecs, now: t2)

        #expect(try wallet.fetchEntitlement(id: savedPromise[0].id)?.state == .fulfilled)
        #expect(try wallet.fetchEntitlement(id: tier50.id)?.state == .claimable)
        let afterDeliveryAlerts = CalendarPlanner.planReminders(
            offers: [], participations: [],
            entitlements: try wallet.fetchActiveEntitlements().filter { $0.id != tier50.id },
            profile: profile, device: .mac, syncEnabled: false, now: asof, localTimeZone: tz
        ).map(\.kind)
        #expect(!afterDeliveryAlerts.contains(.overduePayoutCheck))

        // 2. Two ¥25 vouchers in one batch fulfill the ¥50 claim right while staying two independent vouchers.
        let batchSrc = makeSource(id: "s-two25", text: "Coffee 已发放两张25元券", receivedAt: t2)
        let b1 = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "Coffee", summary: "25元券A", amount: 25, unit: .cny, credentialCode: "V25-A", period: "2026-12")
        let b2 = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招行", campaignName: "Coffee", summary: "25元券B", amount: 25, unit: .cny, credentialCode: "V25-B", period: "2026-12")
        guard case .grantEntitlements(let bg1) = EvidenceGuard.validateFact(b1, source: batchSrc, match: .selected("offer-a")),
              case .grantEntitlements(let bg2) = EvidenceGuard.validateFact(b2, source: batchSrc, match: .selected("offer-a")) else {
            Issue.record("Expected batch grants"); return
        }
        let savedTwo = try wallet.grantEntitlements(bg1 + bg2, now: t2)
        #expect(savedTwo.count == 2)
        #expect(try wallet.fetchEntitlement(id: tier50.id)?.state == .fulfilled)

        // 3. Estimated payout time NEVER populates expectedPayoutDeadline or schedules overdue checks.
        let estSrc = makeSource(id: "s-est", text: "Coffee 10元券预计12月22日发放")
        let estFact = FactReadItem(
            src: "B1", category: .awardPromised, polarity: .expectedFuture,
            issuer: "招行", campaignName: "Coffee", summary: "预计12月22日发放",
            amount: 10, unit: .cny, period: "2026-12", payoutDeadline: "2026-12-22"
        )
        guard case .grantEntitlements(let estRecs) = EvidenceGuard.validateFact(estFact, source: estSrc, match: .selected("offer-a")) else {
            Issue.record("Expected estimated promised grant"); return
        }
        #expect(estRecs[0].expectedPayoutDeadline == nil)
        #expect(estRecs[0].rewardMetadata.estimatedPayoutDate == "2026-12-22")
        #expect(CalendarPlanner.planReminders(
            offers: [], participations: [], entitlements: estRecs,
            profile: profile, device: .mac, syncEnabled: false, now: asof, localTimeZone: tz
        ).isEmpty)

        // 4. Card-scoped (linkedParticipationId) isolation & out-of-order late claim closure.
        let cCard1 = EntitlementRecord(
            originKey: "card1-claim", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥20", linkedOfferId: "offer-a", linkedParticipationId: "part-1111",
            periodKey: "2027-01", state: .claimable, createdAt: t1, systemUpdatedAt: t1
        )
        let cCard2 = EntitlementRecord(
            originKey: "card2-claim", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥20", linkedOfferId: "offer-a", linkedParticipationId: "part-2222",
            periodKey: "2027-01", state: .claimable, createdAt: t1, systemUpdatedAt: t1
        )
        _ = try wallet.grantEntitlements([cCard1, cCard2], now: t1)
        let dCard1 = EntitlementRecord(
            originKey: "card1-deliver", family: .voucherInstance, issuer: "招行", title: "Coffee",
            valueDisplay: "¥20", credentialCode: "CARD1-V", linkedOfferId: "offer-a", linkedParticipationId: "part-1111",
            periodKey: "2027-01", state: .available, createdAt: t2, systemUpdatedAt: t2
        )
        _ = try wallet.grantEntitlements([dCard1], now: t2)
        #expect(try wallet.fetchEntitlement(id: cCard1.id)?.state == .fulfilled)
        #expect(try wallet.fetchEntitlement(id: cCard2.id)?.state == .claimable)

        // A second indistinguishable notification does not create another unit of payout capacity.
        let lateClaim = EntitlementRecord(
            originKey: "card1-late-claim", family: .recurringClaimRight, issuer: "招行", title: "Coffee",
            valueDisplay: "¥20", linkedOfferId: "offer-a", linkedParticipationId: "part-1111",
            periodKey: "2027-01", state: .claimable, createdAt: t1, systemUpdatedAt: t1
        )
        let savedLate = try wallet.grantEntitlements([lateClaim], now: t2)
        #expect(savedLate[0].state == .claimable)
        #expect(try wallet.fetchEntitlement(id: cCard1.id)?.state == .claimable)
        #expect(try wallet.fetchEntitlement(id: dCard1.id)?.rewardMetadata.fulfillsIds == nil)

        // A unique late claim still closes when the matching period has its own delivery.
        let delivery = EntitlementRecord(originKey: "feb-delivery", family: .voucherInstance,
            issuer: "招行", title: "Coffee", valueDisplay: "¥20", credentialCode: "FEB-V",
            linkedOfferId: "offer-a", linkedParticipationId: "feb-1111", periodKey: "2027-02",
            state: .available, createdAt: t2)
        _ = try wallet.grantEntitlements([delivery], now: t2)
        let feb = EntitlementRecord(originKey: "feb-claim", family: .recurringClaimRight,
            issuer: "招行", title: "Coffee", valueDisplay: "¥20", linkedOfferId: "offer-a",
            linkedParticipationId: "feb-1111", periodKey: "2027-02", state: .claimable, createdAt: t1)
        let closed = try #require(try wallet.grantEntitlements([feb], now: t2).first)
        #expect(closed.state == .fulfilled && closed.rewardMetadata.fulfilledByIds == [delivery.id])
    }

    @Test("Progress keeps cumulative totals, comparable deltas, incomparable deltas, remaining gaps, and achievements distinct")
    func testProgressKindPersistenceAndSeparation() throws {
        let total14 = ProgressSnapshot(
            originKey: "t-14", label: "截至12月14日消费 ¥2,400",
            value: ScaledQuantity(minorUnits: 240_000, unit: .cny),
            progressKind: .total, cutoffDate: CivilDate(year: 2026, month: 12, day: 14),
            origin: .official, sourceId: "s-t14", createdAt: "2026-12-14T10:00:00Z"
        )
        let delta15 = ProgressSnapshot(
            originKey: "d-15", label: "12月15日新增 ¥100",
            value: ScaledQuantity(minorUnits: 10_000, unit: .cny),
            progressKind: .delta, cutoffDate: CivilDate(year: 2026, month: 12, day: 15),
            origin: .official, sourceId: "s-d15", createdAt: "2026-12-15T10:00:00Z"
        )

        // Encoded JSON preserves `progressKind` explicitly.
        let encoded = CoreJSON.encode([total14, delta15])
        #expect(encoded.contains("\"progressKind\":\"total\""))
        #expect(encoded.contains("\"progressKind\":\"delta\""))

        // Comparable strictly-after delta adds ONCE even when retried, and headline label never stays stale "2400".
        let sum1 = BalanceCalculator.progressSummary(from: [total14, delta15, delta15])
        #expect(sum1.effectiveTotal?.minorUnits == 250_000)
        #expect(sum1.appliedDeltas.count == 1)
        #expect(sum1.incomparableDeltas.isEmpty)
        #expect(sum1.headline?.value?.minorUnits == 250_000)
        #expect(sum1.headline?.progressKind == .total)
        #expect(sum1.headline?.label.contains("2500") == true)
        #expect(sum1.headline?.label.contains("2,400") == false)

        // Newer confirmed cumulative total supersedes earlier delta instead of adding it again.
        let total16 = ProgressSnapshot(
            originKey: "t-16", label: "截至12月16日消费 ¥2,700",
            value: ScaledQuantity(minorUnits: 270_000, unit: .cny),
            progressKind: .total, cutoffDate: CivilDate(year: 2026, month: 12, day: 16),
            origin: .official, sourceId: "s-t16", createdAt: "2026-12-16T10:00:00Z"
        )
        let sum2 = BalanceCalculator.progressSummary(from: [total14, delta15, total16])
        #expect(sum2.effectiveTotal?.minorUnits == 270_000)
        #expect(sum2.appliedDeltas.isEmpty)
        #expect(sum2.incomparableDeltas.isEmpty)

        // Undated official total + undated official delta are incomparable: delta never overwrites total.
        let undatedTotal = ProgressSnapshot(
            originKey: "u-tot", label: "截至昨日消费2400元",
            value: ScaledQuantity(minorUnits: 240_000, unit: .cny),
            progressKind: .total, cutoffDate: nil, origin: .official, sourceId: "s0", createdAt: t0
        )
        let undatedDelta = ProgressSnapshot(
            originKey: "u-del", label: "今日新增100元",
            value: ScaledQuantity(minorUnits: 10_000, unit: .cny),
            progressKind: .delta, cutoffDate: nil, origin: .official, sourceId: "s1", createdAt: t1
        )
        let sumUndated = BalanceCalculator.progressSummary(from: [undatedTotal, undatedDelta])
        #expect(sumUndated.effectiveTotal?.minorUnits == 240_000)
        #expect(sumUndated.incomparableDeltas.count == 1)
        #expect(sumUndated.headline?.value?.minorUnits == 240_000)
        #expect(sumUndated.headline?.progressKind == .total)

        // Delta-only never poses as a cumulative total.
        let deltaOnly = ProgressSnapshot(
            originKey: "d-only", label: "新增消费 500 元",
            value: ScaledQuantity(minorUnits: 50_000, unit: .cny),
            progressKind: .delta, origin: .official, sourceId: "s-d", createdAt: t1
        )
        let sumDeltaOnly = BalanceCalculator.progressSummary(from: [deltaOnly])
        #expect(sumDeltaOnly.latestTotal == nil)
        #expect(sumDeltaOnly.effectiveTotal == nil)
        #expect(sumDeltaOnly.incomparableDeltas.count == 1)
        #expect(sumDeltaOnly.headline?.progressKind == .delta)

        // Remaining gap never fabricates an attained total; newer achievement advances headline without fabricating target.
        let gap = ProgressSnapshot(
            originKey: "g-1", label: "距达标还差 ¥600",
            value: ScaledQuantity(minorUnits: 60_000, unit: .cny),
            progressKind: .remainingGap, origin: .official, sourceId: "s-g", createdAt: t1
        )
        let sumGap = BalanceCalculator.progressSummary(from: [gap])
        #expect(sumGap.effectiveTotal == nil)
        #expect(sumGap.latestRemainingGap?.progressKind == .remainingGap)
        #expect(sumGap.headline?.isRemainingGap == true)

        let achieved = ProgressSnapshot(
            originKey: "a-1", label: "已达标", value: nil,
            progressKind: .achieved, cutoffDate: CivilDate(year: 2026, month: 12, day: 17),
            origin: .official, sourceId: "s-a", createdAt: "2026-12-17T10:00:00Z"
        )
        let sumAchieved = BalanceCalculator.progressSummary(from: [total14, delta15, achieved])
        #expect(sumAchieved.isAchieved)
        #expect(sumAchieved.effectiveTotal?.minorUnits == 250_000)
        #expect(sumAchieved.headline?.id == achieved.id)
        #expect(sumAchieved.headline?.value == nil)
    }
}
