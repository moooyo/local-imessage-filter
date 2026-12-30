import Foundation
import Testing
@testable import DealRadarCore

@Suite("Card spend qualification at capture and replay")
struct CardSpendEligibilityTests {
    private let day = CivilDate(year: 2026, month: 12, day: 26)
    private let now = "2026-12-26T10:00:00Z"
    private let restricted = "主卡境内线上或境外万事达清算"

    private func seed(_ db: DatabaseContainer, channel: String? = nil, primary: Bool? = nil,
                      signup: EnrollmentMode = .none, cycle: EnrollmentCycle = .monthly) throws -> WalletRepository {
        let wallet = WalletRepository(container: db)
        var card = HoldingRecord(id: "card", kind: .card, institution: "兴业银行", name: "测试卡", network: .mastercard, last4: "1234")
        card.holdingMetadata.isPrimaryCard = primary
        try wallet.saveHolding(card)
        let tier = SpendTier(threshold: .init(minorUnits: 600_000, unit: .cny), reward: "3 点",
                             rewardQuantity: .init(minorUnits: 300, unit: .points))
        _ = try OfferRepository(container: db).insertOffer(.init(id: "plan", issuer: card.institution, title: "消费任务",
            benefit: "每月消费得点数", category: .taskCampaign, deadline: "2027-03-31",
            planningRules: .init(enrollmentMode: signup, enrollmentCycle: cycle, paymentChannel: channel,
                                 tiers: [tier], resetsSpendMonthly: true), publishedAt: "2026-12-01T00:00:00Z"))
        try wallet.enableTrackingAndReminders(offerId: "plan", periodKey: "2026-12", subjectHoldingId: card.id,
                                               now: "2026-12-01T00:00:00Z")
        _ = try wallet.grantEntitlements([.init(id: "pool", family: .allowancePool, issuer: card.institution, title: "权益点",
            valueDisplay: "点", linkedHoldingIds: [card.id], linkedOfferId: "plan", rewardMetadata: .init(rollingExpiryRule:
                .init(grantSchedule: .nextMonthOnDay(3), expirySchedule: .daysAfterGrant(60))))])
        return wallet
    }

    private func source(_ id: String, _ merchant: String, time: String = "12月26日15点03分00秒", action: String = "消费") -> SourceRecord {
        .init(id: id, kind: .wxOfficial, streamKey: "wxdb:bank", upstreamId: id, senderId: "兴业银行信用卡", receivedAt: now,
              rawText: "交易时间：\(time)\n交易类型：\(action)(尾号1234信用卡)\n交易金额：6000.00人民币\n可用额度：10000.00元\n交易说明：\(merchant)")
    }

    private func sync(_ sources: [SourceRecord], _ wallet: WalletRepository) throws -> [String] {
        try CardSpendProgressNoticeParser.syncParticipations(from: sources, walletRepository: wallet, referenceDate: day, now: now)
            .flatMap { $0.appliedSnapshots.compactMap(\.sourceId) }.sorted()
    }

    @Test func restrictedChannelRejectsPOSAndUnprovenTransactionsIncludingRefunds() throws {
        let wallet = try seed(DatabaseContainer(inMemory: true), channel: restricted, primary: true)
        let invalid = [source("pos", "境内线下POS刷卡-示例百货"), source("unknown", "示例百货"), source("foreign", "境外银联线上"),
                       source("supplementary", "附属卡境内线上"), source("rail", "万事达清算"), source("wallet", "财付通快捷--示例")]
        #expect(try sync(invalid, wallet).isEmpty)
        #expect(try wallet.fetchEntitlement(id: "pool")?.buckets.isEmpty == true)
        #expect(try sync([source("online", "境内线上-示例"), source("foreign-mc", "境外万事达清算")], wallet) == ["foreign-mc", "online"])
        let refunds = [source("refund", "境内线上-示例", action: "消费退款"), source("other", "境内POS", action: "消费退款")]
        #expect(try sync(refunds, wallet) == ["refund"])
        #expect(try wallet.fetchEntitlement(id: "pool")?.buckets.first?.quantity.minorUnits == 300)
    }

    @Test func unknownRoleAndUnsupportedRestrictionsAreNotProofOfQualification() throws {
        let domestic = source("pay", "境内线上支付")
        let wallet = try seed(DatabaseContainer(inMemory: true), channel: restricted)
        #expect(try sync([domestic], wallet).isEmpty)
        #expect(try sync([source("confirmed", "主卡消费-境内线上支付")], wallet) == ["confirmed"])
        let unsupported = try seed(DatabaseContainer(inMemory: true), channel: "仅指定商户周末线上消费")
        #expect(try sync([domestic], unsupported).isEmpty)
        let perCard = try seed(DatabaseContainer(inMemory: true), channel: "单卡自然月入账，主附卡分算", primary: false)
        #expect(try sync([source("pos", "境内POS")], perCard) == ["pos"])
    }

    @Test func rescanCannotCreditSpendingBeforeEnrollmentAndOneTimeSignupCarriesForward() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = try seed(db, signup: .manual, cycle: .oneTime)
        let sources = SourceRepository(container: db)
        let batch = [source("before", "示例", time: "12月26日10点00分00秒"), source("date-only", "示例", time: "12月26日"), source("after", "示例")]
        for row in batch { _ = try sources.captureSource(row) }
        #expect(try sync(batch, wallet).isEmpty)
        #expect(try wallet.fetchEntitlement(id: "pool")?.buckets.isEmpty == true)
        try wallet.confirmEnrollment(offerId: "plan", periodKey: "2026-12", subjectHoldingId: "card", now: "2026-12-26T06:00:00Z")
        let rescan = try CardSpendProgressNoticeParser.rescanStoredBankNotices(sourceRepository: sources,
            walletRepository: wallet, referenceDate: day, now: now)
        #expect(rescan.flatMap { $0.appliedSnapshots.compactMap(\.sourceId) } == ["after"])
        #expect(try sync(batch, wallet).isEmpty)
        let jan = CivilDate(year: 2027, month: 1, day: 2)
        let next = try CardSpendProgressNoticeParser.syncParticipations(from: [source("next", "示例", time: "01月01日10点00分00秒")],
            walletRepository: wallet, referenceDate: jan, now: "2027-01-02T10:00:00Z")
        #expect(next.first?.periodKey == "2027-01")
    }

    @Test func remainingGapCannotDisplaceTheEarnedAmountOrCreateANewGrant() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = try seed(db)
        func official(_ kind: DealRadarCore.ProgressKind, on date: CivilDate) throws {
            let snapshot = ProgressSnapshot(label: "进度通知", value: .init(minorUnits: 600_000, unit: .cny), progressKind: kind,
                                            cutoffDate: date, origin: .official, createdAt: now)
            try db.writer.write { db in
                _ = try WalletRepository.applyOfficialProgress(offerId: "plan", periodKey: "2026-12", subjectHoldingId: "card",
                                                             snapshot: snapshot, now: now, in: db)
            }
        }
        try official(.remainingGap, on: day)
        #expect(try wallet.fetchEntitlement(id: "pool")?.buckets.isEmpty == true)
        try official(.total, on: day.addingDays(-1))
        let part = try #require(try wallet.fetchParticipations(offerId: "plan").first)
        #expect(BalanceCalculator.progressSummary(from: part.logs).headline?.progressKind == .remainingGap)
        #expect(try wallet.fetchEntitlement(id: "pool")?.buckets.first?.quantity.minorUnits == 300)
    }

    @Test func writeRechecksEnrollmentEvenWhenProposalWasPreparedEarlier() throws {
        let wallet = try seed(DatabaseContainer(inMemory: true), signup: .manual)
        let part = try wallet.confirmEnrollment(offerId: "plan", periodKey: "2026-12", subjectHoldingId: "card", now: "2026-12-25T01:00:00Z")
        let notice = try #require(CardSpendProgressNoticeParser.parse(source("pay", "示例")))
        let offer = try #require(wallet.fetchActiveCardScopedSpendTargets().offersById["plan"])
        let card = try #require(wallet.fetchHoldings().first)
        #expect(part.acceptsAutoSpend(notice, offer: offer, card: card, asOf: day))
        let delta = ProgressSnapshot(originKey: "auto-spend:wx_official:card:2026-12:pay", label: "消费", value: .init(minorUnits: 600_000, unit: .cny),
            progressKind: .delta, cutoffDate: day, origin: .official, sourceId: "pay", createdAt: notice.occurredTimestamp)
        let item = WalletRepository.AutoSpendProposal(participationId: part.id, snapshot: delta, sourceKind: .wxOfficial, notice: notice)
        try wallet.confirmEnrollment(offerId: "plan", periodKey: "2026-12", subjectHoldingId: "card", state: .notEnrolled, now: now)
        #expect(try wallet.applyAutoSpendProgressProposals([item], asOf: day, now: now).isEmpty)
        var occurrence = ParticipationRecord(offerId: "plan", periodKey: "2026-12", subjectHoldingId: "card", trackingEnabled: true)
        occurrence.occurrenceStates["enrollment:2026-12-26"] = .init(status: .enrolled, updatedAt: "2026-12-26T06:00:00Z")
        #expect(occurrence.acceptsAutoSpend(notice, offer: offer, card: card, asOf: day))
        occurrence.occurrenceStates["enrollment:2026-12-26"]?.status = .skipped
        #expect(!occurrence.acceptsAutoSpend(notice, offer: offer, card: card, asOf: day))
    }
}
