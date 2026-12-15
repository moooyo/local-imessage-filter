import DealRadarAI
import DealRadarCore
import Foundation

public struct SourceProcessingOutcome: Sendable {
    public let sourceId: String
    public let discoveredOfferIds: [String]
    public let mergedIntoOfferIds: [String]
    public let factsApplied: Int
    public let pendingFactsQueued: Int

    public init(
        sourceId: String,
        discoveredOfferIds: [String] = [],
        mergedIntoOfferIds: [String] = [],
        factsApplied: Int = 0,
        pendingFactsQueued: Int = 0
    ) {
        self.sourceId = sourceId
        self.discoveredOfferIds = discoveredOfferIds
        self.mergedIntoOfferIds = mergedIntoOfferIds
        self.factsApplied = factsApplied
        self.pendingFactsQueued = pendingFactsQueued
    }
}

/// Coordinates the full Mac AI recognition pipeline over an immutable `sources` revision:
/// 1. Same-source `Discover -> FactGate/FactRead` ordering (FactRead waits for same-source Discover commit).
/// 2. Decoupled `HardCandidateFilter` + `Match` -> flat evidence absorption (`OfferRepository.mergeOffers`).
/// 3. Automatic `Extract(Fit)` (skipping already-expired offers during backfill), `VisionPosterAnalyzer` (`QR#`),
///    and dual-guarded `LinkMetadataAdapter` OpenGraph preview enrichment.
/// 4. Unified high-recall `FactGate(off) -> 15-field FactRead(b512)` -> `EvidenceGuard` -> Repositories / `pending_facts_json`.
/// 5. Explicit on-demand Mac actions: `preFillPlanning` (Track) and `generateSummary` (AI Summarize).
public final class PipelineOrchestrator: Sendable {
    private let offerRepo: OfferRepository
    private let walletRepo: WalletRepository
    private let sourceRepo: SourceRepository
    private let attachmentStore: AttachmentStore
    private let linkAdapter: LinkMetadataAdapter
    private let transport: any AIInferenceTransport
    private let queue: InferenceQueue

    public init(
        offerRepository: OfferRepository,
        walletRepository: WalletRepository,
        sourceRepository: SourceRepository,
        attachmentStore: AttachmentStore,
        linkMetadataAdapter: LinkMetadataAdapter = LinkMetadataAdapter(),
        transport: any AIInferenceTransport,
        queue: InferenceQueue = InferenceQueue(maxConcurrency: 2)
    ) {
        self.offerRepo = offerRepository
        self.walletRepo = walletRepository
        self.sourceRepo = sourceRepository
        self.attachmentStore = attachmentStore
        self.linkAdapter = linkMetadataAdapter
        self.transport = transport
        self.queue = queue
    }

    // MARK: - Full Same-Source Pipeline (Discover -> Match/Enrich -> FactGate/FactRead)

    @discardableResult
    public func processSource(
        _ source: SourceRecord,
        priority: InferencePriority = .live,
        now: Date = Date()
    ) async throws -> SourceProcessingOutcome {
        var discoveredIDs: [String] = []
        var mergedIDs: [String] = []

        // Lane 1: Discover (commits BEFORE same-source FactRead runs so mixed "receipt + new offer" resolves cleanly!)
        if source.discoverStatus == .pending {
            do {
                let cards = try await queue.enqueue(priority: priority) { [transport] in
                    try await DiscoverCodec.discover(source: source, transport: transport)
                }

                // Extract URL entries from source text and Vision-verified poster QR codes
                let (posterEntries, posterAttachments) = await collectPosterMaterials(for: source, priority: priority)
                let textURLs = IssuerRegistry.extractOrderedURLs(from: source.rawText)
                var textEntries: [OfferEntry] = []
                for url in textURLs {
                    let preview = await linkAdapter.fetchPreviewIfSafe(
                        url: url,
                        surroundingText: source.rawText,
                        sourceKind: source.kind,
                        sender: source.senderId ?? source.streamKey,
                        transport: transport
                    )
                    textEntries.append(
                        OfferEntry(
                            label: preview?.title ?? "活动链接",
                            kind: .url,
                            value: EntryNormalizer.normalizeURL(url),
                            purpose: .lookup,
                            fromPoster: false,
                            sourceId: source.id,
                            previewTitle: preview?.title,
                            previewDescription: preview?.description
                        )
                    )
                }
                let combinedEntries = EntryNormalizer.mergeAndSort(posterEntries + textEntries)

                let existingOffers = try offerRepo.fetchActiveOffers()
                for card in cards {
                    // Commit new offer first, then check decoupled HardCandidateFilter + Match for flat absorption
                    let committed = try offerRepo.commitDiscoveredOffers(
                        [card],
                        source: source,
                        entries: combinedEntries,
                        attachments: posterAttachments
                    )
                    guard let created = committed.first else { continue }

                    let target = CandidateTarget(
                        issuer: created.issuer,
                        title: created.title,
                        text: "\(created.benefit) \(created.path ?? "") \(source.rawText)",
                        category: created.category,
                        deadline: created.deadline,
                        urls: created.entries.filter { $0.kind == .url }.map(\.value),
                        receivedAt: source.receivedAt,
                        sourceId: source.id,
                        excludeOfferIds: [created.id]
                    )
                    let candidates = HardCandidateFilter.selectCandidates(
                        for: target,
                        from: existingOffers,
                        mode: .offerDedup
                    )
                    var finalOffer = created
                    if !candidates.isEmpty {
                        let matchCandidates = candidates.map {
                            MatchCandidate(id: $0.id, summary: HardCandidateFilter.formatMatchSummary(for: $0))
                        }
                        let matchedID = try await queue.enqueue(priority: priority) { [transport] in
                            try await MatchCodec.match(
                                targetKind: "discover_offer",
                                sourceKind: source.kind,
                                receivedAt: source.receivedAt,
                                targetText: HardCandidateFilter.formatMatchSummary(for: created),
                                candidates: matchCandidates,
                                transport: transport
                            )
                        }
                        if let matchedID {
                            finalOffer = try offerRepo.mergeOffers(sourceOfferId: created.id, into: matchedID)
                            mergedIDs.append(matchedID)
                        } else {
                            discoveredIDs.append(created.id)
                        }
                    } else {
                        discoveredIDs.append(created.id)
                    }

                    // Extract(Fit): run on active offers (skip already-expired offers during backfill!)
                    let isExpired = isOfferExpired(finalOffer, relativeTo: now)
                    if priority != .backfill || !isExpired {
                        let terms = "\(finalOffer.issuer) \(finalOffer.title) \(finalOffer.benefit) \(finalOffer.path ?? "") \(source.rawText)"
                        if let fit = try? await queue.enqueue(priority: priority, operation: { [transport] in
                            try await FactAndExtractCodec.extractFit(termsText: terms, transport: transport)
                        }) {
                            _ = try offerRepo.applyAIEnrichment(offerId: finalOffer.id, fitPredicate: fit)
                        }
                    }
                }

                try sourceRepo.markSourceLaneStatus(sourceId: source.id, discoverStatus: .done)
            } catch {
                try sourceRepo.markSourceLaneStatus(sourceId: source.id, discoverStatus: .failed, failureReason: String(describing: error))
                throw error
            }
        }

        // Lane 2: Unified high-recall FactGate(off) -> 15-field FactRead(b512) -> EvidenceGuard
        var factsApplied = 0
        var pendingQueued = 0
        if source.factStatus == .pending {
            do {
                let hasFact = try await queue.enqueue(priority: priority) { [transport] in
                    try await FactAndExtractCodec.runFactGate(source: source, transport: transport)
                }
                if hasFact {
                    let facts = try await queue.enqueue(priority: priority) { [transport] in
                        try await FactAndExtractCodec.runFactRead(source: source, transport: transport)
                    }
                    let activeOffers = try offerRepo.fetchActiveOffers()
                    for (idx, fact) in facts.enumerated() {
                        let (applied, queued) = try await applyValidatedFact(
                            fact,
                            index: idx,
                            source: source,
                            activeOffers: activeOffers,
                            priority: priority
                        )
                        if applied { factsApplied += 1 }
                        if queued { pendingQueued += 1 }
                    }
                }
                try sourceRepo.markSourceLaneStatus(sourceId: source.id, factStatus: .done)
            } catch {
                try sourceRepo.markSourceLaneStatus(sourceId: source.id, factStatus: .failed, failureReason: String(describing: error))
                throw error
            }
        }

        return SourceProcessingOutcome(
            sourceId: source.id,
            discoveredOfferIds: discoveredIDs,
            mergedIntoOfferIds: mergedIDs,
            factsApplied: factsApplied,
            pendingFactsQueued: pendingQueued
        )
    }

    // MARK: - Explicit User-Triggered Mac Actions (Interactive Priority)

    public func preFillPlanning(for offerId: String) async throws -> OfferPlanningRules {
        guard let offer = try offerRepo.fetchOffer(id: offerId) else {
            throw OfferRepositoryError.offerNotFound(offerId)
        }
        return try await queue.enqueue(priority: .interactive) { [transport] in
            try await FactAndExtractCodec.extractPlanningSuggestion(offer: offer, transport: transport)
        }
    }

    @discardableResult
    public func generateOnDemandSummary(for offerId: String) async throws -> OfferRecord {
        guard let offer = try offerRepo.fetchOffer(id: offerId) else {
            throw OfferRepositoryError.offerNotFound(offerId)
        }
        let markdown = try await queue.enqueue(priority: .interactive) { [transport] in
            try await SummarizeCodec.summarize(offer: offer, transport: transport)
        }
        return try offerRepo.saveOnDemandSummary(offerId: offerId, markdown: markdown)
    }

    // MARK: - Private Helpers

    private func collectPosterMaterials(
        for source: SourceRecord,
        priority: InferencePriority
    ) async -> ([OfferEntry], [AttachmentRef]) {
        var attachments: [AttachmentRef] = []
        for filename in source.assetHashes {
            let parts = filename.split(separator: ".", maxSplits: 1)
            guard parts.count == 2 else { continue }
            attachments.append(
                AttachmentRef(
                    sha256: String(parts[0]),
                    ext: String(parts[1]),
                    role: .poster,
                    sourceId: source.id
                )
            )
        }

        guard !source.visionCodes.isEmpty,
              let firstRef = attachments.first,
              let imgData = try? attachmentStore.readData(for: firstRef) else {
            return ([], attachments)
        }

        guard let attr = try? await queue.enqueue(priority: priority, operation: { [transport] in
            try await VisionPosterAnalyzer.attributePosterCodes(
                imagePNGData: imgData,
                visionCodes: source.visionCodes,
                transport: transport
            )
        }) else {
            return ([], attachments)
        }

        var entries: [OfferEntry] = []
        for qr in attr.qrEntries {
            if case .accepted(let entry) = EvidenceGuard.validatePosterCode(qr, source: source) {
                entries.append(entry)
            }
        }
        return (entries, attachments)
    }

    private func applyValidatedFact(
        _ fact: FactReadItem,
        index: Int,
        source: SourceRecord,
        activeOffers: [OfferRecord],
        priority: InferencePriority
    ) async throws -> (applied: Bool, queued: Bool) {
        var matchedOfferIDs: [String] = []
        var targetOffer: OfferRecord?
        var existingPart: ParticipationRecord?

        // Resolve campaign attribution when fact references a campaign or community report
        let needsOfferMatch = [.enrollment, .progress, .achievement, .awardPromised, .claimUnlocked, .awardDelivered, .communityReport].contains(fact.category)
        if needsOfferMatch {
            let candTarget = CandidateTarget(
                issuer: fact.issuer,
                title: fact.campaignName ?? "",
                text: fact.summary,
                receivedAt: source.receivedAt,
                sourceId: source.id
            )
            let pool = HardCandidateFilter.selectCandidates(for: candTarget, from: activeOffers, mode: .factAttribution)
            if !pool.isEmpty {
                let matchCands = pool.map {
                    MatchCandidate(id: $0.id, summary: HardCandidateFilter.formatMatchSummary(for: $0))
                }
                let chosen = try await queue.enqueue(priority: priority) { [transport] in
                    try await MatchCodec.match(
                        targetKind: fact.category.rawValue,
                        sourceKind: source.kind,
                        receivedAt: source.receivedAt,
                        targetText: "\(fact.issuer) \(fact.campaignName ?? "") \(fact.summary)",
                        candidates: matchCands,
                        transport: transport
                    )
                }
                if let chosen {
                    matchedOfferIDs = [chosen]
                    targetOffer = pool.first(where: { $0.id == chosen })
                } else if pool.count >= 2 && (fact.campaignName?.isEmpty == false) {
                    // Explicit campaign receipt abstained among >=2 plausible offers -> route to PendingFactItem!
                    matchedOfferIDs = pool.map(\.id)
                }
            }
        }

        if let oid = matchedOfferIDs.first, matchedOfferIDs.count == 1 {
            let period = fact.period ?? ISO8601Timestamp.civilDate(from: source.receivedAt, timeZoneIdentifier: source.sourceTimezone)
                .map { String(format: "%04d-%02d", $0.year, $0.month) } ?? "one_time"
            existingPart = try walletRepo.fetchParticipation(offerId: oid, periodKey: period)
        }

        let decision = EvidenceGuard.validateFact(
            fact,
            source: source,
            matchedOfferIds: matchedOfferIDs,
            targetOffer: targetOffer,
            existingParticipation: existingPart,
            itemIndex: index
        )

        switch decision {
        case .appendCommunityEvidence(let ev):
            if let oid = matchedOfferIDs.first {
                _ = try offerRepo.appendOfferEvidence(offerId: oid, evidence: [ev])
                return (true, false)
            }
            return (false, false)

        case .confirmEnrollment(let offerId, let periodKey, _, let sourceId):
            _ = try walletRepo.confirmEnrollment(
                offerId: offerId,
                periodKey: periodKey,
                state: .enrolled,
                isUserAction: false,
                sourceId: sourceId
            )
            return (true, false)

        case .recordProgress(let offerId, let periodKey, let snapshot):
            _ = try walletRepo.recordProgressSnapshot(offerId: offerId, periodKey: periodKey, snapshot: snapshot)
            return (true, false)

        case .grantEntitlements(let records):
            _ = try walletRepo.grantEntitlements(records)
            return (true, false)

        case .appendEntitlementLog(_, let canonicalIssuer, let entry):
            let activeEnts = try walletRepo.fetchActiveEntitlements()
            if let pool = activeEnts.first(where: { $0.canonicalIssuer == canonicalIssuer && $0.family == .allowancePool }) {
                if entry.kind == .balanceCheckpoint {
                    _ = try walletRepo.recordBalanceCheckpoint(entitlementId: pool.id, checkpoint: entry)
                } else {
                    _ = try walletRepo.recordEntitlementUse(
                        entitlementId: pool.id,
                        entry: entry,
                        markVoucherUsedIfExhausted: false,
                        isUserAction: false
                    )
                }
                return (true, false)
            }
            return (false, false)

        case .queueAmbiguousPendingFact(let pending):
            _ = try sourceRepo.recordPendingFact(sourceId: source.id, item: pending)
            return (false, true)

        case .rejected:
            return (false, false)
        }
    }

    private func isOfferExpired(_ offer: OfferRecord, relativeTo now: Date) -> Bool {
        guard let dl = offer.deadline, dl != "长期",
              let civil = CivilDate(isoString: dl),
              let dlDate = civil.date(hour: 23, minute: 59) else {
            return false
        }
        return dlDate < now
    }
}
