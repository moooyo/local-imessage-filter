import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Audit #11, #18, #19: split personal effects, same-source revision enrichment, and issuer-fit reconciliation")
struct DiscoverySplitRevisionIssuerTests {
    private let t0 = "2026-12-01T10:00:00.000Z"
    private let t1 = "2026-12-05T10:00:00.000Z"
    private let t2 = "2026-12-06T10:00:00.000Z"
    private let t3 = "2026-12-10T10:00:00.000Z"

    private var nowDate: Date { ISO8601Timestamp.date(from: t3)! }

    private let cmbCredit = HoldingRecord(
        id: "hold-cmb-credit", kind: .card, institution: "招商银行",
        name: "招行经典白金卡", network: .unionpay, tier: .platinum, cardType: .credit
    )
    private let cmbDebit = HoldingRecord(
        id: "hold-cmb-debit", kind: .card, institution: "招商银行",
        name: "招行银联储蓄卡", network: .unionpay, tier: .classic, cardType: .debit
    )
    private let citicCredit = HoldingRecord(
        id: "hold-citic-credit", kind: .card, institution: "中信银行",
        name: "中信万豪白金卡", network: .unionpay, tier: .platinum, cardType: .credit
    )
    private let bocomCredit = HoldingRecord(
        id: "hold-bocom-credit", kind: .card, institution: "交通银行",
        name: "交行白麒麟", network: .unionpay, tier: .platinum, cardType: .credit
    )
    private let icbcCredit = HoldingRecord(
        id: "hold-icbc-credit", kind: .card, institution: "中国工商银行",
        name: "工行牡丹白金卡", network: .unionpay, tier: .platinum, cardType: .credit
    )

    // MARK: - #11: Split personal effects, single transfer, atomic multi-source blocking, no empty shell, providers, ReceiptFact

    @Test("#11: unambiguous single-source split moves participation, entitlement, and receipt facts once, rederives providers, and forbids empty shell")
    func unambiguousSplitMigratesPersonalEffectsRederivesProvidersAndPreventsEmptyShell() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let sourceRepo = SourceRepository(container: db)

        let s1 = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-cmb-1", kind: .wxOfficial, streamKey: "wx:1", upstreamId: "u1",
                receivedAt: t0, discoverStatus: .done, factStatus: .done,
                rawText: "招商银行年底消费返现50元"
            ),
            now: t0
        )
        let s2 = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-bocom-2", kind: .messages, streamKey: "messages:default", upstreamId: "u2",
                senderId: "95559", receivedAt: t1, discoverStatus: .done, factStatus: .pending,
                rawText: "【交通银行】您已成功报名最红星期五12月活动，并已发放25元立减金券码BOCOM25A。",
                blocks: [SourceBlock(id: "B1", author: "95559", text: "【交通银行】您已成功报名最红星期五12月活动，并已发放25元立减金券码BOCOM25A。")]
            ),
            now: t1
        )

        let offerA = try offerRepo.insertOffer(
            OfferRecord(
                id: "offer-a-cmb",
                issuer: "招商银行",
                providerKeys: ["cmb"],
                title: "招行年底消费返现",
                benefit: "满3000返50元",
                category: .taskCampaign,
                deadline: "2026-12-31",
                path: "掌上生活App",
                evidence: [OfferEvidence(sourceId: s1.id, blockId: "B1", kind: .official, note: s1.rawText, observedAt: t0)],
                sourceIds: [s1.id],
                publishedAt: t0, createdAt: t0, aiUpdatedAt: t0
            )
        )
        let offerB = try offerRepo.insertOffer(
            OfferRecord(
                id: "offer-b-bocom",
                issuer: "交通银行",
                providerKeys: ["bocom"],
                title: "交行最红星期五",
                benefit: "满100返25元",
                category: .taskCampaign,
                deadline: "2026-12-31",
                evidence: [OfferEvidence(sourceId: s2.id, blockId: "B1", kind: .official, note: s2.rawText, observedAt: t1)],
                sourceIds: [s2.id],
                publishedAt: t1, createdAt: t1, aiUpdatedAt: t1
            )
        )

        let enrollFact = FactReadItem(
            src: "B1", category: .enrollment, polarity: .confirmed,
            issuer: "交通银行", campaignName: "交行最红星期五",
            summary: "已报名12月最红星期五", period: "2026-12"
        )
        let grantFact = FactReadItem(
            src: "B1", category: .awardDelivered, polarity: .confirmed,
            issuer: "交通银行", campaignName: "交行最红星期五",
            summary: "发放25元立减金", quantity: 1, amount: 25, unit: .cny,
            credentialCode: "BOCOM25A", expiresAt: "2026-12-31", period: "2026-12", rewardKind: .voucher
        )
        let committed = try sourceRepo.commitFacts(
            [.init(fact: enrollFact, target: offerB), .init(fact: grantFact, target: offerB)],
            source: s2,
            now: t1
        )
        #expect(committed.applied == 2 && committed.queued == 0)

        // Wrongly merge B -> A; receipt facts must also move B -> A.
        let merged = try offerRepo.mergeOffers(sourceOfferId: offerB.id, into: offerA.id, now: t1)
        #expect(Set(merged.providerKeys) == ["bocom", "cmb"])
        let factsAfterMerge = try sourceRepo.receiptFacts(for: .source(s2.id))
        #expect(factsAfterMerge.count == 2)
        #expect(factsAfterMerge.allSatisfy { $0.offerID == offerA.id })

        // Split s2 back out into independent Offer C.
        let (remainingA, splitC) = try offerRepo.splitEvidence(
            from: offerA.id,
            sourceIds: [s2.id],
            newTitle: "交行最红星期五",
            newBenefit: "满100返25元",
            now: t2
        )

        // Providers, issuer, and path are cleanly rederived without cross-bank leakage.
        #expect(remainingA.issuer == "招商银行")
        #expect(remainingA.providerKeys == ["cmb"])
        #expect(OfferVisibility.providerKeys(for: remainingA) == ["cmb"])
        #expect(splitC.issuer == "交通银行")
        #expect(splitC.canonicalIssuer == "交通银行")
        #expect(splitC.providerKeys == ["bocom"])
        #expect(splitC.path == nil) // CMB's 掌上生活App is not copied onto BOCOM offer
        #expect(OfferVisibility.providerKeys(for: splitC) == ["bocom"])
        #expect(splitC.trackedAt != nil)

        // Single-source personal effects transferred exactly once (no duplicates, no stragglers on A).
        let partsAfterSplit = try db.writer.read { try ParticipationRecord.fetchAll($0) }
        let entsAfterSplit = try db.writer.read { try EntitlementRecord.fetchAll($0) }
        #expect(partsAfterSplit.count == 1)
        let expectedPartID = DeterministicUUID.participationID(offerId: splitC.id, periodKey: "2026-12", subjectHoldingId: nil)
        #expect(partsAfterSplit[0].id == expectedPartID)
        #expect(partsAfterSplit[0].offerId == splitC.id)
        #expect(partsAfterSplit[0].enrollmentState == .enrolled)
        #expect(partsAfterSplit[0].sourceIds == [s2.id])

        #expect(entsAfterSplit.count == 1)
        #expect(entsAfterSplit[0].linkedOfferId == splitC.id)
        #expect(entsAfterSplit[0].linkedParticipationId == expectedPartID)
        #expect(entsAfterSplit[0].credentialCode == "BOCOM25A")

        // Local receipt_facts were reassigned to splitC and its new deterministic participation ID.
        let factsAfterSplit = try sourceRepo.receiptFacts(for: .source(s2.id))
        #expect(factsAfterSplit.count == 2)
        #expect(factsAfterSplit.allSatisfy { $0.offerID == splitC.id })
        let enrollRF = try #require(factsAfterSplit.first { $0.category == .enrollment })
        #expect(enrollRF.participationID == expectedPartID)

        // Discovery visibility and LocalSearchEngine isolate CMB vs BOCOM cleanly.
        #expect(!OfferVisibility.includes(remainingA, scope: .discovery, holdings: [bocomCredit], catalogInitialized: true, now: nowDate))
        #expect(OfferVisibility.includes(splitC, scope: .discovery, holdings: [bocomCredit], catalogInitialized: true, now: nowDate))
        #expect(OfferVisibility.includes(remainingA, scope: .discovery, holdings: [cmbCredit], catalogInitialized: true, now: nowDate))
        #expect(!OfferVisibility.includes(splitC, scope: .discovery, holdings: [cmbCredit], catalogInitialized: true, now: nowDate))

        let engine = LocalSearchEngine(offers: [remainingA, splitC])
        #expect(engine.search(query: "", tokens: [.issuer("交通银行")], scope: .global, now: nowDate).map(\.offer.id) == [splitC.id])
        #expect(engine.search(query: "", tokens: [.issuer("招商银行")], scope: .global, now: nowDate).map(\.offer.id) == [remainingA.id])

        // Splitting the sole remaining source out of remainingA is rejected (no empty shell).
        #expect(throws: OfferRepositoryError.splitWouldLeaveOfferEmpty) {
            try offerRepo.splitEvidence(from: remainingA.id, sourceIds: [s1.id], newTitle: "空壳测试", now: t3)
        }
        let untouchedA = try #require(try offerRepo.fetchOffer(id: remainingA.id))
        #expect(untouchedA == remainingA)
        #expect(untouchedA.evidence.count == 1 && untouchedA.sourceIds == [s1.id])
    }

    @Test("#11: multi-source split separates independent per-source personal effects cleanly")
    func splitSeparatesIndependentPersonalEffectsPerSource() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let sourceRepo = SourceRepository(container: db)

        let s1 = try sourceRepo.captureSource(
            SourceRecord(
                id: "s-cmb", kind: .messages, streamKey: "messages:default", upstreamId: "m1",
                senderId: "95555", receivedAt: t0, discoverStatus: .done, factStatus: .pending,
                rawText: "【招商银行】已报名11月返现活动，发放10元券码CMB10。",
                blocks: [SourceBlock(id: "B1", author: "95555", text: "【招商银行】已报名11月返现活动，发放10元券码CMB10。")]
            ),
            now: t0
        )
        let s2 = try sourceRepo.captureSource(
            SourceRecord(
                id: "s-bocom", kind: .messages, streamKey: "messages:default", upstreamId: "m2",
                senderId: "95559", receivedAt: t1, discoverStatus: .done, factStatus: .pending,
                rawText: "【交通银行】已报名12月最红星期五，发放20元券码BOCOM20。",
                blocks: [SourceBlock(id: "B1", author: "95559", text: "【交通银行】已报名12月最红星期五，发放20元券码BOCOM20。")]
            ),
            now: t1
        )

        let offer = try offerRepo.insertOffer(
            OfferRecord(
                id: "offer-combined",
                issuer: "招商银行",
                providerKeys: ["bocom", "cmb"],
                title: "招行消费返现",
                benefit: "返现",
                category: .taskCampaign,
                evidence: [
                    OfferEvidence(sourceId: s1.id, blockId: "B1", kind: .official, note: s1.rawText, observedAt: t0),
                    OfferEvidence(sourceId: s2.id, blockId: "B1", kind: .official, note: s2.rawText, observedAt: t1),
                ],
                sourceIds: [s1.id, s2.id],
                publishedAt: t0
            )
        )

        _ = try sourceRepo.commitFacts([
            .init(fact: .init(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招商银行", campaignName: "招行消费返现", summary: "11月报名", period: "2026-11"), target: offer),
            .init(fact: .init(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "招商银行", campaignName: "招行消费返现", summary: "10元券", quantity: 1, amount: 10, unit: .cny, credentialCode: "CMB10", period: "2026-11", rewardKind: .voucher), target: offer),
        ], source: s1, now: t0)
        _ = try sourceRepo.commitFacts([
            .init(fact: .init(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "交通银行", campaignName: "最红星期五", summary: "12月报名", period: "2026-12"), target: offer),
            .init(fact: .init(src: "B1", category: .awardDelivered, polarity: .confirmed, issuer: "交通银行", campaignName: "最红星期五", summary: "20元券", quantity: 1, amount: 20, unit: .cny, credentialCode: "BOCOM20", period: "2026-12", rewardKind: .voucher), target: offer),
        ], source: s2, now: t1)

        let (remaining, splitOff) = try offerRepo.splitEvidence(
            from: offer.id,
            sourceIds: [s2.id],
            newTitle: "交行最红星期五",
            newBenefit: "返20元",
            now: t2
        )

        let remainingParts = try db.writer.read { try ParticipationRecord.filter(Column("offer_id") == remaining.id).fetchAll($0) }
        let splitParts = try db.writer.read { try ParticipationRecord.filter(Column("offer_id") == splitOff.id).fetchAll($0) }
        #expect(remainingParts.map(\.periodKey) == ["2026-11"])
        #expect(splitParts.map(\.periodKey) == ["2026-12"])

        let allEnts = try db.writer.read { try EntitlementRecord.fetchAll($0) }
        #expect(allEnts.count == 2)
        let cmbEnt = try #require(allEnts.first { $0.credentialCode == "CMB10" })
        let bocomEnt = try #require(allEnts.first { $0.credentialCode == "BOCOM20" })
        #expect(cmbEnt.linkedOfferId == remaining.id && cmbEnt.linkedParticipationId == remainingParts[0].id)
        #expect(bocomEnt.linkedOfferId == splitOff.id && bocomEnt.linkedParticipationId == splitParts[0].id)

        #expect(try sourceRepo.receiptFacts(for: .source(s1.id)).allSatisfy { $0.offerID == remaining.id })
        #expect(try sourceRepo.receiptFacts(for: .source(s2.id)).allSatisfy { $0.offerID == splitOff.id })
    }

    @Test("#11: unresolved multi-source participation, entitlement, cross-link, and manual-mixed splits block atomically")
    func unresolvedMultiSourceSplitsBlockAtomically() throws {
        // 1. Multi-source participation (s1 + s2 on same period)
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offerRepo = OfferRepository(container: db)
            let walletRepo = WalletRepository(container: db)
            let offer = try offerRepo.insertOffer(
                OfferRecord(
                    id: "offer-multi-part",
                    issuer: "招商银行",
                    providerKeys: ["bocom", "cmb"],
                    title: "Combined",
                    benefit: "50",
                    category: .taskCampaign,
                    evidence: [
                        OfferEvidence(sourceId: "s1", kind: .official, note: "招商银行条款", observedAt: t0),
                        OfferEvidence(sourceId: "s2", kind: .official, note: "交通银行条款", observedAt: t1),
                    ],
                    sourceIds: ["s1", "s2"],
                    publishedAt: t0
                )
            )
            let sharedPart = ParticipationRecord(
                offerId: offer.id,
                periodKey: "2026-12",
                enrollmentState: .enrolled,
                trackingEnabled: true,
                sourceIds: ["s1", "s2"]
            )
            try db.writer.write { try sharedPart.insert($0) }
            let snapshotBefore = try #require(try offerRepo.fetchOffer(id: offer.id))

            #expect(throws: OfferRepositoryError.splitAmbiguousPersonalEffects(
                participationIds: [sharedPart.id],
                entitlementIds: []
            )) {
                try offerRepo.splitEvidence(from: offer.id, sourceIds: ["s2"], newTitle: "Split", now: t2)
            }
            #expect(try offerRepo.fetchActiveOffers() == [snapshotBefore])
            #expect(try walletRepo.fetchParticipations(offerId: offer.id) == [sharedPart])
        }

        // 2. Multi-source entitlement (s1 + s2 on same entitlement)
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offerRepo = OfferRepository(container: db)
            let walletRepo = WalletRepository(container: db)
            let offer = try offerRepo.insertOffer(
                OfferRecord(
                    id: "offer-multi-ent",
                    issuer: "招商银行",
                    title: "Combined",
                    benefit: "50",
                    category: .taskCampaign,
                    evidence: [
                        OfferEvidence(sourceId: "s1", kind: .official, note: "招商银行", observedAt: t0),
                        OfferEvidence(sourceId: "s2", kind: .official, note: "交通银行", observedAt: t1),
                    ],
                    sourceIds: ["s1", "s2"],
                    publishedAt: t0
                )
            )
            let sharedEnt = EntitlementRecord(
                id: "ent-shared",
                family: .voucherInstance,
                issuer: "招商银行",
                title: "立减金",
                valueDisplay: "¥20",
                linkedOfferId: offer.id,
                sourceIds: ["s1", "s2"]
            )
            try walletRepo.grantEntitlements([sharedEnt])

            #expect(throws: OfferRepositoryError.splitAmbiguousPersonalEffects(
                participationIds: [],
                entitlementIds: [sharedEnt.id]
            )) {
                try offerRepo.splitEvidence(from: offer.id, sourceIds: ["s2"], newTitle: "Split", now: t2)
            }
            #expect(try offerRepo.fetchActiveOffers().count == 1)
            #expect(try walletRepo.fetchEntitlement(id: sharedEnt.id)?.linkedOfferId == offer.id)
        }

        // 3. Cross-linked staying participation (s1) + moving entitlement (s2)
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offerRepo = OfferRepository(container: db)
            let walletRepo = WalletRepository(container: db)
            let offer = try offerRepo.insertOffer(
                OfferRecord(
                    id: "offer-cross-link",
                    issuer: "招商银行",
                    title: "Combined",
                    benefit: "50",
                    category: .taskCampaign,
                    evidence: [
                        OfferEvidence(sourceId: "s1", kind: .official, note: "招商银行", observedAt: t0),
                        OfferEvidence(sourceId: "s2", kind: .official, note: "交通银行", observedAt: t1),
                    ],
                    sourceIds: ["s1", "s2"],
                    publishedAt: t0
                )
            )
            let s1Part = ParticipationRecord(offerId: offer.id, periodKey: "2026-12", enrollmentState: .enrolled, sourceIds: ["s1"])
            try db.writer.write { try s1Part.insert($0) }
            let s2Ent = EntitlementRecord(
                id: "ent-s2",
                family: .voucherInstance,
                issuer: "交通银行",
                title: "立减金",
                valueDisplay: "¥20",
                linkedOfferId: offer.id,
                linkedParticipationId: s1Part.id,
                sourceIds: ["s2"]
            )
            try walletRepo.grantEntitlements([s2Ent])

            #expect(throws: OfferRepositoryError.splitAmbiguousPersonalEffects(
                participationIds: [s1Part.id],
                entitlementIds: [s2Ent.id]
            )) {
                try offerRepo.splitEvidence(from: offer.id, sourceIds: ["s2"], newTitle: "Split", now: t2)
            }
            #expect(try offerRepo.fetchActiveOffers().count == 1)
        }

        // 4. Unattributed manual progress log mixed with split-source participation
        do {
            let db = try DatabaseContainer(inMemory: true)
            let offerRepo = OfferRepository(container: db)
            let offer = try offerRepo.insertOffer(
                OfferRecord(
                    id: "offer-manual-mix",
                    issuer: "招商银行",
                    title: "Combined",
                    benefit: "50",
                    category: .taskCampaign,
                    evidence: [
                        OfferEvidence(sourceId: "s1", kind: .official, note: "招商银行", observedAt: t0),
                        OfferEvidence(sourceId: "s2", kind: .official, note: "交通银行", observedAt: t1),
                    ],
                    sourceIds: ["s1", "s2"],
                    publishedAt: t0
                )
            )
            let mixedPart = ParticipationRecord(
                offerId: offer.id,
                periodKey: "2026-12",
                enrollmentState: .enrolled,
                logs: [
                    ProgressSnapshot(label: "手工消费 ¥500", value: .init(minorUnits: 50_000, unit: .cny), origin: .manualMac, sourceId: nil, createdAt: t0),
                    ProgressSnapshot(label: "官方进度 ¥200", value: .init(minorUnits: 20_000, unit: .cny), origin: .official, sourceId: "s2", createdAt: t1),
                ],
                sourceIds: ["s2"]
            )
            try db.writer.write { try mixedPart.insert($0) }

            #expect(throws: OfferRepositoryError.splitAmbiguousPersonalEffects(
                participationIds: [mixedPart.id],
                entitlementIds: []
            )) {
                try offerRepo.splitEvidence(from: offer.id, sourceIds: ["s2"], newTitle: "Split", now: t2)
            }
            #expect(try offerRepo.fetchActiveOffers().count == 1)
        }
    }

    @Test("#11: purgeExpiredTrash retires local receipt_facts before deleting the expired offer")
    func purgeExpiredTrashRetiresReceiptFacts() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let sourceRepo = SourceRepository(container: db)

        let src = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-purge", kind: .messages, streamKey: "messages:default", upstreamId: "p1",
                senderId: "95555", receivedAt: t0, discoverStatus: .done, factStatus: .pending,
                rawText: "【招商银行】已成功报名12月消费返现活动。",
                blocks: [SourceBlock(id: "B1", author: "95555", text: "【招商银行】已成功报名12月消费返现活动。")]
            ),
            now: t0
        )
        let offer = try offerRepo.insertOffer(
            OfferRecord(id: "offer-purge", issuer: "招商银行", title: "消费返现", benefit: "返50元", category: .taskCampaign, publishedAt: t0)
        )
        _ = try sourceRepo.commitFacts([
            .init(
                fact: .init(src: "B1", category: .enrollment, polarity: .confirmed, issuer: "招商银行", campaignName: "消费返现", summary: "已报名", period: "2026-12"),
                target: offer
            )
        ], source: src, now: t0)

        let before = try sourceRepo.receiptFacts(for: .source(src.id))
        #expect(before.count == 1 && before[0].decision == .applied && before[0].offerID == offer.id)

        _ = try offerRepo.softDeleteOffer(offerId: offer.id, now: t0)
        let cutoff = try #require(ISO8601Timestamp.date(from: t1))
        #expect(try offerRepo.purgeExpiredTrash(olderThan: cutoff, now: t1) == 1)

        let after = try sourceRepo.receiptFacts(for: .source(src.id))
        #expect(after.count == 1 && after[0].decision == .retired && after[0].offerID == nil && after[0].participationID == nil)
    }

    // MARK: - #18: Delayed same-source revision enrichment vs replay and newer official terms

    @Test("#18: same-source revision bump previews & commits enriched terms and fit while honoring user locks and not clobbering newer official sources")
    func sameSourceRevisionEnrichesWithoutClobberingLocksOrNewerOfficialTerms() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let sourceRepo = SourceRepository(container: db)

        let s1 = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-sms-1", kind: .messages, streamKey: "messages:default", upstreamId: "msg-1",
                senderId: "95555", revision: 1, receivedAt: t0, discoverStatus: .pending, factStatus: .done,
                attachmentRetryAttempts: 1, rawText: "【招商银行】年底消费返现活动开启，详见海报细则"
            ),
            now: t0
        )
        let initialCard = DiscoverCard(
            issuer: "招商银行", title: "年底消费返现", benefit: "消费返现",
            category: .taskCampaign, audience: .all, cadence: "限1次",
            deadline: "2026-12-20", path: "掌上生活App"
        )
        let broadFit = FitPredicate(clauses: [SingleCardClause(bank: "招商银行")])

        let firstCommit = try offerRepo.commitDiscovery(
            [.init(card: initialCard, target: nil, fit: broadFit)],
            source: s1, entries: [], attachments: [], now: t0
        )
        let offerId = try #require(firstCommit.created.first)
        let initialOffer = try #require(try offerRepo.fetchOffer(id: offerId))
        #expect(FitEvaluator.evaluate(offer: initialOffer, holdings: [cmbDebit], catalogInitialized: true) == .eligible)

        // Materialize delayed poster -> bumps revision to 2, keeps receivedAt == t0.
        let posterRef = AttachmentRef(sha256: "poster-sha", ext: "png", role: .poster, sourceId: s1.id)
        let refreshedS1 = try sourceRepo.updateAttachmentRetry(
            sourceId: s1.id, materializedHashes: [posterRef.filename], stillMissing: false, now: t1
        )
        #expect(refreshedS1.revision == 2 && refreshedS1.receivedAt == t0)

        let enrichedCard = DiscoverCard(
            issuer: "招商银行", title: "年底消费返现", benefit: "满3000元返100元（仅限Visa白金卡）",
            category: .taskCampaign, audience: .existingCustomer, cadence: "每月1次",
            deadline: "2026-12-31", path: "掌上生活App搜索年底返现报名"
        )
        let stricterFit = FitPredicate(
            clauses: [SingleCardClause(bank: "招商银行", cardType: .credit, network: .visa, minTier: .platinum)]
        )

        // 1. Preview shows all 6 enriched changes and requiresConfirmation == true.
        let preview = try offerRepo.previewDiscovery(
            [.init(card: enrichedCard, target: initialOffer, fit: stricterFit)],
            source: refreshedS1, entries: [], attachments: [posterRef], now: t1
        )
        let previewChange = try #require(preview.first)
        #expect(previewChange.requiresConfirmation)
        #expect(Set(previewChange.termChanges.map(\.field)) == ["benefit", "audience", "deadline", "cadence", "path", "fit_json"])

        // 2. User-locked deadline surfaces blockedByUserLock == true and survives commit.
        let lockedOffer = try offerRepo.updateOfferFields(
            offerId: offerId, patch: .init(deadline: .some("2026-12-19")), basedOn: initialOffer, now: t1
        )
        let lockedPreview = try offerRepo.previewDiscovery(
            [.init(card: enrichedCard, target: lockedOffer, fit: stricterFit)],
            source: refreshedS1, entries: [], attachments: [posterRef], now: t1
        )
        let lockedChange = try #require(lockedPreview.first)
        #expect(lockedChange.requiresConfirmation)
        #expect(lockedChange.termChanges.contains(.init(field: "deadline", previous: "2026-12-19", proposed: "2026-12-31", blockedByUserLock: true)))

        let rev2Commit = try offerRepo.commitDiscovery(
            [.init(card: enrichedCard, target: lockedOffer, fit: stricterFit)],
            source: refreshedS1, entries: [], attachments: [posterRef], now: t1
        )
        #expect(rev2Commit.merged == [offerId])

        let afterRev2 = try #require(try offerRepo.fetchOffer(id: offerId))
        #expect(afterRev2.attachments == [posterRef])
        #expect(afterRev2.benefit == "满3000元返100元（仅限Visa白金卡）")
        #expect(afterRev2.deadline == "2026-12-19") // Protected by user lock!
        #expect(afterRev2.cadence == "每月1次")
        #expect(afterRev2.audience == .existingCustomer)
        #expect(afterRev2.path == "掌上生活App搜索年底返现报名")
        #expect(afterRev2.fitPredicate == stricterFit)
        #expect(FitEvaluator.evaluate(offer: afterRev2, holdings: [cmbDebit], catalogInitialized: true) == .pending)

        // 3. Replaying the exact same committed revision (revision == 2) does NOT overwrite terms.
        try sourceRepo.markSourceLaneStatus(sourceId: s1.id, discoverStatus: .pending, expectedRevision: 2, now: t2)
        let sameRevSource = try #require(try db.writer.read { try SourceRecord.fetchOne($0, key: s1.id) })
        let replayCard = DiscoverCard(
            issuer: "招商银行", title: "年底消费返现", benefit: "同版本重算不应覆盖",
            category: .taskCampaign, audience: .all, cadence: "限99次",
            deadline: "2027-02-01", path: "旧路径"
        )
        let sameRevPreview = try offerRepo.previewDiscovery(
            [.init(card: replayCard, target: afterRev2, fit: broadFit)],
            source: sameRevSource, entries: [], attachments: [], now: t2
        )
        #expect(sameRevPreview.first?.termChanges.isEmpty == true)
        #expect(sameRevPreview.first?.requiresConfirmation == false)
        _ = try offerRepo.commitDiscovery(
            [.init(card: replayCard, target: afterRev2, fit: broadFit)],
            source: sameRevSource, entries: [], attachments: [], now: t2
        )
        let afterSameRev = try #require(try offerRepo.fetchOffer(id: offerId))
        #expect(afterSameRev.benefit == "满3000元返100元（仅限Visa白金卡）")
        #expect(afterSameRev.fitPredicate == stricterFit)

        // 4. Newer official source s2 (t2 > t0) amends terms; a later rev 3 on older s1 (t0) MUST NOT clobber s2.
        let s2 = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-sms-2", kind: .messages, streamKey: "messages:default", upstreamId: "msg-2",
                senderId: "95555", revision: 1, receivedAt: t2, discoverStatus: .pending, factStatus: .done,
                rawText: "【招商银行】官方新规：满5000元返200元"
            ),
            now: t2
        )
        let newerOfficialCard = DiscoverCard(
            issuer: "招商银行", title: "年底消费返现", benefit: "官方新规：满5000元返200元",
            category: .taskCampaign, audience: .all, cadence: "每季度1次",
            deadline: "2027-03-31", path: "新版掌上生活App"
        )
        let newerFit = FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit, network: .mastercard)])
        _ = try offerRepo.commitDiscovery(
            [.init(card: newerOfficialCard, target: afterSameRev, fit: newerFit)],
            source: s2, entries: [], attachments: [], now: t2
        )
        let afterS2 = try #require(try offerRepo.fetchOffer(id: offerId))
        #expect(afterS2.benefit == "官方新规：满5000元返200元")
        #expect(afterS2.fitPredicate == newerFit)

        let latePoster = AttachmentRef(sha256: "poster-2", ext: "png", role: .poster, sourceId: s1.id)
        let s1Rev3 = try sourceRepo.updateAttachmentRetry(
            sourceId: s1.id, materializedHashes: [latePoster.filename], stillMissing: false, now: t3
        )
        #expect(s1Rev3.revision == 3)
        let staleRevPreview = try offerRepo.previewDiscovery(
            [.init(card: initialCard, target: afterS2, fit: broadFit)],
            source: s1Rev3, entries: [], attachments: [latePoster], now: t3
        )
        #expect(staleRevPreview.first?.termChanges.isEmpty == true)
        _ = try offerRepo.commitDiscovery(
            [.init(card: initialCard, target: afterS2, fit: broadFit)],
            source: s1Rev3, entries: [], attachments: [latePoster], now: t3
        )
        let finalOffer = try #require(try offerRepo.fetchOffer(id: offerId))
        #expect(finalOffer.benefit == "官方新规：满5000元返200元")
        #expect(finalOffer.cadence == "每季度1次")
        #expect(finalOffer.fitPredicate == newerFit)
        #expect(finalOffer.attachments.contains(latePoster))
    }

    // MARK: - #19: Manual issuer correction reconciles stale fitPredicate while preserving genuine co-brands

    @Test("#19: correcting misattributed bank issuer reconciles stale fitPredicate, visibility, and search, and survives sync and reanalysis")
    func manualIssuerCorrectionReconcilesStaleFitPredicateAndSurvivesSyncAndReanalysis() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)
        let sourceRepo = SourceRepository(container: db)

        let src = try sourceRepo.captureSource(
            SourceRecord(
                id: "src-misattr", kind: .manual, streamKey: "manual:import", upstreamId: "imp-1",
                receivedAt: t0, discoverStatus: .pending, factStatus: .done,
                rawText: "年底消费满3000元返100元刷卡金，仅限本行信用卡参与"
            ),
            now: t0
        )
        let card = DiscoverCard(
            issuer: "招商银行", title: "年底消费达标礼", benefit: "消费满3000元返100元刷卡金",
            category: .taskCampaign, audience: .all, cadence: "限1次",
            deadline: "2026-12-31", path: "App内报名"
        )
        let staleFit = FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)])
        let offerId = try #require(
            try offerRepo.commitDiscovery([.init(card: card, target: nil, fit: staleFit)], source: src, entries: [], attachments: [], now: t0).created.first
        )
        let discovered = try #require(try offerRepo.fetchOffer(id: offerId))

        // User corrects issuer 招商银行 -> 中信银行
        let corrected = try offerRepo.updateOfferFields(
            offerId: offerId,
            patch: .init(issuer: "中信银行"),
            basedOn: discovered,
            now: t1
        )
        #expect(corrected.canonicalIssuer == "中信银行")
        #expect(corrected.isFieldProtected("issuer"))
        #expect(OfferVisibility.providerKeys(for: corrected) == ["citic"])
        #expect(FitEvaluator.evaluate(offer: corrected, holdings: [citicCredit], catalogInitialized: true) == .pending)
        #expect(OfferVisibility.includes(corrected, scope: .discovery, holdings: [citicCredit], catalogInitialized: true, now: nowDate))
        #expect(FitEvaluator.evaluate(offer: corrected, holdings: [cmbCredit], catalogInitialized: true) == .ineligible)
        #expect(!OfferVisibility.includes(corrected, scope: .discovery, holdings: [cmbCredit], catalogInitialized: true, now: nowDate))

        let engine = LocalSearchEngine(offers: [corrected])
        #expect(engine.search(query: "招行", scope: .global, now: nowDate).isEmpty)
        #expect(engine.search(query: "", tokens: [.issuer("招商银行")], scope: .global, now: nowDate).isEmpty)
        #expect(engine.search(query: "中信", scope: .global, now: nowDate).map(\.offer.id) == [offerId])
        #expect(engine.search(query: "", tokens: [.issuer("中信银行")], scope: .global, now: nowDate).map(\.offer.id) == [offerId])

        // Sync-time protection: even if a remote replica carries a newer aiUpdatedAt with the old CMB fitPredicate,
        // read-time reconciliation keeps CITIC pending and excludes CMB.
        var remoteWithStaleFit = discovered
        remoteWithStaleFit.aiUpdatedAt = t2
        remoteWithStaleFit.fitPredicate = staleFit
        let merged = SyncMergeRules.mergeOffer(local: corrected, remote: remoteWithStaleFit)
        #expect(merged.canonicalIssuer == "中信银行" && merged.isFieldProtected("issuer"))
        #expect(OfferVisibility.providerKeys(for: merged) == ["citic"])
        #expect(FitEvaluator.evaluate(offer: merged, holdings: [citicCredit], catalogInitialized: true) == .pending)
        #expect(FitEvaluator.evaluate(offer: merged, holdings: [cmbCredit], catalogInitialized: true) == .ineligible)
        #expect(LocalSearchEngine(offers: [merged]).search(query: "", tokens: [.issuer("招商银行")], scope: .global, now: nowDate).isEmpty)

        // Reanalysis protection (#18 + #19): a delayed poster on the same source that still extracts
        // bank=招商银行 must surface blockedByUserLock on fit_json and not re-pollute fitPredicate with CMB.
        let poster = AttachmentRef(sha256: "late-poster", ext: "png", role: .poster, sourceId: src.id)
        let refreshed = try sourceRepo.updateAttachmentRetry(sourceId: src.id, materializedHashes: [poster.filename], now: t2)
        let stricterStaleFit = FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit, network: .visa, minTier: .platinum)])
        let reanalysisPreview = try offerRepo.previewDiscovery(
            [.init(card: card, target: corrected, fit: stricterStaleFit)],
            source: refreshed, entries: [], attachments: [poster], now: t2
        )
        let reanalysisChange = try #require(reanalysisPreview.first)
        #expect(reanalysisChange.requiresConfirmation)
        #expect(reanalysisChange.termChanges.contains { $0.field == "fit_json" && $0.blockedByUserLock })
        _ = try offerRepo.commitDiscovery(
            [.init(card: card, target: corrected, fit: stricterStaleFit)],
            source: refreshed, entries: [], attachments: [poster], now: t2
        )
        let afterReanalysis = try #require(try offerRepo.fetchOffer(id: offerId))
        #expect(OfferVisibility.providerKeys(for: afterReanalysis) == ["citic"])
        #expect(FitEvaluator.evaluate(offer: afterReanalysis, holdings: [cmbCredit], catalogInitialized: true) == .ineligible)
        #expect(FitEvaluator.evaluate(offer: afterReanalysis, holdings: [citicCredit], catalogInitialized: true) == .pending)
    }

    @Test("#19: genuine co-brand and designated partner bank predicates are never clobbered on issuer edits")
    func genuineCoBrandAndPartnerBankPredicatesArePreserved() throws {
        let db = try DatabaseContainer(inMemory: true)
        let offerRepo = OfferRepository(container: db)

        // 1. Merchant / payment / airline co-brand (issuer corrected from CMB -> 星巴克) keeps CMB fit clause.
        let merchantCoBrand = try offerRepo.insertOffer(
            OfferRecord(
                id: "co-merchant",
                issuer: "招商银行",
                title: "星巴克消费满50减15",
                benefit: "刷指定信用卡满50减15",
                category: .directDiscount,
                deadline: "2026-12-31",
                fitPredicate: FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)]),
                publishedAt: t0
            )
        )
        let editedMerchant = try offerRepo.updateOfferFields(
            offerId: merchantCoBrand.id,
            patch: .init(issuer: "星巴克"),
            basedOn: merchantCoBrand,
            now: t1
        )
        #expect(OfferVisibility.providerKeys(for: editedMerchant) == ["cmb", "starbucks"])
        #expect(FitEvaluator.evaluate(offer: editedMerchant, holdings: [cmbCredit], catalogInitialized: true) == .eligible)

        // 2. Bank-to-bank joint offer where partner bank is explicitly named in title keeps partner fit clause.
        let jointBank = try offerRepo.insertOffer(
            OfferRecord(
                id: "co-joint-title",
                issuer: "招商银行",
                title: "中信×招行联合高端礼遇",
                benefit: "消费返现",
                category: .taskCampaign,
                deadline: "2026-12-31",
                fitPredicate: FitPredicate(clauses: [SingleCardClause(bank: "招商银行", cardType: .credit)]),
                publishedAt: t0
            )
        )
        let editedJoint = try offerRepo.updateOfferFields(
            offerId: jointBank.id,
            patch: .init(issuer: "中信银行"),
            basedOn: jointBank,
            now: t1
        )
        #expect(OfferVisibility.providerKeys(for: editedJoint) == ["citic", "cmb"])
        #expect(FitEvaluator.evaluate(offer: editedJoint, holdings: [cmbCredit], catalogInitialized: true) == .eligible)

        // 3. Designated partner bank distinct from the replaced issuer (oldIssuer=招行, clause.bank=工行, newIssuer=中信).
        let partnerBank = try offerRepo.insertOffer(
            OfferRecord(
                id: "co-partner-distinct",
                issuer: "招商银行",
                title: "联合活动",
                benefit: "满100返20",
                category: .taskCampaign,
                deadline: "2026-12-31",
                fitPredicate: FitPredicate(clauses: [SingleCardClause(bank: "中国工商银行", cardType: .credit)]),
                publishedAt: t0
            )
        )
        let editedPartner = try offerRepo.updateOfferFields(
            offerId: partnerBank.id,
            patch: .init(issuer: "中信银行"),
            basedOn: partnerBank,
            now: t1
        )
        #expect(OfferVisibility.providerKeys(for: editedPartner) == ["citic", "icbc"])
        #expect(FitEvaluator.evaluate(offer: editedPartner, holdings: [icbcCredit], catalogInitialized: true) == .eligible)

        // 4. Multi-bank fit predicate is preserved across issuer correction.
        let multiBank = try offerRepo.insertOffer(
            OfferRecord(
                id: "co-multi-bank",
                issuer: "招商银行",
                title: "多行联合满减",
                benefit: "满100减20",
                category: .directDiscount,
                deadline: "2026-12-31",
                fitPredicate: FitPredicate(clauses: [
                    SingleCardClause(bank: "招商银行", cardType: .credit),
                    SingleCardClause(bank: "交通银行", cardType: .credit),
                ]),
                publishedAt: t0
            )
        )
        let editedMulti = try offerRepo.updateOfferFields(
            offerId: multiBank.id,
            patch: .init(issuer: "中信银行"),
            basedOn: multiBank,
            now: t1
        )
        #expect(OfferVisibility.providerKeys(for: editedMulti) == ["bocom", "citic", "cmb"])
        #expect(FitEvaluator.evaluate(offer: editedMulti, holdings: [bocomCredit], catalogInitialized: true) == .eligible)
    }
}
