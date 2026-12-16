import CloudKit
import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Discovery #21-#23: traceable issuer fit reconciliation, field-level split hygiene, and same-source revisions")
struct DiscoveryFieldSupportAndReconciliationTests {
    private let t0 = "2026-06-15T10:00:00Z"
    private let t1 = "2026-06-15T10:01:00Z"
    private let t2 = "2026-06-15T10:02:00Z"
    private let t3 = "2026-06-15T10:05:00Z"
    private let t4 = "2026-06-15T10:10:00Z"
    private var nowDate: Date { ISO8601Timestamp.date(from: t0)! }

    private let cmbVisa = HoldingRecord(
        id: "h-cmb-visa", kind: .card, institution: "招商银行",
        name: "招行Visa全币种", network: .visa, tier: .gold, cardType: .credit
    )
    private let icbcUnionPay = HoldingRecord(
        id: "h-icbc-up", kind: .card, institution: "工商银行",
        name: "工行银联卡", network: .unionpay, tier: .classic, cardType: .credit
    )
    private let cmbGold = HoldingRecord(
        id: "h-cmb-gold", kind: .card, institution: "招商银行",
        name: "招行金卡", network: .unionpay, tier: .gold, cardType: .credit
    )
    private let cmbPlatinum = HoldingRecord(
        id: "h-cmb-plat", kind: .card, institution: "招商银行",
        name: "招行经典白金卡", network: .unionpay, tier: .platinum, cardType: .credit
    )
    private let bocomCredit = HoldingRecord(
        id: "h-bocom-credit", kind: .card, institution: "交通银行",
        name: "交行信用卡", network: .unionpay, tier: .gold, cardType: .credit
    )

    // MARK: - #21: Title-only edit and traceable network/bank issuer reconciliation

    @Test("#21: title-only edit after bank->network issuer edit preserves independent Visa branch and subsequent network->bank replaces only UnionPay")
    func titleOnlyEditPreservesIndependentVisaBranch() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)

        var offer = OfferRecord(
            issuer: "工商银行",
            entityKeys: ["icbc", "visa"],
            title: "境外消费返现",
            benefit: "境外消费满额返现",
            category: .directDiscount,
            fitPredicate: FitPredicate(clauses: [
                SingleCardClause(bank: "工商银行", minTier: .platinum),
                SingleCardClause(network: .visa),
            ]),
            evidence: [OfferEvidence(sourceId: "s-21-a", kind: .official, note: "境外消费满额返现", observedAt: t0)],
            sourceIds: ["s-21-a"],
            publishedAt: t0, createdAt: t0, aiUpdatedAt: t0
        )
        offer = try offers.insertOffer(offer)

        // Step 1: Issuer ICBC -> UnionPay replaces only ICBC branch and preserves Visa branch.
        let afterIssuer = try offers.updateOfferFields(
            offerId: offer.id, patch: .init(issuer: "银联"), basedOn: offer, now: t1
        )
        #expect(afterIssuer.fitPredicate?.clauses == [
            SingleCardClause(network: .unionpay),
            SingleCardClause(network: .visa),
        ])
        #expect(FitEvaluator.evaluate(offer: afterIssuer, holdings: [cmbVisa], catalogInitialized: true) == .pending)
        #expect(OfferVisibility.includes(afterIssuer, scope: .discovery, holdings: [cmbVisa], catalogInitialized: true, now: nowDate))

        // Step 2: Title-only edit must NEVER delete the independent Visa clause.
        let afterTitle = try offers.updateOfferFields(
            offerId: afterIssuer.id, patch: .init(title: "境外消费返现（改标题）"), basedOn: afterIssuer, now: t2
        )
        #expect(afterTitle.fitPredicate == afterIssuer.fitPredicate)
        #expect(afterTitle.fitPredicate?.clauses.contains(SingleCardClause(network: .visa)) == true)
        #expect(FitEvaluator.evaluate(offer: afterTitle, holdings: [cmbVisa], catalogInitialized: true) == .pending)
        #expect(OfferVisibility.includes(afterTitle, scope: .discovery, holdings: [cmbVisa], catalogInitialized: true, now: nowDate))

        // Step 3: Subsequent AI enrichment with nil previousIssuer must also preserve Visa.
        let afterEnrich = try offers.applyAIEnrichment(
            offerId: afterTitle.id,
            fitPredicate: afterTitle.fitPredicate,
            now: t3
        )
        #expect(afterEnrich.fitPredicate?.clauses == [
            SingleCardClause(network: .unionpay),
            SingleCardClause(network: .visa),
        ])

        // Step 4: Editing issuer UnionPay -> CMB replaces ONLY the UnionPay clause, keeping Visa intact.
        let afterSecondIssuer = try offers.updateOfferFields(
            offerId: afterEnrich.id, patch: .init(issuer: "招商银行"), basedOn: afterEnrich, now: t4
        )
        #expect(afterSecondIssuer.fitPredicate?.clauses == [
            SingleCardClause(bank: "招商银行"),
            SingleCardClause(network: .visa),
        ])
        #expect(OfferVisibility.includes(afterSecondIssuer, scope: .discovery, holdings: [cmbVisa], catalogInitialized: true, now: nowDate))

        // Sync commutativity against a stale replica with the original ICBC+Visa fit.
        var staleRemote = offer
        staleRemote.aiUpdatedAt = "2026-06-15T10:15:00Z"
        let lr = SyncMergeRules.mergeOffer(local: afterIssuer, remote: staleRemote)
        let rl = SyncMergeRules.mergeOffer(local: staleRemote, remote: afterIssuer)
        #expect(lr.fitPredicate == rl.fitPredicate)
        #expect(lr.fitPredicate?.clauses == [
            SingleCardClause(network: .unionpay),
            SingleCardClause(network: .visa),
        ])
    }

    @Test("#21: direct network->bank issuer edit reconciles unmarked network clause while preserving co-brands and partner banks")
    func directNetworkToBankIssuerEditReconcilesTraceableClause() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)

        // 1. AI originally extracted UnionPay + [network: .unionpay] (no prior marker); user corrects to CMB.
        var direct = OfferRecord(
            issuer: "银联",
            entityKeys: ["unionpay"],
            title: "周六满100减20",
            benefit: "周六消费满100减20",
            category: .directDiscount,
            fitPredicate: FitPredicate(clauses: [SingleCardClause(network: .unionpay)]),
            evidence: [OfferEvidence(sourceId: "s-21-b", kind: .official, note: "周六消费满100减20", observedAt: t0)],
            sourceIds: ["s-21-b"],
            publishedAt: t0, createdAt: t0, aiUpdatedAt: t0
        )
        direct = try offers.insertOffer(direct)
        let edited = try offers.updateOfferFields(
            offerId: direct.id, patch: .init(issuer: "招商银行"), basedOn: direct, now: t1
        )
        #expect(edited.fitPredicate?.clauses == [SingleCardClause(bank: "招商银行")])
        #expect(edited.fitPredicate?.hasUnmodeledCondition == true)
        #expect(FitEvaluator.evaluate(offer: edited, holdings: [icbcUnionPay], catalogInitialized: true) == .ineligible)
        #expect(!OfferVisibility.includes(edited, scope: .discovery, holdings: [icbcUnionPay], catalogInitialized: true, now: nowDate))
        #expect(FitEvaluator.evaluate(offer: edited, holdings: [cmbGold], catalogInitialized: true) == .pending)
        #expect(OfferVisibility.includes(edited, scope: .discovery, holdings: [cmbGold], catalogInitialized: true, now: nowDate))

        // 2. Genuine UnionPay+CMB co-brand preserves UnionPay network clause.
        var cobrand = OfferRecord(
            issuer: "银联",
            entityKeys: ["unionpay", "cmb"],
            title: "周六满100减20",
            benefit: "周六消费满100减20",
            category: .directDiscount,
            fitPredicate: FitPredicate(clauses: [SingleCardClause(network: .unionpay)]),
            evidence: [OfferEvidence(sourceId: "s-21-co", kind: .official, note: "中国银联联合招商银行周六满100减20", observedAt: t0)],
            sourceIds: ["s-21-co"],
            publishedAt: t0, createdAt: t0, aiUpdatedAt: t0
        )
        cobrand = try offers.insertOffer(cobrand)
        let editedCobrand = try offers.updateOfferFields(
            offerId: cobrand.id, patch: .init(issuer: "招商银行"), basedOn: cobrand, now: t1
        )
        #expect(editedCobrand.fitPredicate?.clauses == [SingleCardClause(network: .unionpay)])

        // 3. Designated partner bank clause on a UnionPay offer is preserved when issuer changes to Mastercard.
        var partner = OfferRecord(
            issuer: "银联",
            entityKeys: ["unionpay", "cmb"],
            title: "联合活动",
            benefit: "满100减20",
            category: .directDiscount,
            fitPredicate: FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)]),
            evidence: [OfferEvidence(sourceId: "s-21-partner", kind: .official, note: "满100减20", observedAt: t0)],
            sourceIds: ["s-21-partner"],
            publishedAt: t0, createdAt: t0, aiUpdatedAt: t0
        )
        partner = try offers.insertOffer(partner)
        let editedPartner = try offers.updateOfferFields(
            offerId: partner.id, patch: .init(issuer: "万事达"), basedOn: partner, now: t1
        )
        #expect(editedPartner.fitPredicate?.clauses == [SingleCardClause(bank: "招商银行", cardType: .credit)])
    }

    // MARK: - #22: Field-level support and selective qualification branch cleanup on split

    @Test("#22: splitting another same-bank SMS off a poster offer preserves poster benefit, path, providers, and fit")
    func splitSameBankSMSPreservesRemainingPosterOffer() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)

        let sPoster = try sources.captureSource(SourceRecord(
            id: "s-poster-22", kind: .poster, streamKey: "poster", upstreamId: "p1", senderId: nil,
            receivedAt: t0, rawText: "十元风暴海报"
        ))
        let sOtherCmb = try sources.captureSource(SourceRecord(
            id: "s-cmb2-22", kind: .messages, streamKey: "sms", upstreamId: "u3", senderId: "95555",
            receivedAt: t0, rawText: "【招商银行】周五满50减10"
        ))

        let offer = try offers.insertOffer(OfferRecord(
            issuer: "招商银行",
            entityKeys: ["cmb"],
            providerKeys: ["cmb"],
            title: "招行十元风暴",
            benefit: "招商银行信用卡消费达标领好礼",
            category: .taskCampaign,
            path: "掌上生活 App - 十元风暴",
            fitPredicate: FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)]),
            evidence: [
                OfferEvidence(sourceId: sPoster.id, kind: .official, note: "十元风暴海报", observedAt: t0),
                OfferEvidence(sourceId: sOtherCmb.id, kind: .official, speaker: "95555", note: "【招商银行】周五满50减10", observedAt: t0),
            ],
            sourceIds: [sPoster.id, sOtherCmb.id],
            publishedAt: t0, createdAt: t0, aiUpdatedAt: t0
        ))

        let (remaining, _) = try offers.splitEvidence(from: offer.id, sourceIds: [sOtherCmb.id], now: t3)
        #expect(remaining.benefit == "招商银行信用卡消费达标领好礼")
        #expect(remaining.path == "掌上生活 App - 十元风暴")
        #expect(remaining.providerKeys == ["cmb"])
        #expect(remaining.fitPredicate == FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)]))
    }

    @Test("#22: splitting BOCOM source off multi-bank offer removes only the BOCOM fit branch and preserves CMB platinum threshold")
    func splitMultiBankOfferRemovesOnlyUnsupportedQualificationBranch() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)

        let sCmb = try sources.captureSource(SourceRecord(
            id: "s-cmb-22b", kind: .messages, streamKey: "sms", upstreamId: "u1", senderId: "95555",
            receivedAt: t0, rawText: "【招商银行】白金卡满1000返50"
        ))
        let sBocom = try sources.captureSource(SourceRecord(
            id: "s-bocom-22b", kind: .messages, streamKey: "sms", upstreamId: "u4", senderId: "95559",
            receivedAt: t0, rawText: "【交通银行】周末满100减20"
        ))

        let offer = try offers.insertOffer(OfferRecord(
            issuer: "招商银行",
            entityKeys: ["cmb", "bocom"],
            providerKeys: ["cmb", "bocom"],
            title: "招行白金返现",
            benefit: "消费满1000返50",
            category: .directDiscount,
            fitPredicate: FitPredicate(clauses: [
                SingleCardClause(bank: "招商银行", minTier: .platinum),
                SingleCardClause(bank: "交通银行", cardType: .credit),
            ]),
            evidence: [
                OfferEvidence(sourceId: sCmb.id, kind: .official, speaker: "95555", note: "【招商银行】白金卡满1000返50", observedAt: t0),
                OfferEvidence(sourceId: sBocom.id, kind: .official, speaker: "95559", note: "【交通银行】周末满100减20", observedAt: t0),
            ],
            sourceIds: [sCmb.id, sBocom.id],
            publishedAt: t0, createdAt: t0, aiUpdatedAt: t0
        ))

        let (remaining, _) = try offers.splitEvidence(from: offer.id, sourceIds: [sBocom.id], now: t3)
        #expect(remaining.fitPredicate == FitPredicate(clauses: [SingleCardClause(bank: "招商银行", minTier: .platinum)]))
        #expect(remaining.providerKeys == ["cmb"])
        #expect(FitEvaluator.evaluate(offer: remaining, holdings: [cmbPlatinum], catalogInitialized: true) == .eligible)
        #expect(FitEvaluator.evaluate(offer: remaining, holdings: [cmbGold], catalogInitialized: true) == .pending)
        #expect(FitEvaluator.evaluate(offer: remaining, holdings: [bocomCredit], catalogInitialized: true) == .ineligible)
    }

    @Test("#22: field-level support on current sources clears only split-exclusive fields even for same-bank sources and converges under CloudKit sync")
    func fieldLevelSupportClearsOnlyExclusiveFieldsAndSyncsCommutatively() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)

        let sPoster = try sources.captureSource(SourceRecord(
            id: "s-poster-fs", kind: .poster, streamKey: "poster", upstreamId: "p-fs", senderId: nil,
            receivedAt: t0, rawText: "十元风暴海报"
        ))
        let posterCard = DiscoverCard(
            issuer: "招商银行", title: "招行十元风暴", benefit: "招商银行信用卡消费达标领好礼",
            category: .taskCampaign, audience: .all, path: "掌上生活 App - 十元风暴"
        )
        let posterFit = FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)])
        let offerID = try #require(try offers.commitDiscovery(
            [.init(card: posterCard, target: nil, fit: posterFit)],
            source: sPoster, entries: [], attachments: [], now: t0
        ).created.first)
        let afterPoster = try #require(try offers.fetchOffer(id: offerID))

        // Second same-bank SMS adds ONLY deadline & cadence (same timestamp so it fills missing optional terms without overwriting poster's benefit/path/fit).
        let sOtherCmb = try sources.captureSource(SourceRecord(
            id: "s-cmb2-fs", kind: .messages, streamKey: "sms", upstreamId: "u-fs", senderId: "95555",
            receivedAt: t0, rawText: "【招商银行】周五满50减10，限每周一次，截止2026-12-31"
        ))
        let otherCard = DiscoverCard(
            issuer: "招商银行", title: "招行周五满减", benefit: "周五满50减10",
            category: .directDiscount, audience: .all, cadence: "每周1次", deadline: "2026-12-31"
        )
        _ = try offers.commitDiscovery(
            [.init(card: otherCard, target: afterPoster, fit: nil)],
            source: sOtherCmb, entries: [], attachments: [], now: t1
        )
        let combined = try #require(try offers.fetchOffer(id: offerID))
        #expect(combined.benefit == "招商银行信用卡消费达标领好礼")
        #expect(combined.path == "掌上生活 App - 十元风暴")
        #expect(combined.cadence == "每周1次")
        #expect(combined.deadline == "2026-12-31")
        #expect(combined.fitPredicate == posterFit)

        // Sync commutativity across wire round-trip between combined and earlier replica.
        let wireCombined = try #require(CloudKitRecordCodec.decodeOffer(from: CloudKitRecordCodec.encode(combined)))
        let wirePoster = try #require(CloudKitRecordCodec.decodeOffer(from: CloudKitRecordCodec.encode(afterPoster)))
        let lr = SyncMergeRules.mergeOffer(local: wireCombined, remote: wirePoster)
        let rl = SyncMergeRules.mergeOffer(local: wirePoster, remote: wireCombined)
        #expect(lr.evidence == rl.evidence)
        #expect(lr.deadline == "2026-12-31" && rl.deadline == "2026-12-31")

        // Splitting sOtherCmb removes ONLY the fields exclusively supplied by sOtherCmb (cadence & deadline).
        let (remaining, _) = try offers.splitEvidence(from: offerID, sourceIds: [sOtherCmb.id], now: t3)
        #expect(remaining.benefit == "招商银行信用卡消费达标领好礼")
        #expect(remaining.path == "掌上生活 App - 十元风暴")
        #expect(remaining.fitPredicate == posterFit)
        #expect(remaining.cadence == nil)
        #expect(remaining.deadline == nil)
    }

    // MARK: - #23: Same-source delayed poster revision without placeholder wordlists or length heuristics

    @Test("#23: same-source delayed poster updates title, benefit, and category regardless of draft phrasing, while honoring user locks and community boundaries")
    func sameSourceDelayedPosterUpdatesTitleAndCategoryWithoutPlaceholderGuessing() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offers = OfferRepository(container: db)
        let sources = SourceRepository(container: db)

        // 1. Natural Chinese draft phrasing in wxGroup (F3-NEG) updates title, benefit, and category on poster revision.
        let wx1 = try sources.captureSource(SourceRecord(
            id: "src-f3-neg", kind: .wxGroup, streamKey: "stream-f3-neg", upstreamId: "up-f3-neg",
            senderId: "alice", receivedAt: t0, rawText: "转发海报"
        ))
        let draftCard = DiscoverCard(
            issuer: "招商银行",
            title: "招行活动海报",
            benefit: "详见附件海报图片，具体金额待加载",
            category: .taskCampaign,
            audience: .all
        )
        let createdID = try #require(try offers.commitDiscovery(
            [.init(card: draftCard, target: nil, fit: nil)],
            source: wx1, entries: [], attachments: [], now: t0
        ).created.first)
        let saved1 = try #require(try offers.fetchOffer(id: createdID))

        let wx2 = try sources.updateAttachmentRetry(
            sourceId: wx1.id, materializedHashes: ["sha-poster-f3-neg"], now: t4
        )
        let posterCard = DiscoverCard(
            issuer: "招商银行",
            title: "招商银行周五满100返20",
            benefit: "每周五消费满100返20元刷卡金",
            category: .directDiscount,
            audience: .all
        )
        let preview = try offers.previewDiscovery(
            [.init(card: posterCard, target: saved1, fit: nil)],
            source: wx2, entries: [], attachments: [], now: t4
        )
        let previewFields = Set(preview.first?.termChanges.map(\.field) ?? [])
        #expect(previewFields == ["title", "benefit", "category"])

        _ = try offers.commitDiscovery(
            [.init(card: posterCard, target: saved1, fit: nil)],
            source: wx2, entries: [], attachments: [], now: t4
        )
        let saved2 = try #require(try offers.fetchOffer(id: createdID))
        #expect(saved2.title == "招商银行周五满100返20")
        #expect(saved2.benefit == "每周五消费满100返20元刷卡金")
        #expect(saved2.category == .directDiscount)

        // 2. Official SMS with arbitrary concrete-looking draft phrasing also updates title & category on delayed poster,
        //    while user-locked title is protected and reported as blockedByUserLock.
        let sms1 = try sources.captureSource(SourceRecord(
            id: "src-f3-sms", kind: .messages, streamKey: "sms", upstreamId: "up-f3-sms",
            senderId: "95555", receivedAt: t0, rawText: "【招商银行】周五活动预热，详情见随附图片"
        ))
        let smsDraft = DiscoverCard(
            issuer: "招商银行",
            title: "周五预热通知",
            benefit: "详情见随附图片，具体档位与门槛稍后解析",
            category: .taskCampaign,
            audience: .all
        )
        let smsID = try #require(try offers.commitDiscovery(
            [.init(card: smsDraft, target: nil, fit: nil)],
            source: sms1, entries: [], attachments: [], now: t0
        ).created.first)
        let smsOffer1 = try #require(try offers.fetchOffer(id: smsID))
        let lockedTitleOffer = try offers.updateOfferFields(
            offerId: smsID, patch: .init(title: "我自定义的标题"), basedOn: smsOffer1, now: t1
        )
        let sms2 = try sources.updateAttachmentRetry(
            sourceId: sms1.id, materializedHashes: ["sha-poster-sms"], now: t4
        )
        let lockedPreview = try offers.previewDiscovery(
            [.init(card: posterCard, target: lockedTitleOffer, fit: nil)],
            source: sms2, entries: [], attachments: [], now: t4
        )
        let changes = lockedPreview.first?.termChanges ?? []
        #expect(changes.contains(.init(field: "title", previous: "我自定义的标题", proposed: "招商银行周五满100返20", blockedByUserLock: true)))
        #expect(changes.contains(.init(field: "category", previous: "task_campaign", proposed: "direct_discount", blockedByUserLock: false)))

        _ = try offers.commitDiscovery(
            [.init(card: posterCard, target: lockedTitleOffer, fit: nil)],
            source: sms2, entries: [], attachments: [], now: t4
        )
        let smsOffer2 = try #require(try offers.fetchOffer(id: smsID))
        #expect(smsOffer2.title == "我自定义的标题")
        #expect(smsOffer2.benefit == "每周五消费满100返20元刷卡金")
        #expect(smsOffer2.category == .directDiscount)

        // 3. Community poster revision still NEVER overwrites an official offer.
        let wxOnOff1 = try sources.captureSource(SourceRecord(
            id: "src-f3-wx-off", kind: .wxGroup, streamKey: "wx:g", upstreamId: "up-wx-off",
            senderId: "bob", receivedAt: t4, rawText: "群里转发招行海报"
        ))
        _ = try offers.commitDiscovery(
            [.init(card: draftCard, target: smsOffer2, fit: nil)],
            source: wxOnOff1, entries: [], attachments: [], now: t4
        )
        let smsWithWx = try #require(try offers.fetchOffer(id: smsID))
        let wxOnOff2 = try sources.updateAttachmentRetry(
            sourceId: wxOnOff1.id, materializedHashes: ["sha-wx-off"], now: "2026-06-15T10:15:00Z"
        )
        let communityOverride = DiscoverCard(
            issuer: "招商银行",
            title: "群友乱写标题",
            benefit: "群友乱写优惠",
            category: .taskCampaign,
            audience: .all
        )
        _ = try offers.commitDiscovery(
            [.init(card: communityOverride, target: smsWithWx, fit: nil)],
            source: wxOnOff2, entries: [], attachments: [], now: "2026-06-15T10:15:00Z"
        )
        let afterCommunityRev = try #require(try offers.fetchOffer(id: smsID))
        #expect(afterCommunityRev.title == "我自定义的标题")
        #expect(afterCommunityRev.benefit == "每周五消费满100返20元刷卡金")
        #expect(afterCommunityRev.category == .directDiscount)
    }
}
