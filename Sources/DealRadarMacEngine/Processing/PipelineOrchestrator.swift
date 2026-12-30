import DealRadarAI
import DealRadarCore
import Foundation
import os

public enum PipelineDiscoveryError: Error, Equatable, Sendable {
    case missingPosterMaterial(String)
}

public struct SourceProcessingOutcome: Sendable {
    public let sourceId: String
    public let discoveredOfferIds: [String]
    public let mergedIntoOfferIds: [String]
    public let factsApplied: Int
    public let pendingFactsQueued: Int
    public let billingCycleUpdatedHoldingIds: [String]
    public let spendProgressUpdatedParticipationIds: [String]
    public let enrollmentAppliedOfferIds: [String]
    public let deferredAwaitingAttachment: Bool

    public init(
        sourceId: String,
        discoveredOfferIds: [String] = [],
        mergedIntoOfferIds: [String] = [],
        factsApplied: Int = 0,
        pendingFactsQueued: Int = 0,
        billingCycleUpdatedHoldingIds: [String] = [],
        spendProgressUpdatedParticipationIds: [String] = [],
        enrollmentAppliedOfferIds: [String] = [],
        deferredAwaitingAttachment: Bool = false
    ) {
        self.sourceId = sourceId
        self.discoveredOfferIds = discoveredOfferIds
        self.mergedIntoOfferIds = mergedIntoOfferIds
        self.factsApplied = factsApplied
        self.pendingFactsQueued = pendingFactsQueued
        self.billingCycleUpdatedHoldingIds = billingCycleUpdatedHoldingIds
        self.spendProgressUpdatedParticipationIds = spendProgressUpdatedParticipationIds
        self.enrollmentAppliedOfferIds = enrollmentAppliedOfferIds
        self.deferredAwaitingAttachment = deferredAwaitingAttachment
    }
}

/// Coordinates the Mac AI recognition pipeline over an immutable `sources` revision:
/// 1. When a local oMLX decision transport (`d3-flash-oQ4e`, Apache-2.0) is active on textual sources, runs
///    `JointGateCodec` (`hasOffer` + `hasFact`) to gate out pure noise before invoking `Qwen3.5-4B-8bit` extraction.
///    (Sources carrying poster attachments always enter `Discover` so visual-only offers are never missed.)
/// 2. Same-source `Discover -> FactRead` ordering (FactRead waits for same-source Discover commit).
/// 3. Decoupled `HardCandidateFilter` + calibrated `Match` (`d3-flash-oQ4e` Decision API `p >= 0.50`, or Chat enum fallback)
///    -> flat evidence absorption (`OfferRepository.mergeOffers`).
/// 4. Automatic `Extract(Fit)` (skipping already-expired offers during backfill), `VisionPosterAnalyzer` (`QR#`),
///    and dual-guarded `LinkMetadataAdapter` OpenGraph preview enrichment (`d3-flash-oQ4e` Decision API or Chat fallback).
/// 5. Unified high-recall Fact lane (`JointGate` or Chat `FactGate` -> 18-field `FactRead(b512)`) -> `EvidenceGuard`
///    -> Repositories / `receipt_facts`.
/// 6. Explicit on-demand Mac actions: `preFillPlanning` (Track) and `generateSummary` (AI Summarize).
public final class PipelineOrchestrator: Sendable {
    private let offerRepo: OfferRepository
    private let sourceRepo: SourceRepository
    private let walletRepo: WalletRepository?
    private let attachmentStore: AttachmentStore
    private let linkAdapter: LinkMetadataAdapter
    private let transport: any AIInferenceTransport
    private let explicitDecisionTransport: (any AIDecisionTransport)?
    private let decisionTransportProvider: (@Sendable () -> (any AIDecisionTransport)?)?
    private let queue: InferenceQueue
    private let decisionQueue: InferenceQueue

    private struct PreparedOffersCache {
        var version: UInt64 = UInt64.max
        var prepared: [HardCandidateFilter.PreparedCandidate] = []
        var knownIDs: Set<String> = []
    }
    private let preparedOffersCache = OSAllocatedUnfairLock(initialState: PreparedOffersCache())

    /// Returns active offers pre-indexed as `PreparedCandidate`s, cached strictly against `offerRepo.offersVersion`
    /// (which increments on every committed SQLite transaction touching `offers`), avoiding repeated full-table reads
    /// and O(N) `JSONDecoder` rebuilds across incoming sources and multi-fact receipts.
    private func loadPreparedActiveOffers() throws -> (prepared: [HardCandidateFilter.PreparedCandidate], knownIDs: Set<String>) {
        let currentVersion = offerRepo.offersVersion
        if let hit = preparedOffersCache.withLock({ state -> ([HardCandidateFilter.PreparedCandidate], Set<String>)? in
            guard state.version == currentVersion else { return nil }
            return (state.prepared, state.knownIDs)
        }) {
            return hit
        }
        let fetched = try offerRepo.fetchActiveOffers()
        let prepared = HardCandidateFilter.prepareCandidates(fetched)
        let knownIDs = Set(fetched.map(\.id))
        if offerRepo.offersVersion == currentVersion {
            preparedOffersCache.withLock { state in
                state.version = currentVersion
                state.prepared = prepared
                state.knownIDs = knownIDs
            }
        }
        return (prepared, knownIDs)
    }

    /// Resolves the active Decision API transport dynamically per call so:
    /// - Hybrid backfill can pair a local `d3-flash-oQ4e` decision transport with a remote high-throughput chat/vision endpoint.
    /// - Switching `OMLXClient.config` to a remote endpoint without a live local decision model falls back cleanly to Chat.
    private var activeDecisionTransport: (any AIDecisionTransport)? {
        if let decisionTransportProvider {
            return decisionTransportProvider()
        }
        if let explicitDecisionTransport {
            return explicitDecisionTransport
        }
        if let client = transport as? OMLXClient, client.config.decisionModel != nil {
            return client
        }
        return nil
    }

    public init(
        offerRepository: OfferRepository,
        sourceRepository: SourceRepository,
        walletRepository: WalletRepository? = nil,
        attachmentStore: AttachmentStore,
        linkMetadataAdapter: LinkMetadataAdapter = LinkMetadataAdapter(),
        transport: any AIInferenceTransport,
        decisionTransport: (any AIDecisionTransport)? = nil,
        decisionTransportProvider: (@Sendable () -> (any AIDecisionTransport)?)? = nil,
        queue: InferenceQueue = InferenceQueue(maxConcurrency: 2),
        decisionQueue: InferenceQueue = InferenceQueue(maxConcurrency: 2)
    ) {
        self.offerRepo = offerRepository
        self.sourceRepo = sourceRepository
        self.walletRepo = walletRepository
        self.attachmentStore = attachmentStore
        self.linkAdapter = linkMetadataAdapter
        self.transport = transport
        self.explicitDecisionTransport = decisionTransport
        self.decisionTransportProvider = decisionTransportProvider
        self.queue = queue
        self.decisionQueue = decisionQueue
    }

    public func setChatConcurrency(_ limit: Int) async {
        await queue.setMaxConcurrency(limit)
    }

    public func setDecisionConcurrency(_ limit: Int) async {
        await decisionQueue.setMaxConcurrency(limit)
    }

    /// Returns true when an error indicates the local oMLX endpoint is temporarily offline or unreachable
    /// rather than a permanent per-source extraction failure. Sources remain `.pending` so the runtime can
    /// abort the current drain batch and retry automatically once oMLX recovers.
    public static func isTransientOfflineError(_ error: Error) -> Bool {
        if case OMLXClientError.networkError = error {
            return true
        }
        if case OMLXClientError.httpError(let statusCode, _) = error {
            return statusCode == 408 || statusCode == 429 || statusCode == 503 || statusCode == 504
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet,
                 .networkConnectionLost, .dnsLookupFailed, .cannotLoadFromNetwork, .internationalRoamingOff:
                return true
            default:
                return false
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: nsError.code) {
            case .timedOut, .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet,
                 .networkConnectionLost, .dnsLookupFailed:
                return true
            default:
                return false
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            return [Int(ECONNREFUSED), Int(ECONNRESET), Int(ETIMEDOUT), Int(EHOSTUNREACH), Int(ENETUNREACH)]
                .contains(nsError.code)
        }
        return false
    }

    // MARK: - Full Same-Source Pipeline (JointGate -> Discover -> Match/Enrich -> FactRead)

    @discardableResult
    public func processSource(
        _ source: SourceRecord,
        priority: InferencePriority = .live,
        now: Date = Date()
    ) async throws -> SourceProcessingOutcome {
        var discoveredIDs: [String] = []
        var mergedIDs: [String] = []
        var billingUpdatedHoldingIDs: [String] = []
        var spendUpdatedParticipationIDs: [String] = []

        // Deterministic zero-AI sync of exact credit-card statement & repayment dates from official bank SMS,
        // plus card-scoped spend/refund progress deltas from bank SMS & WeChat official notices (`1A`/`2A`/`3A`).
        if let walletRepo {
            let nowISO = ISO8601Timestamp.string(from: now)
            if source.kind == .messages {
                if let synced = try? CardBillingCycleSMSParser.syncHoldings(
                    from: [source],
                    walletRepository: walletRepo,
                    now: nowISO
                ), !synced.isEmpty {
                    billingUpdatedHoldingIDs = synced.map(\.holdingId)
                }
            }
            if source.kind == .messages || source.kind == .wxOfficial {
                if let syncedSpend = try? CardSpendProgressNoticeParser.syncParticipations(
                    from: [source],
                    walletRepository: walletRepo,
                    referenceDate: ISO8601Timestamp.civilDate(from: now),
                    now: nowISO
                ), !syncedSpend.isEmpty {
                    spendUpdatedParticipationIDs = syncedSpend.map(\.participationId)
                }
            }
        }

        // Fast zero-AI bypass for trivial WeChat group chit-chat, routine SMS alerts, or official transaction notices.
        if (source.discoverStatus == .pending || source.factStatus == .pending),
           TrivialGroupNoiseFilter.shouldSkipZeroAI(source) {
            try Task.checkCancellation()
            try sourceRepo.markSourceLaneStatus(
                sourceId: source.id,
                discoverStatus: source.discoverStatus == .pending ? .done : nil,
                factStatus: source.factStatus == .pending ? .done : nil,
                expectedRevision: source.revision
            )
            return SourceProcessingOutcome(
                sourceId: source.id,
                billingCycleUpdatedHoldingIds: billingUpdatedHoldingIDs,
                spendProgressUpdatedParticipationIds: spendUpdatedParticipationIDs
            )
        }

        let hasTextMaterial = !source.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || source.evidenceBlocks.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        let decisionTransport = activeDecisionTransport

        // Pre-Discover zero-AI short-circuit for exact cross-group text/poster reposts within 14 days:
        // avoids re-running JointGate + 4B LLM/VLM extraction on identical forwards that would otherwise
        // risk wording drift and spawn duplicate offers. Personal Fact lane (Lane 2) still runs normally.
        var discoverAlreadyShortCircuited = false
        if source.discoverStatus == .pending,
           let dupMatch = try sourceRepo.findRecentIdenticalDiscoveredSource(for: source) {
            try Task.checkCancellation()
            let dupAttachments: [AttachmentRef] = source.assetHashes.compactMap { raw in
                let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                return AttachmentRef(sha256: String(parts[0]), ext: String(parts[1]), role: .poster, sourceId: source.id)
            }
            if let attached = try offerRepo.attachDuplicateSourceEvidence(
                source: source,
                toOfferIds: dupMatch.activeOfferIds,
                attachments: dupAttachments
            ) {
                mergedIDs = attached
                discoverAlreadyShortCircuited = true
            } else if source.kind != .manual && source.kind != .poster && hasTextMaterial && VisionPosterAnalyzer.isCheckoutScreenText(source.rawText) {
                try sourceRepo.markSourceLaneStatus(
                    sourceId: source.id,
                    discoverStatus: .done,
                    failureReason: nil,
                    expectedRevision: source.revision
                )
                discoverAlreadyShortCircuited = true
            }
        }

        // Load poster attachments off Swift's cooperative pool before JointGate so sources with readable posters
        // skip redundant `hasOffer` / `JointGate` work when neither predicate is needed (e.g., wx_group + poster).
        var preloadedPosters: (
            attachments: [AttachmentRef],
            loadedPosters: [PosterImageMaterial],
            preDetectedCodes: [[VisionCodeRegion]],
            missingNames: [String]
        )?
        if source.discoverStatus == .pending && !discoverAlreadyShortCircuited {
            preloadedPosters = await loadPosterAttachmentsAsync(for: source)
        }
        let hasReadablePosters = !(preloadedPosters?.loadedPosters.isEmpty ?? true)
        let needsOfferGate = (source.discoverStatus == .pending) && !discoverAlreadyShortCircuited && !hasReadablePosters
        let needsFactGate = (source.factStatus == .pending)
            && source.kind != .wxGroup
            && !TrivialGroupNoiseFilter.shouldForceFactGatePass(source)

        // Pre-gate: run single-forward `JointGate` only for predicates that downstream lanes will actually consume.
        var jointGate: JointGateDecision?
        if let decisionTransport,
           hasTextMaterial,
           (needsOfferGate || needsFactGate) {
            do {
                jointGate = try await decisionQueue.enqueue(priority: priority) {
                    try await JointGateCodec.evaluate(
                        source: source,
                        decisionTransport: decisionTransport,
                        includeOfferQuestions: needsOfferGate,
                        includeFactQuestion: needsFactGate
                    )
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch where Self.isTransientOfflineError(error) {
                throw error
            } catch {
                if source.discoverStatus == .pending {
                    try sourceRepo.markSourceLaneStatus(
                        sourceId: source.id,
                        discoverStatus: .failed,
                        failureReason: String(describing: error),
                        expectedRevision: source.revision
                    )
                } else if source.factStatus == .pending {
                    try sourceRepo.markSourceLaneStatus(
                        sourceId: source.id,
                        factStatus: .failed,
                        failureReason: String(describing: error),
                        expectedRevision: source.revision
                    )
                }
                throw error
            }
        }

        // Lane 1: Discover (commits BEFORE same-source FactRead runs so mixed "receipt + new offer" resolves cleanly!)
        if source.discoverStatus == .pending && !discoverAlreadyShortCircuited {
            do {
                let (posterAttachments, initialPosters, preDetectedCodes, missingAttachmentNames) = preloadedPosters ?? ([], [], [], [])
                var loadedPosters = initialPosters
                preloadedPosters = nil
                if !hasTextMaterial {
                    if loadedPosters.isEmpty && source.attachmentRetryAttempts > 0 {
                        if source.attachmentRetryAttempts <= MessagesAdapter.maxAttachmentRetryAttempts {
                            return SourceProcessingOutcome(
                                sourceId: source.id,
                                billingCycleUpdatedHoldingIds: billingUpdatedHoldingIDs,
                                spendProgressUpdatedParticipationIds: spendUpdatedParticipationIDs,
                                deferredAwaitingAttachment: true
                            )
                        }
                        throw PipelineDiscoveryError.missingPosterMaterial("pending_attachment_download")
                    }
                    if !missingAttachmentNames.isEmpty {
                        throw PipelineDiscoveryError.missingPosterMaterial(
                            "unreadable_attachments:\(missingAttachmentNames.joined(separator: ","))"
                        )
                    }
                }

                // Pure-text noise gated out by JointGate bypasses Discover completely, and WeChat sources whose
                // only images were unreadable tiny preview thumbnails (no readable text or posters) skip Discover
                // cleanly rather than hallucinating offers from blurry pixels.
                if loadedPosters.isEmpty, (!hasTextMaterial || (jointGate?.hasOffer == false)) {
                    try Task.checkCancellation()
                    (discoveredIDs, mergedIDs) = try offerRepo.commitDiscovery(
                        [], source: source, entries: [], attachments: posterAttachments
                    )
                } else {
                    let cards: [DiscoverCard]
                    let attributedPosterEntries: [AttributedPosterEntry]
                    if loadedPosters.isEmpty {
                        cards = try await queue.enqueue(priority: priority) { [transport] in
                            try await DiscoverCodec.discover(
                                source: source,
                                posterImages: [],
                                transport: transport
                            )
                        }
                        attributedPosterEntries = []
                    } else {
                        // Resolve Vision QR regions per poster upfront (running off-pool Vision fallback if needed)
                        // so posters with QR codes execute Discover + QR attribution in a SINGLE VLM pass (Arm B2),
                        // while QR-free posters use the unchanged Discover prompt.
                        let codesByPoster = await resolveVisionCodesByPoster(
                            for: source,
                            attachments: posterAttachments,
                            loadedPosters: loadedPosters,
                            preDetectedCodes: preDetectedCodes
                        )
                        let baseText = OMLXClient.formatSourceInput(source)
                        let total = loadedPosters.count
                        var mergedCards: [DiscoverCard] = []
                        var seenCards: Set<DiscoverCard> = []
                        var attributedEntries: [AttributedPosterEntry] = []

                        for (index, poster) in loadedPosters.enumerated() {
                            let scopedCodes = codesByPoster[index]
                            if scopedCodes.isEmpty {
                                let posterCards = try await queue.enqueue(priority: priority) { [transport] in
                                    try await DiscoverCodec.discoverPoster(
                                        source: source,
                                        poster: poster,
                                        index: index,
                                        total: total,
                                        baseText: baseText,
                                        transport: transport
                                    )
                                }
                                for card in posterCards where seenCards.insert(card).inserted {
                                    mergedCards.append(card)
                                }
                            } else {
                                let result = try await queue.enqueue(priority: priority) { [transport] in
                                    try await DiscoverCodec.discoverPosterWithQR(
                                        source: source,
                                        poster: poster,
                                        visionCodes: scopedCodes,
                                        index: index,
                                        total: total,
                                        baseText: baseText,
                                        transport: transport
                                    )
                                }
                                for card in result.cards where seenCards.insert(card).inserted {
                                    mergedCards.append(card)
                                }
                                var scopedSource = source
                                scopedSource.visionCodes = scopedCodes
                                for qr in result.qrEntries {
                                    if case .accepted(let entry) = EvidenceGuard.validatePosterCode(qr, source: scopedSource) {
                                        attributedEntries.append(AttributedPosterEntry(ownerOffer: qr.ownerOffer, entry: entry))
                                    }
                                }
                            }
                        }
                        cards = mergedCards
                        attributedPosterEntries = attributedEntries
                    }

                    // Release encoded poster buffers immediately once the single VLM pass finishes,
                    // before link preview fetches, Match, ExtractFit, and DB commit.
                    loadedPosters.removeAll(keepingCapacity: false)

                    // Extract URL previews only when Discover actually produced offers (zero wasted AI/HTTPS work on empty results).
                    let textURLs = cards.isEmpty ? [] : IssuerRegistry.extractOrderedURLs(from: source.rawText)
                    let linkAdapter = self.linkAdapter
                    let transport = self.transport
                    let queue = self.queue
                    let decisionQueue = self.decisionQueue

                    let sharedTextEntries = EntryNormalizer.mergeAndSort(
                        await Self.fetchTextLinkEntriesConcurrently(
                            urls: textURLs,
                            source: source,
                            linkAdapter: linkAdapter,
                            transport: transport,
                            decisionTransport: decisionTransport,
                            inferenceQueue: queue,
                            decisionQueue: decisionQueue,
                            priority: priority
                        )
                    )

                    var posterEntriesByCard: [[OfferEntry]] = Array(repeating: [], count: cards.count)
                    if !cards.isEmpty {
                        for item in attributedPosterEntries {
                            if let ownerIndex = Self.resolvePosterOwnerIndex(ownerOffer: item.ownerOffer, cards: cards) {
                                posterEntriesByCard[ownerIndex].append(item.entry)
                            }
                        }
                    }

                    var dedupedCards: [DiscoverCard] = []
                    var dedupedPosterEntries: [[OfferEntry]] = []
                    if cards.count > 1 {
                        // Collapse intra-source duplicate cards (e.g. repeated across multi-poster attachments or blocks)
                        // before concurrent Match + ExtractFit so sibling cards cannot spawn duplicate offers.
                        var siblingDrafts: [HardCandidateFilter.PreparedCandidate] = []
                        var siblingIndexByID: [String: Int] = [:]
                        for (idx, card) in cards.enumerated() {
                            let entries = posterEntriesByCard[idx]
                            let draft = offerRepo.discoveryDraft(
                                card,
                                source: source,
                                entries: EntryNormalizer.mergeAndSort(entries + sharedTextEntries),
                                attachments: posterAttachments
                            )
                            let target = CandidateTarget(
                                issuer: draft.issuer,
                                title: draft.title,
                                text: "\(draft.benefit) \(draft.path ?? "")",
                                category: draft.category,
                                deadline: draft.deadline,
                                urls: draft.entries.filter { $0.kind == .url }.map(\.value),
                                receivedAt: source.receivedAt,
                                sourceId: source.id,
                                excludeOfferIds: [draft.id]
                            )
                            let pool = HardCandidateFilter.selectCandidates(
                                for: target,
                                fromPrepared: siblingDrafts,
                                mode: .offerDedup
                            )
                            if let matched = HardCandidateFilter.deterministicOfferMatch(
                                for: target,
                                benefit: draft.benefit,
                                from: pool
                            ), let existingIdx = siblingIndexByID[matched.id] {
                                dedupedPosterEntries[existingIdx] = EntryNormalizer.mergeAndSort(
                                    dedupedPosterEntries[existingIdx] + entries
                                )
                                continue
                            }
                            let newIdx = dedupedCards.count
                            dedupedCards.append(card)
                            dedupedPosterEntries.append(entries)
                            siblingDrafts.append(HardCandidateFilter.PreparedCandidate(draft))
                            siblingIndexByID[draft.id] = newIdx
                        }
                    } else {
                        dedupedCards = cards
                        dedupedPosterEntries = posterEntriesByCard
                    }

                    let preparedSnapshot: (prepared: [HardCandidateFilter.PreparedCandidate], knownIDs: Set<String>) =
                        dedupedCards.isEmpty ? ([], []) : try loadPreparedActiveOffers()
                    var knownOfferIDs = preparedSnapshot.knownIDs
                    let preparedCandidates = preparedSnapshot.prepared
                    let offerRepo = self.offerRepo
                    let plans: [OfferRepository.DiscoveryPlan]
                    if dedupedCards.count > 1 {
                        // Run per-card Match + ExtractFit concurrently (bounded by decisionQueue/queue) while preserving card order.
                        let indexedPlans = try await withThrowingTaskGroup(of: (Int, OfferRepository.DiscoveryPlan).self) { group in
                            for (idx, card) in dedupedCards.enumerated() {
                                let cardEntries = EntryNormalizer.mergeAndSort(dedupedPosterEntries[idx] + sharedTextEntries)
                                group.addTask {
                                    let plan = try await Self.buildDiscoveryPlan(
                                        card: card,
                                        cardEntries: cardEntries,
                                        source: source,
                                        posterAttachments: posterAttachments,
                                        preparedCandidates: preparedCandidates,
                                        offerRepo: offerRepo,
                                        transport: transport,
                                        decisionTransport: decisionTransport,
                                        queue: queue,
                                        decisionQueue: decisionQueue,
                                        priority: priority,
                                        now: now
                                    )
                                    return (idx, plan)
                                }
                            }
                            var collected: [(Int, OfferRepository.DiscoveryPlan)] = []
                            collected.reserveCapacity(dedupedCards.count)
                            for try await item in group {
                                collected.append(item)
                            }
                            return collected.sorted { $0.0 < $1.0 }.map(\.1)
                        }
                        plans = indexedPlans
                    } else if let card = dedupedCards.first {
                        let cardEntries = EntryNormalizer.mergeAndSort(dedupedPosterEntries[0] + sharedTextEntries)
                        plans = [
                            try await Self.buildDiscoveryPlan(
                                card: card,
                                cardEntries: cardEntries,
                                source: source,
                                posterAttachments: posterAttachments,
                                preparedCandidates: preparedCandidates,
                                offerRepo: offerRepo,
                                transport: transport,
                                decisionTransport: decisionTransport,
                                queue: queue,
                                decisionQueue: decisionQueue,
                                priority: priority,
                                now: now
                            )
                        ]
                    } else {
                        plans = []
                    }

                    try Task.checkCancellation()
                    var currentPlans = plans
                    var commitSucceeded = false
                    for attempt in 0..<4 {
                        do {
                            (discoveredIDs, mergedIDs) = try offerRepo.commitDiscovery(
                                currentPlans,
                                source: source,
                                entries: sharedTextEntries,
                                attachments: posterAttachments,
                                knownOfferIDs: knownOfferIDs
                            )
                            commitSucceeded = true
                            break
                        } catch WriteConflict.stale("match") where attempt < 3 {
                            // Another concurrent worker updated or soft-deleted a matched offer between read and commit.
                            // Refresh active matched target snapshots (falling back to insert if trashed/split) and retry.
                            currentPlans = try currentPlans.map { plan in
                                let freshTarget: OfferRecord? = try plan.target.flatMap { old in
                                    guard let fetched = try offerRepo.fetchOffer(id: old.id),
                                          fetched.deletedAt == nil,
                                          !fetched.splitFromSourceIds.contains(source.id) else {
                                        return nil
                                    }
                                    return fetched
                                }
                                return .init(
                                    card: plan.card,
                                    target: freshTarget,
                                    fit: plan.fit,
                                    scopedEntries: plan.scopedEntries
                                )
                            }
                            try Task.checkCancellation()
                        } catch WriteConflict.stale("concurrent_insert") where attempt < 3 {
                            // Another concurrent worker inserted a new active offer with overlapping entity keys
                            // while this worker's inference was in flight. Run fast dedup against ONLY the delta.
                            let latestSnap = try loadPreparedActiveOffers()
                            let deltaPrepared = latestSnap.prepared.filter { !knownOfferIDs.contains($0.offer.id) }
                            knownOfferIDs.formUnion(latestSnap.knownIDs)
                            if !deltaPrepared.isEmpty {
                                var updatedPlans: [OfferRepository.DiscoveryPlan] = []
                                updatedPlans.reserveCapacity(currentPlans.count)
                                for plan in currentPlans {
                                    if plan.target != nil {
                                        let freshTarget: OfferRecord? = try plan.target.flatMap { old in
                                            guard let fetched = try offerRepo.fetchOffer(id: old.id),
                                                  fetched.deletedAt == nil,
                                                  !fetched.splitFromSourceIds.contains(source.id) else {
                                                return nil
                                            }
                                            return fetched
                                        }
                                        updatedPlans.append(.init(
                                            card: plan.card,
                                            target: freshTarget,
                                            fit: plan.fit,
                                            scopedEntries: plan.scopedEntries
                                        ))
                                        continue
                                    }
                                    let cardEntries = plan.scopedEntries ?? sharedTextEntries
                                    let matchedDelta = try await Self.matchCardAgainstCandidates(
                                        card: plan.card,
                                        cardEntries: cardEntries,
                                        source: source,
                                        posterAttachments: posterAttachments,
                                        preparedCandidates: deltaPrepared,
                                        offerRepo: offerRepo,
                                        transport: transport,
                                        decisionTransport: decisionTransport,
                                        queue: queue,
                                        decisionQueue: decisionQueue,
                                        priority: priority
                                    )
                                    updatedPlans.append(.init(
                                        card: plan.card,
                                        target: matchedDelta,
                                        fit: plan.fit,
                                        scopedEntries: plan.scopedEntries
                                    ))
                                }
                                currentPlans = updatedPlans
                            }
                            try Task.checkCancellation()
                        }
                    }
                    if !commitSucceeded {
                        throw WriteConflict.stale("match")
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch where Self.isTransientOfflineError(error) {
                throw error
            } catch {
                try sourceRepo.markSourceLaneStatus(sourceId: source.id, discoverStatus: .failed,
                                                    failureReason: String(describing: error), expectedRevision: source.revision)
                throw error
            }
        }

        // Lane 2: Personal receipt Fact lane (FactGate -> 18-field FactRead(b512) -> EvidenceGuard).
        // WeChat group chat (`wx_group`) is third-party discussion and never produces personal receipts;
        // community offer evidence is already recorded on the Discover/Match lane.
        var factsApplied = 0
        var pendingQueued = 0
        var enrollmentAppliedOfferIDs: [String] = []
        if source.factStatus == .pending {
            do {
                let hasFact: Bool
                if source.kind == .wxGroup || !hasTextMaterial {
                    hasFact = false
                } else if TrivialGroupNoiseFilter.shouldForceFactGatePass(source) {
                    hasFact = true
                } else if let gate = jointGate {
                    hasFact = gate.hasFact
                } else {
                    hasFact = try await queue.enqueue(priority: priority) { [transport] in
                        try await FactAndExtractCodec.runFactGate(source: source, transport: transport)
                    }
                }
                var plans: [SourceRepository.FactPlan] = []
                if hasFact {
                    let facts = try await queue.enqueue(priority: priority) { [transport] in
                        try await FactAndExtractCodec.runFactRead(source: source, transport: transport)
                    }
                    let preparedOffersForFacts: [HardCandidateFilter.PreparedCandidate]
                    if facts.contains(where: { !$0.category.isPoolReceipt }) {
                        preparedOffersForFacts = try loadPreparedActiveOffers().prepared
                    } else {
                        preparedOffersForFacts = []
                    }
                    for fact in facts {
                        plans.append(try await planFact(fact, source: source, preparedOffers: preparedOffersForFacts, priority: priority))
                    }
                }
                try Task.checkCancellation()
                let hasEnrollmentPlan = plans.contains { $0.factItem.category == .enrollment }
                let priorEnrolledOfferIDs: Set<String> = hasEnrollmentPlan
                    ? Set((try? sourceRepo.fetchAppliedEnrollmentOfferIds(forSourceId: source.id)) ?? [])
                    : []
                var currentPlans = plans
                var factCommitSucceeded = false
                for attempt in 0..<4 {
                    do {
                        (factsApplied, pendingQueued) = try sourceRepo.commitFacts(currentPlans, source: source)
                        factCommitSucceeded = true
                        break
                    } catch WriteConflict.stale("match") where attempt < 3 {
                        var refreshedPrepared: [HardCandidateFilter.PreparedCandidate]?
                        var refreshedPlans: [SourceRepository.FactPlan] = []
                        refreshedPlans.reserveCapacity(currentPlans.count)
                        for plan in currentPlans {
                            if let oldTarget = plan.targetOffer {
                                if let fresh = try offerRepo.fetchOffer(id: oldTarget.id),
                                   fresh.deletedAt == nil,
                                   !fresh.splitFromSourceIds.contains(source.id) {
                                    refreshedPlans.append(.init(fact: plan.factItem, target: fresh))
                                } else {
                                    let activePrepared: [HardCandidateFilter.PreparedCandidate]
                                    if let cached = refreshedPrepared {
                                        activePrepared = cached
                                    } else {
                                        let loaded = try loadPreparedActiveOffers().prepared
                                        refreshedPrepared = loaded
                                        activePrepared = loaded
                                    }
                                    refreshedPlans.append(
                                        try await planFact(
                                            plan.factItem,
                                            source: source,
                                            preparedOffers: activePrepared,
                                            priority: priority
                                        )
                                    )
                                }
                            } else if !plan.unresolvedOffers.isEmpty {
                                let freshUnresolved: [OfferRecord] = try plan.unresolvedOffers.compactMap { old in
                                    guard let fetched = try offerRepo.fetchOffer(id: old.id),
                                          fetched.deletedAt == nil,
                                          !fetched.splitFromSourceIds.contains(source.id) else {
                                        return nil
                                    }
                                    return fetched
                                }
                                refreshedPlans.append(.init(fact: plan.factItem, unresolved: freshUnresolved))
                            } else {
                                refreshedPlans.append(plan)
                            }
                        }
                        currentPlans = refreshedPlans
                        try Task.checkCancellation()
                    }
                }
                if !factCommitSucceeded {
                    throw WriteConflict.stale("match")
                }
                if hasEnrollmentPlan && factsApplied > 0 {
                    let postEnrolledOfferIDs = (try? sourceRepo.fetchAppliedEnrollmentOfferIds(forSourceId: source.id)) ?? []
                    enrollmentAppliedOfferIDs = postEnrolledOfferIDs.filter { !priorEnrolledOfferIDs.contains($0) }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch where Self.isTransientOfflineError(error) {
                throw error
            } catch {
                try sourceRepo.markSourceLaneStatus(sourceId: source.id, factStatus: .failed,
                                                    failureReason: String(describing: error), expectedRevision: source.revision)
                throw error
            }
        }

        return SourceProcessingOutcome(
            sourceId: source.id,
            discoveredOfferIds: discoveredIDs,
            mergedIntoOfferIds: mergedIDs,
            factsApplied: factsApplied,
            pendingFactsQueued: pendingQueued,
            billingCycleUpdatedHoldingIds: billingUpdatedHoldingIDs,
            spendProgressUpdatedParticipationIds: spendUpdatedParticipationIDs,
            enrollmentAppliedOfferIds: enrollmentAppliedOfferIDs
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

    private struct AttributedPosterEntry {
        let ownerOffer: String
        let entry: OfferEntry
    }

    private static func fetchTextLinkEntriesConcurrently(
        urls: [String],
        source: SourceRecord,
        linkAdapter: LinkMetadataAdapter,
        transport: any AIInferenceTransport,
        decisionTransport: (any AIDecisionTransport)?,
        inferenceQueue: InferenceQueue,
        decisionQueue: InferenceQueue,
        priority: InferencePriority
    ) async -> [OfferEntry] {
        guard !urls.isEmpty else { return [] }
        let maxConcurrent = 4
        let sender = source.senderId ?? source.streamKey
        return await withTaskGroup(of: (Int, OfferEntry).self) { group in
            var nextIndex = 0
            var results: [(Int, OfferEntry)] = []
            results.reserveCapacity(urls.count)

            func enqueueNext() {
                guard nextIndex < urls.count else { return }
                let idx = nextIndex
                let url = urls[idx]
                nextIndex += 1
                group.addTask {
                    let preview = await linkAdapter.fetchPreviewIfSafe(
                        url: url,
                        surroundingText: source.rawText,
                        sourceKind: source.kind,
                        sender: sender,
                        transport: transport,
                        decisionTransport: decisionTransport,
                        inferenceQueue: inferenceQueue,
                        decisionQueue: decisionQueue,
                        priority: priority
                    )
                    let entry = OfferEntry(
                        label: preview?.title ?? "活动链接",
                        kind: .url,
                        value: EntryNormalizer.normalizeURL(url),
                        purpose: .lookup,
                        fromPoster: false,
                        sourceId: source.id,
                        previewTitle: preview?.title,
                        previewDescription: preview?.description
                    )
                    return (idx, entry)
                }
            }

            for _ in 0..<min(maxConcurrent, urls.count) {
                enqueueNext()
            }
            while let item = await group.next() {
                results.append(item)
                enqueueNext()
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func matchCardAgainstCandidates(
        card: DiscoverCard,
        cardEntries: [OfferEntry],
        source: SourceRecord,
        posterAttachments: [AttachmentRef],
        preparedCandidates: [HardCandidateFilter.PreparedCandidate],
        offerRepo: OfferRepository,
        transport: any AIInferenceTransport,
        decisionTransport: (any AIDecisionTransport)?,
        queue: InferenceQueue,
        decisionQueue: InferenceQueue,
        priority: InferencePriority
    ) async throws -> OfferRecord? {
        let created = offerRepo.discoveryDraft(
            card, source: source, entries: cardEntries, attachments: posterAttachments
        )
        // Keep CandidateTarget.text scoped to this card's own fields so multi-bank roundup articles
        // never pollute Stage-1 entity pruning or force NLTokenizer over 16KB rawText per card.
        let targetURLs = created.entries.filter { $0.kind == .url }.map(\.value)
        let target = CandidateTarget(
            issuer: created.issuer,
            title: created.title,
            text: "\(created.benefit) \(created.path ?? "")",
            category: created.category,
            deadline: created.deadline,
            urls: targetURLs,
            receivedAt: source.receivedAt,
            sourceId: source.id,
            excludeOfferIds: [created.id]
        )
        let candidates = HardCandidateFilter.selectCandidates(
            for: target,
            fromPrepared: preparedCandidates,
            mode: .offerDedup
        )
        if let fastMatch = HardCandidateFilter.deterministicOfferMatch(
            for: target,
            benefit: created.benefit,
            from: candidates
        ) {
            return fastMatch
        }
        guard !candidates.isEmpty else { return nil }
        let matchCandidates = candidates.map { cand in
            MatchCandidate(
                id: cand.id,
                summary: HardCandidateFilter.formatMatchSummary(
                    for: cand,
                    sharedSpecificURL: HardCandidateFilter.sharesSpecificCampaignURL(urls: targetURLs, with: cand)
                )
            )
        }
        let matchQueue = decisionTransport != nil ? decisionQueue : queue
        let matchedID = try await matchQueue.enqueue(priority: priority) { [transport, decisionTransport] in
            try await MatchCodec.match(
                targetKind: "discover_offer",
                sourceKind: source.kind,
                receivedAt: source.receivedAt,
                targetText: HardCandidateFilter.formatMatchSummary(for: created),
                candidates: matchCandidates,
                transport: transport,
                decisionTransport: decisionTransport
            )
        }
        return candidates.first { $0.id == matchedID }
    }

    private static func buildDiscoveryPlan(
        card: DiscoverCard,
        cardEntries: [OfferEntry],
        source: SourceRecord,
        posterAttachments: [AttachmentRef],
        preparedCandidates: [HardCandidateFilter.PreparedCandidate],
        offerRepo: OfferRepository,
        transport: any AIInferenceTransport,
        decisionTransport: (any AIDecisionTransport)?,
        queue: InferenceQueue,
        decisionQueue: InferenceQueue,
        priority: InferencePriority,
        now: Date
    ) async throws -> OfferRepository.DiscoveryPlan {
        let created = offerRepo.discoveryDraft(
            card, source: source, entries: cardEntries, attachments: posterAttachments
        )
        let match = try await matchCardAgainstCandidates(
            card: card,
            cardEntries: cardEntries,
            source: source,
            posterAttachments: posterAttachments,
            preparedCandidates: preparedCandidates,
            offerRepo: offerRepo,
            transport: transport,
            decisionTransport: decisionTransport,
            queue: queue,
            decisionQueue: decisionQueue,
            priority: priority
        )
        var fit: FitPredicate?
        let skipRedundantGroupFit = (match != nil && match?.fitJSON != nil && source.kind == .wxGroup)
        if !skipRedundantGroupFit && !OfferVisibility.hasEnded(match ?? created, now: now) {
            let contextSlice = localizedFitContext(
                for: created,
                in: source.rawText,
                maxChars: 2_500
            )
            let terms = "\(created.issuer) \(created.title) \(created.benefit) \(created.path ?? "") \(contextSlice)"
            fit = try? await queue.enqueue(priority: priority) { [transport] in
                try await FactAndExtractCodec.extractFit(termsText: terms, transport: transport)
            }
        }
        return .init(card: card, target: match, fit: fit, scopedEntries: cardEntries)
    }

    /// Extracts a card-localized window from long multi-offer roundup articles (matching card title or issuer)
    /// instead of repeating the first 2,500 chars for every card in the roundup.
    private static func localizedFitContext(for offer: OfferRecord, in rawText: String, maxChars: Int) -> String {
        guard rawText.count > maxChars else { return rawText }
        let needles = [offer.title, offer.issuer]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
        for needle in needles {
            if let range = rawText.range(of: needle) {
                let half = maxChars / 2
                let start = rawText.index(range.lowerBound, offsetBy: -half, limitedBy: rawText.startIndex) ?? rawText.startIndex
                let end = rawText.index(start, offsetBy: maxChars, limitedBy: rawText.endIndex) ?? rawText.endIndex
                let prefix = start > rawText.startIndex ? "…" : ""
                let suffix = end < rawText.endIndex ? "…" : ""
                return prefix + String(rawText[start..<end]) + suffix
            }
        }
        return String(rawText.prefix(maxChars)) + "…"
    }

    private func loadPosterAttachmentsAsync(
        for source: SourceRecord
    ) async -> (
        attachments: [AttachmentRef],
        loadedPosters: [PosterImageMaterial],
        preDetectedCodes: [[VisionCodeRegion]],
        missingNames: [String]
    ) {
        guard !source.assetHashes.isEmpty else { return ([], [], [], []) }
        let store = self.attachmentStore
        let isWxDBMedia = (source.kind == .wxGroup || source.kind == .wxOfficial)
            && source.streamKey.hasPrefix("wxdb:")
        let allowUnanchoredPreScanned = source.assetHashes.count == 1
        var attachments: [AttachmentRef] = []
        var loadedPosters: [PosterImageMaterial] = []
        var preDetectedCodes: [[VisionCodeRegion]] = []
        var missingNames: [String] = []

        enum RawLoadOutcome: Sendable {
            case accepted(Data)
            case skipped
            case missing
        }

        for rawFilename in source.assetHashes {
            let trimmed = rawFilename.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(separator: ".", maxSplits: 1)
            guard parts.count == 2 else {
                missingNames.append(trimmed)
                continue
            }
            let ref = AttachmentRef(
                sha256: String(parts[0]),
                ext: String(parts[1]),
                role: .poster,
                sourceId: source.id
            )
            let loadOutcome: RawLoadOutcome = await VisionPosterAnalyzer.runOffCooperativePool {
                guard let imgData = try? store.readData(for: ref), !imgData.isEmpty else {
                    return .missing
                }
                if isWxDBMedia && (!VisionPosterAnalyzer.isDecodableImage(imgData) || VisionPosterAnalyzer.isUnreadableThumbnail(imgData)) {
                    return .skipped
                }
                if source.kind != .manual && source.kind != .poster && VisionPosterAnalyzer.isCheckoutScreenshot(imgData, assetHash: ref.sha256) {
                    return .skipped
                }
                return .accepted(imgData)
            }
            switch loadOutcome {
            case .missing:
                attachments.append(ref)
                missingNames.append(ref.filename)
            case .skipped:
                continue
            case .accepted(let rawData):
                // Run Vision QR detection on raw uncrushed attachment bytes BEFORE `vlmEncodedImage`
                // downscales tall posters (e.g. 1080x8000 -> 276x2048), preserving `maxVisionQRShortEdge = 1600` legibility.
                let hasPreScanned = source.visionCodes.contains {
                    $0.belongsToAsset(
                        hash: ref.sha256,
                        filename: ref.filename,
                        allowUnanchoredFallback: allowUnanchoredPreScanned
                    )
                }
                let detected: [VisionCodeRegion]
                if hasPreScanned {
                    detected = []
                } else {
                    detected = (try? await VisionPosterAnalyzer.detectSquareQRCodesAsync(
                        in: rawData,
                        assetHash: ref.sha256
                    )) ?? []
                }
                let material = await VisionPosterAnalyzer.runOffCooperativePool {
                    PosterImageMaterial(
                        assetHash: ref.sha256,
                        filename: ref.filename,
                        imageData: rawData
                    )
                }
                attachments.append(ref)
                loadedPosters.append(material)
                preDetectedCodes.append(detected)
            }
        }
        return (attachments, loadedPosters, preDetectedCodes, missingNames)
    }

    /// Resolves Vision-detected QR/MP regions per poster upfront (reusing raw-bytes detections from
    /// `loadPosterAttachmentsAsync`, with off-pool raw-attachment fallback if needed) so each QR poster executes
    /// Discover + QR attribution in a single VLM pass with strict per-image code isolation.
    private func resolveVisionCodesByPoster(
        for source: SourceRecord,
        attachments: [AttachmentRef],
        loadedPosters: [PosterImageMaterial],
        preDetectedCodes: [[VisionCodeRegion]] = []
    ) async -> [[VisionCodeRegion]] {
        guard !loadedPosters.isEmpty else { return [] }
        let allowUnanchoredFallback = attachments.count == 1 && loadedPosters.count == 1
        var allVisionCodes = source.visionCodes
        var result: [[VisionCodeRegion]] = []
        result.reserveCapacity(loadedPosters.count)

        for (index, poster) in loadedPosters.enumerated() {
            var codesForPoster = allVisionCodes.filter {
                $0.belongsToAsset(
                    hash: poster.assetHash,
                    filename: poster.filename,
                    allowUnanchoredFallback: allowUnanchoredFallback
                )
            }
            if codesForPoster.isEmpty {
                let detected: [VisionCodeRegion]
                if index < preDetectedCodes.count, !preDetectedCodes[index].isEmpty {
                    detected = preDetectedCodes[index]
                } else {
                    let rawForFallback: Data = {
                        if let ref = attachments.first(where: { $0.sha256 == poster.assetHash && $0.filename == poster.filename }),
                           let raw = try? attachmentStore.readData(for: ref),
                           !raw.isEmpty {
                            return raw
                        }
                        return poster.imageData
                    }()
                    detected = (try? await VisionPosterAnalyzer.detectSquareQRCodesAsync(
                        in: rawForFallback,
                        assetHash: poster.assetHash
                    )) ?? []
                }
                if !detected.isEmpty {
                    let beforeCount = allVisionCodes.count
                    allVisionCodes = VisionCodeRegion.merging(allVisionCodes, with: detected)
                    codesForPoster = Array(allVisionCodes.dropFirst(beforeCount))
                }
            }
            result.append(codesForPoster)
        }
        return result
    }

    /// Resolves a poster QR's `ownerOffer` label to a single `DiscoverCard` index.
    /// Returns `nil` when zero or multiple cards match so ambiguous or unrelated codes are never fabricated onto another offer.
    static func resolvePosterOwnerIndex(ownerOffer: String, cards: [DiscoverCard]) -> Int? {
        let ownerKey = normalizeOwnerMatchText(ownerOffer)
        guard !ownerKey.isEmpty, !cards.isEmpty else { return nil }

        struct CardKeys {
            let index: Int
            let titleKey: String
            let issuerKey: String
            let canonicalIssuerKey: String
            let canonicalBankKey: String
            let fullKey: String
            let canonicalFullKey: String
        }

        let cardKeys: [CardKeys] = cards.enumerated().map { idx, card in
            let titleKey = normalizeOwnerMatchText(card.title)
            let issuerKey = normalizeOwnerMatchText(card.issuer)
            let canonicalName = IssuerRegistry.canonicalName(for: card.issuer)
            let canonicalIssuerKey = normalizeOwnerMatchText(canonicalName)
            let canonicalBankKey = IssuerRegistry.canonicalKey(for: card.issuer)
            return CardKeys(
                index: idx,
                titleKey: titleKey,
                issuerKey: issuerKey,
                canonicalIssuerKey: canonicalIssuerKey,
                canonicalBankKey: canonicalBankKey,
                fullKey: issuerKey + titleKey,
                canonicalFullKey: canonicalIssuerKey + titleKey
            )
        }

        // Tier 1: Exact normalized title or issuer+title match.
        let exactMatches = cardKeys.filter { key in
            !key.titleKey.isEmpty
                && (ownerKey == key.titleKey || ownerKey == key.fullKey || ownerKey == key.canonicalFullKey)
        }
        if !exactMatches.isEmpty {
            return exactMatches.count == 1 ? exactMatches[0].index : nil
        }

        // Tier 2: Clear title containment (never allowing a bare bank name or conflicting bank to match).
        let bankKeysInOwner = Set(
            IssuerRegistry.allIssuers
                .filter { $0.domain == .bank }
                .filter { issuer in
                    let terms = [issuer.canonicalName] + issuer.aliases
                    return terms.contains { alias in
                        let normalizedAlias = normalizeOwnerMatchText(alias)
                        return normalizedAlias.count >= 2 && ownerKey.contains(normalizedAlias)
                    }
                }
                .map(\.key)
        )

        let containmentMatches = cardKeys.filter { key in
            guard !key.titleKey.isEmpty else { return false }
            if !bankKeysInOwner.isEmpty && !bankKeysInOwner.contains(key.canonicalBankKey) {
                return false
            }
            var strippedOwner = ownerKey
            for prefix in [key.canonicalIssuerKey, key.issuerKey] where !prefix.isEmpty && strippedOwner.hasPrefix(prefix) {
                strippedOwner = String(strippedOwner.dropFirst(prefix.count))
                break
            }
            guard !strippedOwner.isEmpty, min(strippedOwner.count, key.titleKey.count) >= 2 else {
                return false
            }
            return strippedOwner.contains(key.titleKey) || key.titleKey.contains(strippedOwner)
        }
        return containmentMatches.count == 1 ? containmentMatches[0].index : nil
    }

    private static func normalizeOwnerMatchText(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private func planFact(
        _ fact: FactReadItem,
        source: SourceRecord,
        preparedOffers: [HardCandidateFilter.PreparedCandidate],
        priority: InferencePriority
    ) async throws -> SourceRepository.FactPlan {
        guard !fact.category.isPoolReceipt else { return .init(fact: fact) }
        let candTarget = CandidateTarget(
            issuer: fact.issuer,
            title: fact.campaignName ?? "",
            text: fact.summary,
            receivedAt: source.receivedAt,
            sourceId: source.id
        )
        let pool = HardCandidateFilter.selectCandidates(for: candTarget, fromPrepared: preparedOffers, mode: .factAttribution)
        if !pool.isEmpty {
            let matchCands = pool.map {
                MatchCandidate(id: $0.id, summary: HardCandidateFilter.formatMatchSummary(for: $0))
            }
            let decisionTransport = activeDecisionTransport
            let matchQueue = decisionTransport != nil ? decisionQueue : queue
            let chosen = try await matchQueue.enqueue(priority: priority) { [transport, decisionTransport] in
                try await MatchCodec.match(
                    targetKind: fact.category.rawValue,
                    sourceKind: source.kind,
                    receivedAt: source.receivedAt,
                    targetText: "\(fact.issuer) \(fact.campaignName ?? "") \(fact.summary)",
                    candidates: matchCands,
                    transport: transport,
                    decisionTransport: decisionTransport
                )
            }
            if let chosen, let match = pool.first(where: { $0.id == chosen }) {
                return .init(fact: fact, target: match)
            }
        }
        return .init(fact: fact, unresolved: pool)
    }

}
