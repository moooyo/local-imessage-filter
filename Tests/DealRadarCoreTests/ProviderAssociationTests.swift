import CloudKit
import Testing
@testable import DealRadarCore

@Suite("Current providers, separate from historical matching keys")
struct ProviderAssociationTests {
    private let t0 = "2026-12-01T00:00:00.000Z"
    private let t1 = "2026-12-02T00:00:00.000Z"
    private let t2 = "2026-12-03T00:00:00.000Z"
    private let alipay = HoldingRecord(kind: .account, institution: "支付宝", name: "Payment")
    private let cmb = HoldingRecord(kind: .card, institution: "招商银行", name: "经典白", network: .unionpay)
    private let visa = HoldingRecord(kind: .card, institution: "建设银行", name: "Credit", network: .visa)

    private func offer(issuer: String = "Store", benefit: String = "10", providers: [String] = []) -> OfferRecord {
        OfferRecord(id: "o", issuer: issuer, entityKeys: ["alipay", "cmb"], providerKeys: providers,
                    title: "Coffee", benefit: benefit, category: .directDiscount, createdAt: t0, aiUpdatedAt: t0)
    }

    private func wire(_ row: OfferRecord) throws -> OfferRecord {
        try #require(CloudKitRecordCodec.decodeOffer(from: CloudKitRecordCodec.encode(row)))
    }

    private func check(_ row: OfferRecord, holding: HoldingRecord, matches: Bool) {
        let index = LocalSearchEngine(offers: [row])
        #expect(OfferVisibility.isAssociated(row, holdings: [holding]) == matches)
        #expect(index.search(query: "", scope: .discovery, holdings: [holding], includeIneligible: true).count == (matches ? 1 : 0))
        #expect(index.search(query: "", tokens: [.issuer(holding.institution)]).count == (matches ? 1 : 0))
    }

    @Test func automaticReplacementAndLateReplayUseCurrentTerms() throws {
        let repo = OfferRepository(container: try DatabaseContainer(inMemory: true))
        let original = try repo.insertOffer(offer(issuer: "招行", benefit: "支付宝支付满50减10"))
        check(original, holding: alipay, matches: true)
        var next = try repo.applyAIEnrichment(offerId: original.id, updatedBenefit: "云闪付支付满50减10", now: t1)
        check(next, holding: alipay, matches: false)
        // Even a stale canonicalIssuer must not reintroduce the previous bank.
        next.issuer = "交通银行"
        check(next, holding: cmb, matches: false)
        let index = LocalSearchEngine(offers: [next])
        for query in ["cmb", "zhaohang", "alipay"] { #expect(index.search(query: query).isEmpty) }
        for query in ["jiaohang", "yunshanfu"] { #expect(index.search(query: query).count == 1) }
        for (left, right) in [(original, next), (next, original)] {
            let result = SyncMergeRules.mergeOffer(local: left, remote: try wire(right))
            #expect(result.entityKeys.contains("alipay") && result.entityKeys.contains("cmb"))
            #expect(OfferVisibility.providerKeys(for: result) == ["bocom", "cloudquickpass"])
        }
    }

    @Test func historicalKeysCannotAssociateAlone() {
        let row = offer()
        check(row, holding: alipay, matches: false)
        check(row, holding: cmb, matches: false)
        #expect(LocalSearchEngine(offers: [row]).search(query: "alipay").isEmpty)
    }

    @Test func titlePunctuationAndUnlockKeepExplicitPlatform() throws {
        let repo = OfferRepository(container: try DatabaseContainer(inMemory: true))
        let initial = try repo.insertOffer(offer(providers: ["支付宝", "alipay"]))
        let edited = try repo.updateOfferFields(offerId: initial.id, patch: .init(title: "Coffee!"), basedOn: initial, now: t1)
        let unlocked = try repo.unlockOfferField(offerId: edited.id, fieldKey: "title", basedOn: edited, now: t2)
        for row in [initial, edited, unlocked] {
            #expect(row.providerKeys == ["alipay"])
            check(row, holding: alipay, matches: true)
        }
        let index = LocalSearchEngine(offers: [unlocked])
        for query in ["alipay", "zhifubao"] { #expect(index.search(query: query).count == 1) }
    }

    @Test func explicitAssociationOutlivesOverlappingText() throws {
        let repo = OfferRepository(container: try DatabaseContainer(inMemory: true))
        let row = try repo.insertOffer(offer(benefit: "支付宝支付立减10元", providers: ["支付宝"]))
        let updated = try repo.applyAIEnrichment(offerId: row.id, updatedBenefit: "满50立减10元", now: t1)
        check(updated, holding: alipay, matches: true)
    }

    @Test func paymentAndEligibilityProvidersDoNotLeakAcrossBanks() {
        var row = offer()
        row.planningRules = .init(paymentChannel: "微信支付/云闪付")
        #expect(OfferVisibility.providerKeys(for: row) == ["cloudquickpass", "store", "wechatpay"])
        for platform in ["微信支付", "云闪付"] {
            check(row, holding: .init(kind: .account, institution: platform, name: platform), matches: true)
        }
        row.planningRules = .init(paymentChannel: "支付宝")
        #expect(OfferVisibility.providerKeys(for: row) == ["alipay", "store"])
        row.planningRules = nil
        row.fitPredicate = .init(clauses: [.init(bank: "中行")])
        check(row, holding: .init(kind: .card, institution: "中国银行", name: "Credit"), matches: true)
        row.fitPredicate = .init(clauses: [.init(bank: "招行", network: .visa)])
        check(row, holding: cmb, matches: true)
        check(row, holding: visa, matches: false)
        row.fitPredicate = .init(clauses: [.init(network: .visa)])
        #expect(OfferVisibility.isAssociated(row, holdings: [visa]))
        #expect(LocalSearchEngine(offers: [row]).search(query: "", tokens: [.issuer("Visa")]).count == 1)
        row.fitPredicate = .init(clauses: [.init(specificProduct: "经典白")])
        #expect(OfferVisibility.isAssociated(row, holdings: [cmb]))
        #expect(!OfferVisibility.isAssociated(row, holdings: [visa]))
    }

    @Test func explicitReplacementAndClearConvergeWithConcurrentTitle() throws {
        let a = try DatabaseContainer(inMemory: true), b = try DatabaseContainer(inMemory: true)
        let left = OfferRepository(container: a), right = OfferRepository(container: b)
        let first = try left.insertOffer(offer(providers: ["支付宝"]))
        try SyncApplier(container: b).applyCloudKitBatch(.init(offers: [try wire(first)]))
        let edited = try right.updateOfferFields(offerId: first.id, patch: .init(title: "Coffee!"), basedOn: first, now: t1)
        let replaced = try left.updateOfferFields(offerId: first.id, patch: .init(providerKeys: ["招行"]), basedOn: first, now: t1)
        try SyncApplier(container: a).applyCloudKitBatch(.init(offers: [try wire(edited)]))
        try SyncApplier(container: b).applyCloudKitBatch(.init(offers: [try wire(replaced)]))
        for repo in [left, right] {
            let result = try #require(try repo.fetchOffer(id: first.id))
            #expect(result.title == "Coffee!" && result.providerKeys == ["cmb"])
            check(result, holding: alipay, matches: false)
        }
        let cleared = try left.updateOfferFields(offerId: first.id, patch: .init(providerKeys: []), basedOn: replaced, now: t2)
        try SyncApplier(container: b).applyCloudKitBatch(.init(offers: [try wire(cleared), try wire(replaced), try wire(first)]))
        #expect(try right.fetchOffer(id: first.id)?.providerKeys == [])
    }
}
