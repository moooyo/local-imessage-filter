import Foundation
import Testing
@testable import DealRadarCore

@Suite("Discovery issuer reconciliation, split term hygiene, and same-source revisions (#23-#25)")
struct DiscoveryReconciliationSplitRevisionTests {
    private let t0 = "2026-12-10T10:00:00Z"
    private let t1 = "2026-12-10T10:05:00Z"
    private let t2 = "2026-12-10T10:06:00Z"
    private let t3 = "2026-12-10T10:07:00Z"
    private var refNow: Date { ISO8601Timestamp.date(from: "2026-12-12T10:00:00Z")! }

    private let cmbVisa = HoldingRecord(
        id: "h-cmb-visa", kind: .card, institution: "招商银行",
        name: "招商银行Visa白金卡", network: .visa, tier: .platinum, cardType: .credit, last4: "1111"
    )
    private let ccbUnionPay = HoldingRecord(
        id: "h-ccb-up", kind: .card, institution: "中国建设银行",
        name: "建设银行龙卡银联信用卡", network: .unionpay, tier: .platinum, cardType: .credit, last4: "2222"
    )

    // MARK: - #23: Unified write/sync eligibility reconciliation without read-time divergence

    @Test("#23: bank -> card network -> bank persists reconciled fit, survives unlock & sync, and preserves co-brands")
    func multiStepIssuerReconciliationUnlockSyncAndCoBrands() throws {
        let db = try DatabaseContainer(inMemory: true)
        let sources = SourceRepository(container: db)
        let offers = OfferRepository(container: db)

        let src = try sources.captureSource(SourceRecord(
            id: "src-23", kind: .messages, streamKey: "sms", senderId: "95516",
            receivedAt: t0, rawText: "银联信用卡周三满100减20"
        ))
        let card = DiscoverCard(
            issuer: "招商银行", title: "周三满100减20", benefit: "刷卡满100立减20",
            category: .directDiscount, audience: .all, deadline: "2026-12-31"
        )
        let cmbFit = FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)])
        let offerID = try #require(try offers.commitDiscovery(
            [.init(card: card, target: nil, fit: cmbFit)], source: src, entries: [], attachments: [], now: t0
        ).created.first)
        let orig = try #require(try offers.fetchOffer(id: offerID))

        // Step 1: Bank -> Card Network (中国银联)
        let step1 = try offers.updateOfferFields(
            offerId: orig.id, patch: .init(issuer: "中国银联"), basedOn: orig, now: t1
        )
        #expect(step1.fitPredicate == (try offers.fetchOffer(id: step1.id))?.fitPredicate)
        #expect(step1.fitPredicate?.clauses.compactMap(\.bank) == [])
        #expect(step1.fitPredicate?.clauses.compactMap(\.network) == [.unionpay])
        #expect(OfferVisibility.providerKeys(for: step1) == ["unionpay"])
        #expect(FitEvaluator.evaluate(offer: step1, holdings: [ccbUnionPay], catalogInitialized: true) == .pending)
        #expect(OfferVisibility.includes(step1, scope: .discovery, holdings: [ccbUnionPay], catalogInitialized: true, now: refNow))
        #expect(!OfferVisibility.includes(step1, scope: .discovery, holdings: [cmbVisa], catalogInitialized: true, now: refNow))

        // Step 2: Card Network -> Bank (中国建设银行)
        let step2 = try offers.updateOfferFields(
            offerId: step1.id, patch: .init(issuer: "中国建设银行"), basedOn: step1, now: t2
        )
        #expect(step2.aiUpdatedAt > step1.aiUpdatedAt)
        #expect(step2.fitPredicate == (try offers.fetchOffer(id: step2.id))?.fitPredicate)
        #expect(step2.fitPredicate?.clauses.compactMap(\.bank) == ["中国建设银行"])
        #expect(OfferVisibility.providerKeys(for: step2) == ["ccb"])

        // Unlocking issuer must never resurrect stale CMB fit.
        let unlocked = try offers.unlockOfferField(offerId: step2.id, fieldKey: "issuer", basedOn: step2, now: t3)
        #expect(unlocked.fitPredicate?.clauses.compactMap(\.bank) == ["中国建设银行"])
        #expect(OfferVisibility.includes(unlocked, scope: .discovery, holdings: [ccbUnionPay], catalogInitialized: true, now: refNow))
        #expect(!OfferVisibility.includes(unlocked, scope: .discovery, holdings: [cmbVisa], catalogInitialized: true, now: refNow))

        // Syncing against an older replica with newer aiUpdatedAt + stale CMB fit reconciles commutatively.
        var staleRemote = orig
        staleRemote.aiUpdatedAt = "2026-12-10T10:08:00Z"
        staleRemote.fitPredicate = cmbFit
        let mergedLR = SyncMergeRules.mergeOffer(local: unlocked, remote: staleRemote)
        let mergedRL = SyncMergeRules.mergeOffer(local: staleRemote, remote: unlocked)
        #expect(mergedLR.fitPredicate == mergedRL.fitPredicate)
        #expect(mergedLR.fitPredicate?.clauses.compactMap(\.bank) == ["中国建设银行"])

        // Positive control: genuine co-brand evidence (UnionPay + CMB) preserves CMB partner bank clause.
        let coSrc = try sources.captureSource(SourceRecord(
            id: "src-23-cobrand", kind: .messages, streamKey: "sms", senderId: "95516",
            receivedAt: t0, rawText: "中国银联联合招商银行信用卡周三满100减20"
        ))
        let coID = try #require(try offers.commitDiscovery(
            [.init(card: card, target: nil, fit: cmbFit)], source: coSrc, entries: [], attachments: [], now: t0
        ).created.first)
        let coOrig = try #require(try offers.fetchOffer(id: coID))
        let coEdited = try offers.updateOfferFields(
            offerId: coOrig.id, patch: .init(issuer: "中国银联"), basedOn: coOrig, now: t1
        )
        #expect(coEdited.fitPredicate?.clauses.compactMap(\.bank) == ["招商银行"])
        #expect(OfferVisibility.providerKeys(for: coEdited) == ["cmb", "unionpay"])
    }

    // MARK: - #24: Splitting mis-merged source cleans unlocked generated terms & fit on remaining offer

    @Test("#24: splitting mis-merged CCB source strips unlocked CCB benefit, path, and fit from remaining CMB offer while honoring user locks")
    func splitCleansUnlockedMisMergedTermsAndHonorsUserLocks() throws {
        let db = try DatabaseContainer(inMemory: true)
        let sources = SourceRepository(container: db)
        let offers = OfferRepository(container: db)

        let s1 = try sources.captureSource(SourceRecord(
            id: "src-24-cmb", kind: .messages, streamKey: "sms", senderId: "95555",
            receivedAt: "2026-12-01T10:00:00Z", rawText: "【招商银行】12月消费满100返20"
        ))
        let offerID = try #require(try offers.commitDiscovery(
            [.init(
                card: DiscoverCard(issuer: "招商银行", title: "12月消费返现", benefit: "消费满100返20",
                                   category: .taskCampaign, audience: .all, deadline: "2026-12-31"),
                target: nil,
                fit: FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)])
            )],
            source: s1, entries: [], attachments: [], now: "2026-12-01T10:00:01Z"
        ).created.first)
        let offer0 = try #require(try offers.fetchOffer(id: offerID))

        let s2 = try sources.captureSource(SourceRecord(
            id: "src-24-ccb", kind: .messages, streamKey: "sms", senderId: "95533",
            receivedAt: t0, rawText: "【建设银行】双十二消费满200返50，路径：建行生活App"
        ))
        _ = try offers.commitDiscovery(
            [.init(
                card: DiscoverCard(issuer: "中国建设银行", title: "双十二返现", benefit: "建设银行信用卡满200返50",
                                   category: .taskCampaign, audience: .all, deadline: "2026-12-31", path: "建行生活App"),
                target: offer0,
                fit: FitPredicate(clauses: [SingleCardClause(bank: "中国建设银行", cardType: .credit)])
            )],
            source: s2, entries: [], attachments: [], now: t0
        )

        let (remaining, splitOff) = try offers.splitEvidence(
            from: offerID, sourceIds: [s2.id], newTitle: "建行双十二返现", newBenefit: "建设银行信用卡满200返50", now: t1
        )
        #expect(remaining.issuer == "招商银行")
        #expect(remaining.path == nil)
        #expect(!remaining.benefit.contains("建设银行"))
        #expect(remaining.fitPredicate == nil)
        #expect(OfferVisibility.providerKeys(for: remaining) == ["cmb"])
        #expect(FitEvaluator.evaluate(offer: remaining, holdings: [cmbVisa], catalogInitialized: true) == .pending)
        #expect(OfferVisibility.includes(remaining, scope: .discovery, holdings: [cmbVisa], catalogInitialized: true, now: refNow))
        #expect(!OfferVisibility.includes(remaining, scope: .discovery, holdings: [ccbUnionPay], catalogInitialized: true, now: refNow))
        #expect(splitOff.issuer == "中国建设银行")
        #expect(splitOff.path == "建行生活App")

        // Positive control: user-locked benefit mentioning a partner bank survives split.
        let lockOffer = try offers.insertOffer(OfferRecord(
            id: "offer-24-locked", issuer: "招商银行", title: "联合返现", benefit: "招商银行×建设银行联合满100返20",
            category: .taskCampaign, deadline: "2026-12-31",
            evidence: [
                OfferEvidence(sourceId: s1.id, kind: .official, speaker: "95555", note: s1.rawText, observedAt: "2026-12-01T10:00:00Z"),
                OfferEvidence(sourceId: s2.id, kind: .official, speaker: "95533", note: s2.rawText, observedAt: t0),
            ],
            sourceIds: [s1.id, s2.id], publishedAt: "2026-12-01T10:00:00Z"
        ))
        let locked = try offers.updateOfferFields(
            offerId: lockOffer.id, patch: .init(benefit: "招商银行×建设银行联合满100返20"), basedOn: lockOffer, now: t0
        )
        let (lockedRem, _) = try offers.splitEvidence(from: locked.id, sourceIds: [s2.id], now: t1)
        #expect(lockedRem.benefit == "招商银行×建设银行联合满100返20")
    }

    // MARK: - #25: Same-source attachment revisions (official placeholder title/category & community-only)

    @Test("#25: official revision replaces unlocked placeholder title/category, community revision updates community-only offer without overwriting official")
    func sameSourceRevisionPlaceholderAndCommunityBoundaries() throws {
        let db = try DatabaseContainer(inMemory: true)
        let sources = SourceRepository(container: db)
        let offers = OfferRepository(container: db)

        // 1. Official SMS placeholder rev1 -> poster rev2 updates title & category.
        let sms1 = try sources.captureSource(SourceRecord(
            id: "src-25-sms", kind: .messages, streamKey: "sms", senderId: "95555",
            receivedAt: t0, attachmentRetryAttempts: 1, rawText: "【招商银行】新活动上线，详见海报"
        ))
        let smsOfferID = try #require(try offers.commitDiscovery(
            [.init(
                card: DiscoverCard(issuer: "招商银行", title: "招商银行新活动", benefit: "详见海报",
                                   category: .directDiscount, audience: .all, deadline: "2026-12-31", path: "掌上生活"),
                target: nil,
                fit: FitPredicate(clauses: [SingleCardClause(bank: "招商银行")])
            )],
            source: sms1, entries: [], attachments: [], now: t0
        ).created.first)
        let smsOffer1 = try #require(try offers.fetchOffer(id: smsOfferID))
        let sms2 = try sources.updateAttachmentRetry(
            sourceId: sms1.id, materializedHashes: ["poster-official"], stillMissing: false, now: t1
        )
        let officialPoster = AttachmentRef(sha256: "poster-official", ext: "jpg", role: .poster, sourceId: sms2.id)
        let smsRev2Card = DiscoverCard(
            issuer: "招商银行", title: "招行12月境外消费笔笔返10%", benefit: "境外线下消费笔笔返10%，上限500元",
            category: .taskCampaign, audience: .existingCustomer, deadline: "2026-12-25", path: "掌上生活App-精选-境外返现"
        )
        _ = try offers.commitDiscovery(
            [.init(card: smsRev2Card, target: smsOffer1, fit: FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit, network: .visa)]))],
            source: sms2, entries: [], attachments: [officialPoster], now: t1
        )
        let smsOffer2 = try #require(try offers.fetchOffer(id: smsOfferID))
        #expect(smsOffer2.title == "招行12月境外消费笔笔返10%")
        #expect(smsOffer2.category == .taskCampaign)
        #expect(smsOffer2.benefit == "境外线下消费笔笔返10%，上限500元")
        #expect(smsOffer2.deadline == "2026-12-25")

        // Concrete title/category must not be overwritten by a later revision, and community revision cannot overwrite official.
        let wxOnOfficial1 = try sources.captureSource(SourceRecord(
            id: "src-25-wx-on-off", kind: .wxGroup, streamKey: "wx:g1", senderId: "群友A",
            receivedAt: t1, attachmentRetryAttempts: 1, rawText: "群里转发招行海报"
        ))
        _ = try offers.commitDiscovery(
            [.init(card: DiscoverCard(issuer: "招商银行", title: "群传标题", benefit: "详见群图片", category: .directDiscount, audience: .all),
                   target: smsOffer2, fit: nil)],
            source: wxOnOfficial1, entries: [], attachments: [], now: t1
        )
        let smsWithWx = try #require(try offers.fetchOffer(id: smsOfferID))
        let wxOnOfficial2 = try sources.updateAttachmentRetry(
            sourceId: wxOnOfficial1.id, materializedHashes: ["poster-wx-off"], stillMissing: false, now: t2
        )
        _ = try offers.commitDiscovery(
            [.init(card: DiscoverCard(issuer: "招商银行", title: "群传新标题", benefit: "群友说返1%", category: .directDiscount, audience: .all, deadline: "2026-12-15"),
                   target: smsWithWx, fit: nil)],
            source: wxOnOfficial2, entries: [], attachments: [AttachmentRef(sha256: "poster-wx-off", ext: "jpg", role: .poster, sourceId: wxOnOfficial2.id)], now: t2
        )
        let officialAfterCommunity = try #require(try offers.fetchOffer(id: smsOfferID))
        #expect(officialAfterCommunity.benefit == "境外线下消费笔笔返10%，上限500元")
        #expect(officialAfterCommunity.deadline == "2026-12-25")
        #expect(officialAfterCommunity.title == "招行12月境外消费笔笔返10%")
        #expect(officialAfterCommunity.category == .taskCampaign)

        // 2. Pure community (.wxGroup) same-source, same-sender revision updates unlocked terms & stays community-only.
        let wx1 = try sources.captureSource(SourceRecord(
            id: "src-25-wx", kind: .wxGroup, streamKey: "wx:g1", senderId: "群友A",
            receivedAt: t0, attachmentRetryAttempts: 1, rawText: "群友分享招行12月返现海报，图片加载中"
        ))
        let wxOfferID = try #require(try offers.commitDiscovery(
            [.init(
                card: DiscoverCard(issuer: "招商银行", title: "招行12月返现", benefit: "详见群图片",
                                   category: .taskCampaign, audience: .all, deadline: "2026-12-31", path: "App首页"),
                target: nil,
                fit: FitPredicate(clauses: [SingleCardClause(bank: "招商银行")])
            )],
            source: wx1, entries: [], attachments: [], now: t0
        ).created.first)
        let wxOffer1 = try #require(try offers.fetchOffer(id: wxOfferID))
        let wx2 = try sources.updateAttachmentRetry(
            sourceId: wx1.id, materializedHashes: ["poster-wx"], stillMissing: false, now: t1
        )
        let wxAttachment = AttachmentRef(sha256: "poster-wx", ext: "jpg", role: .poster, sourceId: wx2.id)
        let wxPlan2 = OfferRepository.DiscoveryPlan(
            card: DiscoverCard(issuer: "招商银行", title: "招行12月周三满200返50", benefit: "周三消费满200返50",
                               category: .taskCampaign, audience: .existingCustomer, deadline: "2026-12-20", path: "掌上生活App-精选"),
            target: wxOffer1,
            fit: FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)])
        )
        let preview = try offers.previewDiscovery([wxPlan2], source: wx2, entries: [], attachments: [wxAttachment], now: t1)
        let changedFields = Set(preview.first?.termChanges.map(\.field) ?? [])
        #expect(changedFields == ["title", "benefit", "audience", "deadline", "path", "fit_json"])

        _ = try offers.commitDiscovery([wxPlan2], source: wx2, entries: [], attachments: [wxAttachment], now: t1)
        let wxOffer2 = try #require(try offers.fetchOffer(id: wxOfferID))
        #expect(wxOffer2.title == "招行12月周三满200返50")
        #expect(wxOffer2.benefit == "周三消费满200返50")
        #expect(wxOffer2.deadline == "2026-12-20")
        #expect(wxOffer2.path == "掌上生活App-精选")
        #expect(wxOffer2.fitPredicate?.clauses.first?.cardType == .credit)
        #expect(wxOffer2.attachments == [wxAttachment])
        #expect(wxOffer2.evidence.allSatisfy { $0.kind == .community })

        // User-locked title on placeholder offer is respected and reported as blockedByUserLock.
        let lockSms1 = try sources.captureSource(SourceRecord(
            id: "src-25-lock", kind: .messages, streamKey: "sms", senderId: "95555",
            receivedAt: t0, attachmentRetryAttempts: 1, rawText: "【招商银行】新活动，详见海报"
        ))
        let lockID = try #require(try offers.commitDiscovery(
            [.init(card: DiscoverCard(issuer: "招商银行", title: "招商银行新活动", benefit: "详见海报",
                                      category: .directDiscount, audience: .all), target: nil, fit: nil)],
            source: lockSms1, entries: [], attachments: [], now: t0
        ).created.first)
        let lockOffer1 = try #require(try offers.fetchOffer(id: lockID))
        let lockOfferEdited = try offers.updateOfferFields(
            offerId: lockID, patch: .init(title: "招商银行新活动", category: .directDiscount), basedOn: lockOffer1, now: t0
        )
        let lockSms2 = try sources.updateAttachmentRetry(
            sourceId: lockSms1.id, materializedHashes: ["poster-lock"], stillMissing: false, now: t1
        )
        let lockPreview = try offers.previewDiscovery(
            [.init(card: smsRev2Card, target: lockOfferEdited, fit: nil)],
            source: lockSms2, entries: [], attachments: [], now: t1
        )
        let blockedFields = Set((lockPreview.first?.termChanges ?? []).filter(\.blockedByUserLock).map(\.field))
        #expect(blockedFields == ["title", "category"])
        _ = try offers.commitDiscovery(
            [.init(card: smsRev2Card, target: lockOfferEdited, fit: nil)],
            source: lockSms2, entries: [], attachments: [], now: t1
        )
        let lockOffer2 = try #require(try offers.fetchOffer(id: lockID))
        #expect(lockOffer2.title == "招商银行新活动")
        #expect(lockOffer2.category == .directDiscount)
        #expect(lockOffer2.benefit == "境外线下消费笔笔返10%，上限500元")
    }
}
