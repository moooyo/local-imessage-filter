import DealRadarAI
import DealRadarCore
import Foundation

public enum PipelineDiscoveryError: Error, Equatable, Sendable {
    case missingPosterMaterial(String)
    case incompletePosterDiscovery(offers: [String])
}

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
    private let attachmentStore: AttachmentStore
    private let linkAdapter: LinkMetadataAdapter
    private let transport: any AIInferenceTransport
    private let explicitDecisionTransport: (any AIDecisionTransport)?
    private let decisionTransportProvider: (@Sendable () -> (any AIDecisionTransport)?)?
    private let queue: InferenceQueue
    private let decisionQueue: InferenceQueue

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

    // MARK: - Full Same-Source Pipeline (JointGate -> Discover -> Match/Enrich -> FactRead)

    @discardableResult
    public func processSource(
        _ source: SourceRecord,
        priority: InferencePriority = .live,
        now: Date = Date()
    ) async throws -> SourceProcessingOutcome {
        var discoveredIDs: [String] = []
        var mergedIDs: [String] = []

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
            return SourceProcessingOutcome(sourceId: source.id)
        }

        let hasTextMaterial = !source.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || source.evidenceBlocks.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        let decisionTransport = activeDecisionTransport

        // Pre-gate: run single-forward `JointGate` when local Decision API is active on text sources.
        var jointGate: JointGateDecision?
        if let decisionTransport,
           hasTextMaterial,
           (source.discoverStatus == .pending || source.factStatus == .pending) {
            do {
                jointGate = try await decisionQueue.enqueue(priority: priority) {
                    try await JointGateCodec.evaluate(source: source, decisionTransport: decisionTransport)
                }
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
        if source.discoverStatus == .pending {
            do {
                var (posterAttachments, loadedPosters, missingAttachmentNames) = await loadPosterAttachmentsAsync(for: source)
                if !hasTextMaterial {
                    if loadedPosters.isEmpty && source.attachmentRetryAttempts > 0 {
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
                    if loadedPosters.count > 1 {
                        // Enqueue each poster separately so `.interactive` requests can preempt between posters
                        // and `InferenceQueue` concurrency can overlap multi-poster runs without changing prompt text.
                        let baseText = OMLXClient.formatSourceInput(source)
                        let total = loadedPosters.count
                        var mergedCards: [DiscoverCard] = []
                        var seenCards: Set<DiscoverCard> = []
                        for (index, poster) in loadedPosters.enumerated() {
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
                        }
                        cards = mergedCards
                    } else {
                        let singlePosters = loadedPosters
                        cards = try await queue.enqueue(priority: priority) { [transport] in
                            try await DiscoverCodec.discover(
                                source: source,
                                posterImages: singlePosters,
                                transport: transport
                            )
                        }
                    }

                    // Extract URL entries from source text and scope Vision-verified poster QR codes per offer.
                    let textURLs = IssuerRegistry.extractOrderedURLs(from: source.rawText)
                    var textEntries: [OfferEntry] = []
                    for url in textURLs {
                        let preview = await linkAdapter.fetchPreviewIfSafe(
                                url: url,
                                surroundingText: source.rawText,
                                sourceKind: source.kind,
                                sender: source.senderId ?? source.streamKey,
                                transport: transport,
                                decisionTransport: decisionTransport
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
                    let sharedTextEntries = EntryNormalizer.mergeAndSort(textEntries)

                    let posterCollection = await collectPosterMaterials(
                        for: source,
                        attachments: posterAttachments,
                        loadedPosters: loadedPosters,
                        priority: priority
                    )
                    // Release encoded poster buffers immediately once VLM stages complete, before Match/ExtractFit/DB commit.
                    loadedPosters.removeAll(keepingCapacity: false)
                    if cards.isEmpty && !posterCollection.posterOffers.isEmpty {
                        throw PipelineDiscoveryError.incompletePosterDiscovery(offers: posterCollection.posterOffers)
                    }

                    var posterEntriesByCard: [[OfferEntry]] = Array(repeating: [], count: cards.count)
                    if !cards.isEmpty {
                        for item in posterCollection.attributedEntries {
                            if let ownerIndex = Self.resolvePosterOwnerIndex(ownerOffer: item.ownerOffer, cards: cards) {
                                posterEntriesByCard[ownerIndex].append(item.entry)
                            }
                        }
                    }

                    let existingOffers = cards.isEmpty ? [] : try offerRepo.fetchActiveOffers()
                    var plans: [OfferRepository.DiscoveryPlan] = []
                    for (idx, card) in cards.enumerated() {
                        let cardEntries = EntryNormalizer.mergeAndSort(posterEntriesByCard[idx] + sharedTextEntries)
                        let created = offerRepo.discoveryDraft(
                            card, source: source, entries: cardEntries, attachments: posterAttachments
                        )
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
                        var match: OfferRecord?
                        if let fastMatch = HardCandidateFilter.deterministicOfferMatch(
                            for: target,
                            benefit: created.benefit,
                            from: candidates
                        ) {
                            match = fastMatch
                        } else if !candidates.isEmpty {
                            let matchCandidates = candidates.map {
                                MatchCandidate(id: $0.id, summary: HardCandidateFilter.formatMatchSummary(for: $0))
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
                            match = candidates.first { $0.id == matchedID }
                        }
                        var fit: FitPredicate?
                        let skipRedundantGroupFit = (match != nil && match?.fitJSON != nil && source.kind == .wxGroup)
                        if !skipRedundantGroupFit && !OfferVisibility.hasEnded(match ?? created, now: now) {
                            let boundedRawText = source.rawText.count > 2_500
                                ? String(source.rawText.prefix(2_500)) + "…"
                                : source.rawText
                            let terms = "\(created.issuer) \(created.title) \(created.benefit) \(created.path ?? "") \(boundedRawText)"
                            fit = try? await queue.enqueue(priority: priority) { [transport] in
                                try await FactAndExtractCodec.extractFit(termsText: terms, transport: transport)
                            }
                        }
                        plans.append(.init(card: card, target: match, fit: fit, scopedEntries: cardEntries))
                    }
                    try Task.checkCancellation()
                    var currentPlans = plans
                    var commitSucceeded = false
                    for attempt in 0..<4 {
                        do {
                            (discoveredIDs, mergedIDs) = try offerRepo.commitDiscovery(
                                currentPlans, source: source, entries: sharedTextEntries, attachments: posterAttachments
                            )
                            commitSucceeded = true
                            break
                        } catch WriteConflict.stale("match") where attempt < 3 {
                            // Another concurrent worker updated a matched offer between read and commit.
                            // Refresh each matched target snapshot and retry commit without re-running inference.
                            currentPlans = try currentPlans.map { plan in
                                let freshTarget: OfferRecord? = try plan.target.flatMap { try offerRepo.fetchOffer(id: $0.id) }
                                return .init(
                                    card: plan.card,
                                    target: freshTarget,
                                    fit: plan.fit,
                                    scopedEntries: plan.scopedEntries
                                )
                            }
                            try Task.checkCancellation()
                        }
                    }
                    if !commitSucceeded {
                        throw WriteConflict.stale("match")
                    }
                }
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
                    let activeOffers = facts.contains { !$0.category.isPoolReceipt } ? try offerRepo.fetchActiveOffers() : []
                    for fact in facts {
                        plans.append(try await planFact(fact, source: source, activeOffers: activeOffers, priority: priority))
                    }
                }
                try Task.checkCancellation()
                (factsApplied, pendingQueued) = try sourceRepo.commitFacts(plans, source: source)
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

    private struct AttributedPosterEntry {
        let ownerOffer: String
        let entry: OfferEntry
    }

    private struct PosterMaterialCollection {
        let attributedEntries: [AttributedPosterEntry]
        let posterOffers: [String]
    }

    private func loadPosterAttachmentsAsync(
        for source: SourceRecord
    ) async -> (attachments: [AttachmentRef], loadedPosters: [PosterImageMaterial], missingNames: [String]) {
        guard !source.assetHashes.isEmpty else { return ([], [], []) }
        let store = self.attachmentStore
        return await VisionPosterAnalyzer.runOffCooperativePool {
            var attachments: [AttachmentRef] = []
            var loadedPosters: [PosterImageMaterial] = []
            var missingNames: [String] = []
            let isWxDBMedia = (source.kind == .wxGroup || source.kind == .wxOfficial)
                && source.streamKey.hasPrefix("wxdb:")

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
                if let imgData = try? store.readData(for: ref), !imgData.isEmpty {
                    if isWxDBMedia && VisionPosterAnalyzer.isUnreadableThumbnail(imgData) {
                        continue
                    }
                    attachments.append(ref)
                    loadedPosters.append(
                        PosterImageMaterial(
                            assetHash: ref.sha256,
                            filename: ref.filename,
                            imageData: imgData
                        )
                    )
                } else {
                    attachments.append(ref)
                    missingNames.append(ref.filename)
                }
            }
            return (attachments, loadedPosters, missingNames)
        }
    }

    /// Attributes Vision-detected QR codes per poster image so multi-image sources pair each image strictly
    /// with its own codes and never fabricate attribution when attribution fails or lacks evidence.
    private func collectPosterMaterials(
        for source: SourceRecord,
        attachments: [AttachmentRef],
        loadedPosters: [PosterImageMaterial],
        priority: InferencePriority
    ) async -> PosterMaterialCollection {
        guard !loadedPosters.isEmpty else {
            return PosterMaterialCollection(attributedEntries: [], posterOffers: [])
        }

        let allowUnanchoredFallback = attachments.count == 1 && loadedPosters.count == 1
        var allVisionCodes = source.visionCodes
        var attributed: [AttributedPosterEntry] = []
        var posterOffers: [String] = []
        var seenPosterOffers: Set<String> = []
        for poster in loadedPosters {
            var codesForPoster = allVisionCodes.filter {
                $0.belongsToAsset(
                    hash: poster.assetHash,
                    filename: poster.filename,
                    allowUnanchoredFallback: allowUnanchoredFallback
                )
            }

            // Fallback Vision scan for images materialized via direct retry or manual import without pre-scanned codes.
            // Run Vision off Swift's cooperative thread pool via VisionPosterAnalyzer.detectSquareQRCodesAsync.
            if codesForPoster.isEmpty,
               let detected = try? await VisionPosterAnalyzer.detectSquareQRCodesAsync(in: poster.imageData, assetHash: poster.assetHash),
               !detected.isEmpty {
                let beforeCount = allVisionCodes.count
                allVisionCodes = VisionCodeRegion.merging(allVisionCodes, with: detected)
                codesForPoster = Array(allVisionCodes.dropFirst(beforeCount))
            }

            guard !codesForPoster.isEmpty else { continue }
            let scopedCodes = codesForPoster

            let attr: PosterVisualAttributionResult
            do {
                attr = try await queue.enqueue(priority: priority) { [transport] in
                    try await VisionPosterAnalyzer.attributePosterCodes(
                        poster: poster,
                        visionCodes: scopedCodes,
                        transport: transport
                    )
                }
            } catch {
                // Visual attribution failure must leave the QR unattributed rather than fabricating ownership.
                continue
            }

            for offerName in attr.offers {
                let trimmed = offerName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, seenPosterOffers.insert(trimmed).inserted {
                    posterOffers.append(trimmed)
                }
            }

            var scopedSource = source
            scopedSource.visionCodes = scopedCodes
            for qr in attr.qrEntries {
                if case .accepted(let entry) = EvidenceGuard.validatePosterCode(qr, source: scopedSource) {
                    attributed.append(AttributedPosterEntry(ownerOffer: qr.ownerOffer, entry: entry))
                }
            }
        }
        return PosterMaterialCollection(attributedEntries: attributed, posterOffers: posterOffers)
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
        _ fact: FactReadItem, source: SourceRecord, activeOffers: [OfferRecord], priority: InferencePriority
    ) async throws -> SourceRepository.FactPlan {
        guard !fact.category.isPoolReceipt else { return .init(fact: fact) }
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
