import Foundation
import GRDB

// MARK: - Unified Ingestion Data Contracts

public struct RawIngestEnvelope: Sendable {
    public var sender: String
    public var text: String
    public var imageURLs: [URL]
    public var receivedAt: Date
    public var sourceKind: SourceKind
    public var channelProfile: ChannelProfile
    public var sourceMessageID: String?
    public var userHint: String?
    public var sourceNote: String?
    public var precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])?
    public var companionSources: [AssociatedSource]
    public var contentHashOverride: String?
    public var allSourceMessageIDsForLog: [String]
    public var document: NormalizedMessageDocument?

    public init(
        sender: String,
        text: String,
        imageURLs: [URL] = [],
        receivedAt: Date = Date(),
        sourceKind: SourceKind,
        channelProfile: ChannelProfile? = nil,
        sourceMessageID: String? = nil,
        userHint: String? = nil,
        sourceNote: String? = nil,
        precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])? = nil,
        companionSources: [AssociatedSource] = [],
        contentHashOverride: String? = nil,
        allSourceMessageIDsForLog: [String] = [],
        document: NormalizedMessageDocument? = nil
    ) {
        self.sender = sender
        self.text = text
        self.imageURLs = imageURLs
        self.receivedAt = receivedAt
        self.sourceKind = sourceKind
        self.channelProfile = channelProfile
            ?? document?.channelProfile
            ?? ChannelProfile.infer(sourceKind: sourceKind, sourceMessageID: sourceMessageID, text: text)
        self.sourceMessageID = sourceMessageID
        self.userHint = userHint
        self.sourceNote = sourceNote
        self.precomputedOCR = precomputedOCR
        self.companionSources = companionSources
        self.contentHashOverride = contentHashOverride
        self.allSourceMessageIDsForLog = allSourceMessageIDsForLog
        self.document = document
    }

    /// Resolves the canonical sender label, falling back to `sourceNote` or a default manual label when blank.
    public var resolvedSender: String {
        let trimmedSender = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSender.isEmpty { return trimmedSender }
        let trimmedNote = sourceNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedNote.isEmpty { return trimmedNote }
        return sourceKind == .manualPaste || sourceKind == .manualImage ? "手动录入" : ""
    }
}

public struct IngestOptions: Sendable {
    public var enableURLMetadataEnrichment: Bool
    public var enableMultiOfferSplit: Bool
    public var enableFeedbackMemory: Bool
    public var duplicatePolicy: DealIngestionPipeline.DuplicatePolicy
    public var persistAttachments: Bool
    public var recordScanLog: Bool
    public var skipStage1Triage: Bool
    public var overrideMode: AIEngineMode?
    public var mutationOrigin: ChangeOrigin
    public var notifyUser: Bool
    public var fallbackProviderName: String
    public var deduplicateFailedLog: Bool

    public init(
        enableURLMetadataEnrichment: Bool = false,
        enableMultiOfferSplit: Bool = false,
        enableFeedbackMemory: Bool = true,
        duplicatePolicy: DealIngestionPipeline.DuplicatePolicy = .mergeIntoExisting,
        persistAttachments: Bool = true,
        recordScanLog: Bool = true,
        skipStage1Triage: Bool = true,
        overrideMode: AIEngineMode? = nil,
        mutationOrigin: ChangeOrigin = .localIngestion,
        notifyUser: Bool = false,
        fallbackProviderName: String = "",
        deduplicateFailedLog: Bool = false
    ) {
        self.enableURLMetadataEnrichment = enableURLMetadataEnrichment
        self.enableMultiOfferSplit = enableMultiOfferSplit
        self.enableFeedbackMemory = enableFeedbackMemory
        self.duplicatePolicy = duplicatePolicy
        self.persistAttachments = persistAttachments
        self.recordScanLog = recordScanLog
        self.skipStage1Triage = skipStage1Triage
        self.overrideMode = overrideMode
        self.mutationOrigin = mutationOrigin
        self.notifyUser = notifyUser
        self.fallbackProviderName = fallbackProviderName
        self.deduplicateFailedLog = deduplicateFailedLog
    }

    // MARK: - Channel Presets

    public static let liveMessages = IngestOptions(
        enableURLMetadataEnrichment: false,
        enableMultiOfferSplit: false,
        enableFeedbackMemory: true,
        duplicatePolicy: .mergeIntoExisting,
        persistAttachments: true,
        recordScanLog: true,
        skipStage1Triage: true,
        mutationOrigin: .localIngestion
    )

    public static let manualQuickImport = IngestOptions(
        enableURLMetadataEnrichment: true,
        enableMultiOfferSplit: true,
        enableFeedbackMemory: true,
        duplicatePolicy: .reportDuplicate,
        persistAttachments: true,
        recordScanLog: true,
        skipStage1Triage: true,
        mutationOrigin: .localIngestion
    )

    public static let remoteInbox = IngestOptions(
        enableURLMetadataEnrichment: true,
        enableMultiOfferSplit: true,
        enableFeedbackMemory: true,
        duplicatePolicy: .mergeIntoExisting,
        persistAttachments: true,
        recordScanLog: true,
        skipStage1Triage: true,
        mutationOrigin: .localIngestion
    )

    public static let wechatBundle = IngestOptions(
        enableURLMetadataEnrichment: false,
        enableMultiOfferSplit: true,
        enableFeedbackMemory: true,
        duplicatePolicy: .mergeIntoExisting,
        persistAttachments: true,
        recordScanLog: true,
        skipStage1Triage: true,
        mutationOrigin: .localIngestion
    )

    public static let iosShare = IngestOptions(
        enableURLMetadataEnrichment: true,
        enableMultiOfferSplit: true,
        enableFeedbackMemory: true,
        duplicatePolicy: .mergeIntoExisting,
        persistAttachments: true,
        recordScanLog: true,
        skipStage1Triage: true,
        mutationOrigin: .localIngestion
    )

    public static let snippetRescan = IngestOptions(
        enableURLMetadataEnrichment: false,
        enableMultiOfferSplit: false,
        enableFeedbackMemory: true,
        duplicatePolicy: .mergeIntoExisting,
        persistAttachments: false,
        recordScanLog: true,
        skipStage1Triage: true,
        mutationOrigin: .localIngestion
    )
}

public struct IngestDuplicatePair: Sendable {
    public let existing: DealItem
    public let candidate: DealItem

    public init(existing: DealItem, candidate: DealItem) {
        self.existing = existing
        self.candidate = candidate
    }
}

public struct IngestOutcome: Sendable {
    public var insertedDeals: [DealItem]
    public var mergedDeals: [DealItem]
    public var duplicateMatches: [DealItem]
    public var duplicatePairs: [IngestDuplicatePair]
    public var autoCompletedCampaigns: [DealItem]
    public var rejectedReason: String?
    public var rejectedCandidate: DealItem?
    public var isOpaqueAppRedirect: Bool
    public var scanLogEntry: ScanLogEntry?
    public var scanLogEntries: [ScanLogEntry]
    public var persistedImagePaths: [String]
    public var didEnrichBareURL: Bool
    public var analysisResults: [DealAnalysisResult]
    public var logReason: String
    public var primaryLinkedDealID: UUID?

    public init(
        insertedDeals: [DealItem] = [],
        mergedDeals: [DealItem] = [],
        duplicateMatches: [DealItem] = [],
        duplicatePairs: [IngestDuplicatePair] = [],
        autoCompletedCampaigns: [DealItem] = [],
        rejectedReason: String? = nil,
        rejectedCandidate: DealItem? = nil,
        isOpaqueAppRedirect: Bool = false,
        scanLogEntry: ScanLogEntry? = nil,
        scanLogEntries: [ScanLogEntry] = [],
        persistedImagePaths: [String] = [],
        didEnrichBareURL: Bool = false,
        analysisResults: [DealAnalysisResult] = [],
        logReason: String = "",
        primaryLinkedDealID: UUID? = nil
    ) {
        self.insertedDeals = insertedDeals
        self.mergedDeals = mergedDeals
        self.duplicateMatches = duplicateMatches
        self.duplicatePairs = duplicatePairs
        self.autoCompletedCampaigns = autoCompletedCampaigns
        self.rejectedReason = rejectedReason
        self.rejectedCandidate = rejectedCandidate
        self.isOpaqueAppRedirect = isOpaqueAppRedirect
        self.scanLogEntry = scanLogEntry
        self.scanLogEntries = scanLogEntries
        self.persistedImagePaths = persistedImagePaths
        self.didEnrichBareURL = didEnrichBareURL
        self.analysisResults = analysisResults
        self.logReason = logReason
        self.primaryLinkedDealID = primaryLinkedDealID
    }
}

// MARK: - Unified Cross-Channel Ingestion Engine

/// Single cross-platform ingestion chokepoint unifying attachment persistence, optional bare-URL
/// metadata enrichment, user-feedback memory injection, unified Active-Deal state machine execution,
/// deterministic deduplication, persistence, and SQLite scan-log recording across all channels.
public final class IngestionEngine: Sendable {
    public let repository: DealRepository
    public let aiPipeline: any OfferAIPipeline
    public let attachmentStore: AttachmentStore
    public let urlMetadataFetcher: (any URLMetadataFetcher)?

    public init(
        repository: DealRepository,
        aiPipeline: any OfferAIPipeline,
        attachmentStore: AttachmentStore? = nil,
        urlMetadataFetcher: (any URLMetadataFetcher)? = nil
    ) {
        self.repository = repository
        self.aiPipeline = aiPipeline
        self.attachmentStore = attachmentStore ?? repository.attachments
        self.urlMetadataFetcher = urlMetadataFetcher
    }

    // MARK: - Direct SQLite Skip Check (Never Touches UI-Capped Scan Logs)

    /// Authoritative SQLite-backed skip check spanning all deals (including tombstones & merged
    /// `associated_sources`) and all non-failed `scan_logs` rows (never limited to the 500-row UI slice).
    public func shouldSkipMessageInSQLite(
        sourceMessageID: String,
        text: String,
        imagePaths: [String],
        rescanMode: RescanMode = .unscannedAndFailed
    ) async -> Bool {
        switch rescanMode {
        case .full:
            return false
        case .includeNotDeals:
            let hash = DeduplicationService.contentHash(text: text, imagePaths: imagePaths)
            return await repository.hasDealMatching(sourceMessageID: sourceMessageID, contentHash: hash)
        case .unscannedAndFailed:
            let hash = DeduplicationService.contentHash(text: text, imagePaths: imagePaths)
            if await repository.hasDealMatching(sourceMessageID: sourceMessageID, contentHash: hash) {
                return true
            }
            return await hasProcessedNonFailedScanLog(sourceMessageID: sourceMessageID, contentHash: hash)
        }
    }

    /// Direct indexed SQLite existence query against `scan_logs` for non-failed rows.
    public func hasProcessedNonFailedScanLog(sourceMessageID: String?, contentHash: String) async -> Bool {
        (try? await repository.dbPool.read { db in
            if let sourceMessageID, !sourceMessageID.isEmpty {
                let exists = try Bool.fetchOne(
                    db,
                    sql: """
                    SELECT EXISTS(
                        SELECT 1 FROM scan_logs
                        WHERE outcome != 'failed' AND source_message_id = ?
                    )
                    """,
                    arguments: [sourceMessageID]
                ) ?? false
                if exists { return true }
            }
            if !contentHash.isEmpty {
                let exists = try Bool.fetchOne(
                    db,
                    sql: """
                    SELECT EXISTS(
                        SELECT 1 FROM scan_logs
                        WHERE outcome != 'failed' AND content_hash = ?
                    )
                    """,
                    arguments: [contentHash]
                ) ?? false
                if exists { return true }
            }
            return false
        }) ?? false
    }

    // MARK: - Attachment Persistence

    /// Ingests image URLs into the content-addressed `AttachmentStore`, preserving already-canonical
    /// `<64-hex>.<ext>` files inside `attachmentStore.directoryURL` without re-encoding.
    public func persistAttachments(from urls: [URL]) async -> [String] {
        guard !urls.isEmpty else { return [] }
        let fm = FileManager.default
        let storeDir = attachmentStore.directoryURL.standardizedFileURL
        var persisted: [String] = []
        var seen = Set<String>()

        for url in urls {
            let standardized = url.standardizedFileURL
            let stem = standardized.deletingPathExtension().lastPathComponent.lowercased()
            if standardized.deletingLastPathComponent() == storeDir,
               DealRelationalMapper.isSHA256Hex(stem),
               fm.fileExists(atPath: standardized.path) {
                try? await attachmentStore.touch(sha256: stem)
                if seen.insert(standardized.path).inserted {
                    persisted.append(standardized.path)
                }
                continue
            }

            if let data = try? Data(contentsOf: url),
               let stored = try? await attachmentStore.ingestImageData(data) {
                if seen.insert(stored.fileURL.path).inserted {
                    persisted.append(stored.fileURL.path)
                }
            } else if fm.fileExists(atPath: url.path) {
                if seen.insert(url.path).inserted {
                    persisted.append(url.path)
                }
            }
        }
        return persisted
    }

    // MARK: - Full End-to-End Ingestion

    public func ingest(
        _ envelope: RawIngestEnvelope,
        settings: AppSettings,
        options: IngestOptions,
        now: Date = Date()
    ) async throws -> IngestOutcome {
        let resolvedSender = envelope.resolvedSender

        // 1. Attachment persistence (canonical content-addressed AttachmentStore paths).
        let persistedImagePaths: [String]
        if options.persistAttachments && !envelope.imageURLs.isEmpty {
            persistedImagePaths = await persistAttachments(from: envelope.imageURLs)
        } else {
            persistedImagePaths = envelope.imageURLs.map(\.path)
        }
        let persistedURLs = persistedImagePaths.map { URL(fileURLWithPath: $0) }

        // 2. Bare-URL metadata enrichment when enabled, a WebKit fetcher is injected, and no image is attached.
        var enrichedText = envelope.text
        var didEnrichBareURL = false
        if options.enableURLMetadataEnrichment,
           persistedImagePaths.isEmpty,
           let fetcher = urlMetadataFetcher,
           fetcher.isMostlyBareURL(envelope.text),
           let url = fetcher.extractFirstURL(from: envelope.text) {
            let meta = await fetcher.fetchMetadata(for: url)
            if meta.hasUsefulContent {
                enrichedText = "\(envelope.text)\n\n\(meta.combinedSummary)"
                didEnrichBareURL = true
            } else if meta.isOpaqueAppRedirect {
                let placeholderDeal = DealItem(
                    issuerName: url.host ?? "未注明机构",
                    title: url.host ?? "活动链接",
                    actionEntries: [ActionEntry(kind: .link, label: "活动链接", value: url.absoluteString, verifiedInSource: true)],
                    sourceKind: envelope.sourceKind,
                    sender: resolvedSender,
                    rawText: envelope.text,
                    discoveredAt: envelope.receivedAt
                )
                return IngestOutcome(
                    rejectedReason: "该链接为 App 加密唤起页，网页本身不含活动文案。请返回补充粘贴活动标题，或直接拖入微信/银行卡片截图（链接已保留）。",
                    rejectedCandidate: placeholderDeal,
                    isOpaqueAppRedirect: true,
                    persistedImagePaths: persistedImagePaths,
                    didEnrichBareURL: false
                )
            }
        }

        // 3. Feedback memory injection (top-2 user corrections).
        let feedback: [UserFeedbackExample]
        if options.enableFeedbackMemory {
            feedback = (try? await repository.retrieveFeedbackExamples(for: enrichedText, limit: 2)) ?? []
        } else {
            feedback = []
        }

        // 4. Unified Active-Deal RAG State Machine (single-card or pre-split multi-card).
        let input = DealAnalysisInput(
            sender: resolvedSender,
            text: enrichedText,
            imageURLs: persistedURLs,
            receivedAt: envelope.receivedAt,
            sourceKind: envelope.sourceKind,
            channelProfile: envelope.channelProfile,
            sourceMessageID: envelope.sourceMessageID,
            userHint: envelope.userHint,
            feedbackExamples: feedback,
            document: envelope.document
        )

        let retriever = ActiveDealContextRetriever(repository: repository)
        let decisions: [OfferDecisionEnvelope]
        if options.enableMultiOfferSplit {
            decisions = try await aiPipeline.decideMultiple(
                input: input,
                activeDealsProvider: { segInput, segOCR in
                    await retriever.retrieveTopCandidates(
                        sender: segInput.sender,
                        text: segInput.text,
                        ocrText: segOCR,
                        receivedAt: segInput.receivedAt,
                        limit: 4
                    )
                },
                settings: settings,
                overrideMode: options.overrideMode,
                precomputedOCR: envelope.precomputedOCR
            )
        } else {
            let ocrTextHint = envelope.precomputedOCR?.ocrText ?? envelope.document?.combinedOCRText ?? ""
            let activeDeals = await retriever.retrieveTopCandidates(
                sender: resolvedSender,
                text: enrichedText,
                ocrText: ocrTextHint,
                receivedAt: envelope.receivedAt,
                limit: 4
            )
            var singleInput = input
            singleInput.activeDealContexts = activeDeals
            decisions = [try await aiPipeline.decide(
                input: singleInput,
                activeDeals: activeDeals,
                scope: .automatic,
                settings: settings,
                overrideMode: options.overrideMode,
                precomputedOCR: envelope.precomputedOCR
            )]
        }

        var enrichedEnvelope = envelope
        enrichedEnvelope.text = enrichedText
        enrichedEnvelope.sender = resolvedSender
        enrichedEnvelope.imageURLs = persistedURLs

        var postOptions = options
        postOptions.persistAttachments = false // Already persisted above.

        return await commitDecisions(
            decisions,
            envelope: enrichedEnvelope,
            persistedImagePaths: persistedImagePaths,
            settings: settings,
            options: postOptions,
            didEnrichBareURL: didEnrichBareURL,
            now: now
        )
    }

    // MARK: - Post-AI Unified Dedup, Auto-Complete & Persistence Chokepoint

    /// Shared post-AI deterministic persistence chokepoint (Level-1 exact + Level-2 similarity dedup
    /// and campaign auto-completion; semantic dedup/merge is handled upstream by `OfferStateMachine`).
    public func persistAnalyzedResults(
        _ results: [DealAnalysisResult],
        envelope: RawIngestEnvelope,
        persistedImagePaths: [String],
        settings: AppSettings,
        options: IngestOptions,
        didEnrichBareURL: Bool = false,
        routingTier: RoutingTier? = nil,
        now: Date = Date()
    ) async -> IngestOutcome {
        let resolvedSender = envelope.resolvedSender
        let positiveResults = results.filter(\.isDeal)

        // Rejected / non-deal path: skip persisting raw noise images into AttachmentStore.
        if positiveResults.isEmpty {
            let finalPaths = !persistedImagePaths.isEmpty ? persistedImagePaths : envelope.imageURLs.map(\.path)
            let baseInput = DealAnalysisInput(
                sender: resolvedSender,
                text: envelope.text,
                imageURLs: finalPaths.map { URL(fileURLWithPath: $0) },
                receivedAt: envelope.receivedAt,
                sourceKind: envelope.sourceKind,
                sourceMessageID: envelope.sourceMessageID,
                userHint: envelope.userHint
            )
            let first = results.first
            let reason = first?.reason.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fallbackCandidate: DealItem
            if let first {
                fallbackCandidate = DealIngestionPipeline.buildDealItem(
                    from: first,
                    input: baseInput,
                    persistedImagePaths: finalPaths,
                    contentHashOverride: envelope.contentHashOverride,
                    now: now
                )
            } else {
                fallbackCandidate = DealItem(
                    issuerName: "未注明机构",
                    title: String(envelope.text.prefix(32)),
                    sourceKind: envelope.sourceKind,
                    sender: resolvedSender,
                    sourceMessageID: envelope.sourceMessageID,
                    contentHash: envelope.contentHashOverride ?? DeduplicationService.contentHash(text: envelope.text, imagePaths: finalPaths),
                    rawText: envelope.text,
                    imageFilePaths: finalPaths,
                    discoveredAt: envelope.receivedAt
                )
            }

            let providerName = first?.providerName.isEmpty == false ? first!.providerName : options.fallbackProviderName
            let logReason = reason.isEmpty ? "非目标银行/航司优惠" : reason
            let loggedEntries: [ScanLogEntry]
            if options.recordScanLog {
                loggedEntries = await persistScanLogs(
                    for: envelope,
                    resolvedSender: resolvedSender,
                    persistedImagePaths: finalPaths,
                    contentHash: envelope.contentHashOverride ?? DeduplicationService.contentHash(text: envelope.text, imagePaths: finalPaths),
                    outcome: .notDeal,
                    reason: logReason,
                    errorMessage: nil,
                    providerName: providerName,
                    linkedDealID: nil,
                    stateAction: .reject,
                    validationTrace: first?.validationTrace ?? [],
                    deduplicateFailed: false,
                    now: now
                )
            } else {
                loggedEntries = []
            }

            return IngestOutcome(
                rejectedReason: reason.isEmpty ? "不属于当前关注的银行、卡组织、支付平台或航司优惠活动" : reason,
                rejectedCandidate: fallbackCandidate,
                scanLogEntry: loggedEntries.first,
                scanLogEntries: loggedEntries,
                persistedImagePaths: finalPaths,
                didEnrichBareURL: didEnrichBareURL,
                analysisResults: results,
                logReason: logReason
            )
        }

        // Positive offer(s): ensure attachments are persisted in AttachmentStore before computing canonical hashes.
        let resolvedImagePaths: [String]
        if options.persistAttachments {
            let sourceURLs: [URL] = !persistedImagePaths.isEmpty
                ? persistedImagePaths.map { URL(fileURLWithPath: $0) }
                : envelope.imageURLs
            resolvedImagePaths = await persistAttachments(from: sourceURLs)
        } else {
            resolvedImagePaths = !persistedImagePaths.isEmpty
                ? persistedImagePaths
                : envelope.imageURLs.map(\.path)
        }

        let resolvedImageURLs = resolvedImagePaths.map { URL(fileURLWithPath: $0) }
        let baseContentHash = envelope.contentHashOverride
            ?? DeduplicationService.contentHash(text: envelope.text, imagePaths: resolvedImagePaths)

        var activeDeals = (try? await repository.loadAllDeals()) ?? []
        var insertedDeals: [DealItem] = []
        var mergedDeals: [DealItem] = []
        var duplicateMatches: [DealItem] = []
        var duplicatePairs: [IngestDuplicatePair] = []
        var autoCompletedCampaigns: [DealItem] = []
        var logReasons: [String] = []
        var primaryLinkedDealID: UUID?

        let isMultiOffer = positiveResults.count > 1

        for (offerIdx, analyzed) in positiveResults.enumerated() {
            var itemText = envelope.text
            if isMultiOffer && itemText.isEmpty {
                itemText = "\(analyzed.issuerName)：\(analyzed.title)\n\(analyzed.benefitSummary)"
            }
            let itemMessageID: String?
            if isMultiOffer, let baseMsgID = envelope.sourceMessageID, !baseMsgID.isEmpty {
                itemMessageID = "\(baseMsgID)#\(offerIdx)"
            } else {
                itemMessageID = envelope.sourceMessageID
            }
            let itemHash: String
            if isMultiOffer {
                if let explicitBase = envelope.contentHashOverride, !explicitBase.isEmpty {
                    itemHash = "\(explicitBase)#\(offerIdx)"
                } else {
                    itemHash = DeduplicationService.contentHash(
                        text: "\(analyzed.issuerName)#\(analyzed.title)#\(offerIdx)",
                        imagePaths: resolvedImagePaths
                    )
                }
            } else {
                itemHash = baseContentHash
            }

            let itemInput = DealAnalysisInput(
                sender: resolvedSender,
                text: itemText,
                imageURLs: resolvedImageURLs,
                receivedAt: envelope.receivedAt,
                sourceKind: envelope.sourceKind,
                sourceMessageID: itemMessageID,
                userHint: envelope.userHint
            )

            // Deterministic Level-1 / Level-2 dedup + merge + campaign auto-completion.
            let ingested = DealIngestionPipeline.ingest(
                result: analyzed,
                input: itemInput,
                persistedImagePaths: resolvedImagePaths,
                deals: &activeDeals,
                duplicateHandling: options.duplicatePolicy,
                notifyUser: options.notifyUser,
                contentHashOverride: itemHash,
                companionSources: envelope.companionSources,
                eventTime: envelope.receivedAt,
                now: now
            )

            var persistedDeal: DealItem?
            if let dealToPersist = ingested.dealToPersist {
                if let (hydrated, _) = try? await repository.upsertLocalDeal(
                    dealToPersist,
                    origin: options.mutationOrigin,
                    preserveExistingLedger: true
                ) {
                    persistedDeal = hydrated
                    if let idx = activeDeals.firstIndex(where: { $0.id == hydrated.id }) {
                        activeDeals[idx] = hydrated
                    }
                } else {
                    persistedDeal = dealToPersist
                }
            }

            if let completedCampaign = ingested.autoCompletedCampaign {
                let persistedCompleted: DealItem
                if let (hydrated, _) = try? await repository.upsertLocalDeal(
                    completedCampaign,
                    origin: options.mutationOrigin,
                    preserveExistingLedger: false
                ) {
                    persistedCompleted = hydrated
                    if let idx = activeDeals.firstIndex(where: { $0.id == hydrated.id }) {
                        activeDeals[idx] = hydrated
                    }
                } else {
                    persistedCompleted = completedCampaign
                }
                autoCompletedCampaigns.append(persistedCompleted)
            }

            switch ingested.action {
            case .inserted(let inserted):
                let finalDeal = persistedDeal ?? inserted
                insertedDeals.append(finalDeal)
                primaryLinkedDealID = primaryLinkedDealID ?? finalDeal.id
            case .updatedExact(let updated):
                let finalDeal = persistedDeal ?? updated
                mergedDeals.append(finalDeal)
                primaryLinkedDealID = primaryLinkedDealID ?? finalDeal.id
            case .mergedSimilar(let merged):
                let finalDeal = persistedDeal ?? merged
                mergedDeals.append(finalDeal)
                primaryLinkedDealID = primaryLinkedDealID ?? finalDeal.id
            case .duplicateFound(let existing, let candidate):
                duplicateMatches.append(existing)
                duplicatePairs.append(IngestDuplicatePair(existing: existing, candidate: candidate))
                primaryLinkedDealID = primaryLinkedDealID ?? existing.id
            }

            if !ingested.logReason.isEmpty {
                logReasons.append(ingested.logReason)
            }
        }

        let combinedReason = logReasons.joined(separator: "；")
        let providerName = positiveResults.first?.providerName.isEmpty == false
            ? positiveResults.first!.providerName
            : options.fallbackProviderName

        let loggedEntries: [ScanLogEntry]
        if options.recordScanLog && (!insertedDeals.isEmpty || !mergedDeals.isEmpty) {
            let inferredAction: OfferDecisionActionKind = !autoCompletedCampaigns.isEmpty
                ? .completeAndReward
                : (!insertedDeals.isEmpty ? .createNew : .mergeInto)
            loggedEntries = await persistScanLogs(
                for: envelope,
                resolvedSender: resolvedSender,
                persistedImagePaths: resolvedImagePaths,
                contentHash: baseContentHash,
                outcome: .archived,
                reason: combinedReason,
                errorMessage: nil,
                providerName: providerName,
                linkedDealID: primaryLinkedDealID,
                stateAction: inferredAction,
                routingTier: routingTier,
                validationTrace: positiveResults.flatMap(\.validationTrace),
                deduplicateFailed: false,
                now: now
            )
        } else {
            loggedEntries = []
        }

        return IngestOutcome(
            insertedDeals: insertedDeals,
            mergedDeals: mergedDeals,
            duplicateMatches: duplicateMatches,
            duplicatePairs: duplicatePairs,
            autoCompletedCampaigns: autoCompletedCampaigns,
            rejectedReason: nil,
            rejectedCandidate: nil,
            isOpaqueAppRedirect: false,
            scanLogEntry: loggedEntries.first,
            scanLogEntries: loggedEntries,
            persistedImagePaths: resolvedImagePaths,
            didEnrichBareURL: didEnrichBareURL,
            analysisResults: results,
            logReason: combinedReason,
            primaryLinkedDealID: primaryLinkedDealID
        )
    }

    // MARK: - Single-Deal Re-Analysis & Campaign Progress Extraction

    /// Re-runs AI extraction on an existing `DealItem` while preserving its event-sourced progress ledger.
    public func reanalyzeDeal(
        _ deal: DealItem,
        settings: AppSettings,
        overrideMode: AIEngineMode? = nil,
        userHint: String? = nil
    ) async throws -> (updated: DealItem, result: DealAnalysisResult) {
        let feedback = (try? await repository.retrieveFeedbackExamples(for: deal.rawText)) ?? []
        let input = DealAnalysisInput(
            sender: deal.sender,
            text: deal.rawText,
            imageURLs: deal.imageFilePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: deal.discoveredAt,
            sourceKind: deal.sourceKind,
            sourceMessageID: deal.sourceMessageID,
            userHint: userHint,
            feedbackExamples: feedback
        )
        let decisionEnvelope = try await aiPipeline.decide(
            input: input,
            activeDeals: [],
            scope: .automatic,
            settings: settings,
            overrideMode: overrideMode,
            precomputedOCR: nil
        )
        let result = decisionEnvelope.asDealAnalysisResult
        var updated = deal
        updated.offerKind = result.offerKind
        if result.offerKind == .campaign {
            var mergedCampaign = result.campaignDetails ?? CampaignDetails(rewardDescription: result.benefitSummary)
            if let existing = deal.campaign {
                mergedCampaign.periodKey = existing.periodKey
                mergedCampaign.progressEvents = existing.progressEvents
                mergedCampaign.verifiedValue = existing.verifiedValue
                mergedCampaign.verifiedAsOf = existing.verifiedAsOf
                mergedCampaign.estimatedDelta = existing.estimatedDelta
                mergedCampaign.currentValue = existing.currentValue
                mergedCampaign.linkedRewardDealIDs = existing.linkedRewardDealIDs
                mergedCampaign.completedCycles = existing.completedCycles
            }
            updated.campaign = mergedCampaign
            if updated.campaignLifecycle == nil {
                updated.lifecycle = .campaign(deal.isDone ? .completed : (deal.isIgnored ? .ignored : result.suggestedCampaignLifecycle))
            }
        } else {
            updated.campaign = nil
            if updated.rewardLifecycle == nil {
                updated.lifecycle = .reward(deal.isDone ? .redeemed : (deal.isIgnored ? .ignored : .available))
            }
        }
        if !result.issuerName.isEmpty { updated.issuerName = result.issuerName }
        updated.domain = result.domain
        if !result.title.isEmpty { updated.title = result.title }
        if !result.benefitSummary.isEmpty { updated.benefitSummary = result.benefitSummary }
        updated.regionScope = result.regionScope
        updated.conditions = result.conditions
        updated.startTime = result.startTime
        updated.expireTime = result.expireTime
        updated.rawTimeText = result.rawTimeText
        updated.actionEntries = result.actionEntries
        updated.confidence = result.confidence
        updated.needsReview = result.needsReview
        updated.aiReason = result.reason
        if !result.ocrText.isEmpty { updated.ocrText = result.ocrText }
        let persisted: DealItem
        if let (hydrated, _) = try? await repository.upsertLocalDeal(
            updated,
            origin: .localUser,
            preserveExistingLedger: true
        ) {
            persisted = hydrated
        } else {
            persisted = updated
        }
        return (persisted, result)
    }

    /// Parses screenshot(s) or pasted text for a tracked campaign and appends an authoritative progress checkpoint.
    public func analyzeAndApplyProgressUpdate(
        dealID: UUID,
        text: String,
        imageURLs: [URL],
        settings: AppSettings,
        sourceLabel: String? = nil,
        persistAttachments shouldPersistAttachments: Bool = true,
        now: Date = Date()
    ) async throws -> (parsed: ProgressUpdateResult, reachedTarget: Bool) {
        guard let deal = await repository.loadDeal(id: dealID) else {
            throw NSError(domain: "DealRadar", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到该活动"])
        }
        let persistedURLs: [URL]
        if shouldPersistAttachments && !imageURLs.isEmpty {
            let persistedPaths = await persistAttachments(from: imageURLs)
            persistedURLs = persistedPaths.map { URL(fileURLWithPath: $0) }
        } else {
            persistedURLs = imageURLs
        }
        let targetCard = ActiveDealContextCard(alias: "D1", from: deal)
        let progressInput = DealAnalysisInput(
            sender: deal.sender,
            text: text,
            imageURLs: persistedURLs,
            receivedAt: now,
            sourceKind: persistedURLs.isEmpty ? .manualPaste : .manualImage,
            channelProfile: .manual,
            activeDealContexts: [targetCard]
        )
        let decisionEnvelope = try await aiPipeline.decide(
            input: progressInput,
            activeDeals: [targetCard],
            scope: .targetedProgress(targetCard),
            settings: settings,
            overrideMode: nil,
            precomputedOCR: nil
        )
        let parsed: ProgressUpdateResult
        if case .progressUpdate(_, _, let snapshot) = decisionEnvelope.decision {
            parsed = snapshot.asProgressUpdateResult
        } else {
            parsed = ProgressUpdateResult(
                currentValue: nil,
                targetValue: nil,
                isCompleted: false,
                summaryNote: decisionEnvelope.asDealAnalysisResult.reason
            )
        }

        let existingValue = deal.campaign?.currentValue ?? 0
        let effectiveTarget = parsed.targetValue ?? deal.campaign?.effectiveTarget ?? 0
        let newValue: Double
        if let v = parsed.currentValue {
            newValue = v
        } else if parsed.isCompleted && effectiveTarget > 0 {
            newValue = effectiveTarget
        } else {
            newValue = existingValue
        }

        let resolvedSourceLabel = sourceLabel ?? (persistedURLs.isEmpty ? "粘贴文本解析" : "截图识别更新")
        let origin: ProgressEventOrigin = persistedURLs.isEmpty ? .manualCheckpoint : .screenshotCheckpoint
        let (_, derived, _) = try await repository.appendProgressCheckpoint(
            dealID: dealID,
            authoritativeValue: newValue,
            asOf: now,
            origin: origin,
            targetOverride: parsed.targetValue,
            note: parsed.summaryNote,
            sourceLabel: resolvedSourceLabel,
            forceCompleted: parsed.isCompleted
        )
        let reachedTarget = parsed.isCompleted || derived.reachedTarget
        return (parsed, reachedTarget)
    }

    // MARK: - Unified Active-Deal RAG State Machine Ingestion (M3)

    /// Executes the M3 Active-Deal RAG State Machine end-to-end:
    /// 1. Retrieves Top-4 active deals (`D1..D4`) in `<1ms` from SQLite via `ActiveDealContextRetriever`.
    /// 2. Invokes `aiPipeline.decide(...)` (RTT-adaptive Two-Stage for Edge/LAN, Single-Pass for Public Cloud)
    ///    protected by Stage-6 `StateTransitionGuardStage`.
    /// 3. Atomically commits `.reject`, `.createNew`, `.mergeInto`, `.progressUpdate`, or `.completeAndReward`
    ///    (with bidirectional `linkedRewardDealIDs`).
    public func ingestWithStateMachine(
        _ envelope: RawIngestEnvelope,
        settings: AppSettings,
        options: IngestOptions = .liveMessages,
        now: Date = Date()
    ) async throws -> (decision: OfferDecisionEnvelope, outcome: IngestOutcome) {
        let resolvedSender = envelope.resolvedSender
        let persistedImagePaths: [String]
        if options.persistAttachments && !envelope.imageURLs.isEmpty {
            persistedImagePaths = await persistAttachments(from: envelope.imageURLs)
        } else {
            persistedImagePaths = envelope.imageURLs.map(\.path)
        }
        let persistedURLs = persistedImagePaths.map { URL(fileURLWithPath: $0) }

        let ocrTextHint = envelope.precomputedOCR?.ocrText ?? envelope.document?.combinedOCRText ?? ""
        let retriever = ActiveDealContextRetriever(repository: repository)
        let activeDeals = await retriever.retrieveTopCandidates(
            sender: resolvedSender,
            text: envelope.text,
            ocrText: ocrTextHint,
            receivedAt: envelope.receivedAt,
            limit: 4
        )

        let feedback: [UserFeedbackExample]
        if options.enableFeedbackMemory {
            feedback = (try? await repository.retrieveFeedbackExamples(for: envelope.text, limit: 2)) ?? []
        } else {
            feedback = []
        }

        let input = DealAnalysisInput(
            sender: resolvedSender,
            text: envelope.text,
            imageURLs: persistedURLs,
            receivedAt: envelope.receivedAt,
            sourceKind: envelope.sourceKind,
            channelProfile: envelope.channelProfile,
            sourceMessageID: envelope.sourceMessageID,
            userHint: envelope.userHint,
            feedbackExamples: feedback,
            document: envelope.document,
            activeDealContexts: activeDeals
        )

        let decisionEnvelope = try await aiPipeline.decide(
            input: input,
            activeDeals: activeDeals,
            scope: .automatic,
            settings: settings,
            overrideMode: options.overrideMode,
            precomputedOCR: envelope.precomputedOCR
        )

        var postOptions = options
        postOptions.persistAttachments = false
        let outcome = await commitDecisions(
            [decisionEnvelope],
            envelope: envelope,
            persistedImagePaths: persistedImagePaths,
            settings: settings,
            options: postOptions,
            now: now
        )
        return (decisionEnvelope, outcome)
    }

    /// Unified atomic state-machine commit chokepoint shared by single-card `ingest`, multi-card
    /// `decideMultiple`, `ingestBatch`, `retryFailedScanLogs`, and WeChat pools.
    public func commitDecisions(
        _ decisions: [OfferDecisionEnvelope],
        envelope: RawIngestEnvelope,
        persistedImagePaths: [String],
        settings: AppSettings,
        options: IngestOptions,
        didEnrichBareURL: Bool = false,
        now: Date = Date()
    ) async -> IngestOutcome {
        let resolvedSender = envelope.resolvedSender
        let resolvedImagePaths: [String]
        if !persistedImagePaths.isEmpty {
            resolvedImagePaths = persistedImagePaths
        } else if options.persistAttachments && !envelope.imageURLs.isEmpty {
            resolvedImagePaths = await persistAttachments(from: envelope.imageURLs)
        } else {
            resolvedImagePaths = envelope.imageURLs.map(\.path)
        }
        let baseHash = envelope.contentHashOverride
            ?? DeduplicationService.contentHash(text: envelope.text, imagePaths: resolvedImagePaths)

        guard !decisions.isEmpty else {
            return IngestOutcome(
                rejectedReason: "不属于当前关注的银行、卡组织、支付平台或航司优惠活动",
                persistedImagePaths: resolvedImagePaths,
                didEnrichBareURL: didEnrichBareURL
            )
        }

        if decisions.count == 1, let single = decisions.first {
            var outcome = await commitSingleDecision(
                single,
                envelope: envelope,
                persistedImagePaths: resolvedImagePaths,
                baseHash: baseHash,
                settings: settings,
                options: options,
                didEnrichBareURL: didEnrichBareURL,
                now: now
            )
            outcome.didEnrichBareURL = didEnrichBareURL
            return outcome
        }

        // Multi-card batch commit: process each split decision sequentially without per-card scan logs,
        // then write a single consolidated scan log for the parent message.
        var insertedDeals: [DealItem] = []
        var mergedDeals: [DealItem] = []
        var duplicateMatches: [DealItem] = []
        var duplicatePairs: [IngestDuplicatePair] = []
        var autoCompletedCampaigns: [DealItem] = []
        var analysisResults: [DealAnalysisResult] = []
        var logReasons: [String] = []
        var combinedTrace: [RuleAuditEvent] = []
        var primaryLinkedDealID: UUID?

        var subOptions = options
        subOptions.persistAttachments = false
        subOptions.recordScanLog = false

        for (idx, decisionEnv) in decisions.enumerated() {
            var subEnvelope = envelope
            subEnvelope.sourceMessageID = envelope.sourceMessageID.map { "\($0)#\(idx + 1)" }
            subEnvelope.contentHashOverride = nil
            let subOutcome = await commitSingleDecision(
                decisionEnv,
                envelope: subEnvelope,
                persistedImagePaths: resolvedImagePaths,
                baseHash: baseHash,
                settings: settings,
                options: subOptions,
                didEnrichBareURL: didEnrichBareURL,
                now: now
            )
            insertedDeals.append(contentsOf: subOutcome.insertedDeals)
            mergedDeals.append(contentsOf: subOutcome.mergedDeals)
            duplicateMatches.append(contentsOf: subOutcome.duplicateMatches)
            duplicatePairs.append(contentsOf: subOutcome.duplicatePairs)
            autoCompletedCampaigns.append(contentsOf: subOutcome.autoCompletedCampaigns)
            analysisResults.append(contentsOf: subOutcome.analysisResults)
            if !subOutcome.logReason.isEmpty {
                logReasons.append(subOutcome.logReason)
            }
            combinedTrace.append(contentsOf: decisionEnv.validationTrace)
            primaryLinkedDealID = primaryLinkedDealID ?? subOutcome.primaryLinkedDealID
        }

        let hasPositiveOutcome = !insertedDeals.isEmpty
            || !mergedDeals.isEmpty
            || !duplicateMatches.isEmpty
            || !autoCompletedCampaigns.isEmpty
        let providerName = decisions.first(where: { !$0.providerName.isEmpty })?.providerName ?? options.fallbackProviderName
        let routingTier = decisions.first?.routingTier

        if !hasPositiveOutcome {
            let reason = logReasons.first ?? "不属于当前关注的银行、卡组织、支付平台或航司优惠活动"
            let fallbackCandidate = DealItem(
                issuerName: "未注明机构",
                title: String(envelope.text.prefix(32)),
                sourceKind: envelope.sourceKind,
                sender: resolvedSender,
                sourceMessageID: envelope.sourceMessageID,
                contentHash: baseHash,
                rawText: envelope.text,
                imageFilePaths: resolvedImagePaths,
                discoveredAt: envelope.receivedAt
            )
            let logged = options.recordScanLog
                ? await persistScanLogs(
                    for: envelope,
                    resolvedSender: resolvedSender,
                    persistedImagePaths: resolvedImagePaths,
                    contentHash: baseHash,
                    outcome: .notDeal,
                    reason: reason,
                    errorMessage: nil,
                    providerName: providerName,
                    linkedDealID: nil,
                    stateAction: .reject,
                    routingTier: routingTier,
                    validationTrace: combinedTrace,
                    deduplicateFailed: false,
                    now: now
                )
                : []
            return IngestOutcome(
                rejectedReason: reason,
                rejectedCandidate: fallbackCandidate,
                scanLogEntry: logged.first,
                scanLogEntries: logged,
                persistedImagePaths: resolvedImagePaths,
                didEnrichBareURL: didEnrichBareURL,
                analysisResults: analysisResults,
                logReason: reason
            )
        }

        let combinedReason = logReasons.joined(separator: "；")
        let summaryAction: OfferDecisionActionKind = !autoCompletedCampaigns.isEmpty
            ? .completeAndReward
            : (!insertedDeals.isEmpty ? .createNew : .mergeInto)
        let logged: [ScanLogEntry]
        if options.recordScanLog && (!insertedDeals.isEmpty || !mergedDeals.isEmpty || !autoCompletedCampaigns.isEmpty) {
            logged = await persistScanLogs(
                for: envelope,
                resolvedSender: resolvedSender,
                persistedImagePaths: resolvedImagePaths,
                contentHash: baseHash,
                outcome: .archived,
                reason: combinedReason,
                errorMessage: nil,
                providerName: providerName,
                linkedDealID: primaryLinkedDealID,
                stateAction: summaryAction,
                routingTier: routingTier,
                validationTrace: combinedTrace,
                deduplicateFailed: false,
                now: now
            )
        } else {
            logged = []
        }

        return IngestOutcome(
            insertedDeals: insertedDeals,
            mergedDeals: mergedDeals,
            duplicateMatches: duplicateMatches,
            duplicatePairs: duplicatePairs,
            autoCompletedCampaigns: autoCompletedCampaigns,
            scanLogEntry: logged.first,
            scanLogEntries: logged,
            persistedImagePaths: resolvedImagePaths,
            didEnrichBareURL: didEnrichBareURL,
            analysisResults: analysisResults,
            logReason: combinedReason,
            primaryLinkedDealID: primaryLinkedDealID
        )
    }

    private func commitSingleDecision(
        _ decisionEnvelope: OfferDecisionEnvelope,
        envelope: RawIngestEnvelope,
        persistedImagePaths: [String],
        baseHash: String,
        settings: AppSettings,
        options: IngestOptions,
        didEnrichBareURL: Bool,
        now: Date
    ) async -> IngestOutcome {
        let resolvedSender = envelope.resolvedSender
        var postOptions = options
        postOptions.persistAttachments = false

        switch decisionEnvelope.decision {
        case .reject(_, let reason):
            let logReason = reason.isEmpty ? "状态机判定为非目标优惠" : reason
            let rejectedResult = decisionEnvelope.asDealAnalysisResult
            let fallbackCandidate = DealItem(
                issuerName: "未注明机构",
                title: String(envelope.text.prefix(32)),
                sourceKind: envelope.sourceKind,
                sender: resolvedSender,
                sourceMessageID: envelope.sourceMessageID,
                contentHash: baseHash,
                rawText: envelope.text,
                imageFilePaths: persistedImagePaths,
                discoveredAt: envelope.receivedAt
            )
            let logged = options.recordScanLog
                ? await persistScanLogs(
                    for: envelope,
                    resolvedSender: resolvedSender,
                    persistedImagePaths: persistedImagePaths,
                    contentHash: baseHash,
                    outcome: .notDeal,
                    reason: logReason,
                    errorMessage: nil,
                    providerName: decisionEnvelope.providerName.isEmpty ? options.fallbackProviderName : decisionEnvelope.providerName,
                    linkedDealID: nil,
                    stateAction: .reject,
                    routingTier: decisionEnvelope.routingTier,
                    validationTrace: decisionEnvelope.validationTrace,
                    deduplicateFailed: false,
                    now: now
                )
                : []
            return IngestOutcome(
                rejectedReason: logReason,
                rejectedCandidate: fallbackCandidate,
                scanLogEntry: logged.first,
                scanLogEntries: logged,
                persistedImagePaths: persistedImagePaths,
                didEnrichBareURL: didEnrichBareURL,
                analysisResults: [rejectedResult],
                logReason: logReason
            )

        case .createNew(let offer):
            return await persistAnalyzedResults(
                [offer],
                envelope: envelope,
                persistedImagePaths: persistedImagePaths,
                settings: settings,
                options: postOptions,
                didEnrichBareURL: didEnrichBareURL,
                routingTier: decisionEnvelope.routingTier,
                now: now
            )

        case .mergeInto(let targetDealID, _, let delta, let fallbackOffer):
            guard var existing = await repository.loadDeal(id: targetDealID) else {
                return await persistAnalyzedResults(
                    [fallbackOffer],
                    envelope: envelope,
                    persistedImagePaths: persistedImagePaths,
                    settings: settings,
                    options: postOptions,
                    didEnrichBareURL: didEnrichBareURL,
                    routingTier: decisionEnvelope.routingTier,
                    now: now
                )
            }

            if options.duplicatePolicy == .reportDuplicate {
                let candidateInput = DealAnalysisInput(
                    sender: resolvedSender,
                    text: envelope.text,
                    imageURLs: persistedImagePaths.map { URL(fileURLWithPath: $0) },
                    receivedAt: envelope.receivedAt,
                    sourceKind: envelope.sourceKind,
                    channelProfile: envelope.channelProfile,
                    sourceMessageID: envelope.sourceMessageID,
                    userHint: envelope.userHint
                )
                let candidatePreview = DealIngestionPipeline.buildDealItem(
                    from: fallbackOffer,
                    input: candidateInput,
                    persistedImagePaths: persistedImagePaths,
                    contentHashOverride: baseHash,
                    companionSources: envelope.companionSources,
                    now: now
                )
                let dupReason = delta.note.isEmpty ? "状态机判定与已有活动重复：\(existing.title)" : delta.note
                return IngestOutcome(
                    duplicateMatches: [existing],
                    duplicatePairs: [IngestDuplicatePair(existing: existing, candidate: candidatePreview)],
                    persistedImagePaths: persistedImagePaths,
                    didEnrichBareURL: didEnrichBareURL,
                    analysisResults: [fallbackOffer],
                    logReason: dupReason,
                    primaryLinkedDealID: existing.id
                )
            }

            if let summary = delta.updatedBenefitSummary, !summary.isEmpty, summary.count > existing.benefitSummary.count {
                existing.benefitSummary = summary
            }
            for cond in delta.additionalConditions where !existing.conditions.contains(cond) {
                existing.conditions.append(cond)
            }
            if let extExp = delta.extendedExpireTime {
                if let curExp = existing.expireTime {
                    if extExp > curExp { existing.expireTime = extExp }
                } else {
                    existing.expireTime = extExp
                }
            }
            let existingValues = Set(existing.actionEntries.map { $0.value.lowercased() })
            for entry in delta.newActionEntries where !entry.value.isEmpty && !existingValues.contains(entry.value.lowercased()) {
                existing.actionEntries.append(entry)
            }
            existing.associatedSources.append(AssociatedSource(
                sourceKind: envelope.sourceKind,
                sender: resolvedSender,
                sourceMessageID: envelope.sourceMessageID,
                rawText: envelope.text,
                receivedAt: envelope.receivedAt
            ))
            let mergedDeal: DealItem
            if let (hydrated, _) = try? await repository.upsertLocalDeal(
                existing,
                origin: options.mutationOrigin,
                preserveExistingLedger: true
            ) {
                mergedDeal = hydrated
            } else {
                mergedDeal = existing
            }
            let reason = delta.note.isEmpty ? "状态机已合并到已有活动：\(mergedDeal.title)" : delta.note
            let logged = options.recordScanLog
                ? await persistScanLogs(
                    for: envelope,
                    resolvedSender: resolvedSender,
                    persistedImagePaths: persistedImagePaths,
                    contentHash: baseHash,
                    outcome: .archived,
                    reason: reason,
                    errorMessage: nil,
                    providerName: decisionEnvelope.providerName,
                    linkedDealID: mergedDeal.id,
                    stateAction: .mergeInto,
                    routingTier: decisionEnvelope.routingTier,
                    validationTrace: decisionEnvelope.validationTrace,
                    deduplicateFailed: false,
                    now: now
                )
                : []
            return IngestOutcome(
                mergedDeals: [mergedDeal],
                scanLogEntry: logged.first,
                scanLogEntries: logged,
                persistedImagePaths: persistedImagePaths,
                didEnrichBareURL: didEnrichBareURL,
                analysisResults: [fallbackOffer],
                logReason: reason,
                primaryLinkedDealID: mergedDeal.id
            )

        case .progressUpdate(let targetDealID, _, let snapshot):
            guard let existing = await repository.loadDeal(id: targetDealID) else {
                return IngestOutcome(rejectedReason: "未找到目标追踪活动", persistedImagePaths: persistedImagePaths)
            }
            var updatedDeal = existing
            if !snapshot.requiresConfirmation {
                let effectiveTarget = snapshot.targetValue ?? existing.campaign?.effectiveTarget ?? 0
                if snapshot.kind == .delta, let deltaVal = snapshot.signedDelta {
                    if let (hydrated, _, _) = try? await repository.appendProgressDelta(
                        dealID: targetDealID,
                        signedDelta: deltaVal,
                        effectiveAt: envelope.receivedAt,
                        origin: .autoTransactionDelta,
                        note: snapshot.summaryNote,
                        sourceLabel: "状态机进度更新"
                    ) {
                        updatedDeal = hydrated
                    }
                } else {
                    let checkpointVal = snapshot.currentValue ?? (snapshot.isCompleted && effectiveTarget > 0 ? effectiveTarget : (existing.campaign?.currentValue ?? 0))
                    let origin: ProgressEventOrigin = persistedImagePaths.isEmpty ? .manualCheckpoint : .screenshotCheckpoint
                    if let (hydrated, _, _) = try? await repository.appendProgressCheckpoint(
                        dealID: targetDealID,
                        authoritativeValue: checkpointVal,
                        asOf: envelope.receivedAt,
                        origin: origin,
                        targetOverride: snapshot.targetValue,
                        note: snapshot.summaryNote,
                        sourceLabel: persistedImagePaths.isEmpty ? "短信进度播报" : "截图进度识别",
                        forceCompleted: snapshot.isCompleted
                    ) {
                        updatedDeal = hydrated
                    }
                }
            }
            let reason = snapshot.requiresConfirmation
                ? "低置信度进度更新，已降级待人工确认（\(snapshot.summaryNote)）"
                : "状态机已更新活动进度：\(updatedDeal.title)"
            let logged = options.recordScanLog
                ? await persistScanLogs(
                    for: envelope,
                    resolvedSender: resolvedSender,
                    persistedImagePaths: persistedImagePaths,
                    contentHash: baseHash,
                    outcome: .archived,
                    reason: reason,
                    errorMessage: nil,
                    providerName: decisionEnvelope.providerName,
                    linkedDealID: updatedDeal.id,
                    stateAction: .progressUpdate,
                    routingTier: decisionEnvelope.routingTier,
                    validationTrace: decisionEnvelope.validationTrace,
                    deduplicateFailed: false,
                    now: now
                )
                : []
            let progressResult = DealAnalysisResult(
                isDeal: true,
                offerKind: .campaign,
                confidence: snapshot.confidence,
                reason: reason,
                issuerName: updatedDeal.issuerName,
                domain: updatedDeal.domain,
                title: updatedDeal.title,
                benefitSummary: snapshot.summaryNote.isEmpty ? updatedDeal.benefitSummary : snapshot.summaryNote,
                providerName: decisionEnvelope.providerName,
                validationTrace: decisionEnvelope.validationTrace
            )
            return IngestOutcome(
                mergedDeals: [updatedDeal],
                scanLogEntry: logged.first,
                scanLogEntries: logged,
                persistedImagePaths: persistedImagePaths,
                didEnrichBareURL: didEnrichBareURL,
                analysisResults: [progressResult],
                logReason: reason,
                primaryLinkedDealID: updatedDeal.id
            )

        case .completeAndReward(let targetDealID, _, let completionNote, let newReward):
            var insertedRewards: [DealItem] = []
            var autoCompleted: [DealItem] = []
            var positiveResults: [DealAnalysisResult] = []

            if let newReward, newReward.isDeal {
                var rewardOptions = postOptions
                rewardOptions.recordScanLog = false
                let rewardOutcome = await persistAnalyzedResults(
                    [newReward],
                    envelope: envelope,
                    persistedImagePaths: persistedImagePaths,
                    settings: settings,
                    options: rewardOptions,
                    didEnrichBareURL: didEnrichBareURL,
                    routingTier: decisionEnvelope.routingTier,
                    now: now
                )
                insertedRewards = rewardOutcome.insertedDeals + rewardOutcome.mergedDeals
                positiveResults.append(newReward)
            }

            if var campaign = await repository.loadDeal(id: targetDealID), campaign.offerKind == .campaign {
                let targetVal = campaign.campaign?.effectiveTarget ?? 0
                if targetVal > 0,
                   let (hydrated, _, _) = try? await repository.appendProgressCheckpoint(
                    dealID: targetDealID,
                    authoritativeValue: max(targetVal, campaign.campaign?.currentValue ?? 0),
                    asOf: envelope.receivedAt,
                    origin: .completionNoticeCheckpoint,
                    note: completionNote,
                    sourceLabel: "活动达标通知",
                    forceCompleted: true
                   ) {
                    campaign = hydrated
                }
                if !insertedRewards.isEmpty {
                    var details = campaign.campaign ?? CampaignDetails()
                    for r in insertedRewards where !details.linkedRewardDealIDs.contains(r.id) {
                        details.linkedRewardDealIDs.append(r.id)
                    }
                    campaign.campaign = details
                    campaign.lifecycle = .campaign(.completed)
                    if let (hydrated, _) = try? await repository.upsertLocalDeal(
                        campaign,
                        origin: options.mutationOrigin,
                        preserveExistingLedger: true
                    ) {
                        campaign = hydrated
                    }
                }
                autoCompleted.append(campaign)
                if positiveResults.isEmpty {
                    positiveResults.append(DealAnalysisResult(
                        isDeal: true,
                        offerKind: .campaign,
                        confidence: decisionEnvelope.confidence,
                        reason: completionNote,
                        issuerName: campaign.issuerName,
                        domain: campaign.domain,
                        title: campaign.title,
                        benefitSummary: campaign.benefitSummary,
                        providerName: decisionEnvelope.providerName,
                        validationTrace: decisionEnvelope.validationTrace
                    ))
                }
            }

            let primaryID = insertedRewards.first?.id ?? autoCompleted.first?.id
            let reason = completionNote.isEmpty ? "状态机已标记活动达标并关联奖励" : completionNote
            let logged = options.recordScanLog
                ? await persistScanLogs(
                    for: envelope,
                    resolvedSender: resolvedSender,
                    persistedImagePaths: persistedImagePaths,
                    contentHash: baseHash,
                    outcome: .archived,
                    reason: reason,
                    errorMessage: nil,
                    providerName: decisionEnvelope.providerName,
                    linkedDealID: primaryID,
                    stateAction: .completeAndReward,
                    routingTier: decisionEnvelope.routingTier,
                    validationTrace: decisionEnvelope.validationTrace,
                    deduplicateFailed: false,
                    now: now
                )
                : []
            return IngestOutcome(
                insertedDeals: insertedRewards,
                autoCompletedCampaigns: autoCompleted,
                scanLogEntry: logged.first,
                scanLogEntries: logged,
                persistedImagePaths: persistedImagePaths,
                didEnrichBareURL: didEnrichBareURL,
                analysisResults: positiveResults,
                logReason: reason,
                primaryLinkedDealID: primaryID
            )
        }
    }

    // MARK: - Failure Logging

    @discardableResult
    public func recordFailedScanLog(
        for envelope: RawIngestEnvelope,
        persistedImagePaths: [String],
        errorDescription: String,
        providerName: String,
        deduplicateFailed: Bool = false,
        now: Date = Date()
    ) async -> ScanLogEntry {
        let finalPaths = !persistedImagePaths.isEmpty ? persistedImagePaths : envelope.imageURLs.map(\.path)
        let hash = envelope.contentHashOverride
            ?? DeduplicationService.contentHash(text: envelope.text, imagePaths: finalPaths)
        let entries = await persistScanLogs(
            for: envelope,
            resolvedSender: envelope.resolvedSender,
            persistedImagePaths: finalPaths,
            contentHash: hash,
            outcome: .failed,
            reason: "",
            errorMessage: errorDescription,
            providerName: providerName,
            linkedDealID: nil,
            deduplicateFailed: deduplicateFailed,
            now: now
        )
        return entries.first ?? makeScanLogEntry(
            envelope: envelope,
            resolvedSender: envelope.resolvedSender,
            sourceMessageID: envelope.sourceMessageID,
            rawText: envelope.text,
            persistedImagePaths: finalPaths,
            contentHash: hash,
            outcome: .failed,
            reason: "",
            errorMessage: errorDescription,
            providerName: providerName,
            linkedDealID: nil,
            now: now
        )
    }

    // MARK: - Internal Scan Log Helpers

    private func persistScanLogs(
        for envelope: RawIngestEnvelope,
        resolvedSender: String,
        persistedImagePaths: [String],
        contentHash: String,
        outcome: ScanOutcome,
        reason: String,
        errorMessage: String?,
        providerName: String,
        linkedDealID: UUID?,
        stateAction: OfferDecisionActionKind? = nil,
        routingTier: RoutingTier? = nil,
        validationTrace: [RuleAuditEvent] = [],
        deduplicateFailed: Bool,
        now: Date
    ) async -> [ScanLogEntry] {
        let messageIDs: [String?]
        if !envelope.allSourceMessageIDsForLog.isEmpty {
            messageIDs = envelope.allSourceMessageIDsForLog.map { Optional($0) }
        } else {
            messageIDs = [envelope.sourceMessageID]
        }

        let primaryID = envelope.sourceMessageID ?? envelope.allSourceMessageIDsForLog.first ?? ""
        var entries: [ScanLogEntry] = []
        entries.reserveCapacity(messageIDs.count)

        for (idx, msgID) in messageIDs.enumerated() {
            let entryRawText = idx == 0 ? envelope.text : "（已合并至主消息 \(primaryID)）"
            let entryImages = idx == 0 ? persistedImagePaths : []
            let entry = makeScanLogEntry(
                envelope: envelope,
                resolvedSender: resolvedSender,
                sourceMessageID: msgID,
                rawText: entryRawText,
                persistedImagePaths: entryImages,
                contentHash: contentHash,
                outcome: outcome,
                reason: reason,
                errorMessage: errorMessage,
                providerName: providerName,
                linkedDealID: linkedDealID,
                stateAction: idx == 0 ? stateAction : nil,
                routingTier: idx == 0 ? routingTier : nil,
                validationTrace: idx == 0 ? validationTrace : [],
                now: now
            )
            entries.append(entry)
        }

        if deduplicateFailed && outcome == .failed {
            for entry in entries {
                try? await repository.upsertDeduplicatedFailedScanLog(entry)
            }
        } else {
            try? await repository.upsertScanLogs(entries)
        }

        return entries
    }

    private func makeScanLogEntry(
        envelope: RawIngestEnvelope,
        resolvedSender: String,
        sourceMessageID: String?,
        rawText: String,
        persistedImagePaths: [String],
        contentHash: String,
        outcome: ScanOutcome,
        reason: String,
        errorMessage: String?,
        providerName: String,
        linkedDealID: UUID?,
        stateAction: OfferDecisionActionKind? = nil,
        routingTier: RoutingTier? = nil,
        validationTrace: [RuleAuditEvent] = [],
        now: Date
    ) -> ScanLogEntry {
        let baseText = envelope.text.isEmpty ? "[图片] \(persistedImagePaths.count) 张" : envelope.text
        let snippet = baseText
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ScanLogEntry(
            timestamp: now,
            messageDate: envelope.receivedAt,
            sourceKind: envelope.sourceKind,
            sender: resolvedSender,
            sourceMessageID: sourceMessageID,
            contentHash: contentHash,
            snippet: String(snippet.prefix(120)),
            rawText: rawText,
            imageFilePaths: persistedImagePaths,
            outcome: outcome,
            aiReason: reason,
            errorMessage: errorMessage,
            providerName: providerName,
            linkedDealID: linkedDealID,
            stateAction: stateAction,
            routingTier: routingTier,
            validationTrace: validationTrace
        )
    }
}
