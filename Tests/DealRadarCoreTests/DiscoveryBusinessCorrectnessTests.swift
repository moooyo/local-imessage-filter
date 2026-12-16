import Foundation
import GRDB
import Testing
@testable import DealRadarCore

@Suite("Discovery consolidation, official amendments, merge conflicts, and ordering")
struct DiscoveryBusinessCorrectnessTests {
    private let t0 = "2026-12-01T10:00:00.000Z"
    private let t1 = "2026-12-10T10:00:00.000Z"
    private let t2 = "2026-12-20T10:00:00.000Z"

    private func makeSource(
        _ id: String,
        kind: SourceKind = .messages,
        receivedAt: String
    ) -> SourceRecord {
        SourceRecord(
            id: id,
            kind: kind,
            streamKey: "fixture:\(kind.rawValue)",
            receivedAt: receivedAt,
            factStatus: .done,
            rawText: "Synthetic source \(id)"
        )
    }

    // MARK: - Audit #14: Same-source punctuation variation does not resurrect offers

    @Test("Audit #14: same-source punctuation variants do not resurrect dismissed, trashed, or purged offers while truly new offers still create")
    func sameSourcePunctuationVariantsRespectPriorDecisions() throws {
        enum PriorAction { case dismiss, trash, purge }

        for action in [PriorAction.dismiss, .trash, .purge] {
            let db = try DatabaseContainer(inMemory: true)
            let repo = OfferRepository(container: db)
            let sources = SourceRepository(container: db)
            let initialSource = try sources.captureSource(makeSource("src-\(action)", receivedAt: t0))

            let originalCard = DiscoverCard(
                issuer: "招行",
                title: "咖啡日",
                benefit: "满20减10",
                category: .directDiscount,
                audience: .all
            )
            let firstCommit = try repo.commitDiscovery(
                [.init(card: originalCard, target: nil, fit: nil)],
                source: initialSource,
                entries: [],
                attachments: [],
                now: t0
            )
            #expect(firstCommit.created.count == 1)
            let offerID = firstCommit.created[0]

            switch action {
            case .dismiss:
                _ = try repo.setDismissed(offerId: offerID, dismissed: true, now: t0)
            case .trash:
                _ = try repo.softDeleteOffer(offerId: offerID, now: t0)
            case .purge:
                _ = try repo.softDeleteOffer(offerId: offerID, now: t0)
                let cutoff = try #require(ISO8601Timestamp.date(from: t1))
                #expect(try repo.purgeExpiredTrash(olderThan: cutoff, now: t1) == 1)
            }

            let updatedSource = try sources.updateAttachmentRetry(
                sourceId: initialSource.id,
                materializedHashes: ["poster.png"]
            )
            let photo = AttachmentRef(sha256: "poster", ext: "png", role: .poster, sourceId: initialSource.id)

            let punctuatedVariant = DiscoverCard(
                issuer: "招商银行",
                title: "「咖啡日」！",
                benefit: "满 20 减 10。",
                category: .directDiscount,
                audience: .all
            )
            let genuinelyNewTitle = DiscoverCard(
                issuer: "招行",
                title: "电影日",
                benefit: "满50减20",
                category: .directDiscount,
                audience: .all
            )
            let genuinelyNewBenefit = DiscoverCard(
                issuer: "招行",
                title: "咖啡日",
                benefit: "满50减25",
                category: .directDiscount,
                audience: .all
            )

            let replay = try repo.commitDiscovery(
                [
                    .init(card: punctuatedVariant, target: nil, fit: nil),
                    .init(card: genuinelyNewTitle, target: nil, fit: nil),
                    .init(card: genuinelyNewBenefit, target: nil, fit: nil),
                ],
                source: updatedSource,
                entries: [],
                attachments: [photo],
                now: t1
            )

            #expect(replay.created.count == 2)
            let activeVisible = try repo.fetchActiveOffers().filter { !$0.isDismissed }
            #expect(Set(activeVisible.map(\.title)) == ["电影日", "咖啡日"])
            #expect(Set(activeVisible.map(\.benefit)) == ["满50减20", "满50减25"])

            switch action {
            case .dismiss:
                #expect(replay.merged == [offerID])
                let saved = try #require(try repo.fetchOffer(id: offerID))
                #expect(saved.isDismissed)
                #expect(saved.attachments == [photo])
            case .trash:
                #expect(replay.merged.isEmpty)
                #expect(try repo.fetchTrashOffers().map(\.id) == [offerID])
            case .purge:
                #expect(replay.merged.isEmpty)
                #expect(try repo.fetchOffer(id: offerID) == nil)
            }
        }
    }

    @Test("Audit #14: identity normalization keeps decimals, percentages, and currency symbols distinct")
    func identityNormalizationDoesNotOverMergeNumericOrCurrencyVariants() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let sources = SourceRepository(container: db)
        let src = try sources.captureSource(makeSource("src-num", receivedAt: t0))

        let cards = [
            DiscoverCard(issuer: "招行", title: "境外返现", benefit: "1.5%返现", category: .directDiscount, audience: .all),
            DiscoverCard(issuer: "招行", title: "境外返现", benefit: "15%返现", category: .directDiscount, audience: .all),
            DiscoverCard(issuer: "招行", title: "消费礼", benefit: "$10", category: .directDiscount, audience: .all),
            DiscoverCard(issuer: "招行", title: "消费礼", benefit: "¥10", category: .directDiscount, audience: .all),
        ]
        let committed = try repo.commitDiscovery(
            cards.map { .init(card: $0, target: nil, fit: nil) },
            source: src,
            entries: [],
            attachments: [],
            now: t0
        )
        #expect(committed.created.count == 4)
    }

    // MARK: - Audit #29: Issuer correction updates recall keys while retaining historical aliases

    @Test("Audit #29: updating issuer refreshes entity_keys with the corrected bank while preserving historical aliases")
    func updatingIssuerRefreshesEntityKeys() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let inserted = try repo.insertOffer(
            OfferRecord(id: "offer-coffee", issuer: "招行", title: "Coffee", benefit: "10", category: .directDiscount, publishedAt: t0)
        )
        #expect(inserted.entityKeys == ["cmb"])

        let updated = try repo.updateOfferFields(
            offerId: inserted.id,
            patch: .init(issuer: "建行"),
            basedOn: inserted,
            now: t1
        )
        #expect(updated.canonicalIssuer == "中国建设银行")
        #expect(updated.entityKeys.contains("ccb"))
        #expect(updated.entityKeys.contains("cmb"))
    }

    // MARK: - Audit #30: Official amendments update unlocked terms in place and respect locks

    @Test("Audit #30: newer official amendments update unlocked terms in place, preserve publishedAt, and surface preview diffs without overwriting locks")
    func officialAmendmentsUpdateInPlaceAndHonorLocks() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let sources = SourceRepository(container: db)

        let s1 = try sources.captureSource(makeSource("s1", kind: .messages, receivedAt: t0))
        let initialCard = DiscoverCard(
            issuer: "招行",
            title: "咖啡日",
            benefit: "10",
            category: .directDiscount,
            audience: .all,
            deadline: "2026-12-15"
        )
        let firstID = try repo.commitDiscovery(
            [.init(card: initialCard, target: nil, fit: nil)],
            source: s1,
            entries: [],
            attachments: [],
            now: t0
        ).created[0]
        let offer1 = try #require(try repo.fetchOffer(id: firstID))
        #expect(offer1.benefit == "10")
        #expect(offer1.deadline == "2026-12-15")
        #expect(offer1.publishedAt == t0)

        let s2 = try sources.captureSource(makeSource("s2", kind: .messages, receivedAt: t1))
        let amendedCard = DiscoverCard(
            issuer: "招行",
            title: "咖啡日",
            benefit: "20",
            category: .directDiscount,
            audience: .all,
            deadline: "2026-12-31"
        )
        let plan2 = OfferRepository.DiscoveryPlan(card: amendedCard, target: offer1, fit: nil)

        let preview = try repo.previewDiscovery([plan2], source: s2, entries: [], attachments: [], now: t1)
        #expect(preview.count == 1)
        let change = try #require(preview.first)
        #expect(change.requiresConfirmation)
        #expect(change.proposed.benefit == "20")
        #expect(change.proposed.deadline == "2026-12-31")
        #expect(change.proposed.publishedAt == t0)
        #expect(change.termChanges.contains(.init(field: "benefit", previous: "10", proposed: "20", blockedByUserLock: false)))
        #expect(change.termChanges.contains(.init(field: "deadline", previous: "2026-12-15", proposed: "2026-12-31", blockedByUserLock: false)))

        let committed = try repo.commitDiscovery([plan2], source: s2, entries: [], attachments: [], now: t1)
        #expect(committed.merged == [firstID])
        let amended = try #require(try repo.fetchOffer(id: firstID))
        #expect(amended.evidence.count == 2)
        #expect(amended.benefit == "20")
        #expect(amended.deadline == "2026-12-31")
        #expect(amended.publishedAt == t0)

        // Older official notice arriving later must not downgrade newer terms, only fill missing fields and pull publishedAt earlier
        let earlier = "2026-11-20T10:00:00.000Z"
        let s0 = try sources.captureSource(makeSource("s0", kind: .messages, receivedAt: earlier))
        let olderCard = DiscoverCard(
            issuer: "招行",
            title: "咖啡日",
            benefit: "5",
            category: .directDiscount,
            audience: .all,
            deadline: "2026-12-10",
            path: "掌上生活App"
        )
        _ = try repo.commitDiscovery(
            [.init(card: olderCard, target: amended, fit: nil)],
            source: s0,
            entries: [],
            attachments: [],
            now: t1
        )
        let afterOlder = try #require(try repo.fetchOffer(id: firstID))
        #expect(afterOlder.benefit == "20")
        #expect(afterOlder.deadline == "2026-12-31")
        #expect(afterOlder.path == "掌上生活App")
        #expect(afterOlder.publishedAt == earlier)

        // User-locked deadline must never be silently overwritten by a newer official amendment
        let locked = try repo.updateOfferFields(
            offerId: firstID,
            patch: .init(deadline: "2026-12-25"),
            basedOn: afterOlder,
            now: t1
        )
        let s3 = try sources.captureSource(makeSource("s3", kind: .messages, receivedAt: t2))
        let newerCard = DiscoverCard(
            issuer: "招行",
            title: "咖啡日",
            benefit: "30",
            category: .directDiscount,
            audience: .all,
            deadline: "2027-01-15"
        )
        let plan3 = OfferRepository.DiscoveryPlan(card: newerCard, target: locked, fit: nil)
        let lockedPreview = try repo.previewDiscovery([plan3], source: s3, entries: [], attachments: [], now: t2)
        let lockedChange = try #require(lockedPreview.first)
        #expect(lockedChange.requiresConfirmation)
        #expect(lockedChange.proposed.benefit == "30")
        #expect(lockedChange.proposed.deadline == "2026-12-25")
        #expect(lockedChange.termChanges.contains(.init(field: "deadline", previous: "2026-12-25", proposed: "2027-01-15", blockedByUserLock: true)))

        _ = try repo.commitDiscovery([plan3], source: s3, entries: [], attachments: [], now: t2)
        let finalOffer = try #require(try repo.fetchOffer(id: firstID))
        #expect(finalOffer.benefit == "30")
        #expect(finalOffer.deadline == "2026-12-25")
    }

    // MARK: - Audit #31: Manual merge surfaces personal field conflicts instead of dropping choices

    @Test("Audit #31: mergeOffers surfaces conflicting personal notes and decisions without deleting either row, then honors explicit resolution")
    func mergeOffersSurfacesPersonalFieldConflictsAndHonorsExplicitResolution() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)

        let rawA = try repo.insertOffer(OfferRecord(id: "offer-a", issuer: "招行", title: "Coffee A", benefit: "10", category: .directDiscount, publishedAt: t0))
        let rawB = try repo.insertOffer(OfferRecord(id: "offer-b", issuer: "招行", title: "Coffee B", benefit: "10", category: .directDiscount, publishedAt: t1))
        let a = try repo.updateUserNotes(offerId: rawA.id, notes: "My first note", basedOn: rawA, now: t0)
        let b = try repo.updateUserNotes(offerId: rawB.id, notes: "My second note", basedOn: rawB, now: t1)

        #expect(throws: OfferRepositoryError.mergePersonalFieldConflict([
            OfferMergeConflict(field: "user_notes", targetValue: "My first note", absorbedValue: "My second note")
        ])) {
            try repo.mergeOffers(sourceOfferId: b.id, into: a.id, now: t2)
        }
        // Neither offer is mutated or deleted on conflict
        #expect(try repo.fetchOffer(id: a.id)?.userNotes == "My first note")
        #expect(try repo.fetchOffer(id: b.id)?.userNotes == "My second note")

        // Combine both notes explicitly
        let combined = try repo.mergeOffers(
            sourceOfferId: b.id,
            into: a.id,
            resolution: .init(userNotes: .combine()),
            now: t2
        )
        #expect(combined.userNotes == "My first note\n\nMy second note")
        #expect(try repo.fetchOffer(id: b.id) == nil)

        // Conflicting fitOverride and locked title also surface and require explicit per-field resolution
        let rawC = try repo.insertOffer(OfferRecord(id: "offer-c", issuer: "建行", title: "C", benefit: "10", category: .directDiscount, publishedAt: t0))
        let rawD = try repo.insertOffer(OfferRecord(id: "offer-d", issuer: "建行", title: "D", benefit: "10", category: .directDiscount, publishedAt: t1))
        let c1 = try repo.updateOfferFields(offerId: rawC.id, patch: .init(title: "User Title C"), basedOn: rawC, now: t0)
        _ = try repo.setFitOverride(offerId: c1.id, override: .eligible, now: t0)
        let d1 = try repo.updateOfferFields(offerId: rawD.id, patch: .init(title: "User Title D"), basedOn: rawD, now: t1)
        _ = try repo.setFitOverride(offerId: d1.id, override: .ineligible, now: t1)

        #expect(throws: OfferRepositoryError.mergePersonalFieldConflict([
            OfferMergeConflict(field: "fit_override", targetValue: "eligible", absorbedValue: "ineligible"),
            OfferMergeConflict(field: "title", targetValue: "User Title C", absorbedValue: "User Title D"),
        ])) {
            try repo.mergeOffers(sourceOfferId: rawD.id, into: rawC.id, now: t2)
        }

        let resolved = try repo.mergeOffers(
            sourceOfferId: rawD.id,
            into: rawC.id,
            resolution: .init(fieldChoices: [
                "fit_override": .keepTarget,
                "title": .keepAbsorbed,
            ]),
            now: t2
        )
        #expect(resolved.fitOverride == .eligible)
        #expect(resolved.title == "User Title D")
        #expect(try repo.fetchOffer(id: rawD.id) == nil)

        // Non-conflicting note and favorite/dismissed state merge cleanly without prompting
        let rawE = try repo.insertOffer(OfferRecord(id: "offer-e", issuer: "工行", title: "E", benefit: "10", category: .directDiscount, publishedAt: t0))
        let rawF = try repo.insertOffer(OfferRecord(id: "offer-f", issuer: "工行", title: "F", benefit: "10", category: .directDiscount, publishedAt: t1))
        _ = try repo.setFavorite(offerId: rawE.id, isFavorite: true, now: t0)
        _ = try repo.updateUserNotes(offerId: rawF.id, notes: "Only F note", basedOn: rawF, now: t1)
        let cleanMerge = try repo.mergeOffers(sourceOfferId: rawF.id, into: rawE.id, now: t2)
        #expect(cleanMerge.isFavorite)
        #expect(cleanMerge.userNotes == "Only F note")
    }

    // MARK: - Audit #33: Community speculation must not fill or overwrite official terms

    @Test("Audit #33: community-only material stays traceable in evidence without filling official deadline or terms")
    func communityMaterialDoesNotFillOfficialTerms() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let sources = SourceRepository(container: db)

        let officialSource = try sources.captureSource(makeSource("src-official", kind: .messages, receivedAt: t0))
        let officialCard = DiscoverCard(
            issuer: "招行",
            title: "咖啡日",
            benefit: "满20减10",
            category: .directDiscount,
            audience: .all,
            deadline: nil
        )
        let offerID = try repo.commitDiscovery(
            [.init(card: officialCard, target: nil, fit: nil)],
            source: officialSource,
            entries: [],
            attachments: [],
            now: t0
        ).created[0]
        let savedOfficial = try #require(try repo.fetchOffer(id: offerID))
        #expect(savedOfficial.deadline == nil)

        let groupSource = try sources.captureSource(makeSource("src-group", kind: .wxGroup, receivedAt: t1))
        let rumorCard = DiscoverCard(
            issuer: "招行",
            title: "咖啡日",
            benefit: "听说满20减20",
            category: .directDiscount,
            audience: .newCustomer,
            cadence: "估计每周五",
            deadline: "2026-12-31",
            path: "群友说App里领"
        )
        let rumorFit = FitPredicate(clauses: [.init(bank: "招行", cardType: .credit)])
        let plan = OfferRepository.DiscoveryPlan(card: rumorCard, target: savedOfficial, fit: rumorFit)

        let preview = try repo.previewDiscovery([plan], source: groupSource, entries: [], attachments: [], now: t1)
        #expect(preview.first?.termChanges.isEmpty == true)
        #expect(preview.first?.requiresConfirmation == false)

        let result = try repo.commitDiscovery([plan], source: groupSource, entries: [], attachments: [], now: t1)
        #expect(result.merged == [offerID])

        let afterCommunity = try #require(try repo.fetchOffer(id: offerID))
        #expect(Set(afterCommunity.evidence.map(\.kind)) == [.official, .community])
        #expect(afterCommunity.deadline == nil)
        #expect(afterCommunity.cadence == nil)
        #expect(afterCommunity.path == nil)
        #expect(afterCommunity.benefit == "满20减10")
        #expect(afterCommunity.audience == .all)
        #expect(afterCommunity.fitPredicate == nil)
    }

    // MARK: - Coordination: Scoped poster entries, personal receipt stub adoption, and Audit #37 ordering

    @Test("DiscoveryPlan.scopedEntries isolates per-card entries while falling back to shared entries when nil")
    func scopedEntriesIsolateMultiOfferPosterLinks() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let sources = SourceRepository(container: db)
        let src = try sources.captureSource(makeSource("src-poster", kind: .poster, receivedAt: t0))

        let qr1 = OfferEntry(label: "咖啡报名", kind: .url, value: "https://bank.invalid/coffee", purpose: .enrollment, fromPoster: true, sourceId: src.id)
        let qr2 = OfferEntry(label: "电影领取", kind: .url, value: "https://bank.invalid/cinema", purpose: .claim, fromPoster: true, sourceId: src.id)

        let plans: [OfferRepository.DiscoveryPlan] = [
            .init(card: .init(issuer: "招行", title: "咖啡", benefit: "10", category: .directDiscount, audience: .all),
                  target: nil, fit: nil, scopedEntries: [qr1]),
            .init(card: .init(issuer: "招行", title: "电影", benefit: "20", category: .directDiscount, audience: .all),
                  target: nil, fit: nil, scopedEntries: [qr2]),
            .init(card: .init(issuer: "招行", title: "无码活动", benefit: "5", category: .directDiscount, audience: .all),
                  target: nil, fit: nil, scopedEntries: []),
            .init(card: .init(issuer: "招行", title: "默认共享", benefit: "15", category: .directDiscount, audience: .all),
                  target: nil, fit: nil),
        ]

        let committed = try repo.commitDiscovery(plans, source: src, entries: [qr1, qr2], attachments: [], now: t0)
        #expect(committed.created.count == 4)
        let byTitle = Dictionary(uniqueKeysWithValues: try repo.fetchActiveOffers().map { ($0.title, $0) })
        #expect(byTitle["咖啡"]?.entries.map(\.value) == [qr1.value])
        #expect(byTitle["电影"]?.entries.map(\.value) == [qr2.value])
        #expect(byTitle["无码活动"]?.entries.isEmpty == true)
        #expect(Set(byTitle["默认共享"]?.entries.map(\.value) ?? []) == [qr1.value, qr2.value])
    }

    @Test("Official discovery reconnects to a matching personal-receipt stub without swallowing sibling offers")
    func officialDiscoveryEnrichesPersonalReceiptStub() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)
        let sources = SourceRepository(container: db)

        let stubID = DeterministicUUID.make(name: "receipt-offer:cmb:coffee day")
        _ = try repo.insertOffer(
            OfferRecord(
                id: stubID,
                issuer: "招行",
                title: "Coffee Day",
                benefit: "已报名（待官方细则）",
                category: .taskCampaign,
                audience: .unknown,
                evidence: [
                    OfferEvidence(sourceId: "src-receipt", blockId: "B1", kind: .personal, note: "报名成功", observedAt: t0)
                ],
                sourceIds: ["src-receipt"],
                publishedAt: t0
            )
        )

        let officialSource = try sources.captureSource(makeSource("src-official", kind: .messages, receivedAt: t1))
        let plans: [OfferRepository.DiscoveryPlan] = [
            .init(
                card: .init(
                    issuer: "招商银行",
                    title: " Coffee Day ",
                    benefit: "满20减10",
                    category: .directDiscount,
                    audience: .all,
                    deadline: "2026-12-31",
                    path: "掌上生活App"
                ),
                target: nil,
                fit: nil
            ),
            .init(
                card: .init(
                    issuer: "招商银行",
                    title: "Movie Night",
                    benefit: "满50减20",
                    category: .directDiscount,
                    audience: .all
                ),
                target: nil,
                fit: nil
            ),
        ]

        let result = try repo.commitDiscovery(plans, source: officialSource, entries: [], attachments: [], now: t1)
        #expect(result.merged == [stubID])
        #expect(result.created.count == 1)

        let enriched = try #require(try repo.fetchOffer(id: stubID))
        #expect(Set(enriched.evidence.map(\.kind)) == [.personal, .official])
        #expect(enriched.benefit == "满20减10")
        #expect(enriched.category == .directDiscount)
        #expect(enriched.audience == .all)
        #expect(enriched.deadline == "2026-12-31")
        #expect(enriched.path == "掌上生活App")
        #expect(enriched.publishedAt == t0)

        let sibling = try #require(try repo.fetchOffer(id: result.created[0]))
        #expect(sibling.title == "Movie Night")
    }

    @Test("Audit #37: fetchActiveOffers and fetchTrashOffers sort by real instant with id tie-breaking")
    func offerQueriesSortByRealInstantAcrossFormats() throws {
        let db = try DatabaseContainer(inMemory: true)
        let repo = OfferRepository(container: db)

        _ = try repo.insertOffer(OfferRecord(id: "offset", issuer: "招行", title: "Offset", benefit: "10", category: .directDiscount, publishedAt: "2026-12-01T17:59:59+08:00"))
        _ = try repo.insertOffer(OfferRecord(id: "old", issuer: "招行", title: "Old", benefit: "10", category: .directDiscount, publishedAt: "2026-12-01T10:00:00Z"))
        _ = try repo.insertOffer(OfferRecord(id: "new", issuer: "招行", title: "New", benefit: "10", category: .directDiscount, publishedAt: "2026-12-01T10:00:00.900Z"))
        _ = try repo.insertOffer(OfferRecord(id: "tie-b", issuer: "招行", title: "Tie B", benefit: "10", category: .directDiscount, publishedAt: "2026-12-01T09:00:00Z"))
        _ = try repo.insertOffer(OfferRecord(id: "tie-a", issuer: "招行", title: "Tie A", benefit: "10", category: .directDiscount, publishedAt: "2026-12-01T17:00:00+08:00"))

        #expect(try repo.fetchActiveOffers().map(\.id) == ["new", "old", "offset", "tie-a", "tie-b"])

        _ = try repo.softDeleteOffer(offerId: "offset", now: "2026-12-02T17:59:59+08:00")
        _ = try repo.softDeleteOffer(offerId: "old", now: "2026-12-02T10:00:00Z")
        _ = try repo.softDeleteOffer(offerId: "new", now: "2026-12-02T10:00:00.900Z")
        #expect(try repo.fetchTrashOffers().map(\.id) == ["new", "old", "offset"])
    }
}
