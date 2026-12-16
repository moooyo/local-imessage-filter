import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Campaign fact attribution, retry and atomic completion")
struct CampaignFactCommitTests {
    private let dec = "2026-12-10T00:00:00Z"
    private let jan = "2027-01-02T00:00:00Z"

    private func offer(_ id: String) -> OfferRecord {
        .init(id: id, issuer: "Bank", title: "Coffee", benefit: "10", category: .taskCampaign,
              deadline: "2026-12-31", publishedAt: dec, createdAt: dec, aiUpdatedAt: dec)
    }

    private func source(_ id: String = "s", time: String? = nil, text: String = "Coffee signup confirmed") -> SourceRecord {
        .init(id: id, kind: .messages, streamKey: "test", receivedAt: time ?? dec, discoverStatus: .done, rawText: text)
    }

    private func signup(_ period: String? = "2026-12", card: String? = nil) -> FactReadItem {
        .init(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "Bank", campaignName: "Coffee",
              summary: "Coffee signup confirmed", period: period, cardLast4: card)
    }

    @Test func retryCannotRebindAnAppliedReceiptAndSuccessfulResolutionClearsReview() throws {
        let db = try DatabaseContainer(inMemory: true), repo = OfferRepository(container: db)
        let s = SourceRepository(container: db), w = WalletRepository(container: db)
        let first = try repo.insertOffer(offer("a")), second = try repo.insertOffer(offer("b"))
        let msg = try s.captureSource(source()), fact = signup()
        let unclear = try s.commitFacts([.init(fact: fact, unresolved: [first, second])], source: msg)
        #expect(unclear.queued == 1 && unclear.applied == 0)
        for target in [second, first] {
            try s.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
            _ = try s.commitFacts([.init(fact: fact, target: target)], source: msg)
        }
        #expect(try w.fetchParticipations().map(\.offerId) == [second.id])
        #expect(try s.fetchSourcesWithPendingFacts().isEmpty)
    }

    @Test func completionFailureRollsBackCampaignAndWalletAndRetryCommitsOnce() throws {
        let db = try DatabaseContainer(inMemory: true), s = SourceRepository(container: db)
        let target = try OfferRepository(container: db).insertOffer(offer("a"))
        let w = WalletRepository(container: db), msg = try s.captureSource(source(text: "Coffee signup confirmed. One voucher delivered."))
        let grant = FactReadItem(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "Bank",
                                 campaignName: "Coffee", summary: "One voucher delivered", credentialCode: "SYN", period: "2026-12")
        let plans: [SourceRepository.FactPlan] = [.init(fact: signup(), target: target), .init(fact: grant, target: target)]
        try db.writer.write { try $0.execute(sql: """
            CREATE TRIGGER stop BEFORE UPDATE OF fact_status ON sources WHEN NEW.fact_status = 'done'
            BEGIN SELECT RAISE(ABORT, 'simulated'); END;
            """) }
        #expect(throws: DatabaseError.self) { try s.commitFacts(plans, source: msg) }
        #expect(try w.fetchParticipations().isEmpty)
        #expect(try w.fetchActiveEntitlements().isEmpty)
        #expect(try s.fetchPendingSources().count == 1)
        try db.writer.write { try $0.execute(sql: "DROP TRIGGER stop") }
        let success = try s.commitFacts(plans, source: msg)
        #expect(success.applied == 2)
        _ = try s.commitFacts(plans, source: msg)
        #expect(try w.fetchParticipations().count == 1)
        #expect(try w.fetchActiveEntitlements().count == 1)
    }

    @Test func separateCodesInOneNoticeFulfillOneRightButAPoolDoesNot() throws {
        let db = try DatabaseContainer(inMemory: true), s = SourceRepository(container: db), w = WalletRepository(container: db)
        let target = try OfferRepository(container: db).insertOffer(offer("a"))
        let claim = FactReadItem(src: "B1", category: .claimUnlocked, polarity: .confirmed, issuer: "Bank",
                                 campaignName: "Coffee", summary: "Claim 50", amount: 50, unit: .cny,
                                 expiresAt: "2026-12-20", period: "2026-12", rewardKind: .voucher)
        let first = try s.captureSource(source("claim", text: claim.summary))
        _ = try s.commitFacts([.init(fact: claim, target: target)], source: first)
        let pool = EntitlementRecord(family: .allowancePool, issuer: "Bank", title: "Lounge", valueDisplay: "¥50",
                                     linkedOfferId: target.id, periodKey: "2026-12")
        _ = try w.grantEntitlements([pool])
        #expect(try w.fetchActiveEntitlements().contains { $0.state == .claimable })
        let notice = try s.captureSource(source("delivered", text: "Coffee vouchers 25 A and 25 B"))
        let plans = ["A", "B"].map { code in
            SourceRepository.FactPlan(fact: .init(src: "B1", category: .awardDelivered, polarity: .confirmed,
                issuer: "Bank", campaignName: "Coffee", summary: notice.rawText, amount: 25, unit: .cny,
                credentialCode: code, period: "2026-12", rewardKind: .voucher), target: target)
        }
        _ = try s.commitFacts(plans, source: notice)
        let rows = try w.fetchActiveEntitlements()
        let receipts = rows.filter { $0.family == .voucherInstance && $0.state == .available }
        #expect(receipts.compactMap(\.credentialCode).sorted() == ["A", "B"])
        #expect(rows.first { $0.state == .fulfilled }?.rewardMetadata.fulfilledByIds == receipts.map(\.id).sorted())
        #expect(rows.count == 4 && !rows.contains { $0.state == .claimable })
    }

    @Test func manualReceiptReviewGuardsPeriodAndUndoPreservesOtherTracking() throws {
        let db = try DatabaseContainer(inMemory: true), s = SourceRepository(container: db), w = WalletRepository(container: db)
        let target = try OfferRepository(container: db).insertOffer(offer("a"))
        let msg = try s.captureSource(source())
        let plans: [SourceRepository.FactPlan] = [.init(fact: signup(), unresolved: [target])]
        _ = try s.commitFacts(plans, source: msg)
        let pending = try #require(try s.fetchSourcesWithPendingFacts().first?.pendingFacts.first)
        #expect(throws: WriteConflict.stale("period")) {
            try s.confirmPendingEnrollment(sourceId: msg.id, pending: pending, offer: target, periodKey: "2027-01")
        }
        let undo = try s.confirmPendingEnrollment(sourceId: msg.id, pending: pending, offer: target, periodKey: "2026-12")
        #expect(throws: WriteConflict.stale("receipt")) {
            try s.confirmPendingEnrollment(sourceId: msg.id, pending: pending, offer: target, periodKey: "2026-12")
        }
        try s.markSourceLaneStatus(sourceId: msg.id, factStatus: .pending)
        _ = try s.commitFacts(plans, source: msg)
        #expect(try s.fetchSourcesWithPendingFacts().isEmpty)
        try w.enableTrackingAndReminders(offerId: target.id, periodKey: "2026-11")
        try s.undoPendingEnrollment(undo)
        let rows = try w.fetchParticipations()
        #expect(rows.first { $0.periodKey == "2026-11" }?.trackingEnabled == true)
        #expect(rows.first { $0.periodKey == "2026-12" }?.enrollmentState == .notEnrolled)
        #expect(try s.fetchSourcesWithPendingFacts().first?.pendingFacts == [pending])
        #expect(try OfferRepository(container: db).fetchActiveOffers().first?.trackedAt != nil)
    }

    @Test func staleSourceOrTargetCannotMutateButFavoriteDoesNotInvalidate() throws {
        let db = try DatabaseContainer(inMemory: true), s = SourceRepository(container: db)
        let r = OfferRepository(container: db), first = try r.insertOffer(offer("a"))
        let stale = try s.captureSource(source())
        _ = try s.updateAttachmentRetry(sourceId: stale.id, materializedHashes: ["late.png"])
        let plans: [SourceRepository.FactPlan] = [.init(fact: signup(), target: first)]
        #expect(throws: WriteConflict.stale("source")) { try s.commitFacts(plans, source: stale) }
        let fresh = try s.captureSource(source("second"))
        try r.setFavorite(offerId: first.id, isFavorite: true)
        _ = try s.commitFacts(plans, source: fresh)
        let next = try s.captureSource(source("third"))
        try r.updateOfferFields(offerId: first.id, patch: .init(title: "Unrelated"), basedOn: first)
        #expect(throws: WriteConflict.stale("match")) { try s.commitFacts(plans, source: next) }
        #expect(try WalletRepository(container: db).fetchParticipations().first?.sourceIds == [fresh.id])
    }

    @Test func manualCorrectionSurvivesHistoryAndPublicQuotesNeverConfirm() throws {
        let db = try DatabaseContainer(inMemory: true), s = SourceRepository(container: db), w = WalletRepository(container: db)
        let target = try OfferRepository(container: db).insertOffer(offer("a"))
        for kind in [SourceKind.messages, .wxOfficial] {
            var row = source(kind.rawValue)
            row.kind = kind
            row.blocks = [.init(id: "B1", author: "Bank", quoted: kind == .messages, text: row.rawText)]
            let msg = try s.captureSource(row)
            _ = try s.commitFacts([.init(fact: signup(), target: target)], source: msg)
        }
        #expect(try w.fetchParticipations().isEmpty)
        let base = try w.confirmEnrollment(offerId: target.id, periodKey: "2026-12", state: .notEnrolled, now: jan)
        let msg = try s.captureSource(source())
        _ = try s.commitFacts([.init(fact: signup(), target: target)], source: msg)
        #expect(try w.fetchParticipations() == [base])
        #expect(try s.fetchSourcesWithPendingFacts().count == 1)
    }

    @Test func receiptFirstAndLaterRulesProduceOneTrackedOffer() throws {
        let db = try DatabaseContainer(inMemory: true), s = SourceRepository(container: db), w = WalletRepository(container: db)
        let r = OfferRepository(container: db), msg = try s.captureSource(source())
        _ = try s.commitFacts([.init(fact: signup())], source: msg)
        let row = try #require(try w.fetchParticipations().first)
        #expect(row.trackingEnabled && row.enrollmentState == .enrolled && row.reminderLevel == .off)
        let rules = try s.captureSource(.init(id: "rules", kind: .messages, streamKey: "test", receivedAt: dec, rawText: "Coffee rules"))
        let card = DiscoverCard(issuer: "Bank", title: "Coffee", benefit: "10", category: .taskCampaign, audience: .all)
        _ = try r.commitDiscovery([.init(card: card, target: nil, fit: nil)], source: rules, entries: [], attachments: [])
        let all = try r.fetchActiveOffers()
        #expect(all.count == 1 && all.first?.id == row.offerId && all.first?.benefit == "10")
    }

    @Test func cardPeriodAndOccurrenceMustAllResolve() throws {
        let db = try DatabaseContainer(inMemory: true), s = SourceRepository(container: db), w = WalletRepository(container: db)
        var candidate = offer("a")
        candidate.planningRules = .init(enrollmentMode: .manual, enrollmentDeadline: "2026-12-18", additionalEnrollmentDeadlines: ["2026-12-25"])
        let target = try OfferRepository(container: db).insertOffer(candidate)
        for suffix in ["1111", "2222"] {
            try w.saveHolding(.init(id: suffix, kind: .card, institution: "Bank", name: suffix, last4: suffix))
            try w.enableTrackingAndReminders(offerId: target.id, periodKey: "2026-12", subjectHoldingId: suffix)
        }
        for (index, fact) in [signup(nil), signup(), signup(card: "9999"), signup(card: "1111")].enumerated() {
            let msg = try s.captureSource(source("s\(index)", time: jan))
            let result = try s.commitFacts([.init(fact: fact, target: target)], source: msg)
            #expect(result.queued == 1)
        }
        let msg = try s.captureSource(source("exact", text: "Coffee 12月18日场 1111 报名成功"))
        _ = try s.commitFacts([.init(fact: signup(card: "1111"), target: target)], source: msg)
        let rows = try w.fetchParticipations()
        #expect(rows.count == 2 && rows.allSatisfy { $0.enrollmentState == .notEnrolled })
        let selected = try #require(rows.first { $0.subjectHoldingId == "1111" })
        #expect(selected.occurrenceStates.count == 1 && selected.occurrenceStates["enrollment:2026-12-18"]?.status == .enrolled)
        #expect(rows.first { $0.subjectHoldingId == "2222" }?.occurrenceStates.isEmpty == true)
    }
}
