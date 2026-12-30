import Testing
@testable import DealRadarCore

@Suite("Cross-channel transaction matching")
struct AutoSpendMatchingTests {
    private let day = CivilDate(year: 2026, month: 12, day: 23)

    private func notice(_ id: String, at time: String = "15:09", stream: String = "bank",
                        amount: Int = 200, merchant: String = "", balance: Int? = nil, refund: Bool = false) -> SourceRecord {
        let verb = refund ? "消费退款" : "消费"
        let footer = balance.map { "，可用额度：\($0).00元" } ?? ""
        let merchantLabel = merchant.isEmpty ? "" : "\n交易商户：\(merchant)"
        let sms = stream == "sms"
        let text = sms
            ? "【建设银行】您尾号1234的龙卡信用卡12月23日\(time)在支付宝-\(merchant.isEmpty ? "甲店" : merchant)\(verb)\(amount).00元"
            : "交易时间：12月23日 \(time)\n交易类型：尾号1234信用卡人民币\(verb)\n交易金额：\(amount).00元\(merchantLabel)"
        return SourceRecord(id: id, kind: sms ? .messages : .wxOfficial, streamKey: stream, upstreamId: id,
                            senderId: "中国建设银行", receivedAt: "2026-12-23T08:00:00Z", rawText: text + footer)
    }

    private func run(_ polls: [[SourceRecord]], count: Bool = false, baseline: Bool = false,
                     capture: Bool = true) throws -> ProgressSummary {
        let container = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: container)
        let card = HoldingRecord(id: "card", kind: .card, institution: "中国建设银行", name: "示例", last4: "1234")
        _ = try wallet.saveHolding(card)
        let tier = SpendTier(threshold: ScaledQuantity(minorUnits: 120_000, unit: count ? .count : .cny),
                             reward: "达标", rewardQuantity: ScaledQuantity(minorUnits: 100, unit: .points))
        let offer = OfferRecord(id: "job", issuer: card.institution, title: "达标", benefit: "奖励", category: .taskCampaign,
            planningRules: OfferPlanningRules(enrollmentMode: EnrollmentMode.none, enrollmentCycle: .monthly, tiers: [tier]),
            trackingState: .explicitTracked, publishedAt: "2026-12-01T00:00:00Z")
        _ = try OfferRepository(container: container).insertOffer(offer)
        let part = try wallet.enableTrackingAndReminders(offerId: offer.id, periodKey: "2026-12", subjectHoldingId: card.id,
                                                        reminderLevel: .off, now: offer.publishedAt)
        let pool = EntitlementRecord(family: .allowancePool, issuer: card.institution, title: "奖励", valueDisplay: "点数",
            linkedHoldingIds: [card.id], linkedOfferId: offer.id, rewardMetadata: .init(rollingExpiryRule: .init(
                grantSchedule: .nextMonthOnDay(3), expirySchedule: .daysAfterGrant(60), unit: .points)))
        if baseline {
            _ = try wallet.grantEntitlements([pool])
            let snap = ProgressSnapshot(label: "累计", value: ScaledQuantity(minorUnits: 100_000, unit: .cny),
                                        cutoffDate: day, origin: .manualMac, createdAt: "2026-12-23T07:00:00Z")
            try wallet.recordManualProgress(snap, basedOn: part, now: snap.createdAt)
        }
        let sources = SourceRepository(container: container)
        func sync(_ batch: [SourceRecord]) throws -> [WalletRepository.AutoSpendCommitItem] {
            try CardSpendProgressNoticeParser.syncParticipations(from: batch, walletRepository: wallet,
                referenceDate: day, now: "2026-12-23T09:00:00Z")
        }
        for batch in polls {
            if capture { for source in batch { _ = try sources.captureSource(source) } }
            _ = try sync(batch)
        }
        #expect(try sync(polls.flatMap { $0 }.reversed()).isEmpty)
        let row = try #require(try wallet.fetchParticipations(offerId: offer.id).first)
        #expect(Set(row.sourceIds) == Set(polls.flatMap { $0 }.map(\.id)))
        let summary = BalanceCalculator.progressSummary(from: row.logs)
        if baseline {
            let grant = try #require(try wallet.fetchEntitlement(id: pool.id))
            let expected: Int64 = (summary.effectiveTotal?.minorUnits ?? 0) >= 120_000 ? 100 : 0
            #expect(grant.resolvedRollingBatches(asOf: day).pendingTotalMinorUnits == expected)
        }
        return summary
    }

    @Test("One SMS cannot swallow two bank notices in any poll order")
    func repeatedSpends() throws {
        let sms = notice("sms", stream: "sms", balance: 12345)
        let first = notice("wx1", balance: 12345)
        let second = notice("wx2", at: "15:11", balance: 12145)
        for polls in [[[sms], [first, second]], [[second, first], [sms]], [[sms, first, second]], [[second], [sms], [first]]] {
            let result = try run(polls)
            #expect(result.effectiveTotal?.minorUnits == 40_000)
            #expect(result.appliedDeltas.count == 2)
        }
    }

    @Test("Each stream can contribute only one alert per swipe, even without timestamps or stored source rows")
    func repeatedRefundsAndThreeStreams() throws {
        let sms = notice("sms", at: "", stream: "sms", refund: true)
        let first = notice("wx1", refund: true)
        let second = notice("wx2", at: "15:11", refund: true)
        let extra = notice("pay", stream: "pay", refund: true)
        for polls in [[[sms], [first], [extra], [second]], [[second, extra], [first], [sms]], [[extra, sms, first, second]]] {
            let result = try run(polls, baseline: true, capture: false)
            #expect(result.effectiveTotal?.minorUnits == 60_000)
            #expect(result.appliedDeltas.count == 2)
        }
    }

    @Test("Contradictory balance, merchant, time or underlying swipe amount cannot match")
    func distinctSignals() throws {
        let sms = notice("sms", stream: "sms", balance: 12345)
        for other in [notice("b", balance: 12145), notice("m", merchant: "乙店"), notice("t", at: "15:20")] {
            #expect(try run([[sms], [other]]).appliedDeltas.count == 2)
        }
        #expect(try run([[sms, notice("diff", amount: 100)]], count: true).effectiveTotal?.minorUnits == 200)
        let vague = notice("generic")
        let otherSMS = notice("other", at: "15:10", stream: "sms", merchant: "乙店")
        let identified = notice("identified", at: "15:10", merchant: "甲店", balance: 12345)
        for polls in [[[sms, vague], [otherSMS, identified]], [[identified, vague], [sms, otherSMS]]] {
            #expect(try run(polls).appliedDeltas.count == 2)
        }
    }

    @Test("A precise counterpart resolves a same-day baseline regardless of which notice was first")
    func preciseTime() throws {
        let sms = notice("sms", at: "", stream: "sms")
        let exact = notice("wx", merchant: "甲店")
        for polls in [[[sms], [exact]], [[exact], [sms]], [[sms, exact]]] {
            let result = try run(polls, baseline: true)
            #expect(result.effectiveTotal?.minorUnits == 120_000)
            #expect(result.appliedDeltas.count == 1)
        }
        let late = notice("late", at: "15:01")
        let early = notice("early", at: "14:59", stream: "sms")
        #expect(try run([[late], [early]], baseline: true).effectiveTotal?.minorUnits == 100_000)
    }
}
