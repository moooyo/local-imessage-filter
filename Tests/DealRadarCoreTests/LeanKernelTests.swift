import CloudKit
import Foundation
import Testing
@testable import DealRadarCore

@Suite("Visibility, evidence and manual command boundaries")
struct LeanKernelTests {
    private let t0 = "2026-12-01T00:00:00.000Z"
    private let t1 = "2026-12-02T00:00:00.000Z"
    private let t2 = "2026-12-03T00:00:00.000Z"

    private func offer(_ id: String, issuer: String = "招行") -> OfferRecord {
        OfferRecord(id: id, issuer: issuer, title: "Coffee", benefit: "10", category: .directDiscount,
                    publishedAt: t0, createdAt: t0, aiUpdatedAt: t0)
    }

    @Test func dismissalIsReversibleAndDoesNotPropagateToPersonalHistoryOrSiblings() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let wallet = WalletRepository(container: db)
        let first = try repo.insertOffer(offer("a"))
        let other = try repo.insertOffer(offer("b"))
        let saved = try repo.setFavorite(offerId: first.id, isFavorite: true, now: t0)
        let hidden = try repo.setDismissed(offerId: first.id, dismissed: true, now: t1)
        let cloud = CloudKitRecordCodec.encode(hidden)
        #expect(cloud["follow_override"] == nil)
        let decoded = try #require(CloudKitRecordCodec.decodeOffer(from: cloud))
        let sync = SyncApplier(container: db)
        try sync.applyCloudKitBatch(.init(offers: [saved, decoded]))
        let index = LocalSearchEngine(offers: try repo.fetchActiveOffers())
        #expect(index.search(query: "Coffee").map(\.offer.id) == [other.id])
        #expect(index.search(query: "Coffee", tokens: [.favoriteOnly]).isEmpty)
        #expect(index.search(query: "", scope: .favorites).isEmpty)
        #expect(index.search(query: "", scope: .dismissed).map(\.offer.id) == [first.id])
        let source = SourceRecord(id: "s", kind: .messages, streamKey: "sample", receivedAt: t1,
                                  rawText: "报名成功", blocks: [.init(id: "B1", author: "Bank", text: "报名成功")])
        let fact = FactReadItem(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招行",
                                campaignName: "Coffee", summary: "报名成功", period: "2026-12")
        guard case .confirmEnrollment(let id, let period, _, let sid) = EvidenceGuard.validateFact(
            fact, source: source, matchedOfferIds: [first.id], targetOffer: decoded
        ) else { Issue.record("Dismissal blocked personal evidence"); return }
        let recorded = try wallet.recordOfficialEnrollment(offerId: id, periodKey: #require(period), sourceId: sid)
        #expect(recorded.enrollmentState == .enrolled)
        try repo.setDismissed(offerId: first.id, dismissed: false, now: t2)
        try sync.applyCloudKitBatch(.init(offers: [decoded]))
        index.rebuild(with: try repo.fetchActiveOffers())
        #expect(index.search(query: "Coffee", scope: .favorites).map(\.offer.id) == [first.id])
        #expect(index.search(query: "", scope: .dismissed).isEmpty)
    }

    @Test func discoveryUsesCurrentHoldingsAndGlobalSearchPreservesUnlinkedOffers() {
        let card = HoldingRecord(kind: .card, institution: "招商银行", name: "主卡", network: .visa)
        let payment = HoldingRecord(kind: .account, institution: "支付宝", name: "支付账户")
        let member = HoldingRecord(kind: .membership, institution: "国泰航空", name: "会员")
        let inactive = HoldingRecord(kind: .card, institution: "工商银行", name: "副卡", active: false)
        let holdings = [card, payment, member, inactive]
        var excluded = offer("excluded")
        excluded.fitOverride = .ineligible
        var provider = offer("provider", issuer: "Store")
        provider.providerKeys = ["alipay"]
        let index = LocalSearchEngine(offers: [provider, offer("bank"), offer("member", issuer: "国泰航空"),
                                                offer("unlinked", issuer: "工行"), excluded])
        let normal = index.search(query: "", scope: .discovery, holdings: holdings, catalogInitialized: true)
        #expect(Set(normal.map(\.offer.id)) == ["bank", "provider", "member"])
        #expect(index.search(query: "", scope: .discovery, holdings: [], catalogInitialized: true).isEmpty)
        let expanded = index.search(query: "", scope: .discovery, holdings: holdings, includeIneligible: true)
        #expect(expanded.count == 4)
        #expect(index.search(query: "Coffee", scope: .global).count == 5)
    }

    @Test func oldRecallKeyCannotUndoIssuerCorrection() throws {
        let repo = OfferRepository(container: try DatabaseContainer(inMemory: true))
        let initial = try repo.insertOffer(offer("a"))
        let corrected = try repo.updateOfferFields(offerId: initial.id, patch: .init(issuer: "交通银行"), basedOn: initial)
        let merged = SyncMergeRules.mergeOffer(local: initial, remote: corrected)
        let original = HoldingRecord(kind: .card, institution: "招商银行", name: "Credit")
        #expect(!OfferVisibility.isAssociated(merged, holdings: [original]))
        let index = LocalSearchEngine(offers: [merged])
        #expect(index.search(query: "", tokens: [.issuer("招行")]).isEmpty)
        #expect(index.search(query: "", tokens: [.issuer("交行")]).map(\.offer.id) == [initial.id])
    }

    @Test func localAppendAbsorptionAndSyncUseIdenticalEvidenceOrdering() throws {
        func evidence(_ note: String, _ stamp: String) -> OfferEvidence {
            .init(sourceId: "s", blockId: "b", kind: .official, note: note, observedAt: stamp)
        }
        let old = evidence("old", t0), new = evidence("new", t1), tied = evidence("tie", t1)
        for pair in [(old, new), (new, old), (new, tied), (tied, new)] {
            let repo = OfferRepository(container: try DatabaseContainer(inMemory: true))
            var a = offer("a"), b = offer("b")
            a.evidence = [pair.0]
            b.evidence = [pair.1]
            try repo.insertOffer(a)
            try repo.insertOffer(b)
            let local = try repo.appendOfferEvidence(offerId: a.id, evidence: [pair.1])
            let merged = try repo.mergeOffers(sourceOfferId: b.id, into: a.id)
            let remote = SyncMergeRules.mergeEvidence([pair.1], [pair.0])
            #expect(local.evidence == merged.evidence && local.evidence == remote)
            #expect(remote.count == 1 && remote[0].observedAt == t1)
        }
    }

    @Test func manualCommandsNeverAcceptAnOfficialOrOversizedDebit() throws {
        let db = try DatabaseContainer(inMemory: true)
        let wallet = WalletRepository(container: db)
        let pool = EntitlementRecord(family: .allowancePool, issuer: "Bank", title: "One", valueDisplay: "1",
            logs: [.init(kind: .grant, deltaMinorUnits: 100, unit: .count, origin: .official)])
        try wallet.grantEntitlements([pool])
        for origin in EntitlementOrigin.allCases {
            let entry = EntitlementLogEntry(kind: .use, deltaMinorUnits: 200, unit: .count, origin: origin)
            #expect(throws: WriteConflict.invalidQuantity) { try wallet.recordEntitlementUse(entitlementId: pool.id, entry: entry) }
        }
        let external = EntitlementLogEntry(kind: .balanceCheckpoint, deltaMinorUnits: 10, unit: .count, origin: .official)
        #expect(throws: WriteConflict.invalidQuantity) {
            try wallet.recordBalanceCheckpoint(entitlementId: pool.id, checkpoint: external, basedOn: pool)
        }
        let unchanged = try #require(try wallet.fetchEntitlement(id: pool.id))
        #expect(unchanged.logs == pool.logs && unchanged.localRevision == pool.localRevision)
    }
}
