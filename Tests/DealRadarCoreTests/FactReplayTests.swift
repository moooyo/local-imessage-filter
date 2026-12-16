import Foundation
import Testing
@testable import DealRadarCore

@Suite("Resolved fact identity and replay decisions")
struct FactReplayTests {
    let t = "2026-12-02T03:00:00Z"

    private func offer(_ id: String, in db: DatabaseContainer) throws -> OfferRecord {
        try OfferRepository(container: db).insertOffer(.init(
            id: id, issuer: "Bank", title: "Coffee \(id)", benefit: "10", category: .taskCampaign,
            deadline: "2026-12-31", publishedAt: t))
    }

    @Test func inferredAndExplicitIncrementShareOneLedgerEntry() throws {
        let db = try DatabaseContainer(inMemory: true), s = SourceRepository(container: db), w = WalletRepository(container: db)
        let target = try offer("a", in: db)
        let base = try w.enableTrackingAndReminders(offerId: target.id, periodKey: "2026-12")
        try w.recordManualProgress(.init(label: "Base", value: .init(minorUnits: 240000, unit: .cny),
            cutoffDate: .init(year: 2026, month: 12, day: 1), origin: .manualMac), basedOn: base)
        let message = try s.captureSource(.init(id: "delta", kind: .messages, streamKey: "test", receivedAt: t,
                                                rawText: "Coffee 新增100元"))
        for kind in [nil, DealRadarCore.ProgressKind.delta, .delta] {
            let fact = FactReadItem(src: "B1", category: .progress, polarity: .confirmed, issuer: "Bank",
                campaignName: target.title, summary: message.rawText, amount: 100, unit: .cny,
                progressKind: kind, cutoffDate: "2026-12-02", period: "2026-12")
            try s.markSourceLaneStatus(sourceId: message.id, factStatus: .pending)
            _ = try s.commitFacts([.init(fact: fact, target: target)], source: message)
        }
        let logs = try #require(w.fetchParticipations().first?.logs)
        #expect(logs.count == 2)
        #expect(BalanceCalculator.progressSummary(from: logs).effectiveTotal?.minorUnits == 250000)
    }

    @Test func abstainingNeverAttachesAnIndependentVoucherToAnOffer() throws {
        for count in 0...2 {
            let db = try DatabaseContainer(inMemory: true), s = SourceRepository(container: db)
            let pool = try (0..<count).map { try offer(String($0), in: db) }
            let msg = try s.captureSource(.init(id: "delivery", kind: .messages, streamKey: "test", receivedAt: t,
                                                rawText: "Voucher issued"))
            let fact = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "Bank",
                                    summary: msg.rawText, credentialCode: "SYN", period: "2026-12")
            let result = try s.commitFacts([.init(fact: fact, unresolved: pool)], source: msg)
            let grants = try WalletRepository(container: db).fetchActiveEntitlements()
            #expect(result.queued == 0 && grants.count == 1)
            #expect(grants.first?.linkedOfferId == nil)
        }
    }

    @Test func inferredKindAndExplicitRewardSharePendingAndGrantIdentity() throws {
        let db = try DatabaseContainer(inMemory: true), sources = SourceRepository(container: db)
        let a = try offer("a", in: db)
        let msg = try sources.captureSource(.init(id: "credit", kind: .messages, streamKey: "test", receivedAt: t,
                                                rawText: "Coffee 返现10元"))
        func credit(_ kind: RewardKind?) -> FactReadItem {
            .init(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: a.issuer, campaignName: a.title,
                  summary: kind == nil ? "Credit" : "Reworded", amount: 10, unit: .cny, period: "2026-12", rewardKind: kind)
        }
        _ = try sources.commitFacts([.init(fact: credit(nil), unresolved: [a])], source: msg)
        let key = try #require(try sources.fetchSourcesWithPendingFacts().first?.pendingFacts.first?.id)
        for kind in [RewardKind.cashCredit, nil] {
            try sources.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try sources.commitFacts([.init(fact: credit(kind), target: a)], source: msg)
        }
        let rows = try WalletRepository(container: db).fetchActiveEntitlements()
        #expect(try sources.fetchSourcesWithPendingFacts().isEmpty)
        #expect(rows.count == 1 && rows.first?.state == .credited)
        #expect(rows.first?.originKey == key + ":0")
    }

    @Test func achievementAndSummaryAgreeOnTombstones() {
        let record = ProgressSnapshot(label: "Achieved", progressKind: .achieved, origin: .official, createdAt: t)
        var deleted = record
        deleted.deletedAt = "2026-12-03T00:00:00Z"
        for logs in [[record, deleted], [deleted, record]] {
            #expect(!BalanceCalculator.isGoalAchieved(from: logs))
            #expect(!BalanceCalculator.progressSummary(from: logs).isAchieved)
        }
    }
}

@discardableResult
func seedEnrollment(_ db: DatabaseContainer, _ offer: OfferRecord, sourceId: String, now: String) throws -> ParticipationRecord {
    let sources = SourceRepository(container: db)
    let msg = try sources.captureSource(.init(id: sourceId, kind: .messages, streamKey: "test", receivedAt: now,
        discoverStatus: .done, rawText: offer.title + " enrollment confirmed"))
    let fact = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: offer.issuer,
                            campaignName: offer.title, summary: msg.rawText, period: "2026-12")
    _ = try sources.commitFacts([.init(fact: fact, target: offer)], source: msg, now: now)
    guard let row = try WalletRepository(container: db).fetchParticipation(offerId: offer.id, periodKey: "2026-12") else {
        throw WriteConflict.inactive
    }
    return row
}
