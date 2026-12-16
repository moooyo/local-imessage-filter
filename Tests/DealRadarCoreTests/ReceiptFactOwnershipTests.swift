import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Current decisions, original evidence and durable result ownership")
struct ReceiptFactOwnershipTests {
    let now = "2026-12-10T00:00:00Z"
    let period = "2026-12"

    private func offer(_ db: DatabaseContainer, id: String = "a") throws -> OfferRecord {
        try OfferRepository(container: db).insertOffer(.init(id: id, issuer: "Bank", title: "Coffee",
            benefit: "10", category: .taskCampaign, deadline: "2026-12-31", publishedAt: now))
    }

    private func source(_ db: DatabaseContainer, _ text: String, id: String = "s") throws -> SourceRecord {
        try SourceRepository(container: db).captureSource(.init(id: id, kind: .messages, streamKey: "test",
            receivedAt: now, discoverStatus: .done, rawText: text))
    }

    private func enrollment(_ period: String? = nil, card: String? = nil) -> FactReadItem {
        .init(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "Bank", campaignName: "Coffee",
              summary: "Coffee 报名成功", period: period, cardLast4: card)
    }

    private func increment(_ period: String?, quote: String? = nil, card: String? = nil) -> FactReadItem {
        .init(src: "B1", category: .progress, polarity: .confirmed, issuer: "Bank", campaignName: "Coffee",
              summary: "Change", amount: 100, unit: .cny, progressKind: .delta, cutoffDate: "2026-12-09",
              period: period, cardLast4: card, evidenceQuote: quote)
    }

    private func voucher(_ code: String? = nil, expiry: String? = nil) -> FactReadItem {
        .init(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "Bank", campaignName: "Coffee",
              summary: "One voucher", amount: 10, unit: .cny, credentialCode: code, expiresAt: expiry,
              period: period, rewardKind: .voucher)
    }

    @Test func firstCompoundMessageIsAtomicAndQueryableInBothDirections() throws {
        for reverse in [false, true] {
            let db = try DatabaseContainer(inMemory: true), repo = SourceRepository(container: db)
            let message = try source(db, "Coffee 12月报名成功，新增100元，已发券 SYN。")
            let facts = [enrollment(period), increment(period), voucher("SYN")]
            let plans = (reverse ? Array(facts.reversed()) : facts).map { SourceRepository.FactPlan(fact: $0) }
            try db.writer.write { db in
                let columns = try db.columns(in: "sources").map(\.name)
                #expect(columns.allSatisfy { !$0.contains("fact_ids") && !$0.contains("pending_facts") })
                try db.execute(sql: """
                    CREATE TRIGGER abort_facts BEFORE UPDATE OF fact_status ON sources WHEN NEW.fact_status = 'done'
                    BEGIN SELECT RAISE(ABORT, 'interrupt'); END;
                    """)
            }
            #expect(throws: DatabaseError.self) { try repo.commitFacts(plans, source: message) }
            #expect(try repo.receiptFacts(for: .source(message.id)).isEmpty)
            #expect(try OfferRepository(container: db).fetchActiveOffers().isEmpty)
            try db.writer.write { try $0.execute(sql: "DROP TRIGGER abort_facts") }
            let result = try repo.commitFacts(plans, source: message)
            #expect(result.applied == 3 && result.queued == 0)
            let wallet = WalletRepository(container: db)
            let row = try #require(try wallet.fetchParticipations().first)
            let log = try #require(row.logs.first)
            let grant = try #require(try wallet.fetchActiveEntitlements().first)
            let records = try repo.receiptFacts(for: .source(message.id))
            #expect(records.count == 3 && records.allSatisfy { $0.decision == .applied })
            #expect(try repo.receiptFacts(for: .offer(row.offerId)) == records)
            #expect(try repo.receiptFacts(for: .participation(row.id)) == records)
            #expect(try repo.receiptFacts(for: .entitlement(grant.id)).first?.category == .awardDelivered)
            #expect(try repo.receiptFacts(for: .log(log.id)).first?.id == log.originKey)
        }
    }

    @Test func separateVerbatimActionsSurviveReorderingAndEnrichment() throws {
        let db = try DatabaseContainer(inMemory: true), repo = SourceRepository(container: db), w = WalletRepository(container: db)
        let o = try offer(db), msg = try source(db, "Coffee 12月，上午新增100元，下午另新增100元。")
        try w.saveHolding(.init(id: "c", kind: .card, institution: "Bank", name: "Card", last4: "1111"))
        let row = try w.enableTrackingAndReminders(offerId: o.id, periodKey: period, subjectHoldingId: "c")
        try w.recordManualProgress(.init(label: "Base", value: .init(minorUnits: 240000, unit: .cny),
            cutoffDate: .init(year: 2026, month: 12, day: 1), origin: .manualMac), basedOn: row)
        let first = "上午新增100元", second = "下午另新增100元"
        for enriched in [false, true, false] {
            let quotes = enriched ? [second, first, second] : [first, second, first]
            try repo.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try repo.commitFacts(quotes.map { .init(fact: increment(enriched ? period : nil, quote: $0,
                card: enriched ? "1111" : nil), target: o) }, source: msg)
            let facts = try repo.receiptFacts(for: .source(msg.id))
            #expect(facts.count == 2 && Set(facts.compactMap(\.evidenceOffset)).count == 2)
            let logs = try #require(w.fetchParticipations().first?.logs)
            #expect(BalanceCalculator.progressSummary(from: logs).effectiveTotal?.minorUnits == 260000)
        }
        if case .rejected = EvidenceGuard.validateFact(increment(period, quote: "invented"), source: msg,
                                                       match: .selected(o.id)) {} else { Issue.record("Invented quote accepted") }
    }

    @Test func supplementalCodeDoesNotReissueOrResurrectUsedVoucher() throws {
        let db = try DatabaseContainer(inMemory: true), repo = SourceRepository(container: db), w = WalletRepository(container: db)
        let o = try offer(db), msg = try source(db, "Coffee 10元券 SYN，有效至12月20日")
        _ = try repo.commitFacts([.init(fact: voucher(), target: o)], source: msg)
        let grant = try #require(try w.fetchActiveEntitlements().first)
        _ = try w.recordEntitlementUse(entitlementId: grant.id, entry: .init(kind: .use, deltaMinorUnits: -100,
            unit: .count, effectiveAt: now, origin: .manualMac))
        try repo.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
        _ = try repo.commitFacts([.init(fact: voucher("SYN"), target: o)], source: msg)
        try repo.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
        _ = try repo.commitFacts([.init(fact: voucher(expiry: "2026-12-20"), target: o)], source: msg)
        let fact = try #require(try repo.receiptFacts(for: .source(msg.id)).first)
        #expect(fact.review.fact.credentialCode == "SYN" && fact.review.fact.expiresAt == "2026-12-20")
        let rows = try w.fetchActiveEntitlements()
        #expect(rows.count == 1 && rows.first?.id == grant.id && rows.first?.state == .used)
        #expect(rows.first?.credentialCode == "SYN" && rows.first?.expiresAt == "2026-12-20")
        #expect(try repo.receiptFacts(for: .entitlement(grant.id)).count == 1)
    }

    @Test func decisionSurvivesReanalysisAndUndoIsOperationScoped() throws {
        let db = try DatabaseContainer(inMemory: true), repo = SourceRepository(container: db), w = WalletRepository(container: db)
        let o = try offer(db), b = try offer(db, id: "b"), msg = try source(db, "Coffee 12月已报名")
        _ = try repo.commitFacts([.init(fact: enrollment(), unresolved: [o, b])], source: msg)
        let pending = try #require(try repo.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        let undo = try repo.receipts.dismissCampaignFact(sourceId: msg.id, pending: pending)
        try repo.receipts.undoCampaignDismissal(undo)
        let current = try repo.receipts.dismissCampaignFact(sourceId: msg.id, pending: pending)
        #expect(throws: WriteConflict.stale("receipt")) { try repo.receipts.undoCampaignDismissal(undo) }
        try repo.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
        _ = try repo.commitFacts([.init(fact: enrollment(period), target: b)], source: msg)
        #expect(try w.fetchParticipations().isEmpty)
        try repo.receipts.undoCampaignDismissal(current)
        _ = try repo.confirmPendingEnrollment(sourceId: msg.id, pending: pending, offer: o, periodKey: period)
        try repo.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
        _ = try repo.commitFacts([.init(fact: enrollment(period), target: b)], source: msg)
        #expect(try w.fetchParticipations().map(\.offerId) == [o.id])
        #expect(try repo.receiptFacts(for: .source(msg.id)).count == 1)
    }

    @Test func nonEnrollmentReviewResolvesOriginalCategoryWithoutTracking() throws {
        let db = try DatabaseContainer(inMemory: true), repo = SourceRepository(container: db), w = WalletRepository(container: db)
        let o = try offer(db), b = try offer(db, id: "b"), msg = try source(db, "Coffee 新增100元，获赠券 SYN")
        _ = try repo.commitFacts([increment(period), voucher("SYN")].map { .init(fact: $0, unresolved: [o,b]) }, source: msg)
        let original = try #require(try w.fetchActiveEntitlements().first)
        _ = try repo.updateAttachmentRetry(sourceId: msg.id, materializedHashes: ["poster.png"])
        let reviews = try #require(try repo.fetchSourcesWithPendingFacts().first?.pendingFacts)
        #expect(reviews.count == 2)
        for item in reviews {
            let base = try w.fetchParticipation(offerId: o.id, periodKey: period)
            let applied = try repo.confirmPendingCampaignFact(sourceId: msg.id, pending: item, offer: o, periodKey: period, basedOn: base)
            #expect(applied.decision == .applied && applied.category == item.fact.category)
        }
        let part = try #require(try w.fetchParticipations().first)
        #expect(part.logs.count == 1 && !part.trackingEnabled && part.enrollmentState == .notEnrolled)
        #expect(try w.fetchActiveEntitlements().map(\.linkedOfferId) == [o.id])
        #expect(try repo.receiptFacts(for: .entitlement(original.id)).map(\.participationID) == [part.id])
        #expect(try repo.fetchSourcesWithPendingFacts().isEmpty)
    }
}
