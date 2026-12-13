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
    public var enableStateMachine: Bool
    public var enableGrayZoneJudge: Bool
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
        enableStateMachine: Bool = false,
        enableGrayZoneJudge: Bool = true,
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
        self.enableStateMachine = enableStateMachine
        self.enableGrayZoneJudge = enableGrayZoneJudge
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
        enableStateMachine: true,
        enableGrayZoneJudge: true,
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
        enableStateMachine: false,
        enableGrayZoneJudge: true,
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
        enableStateMachine: true,
        enableGrayZoneJudge: true,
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
        enableStateMachine: true,
        enableGrayZoneJudge: true,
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
        enableStateMachine: true,
        enableGrayZoneJudge: true,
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
        enableGrayZoneJudge: true,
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

/// Single cross-platform ingestion chokepoint unifying attachment persistence, bare-URL metadata
/// enrichment, user-feedback memory injection, AI extraction, 3-level deduplication (including
/// Level-3 gray-zone LLM adjudication), historical-time campaign auto-completion, persistence,
/// and SQLite scan-log recording across iMessage, WeChat, Quick Import, Remote Inbox, and iOS Share.
public final class IngestionEngine: Sendable {
    public let repository: DealRepository
    public let aiPipeline: any OfferAIPipeline
    public let attachmentStore: AttachmentStore

    public init(
        repository: DealRepository,
        aiPipeline: any OfferAIPipeline,
        attachmentStore: AttachmentStore? = nil
    ) {
        self.repository = repository
        self.aiPipeline = aiPipeline
        self.attachmentStore = attachmentStore ?? repository.attachments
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

        // 2. Bare-URL metadata enrichment when enabled and no image is attached.
        var enrichedText = envelope.text
        var didEnrichBareURL = false
        if options.enableURLMetadataEnrichment,
           persistedImagePaths.isEmpty,
           URLMetadataService.isMostlyBareURL(envelope.text),
           let url = URLMetadataService.extractFirstURL(from: envelope.text) {
            let meta = await URLMetadataService.fetchMetadata(for: url)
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

        // 3. Active-Deal RAG State Machine path for live single-offer channels (iMessage, iOS Share, Remote Inbox, single-card WeChat).
        let shouldRouteViaStateMachine: Bool = {
            guard options.enableStateMachine else { return false }
            if !options.enableMultiOfferSplit { return true }
            if persistedURLs.count >= 2 { return false }
            if (envelope.document?.structuredCardCount ?? 0) >= 2 { return false }
            if IssuerRegistry.extractOrderedURLs(from: enrichedText).count >= 2 { return false }
            return true
        }()
        if shouldRouteViaStateMachine {
            var enrichedEnvelope = envelope
            enrichedEnvelope.text = enrichedText
            enrichedEnvelope.sender = resolvedSender
            enrichedEnvelope.imageURLs = persistedURLs
            var smOptions = options
            smOptions.persistAttachments = false
            var (_, smOutcome) = try await ingestWithStateMachine(
                enrichedEnvelope,
                settings: settings,
                options: smOptions,
                now: now
            )
            smOutcome.didEnrichBareURL = didEnrichBareURL
            return smOutcome
        }

        // 4. Feedback memory injection (top-2 user corrections).
        let feedback: [UserFeedbackExample]
        if options.enableFeedbackMemory {
            feedback = (try? await repository.retrieveFeedbackExamples(for: enrichedText, limit: 2)) ?? []
        } else {
            feedback = []
        }

        // 4. AI Extraction (reusing `precomputedOCR` when supplied so Vision OCR never runs twice).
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

        let results: [DealAnalysisResult]
        if options.enableMultiOfferSplit {
            results = try await aiPipeline.analyzeMultiple(
                input: input,
                settings: settings,
                overrideMode: options.overrideMode,
                precomputedOCR: envelope.precomputedOCR
            )
        } else {
            results = [try await aiPipeline.analyze(
                input: input,
                settings: settings,
                overrideMode: options.overrideMode,
                skipStage1Triage: options.skipStage1Triage,
                precomputedOCR: envelope.precomputedOCR
            )]
        }

        var enrichedEnvelope = envelope
        enrichedEnvelope.text = enrichedText
        enrichedEnvelope.sender = resolvedSender

        var postOptions = options
        postOptions.persistAttachments = false // Already persisted above.

        return await persistAnalyzedResults(
            results,
            envelope: enrichedEnvelope,
            persistedImagePaths: persistedImagePaths,
            settings: settings,
            options: postOptions,
            didEnrichBareURL: didEnrichBareURL,
            now: now
        )
    }

    // MARK: - Post-AI Unified Dedup, Gray-Zone Judge, Auto-Complete & Persistence Chokepoint

    /// Shared post-AI persistence chokepoint used both by `ingest(...)` and by high-throughput
    /// batch TaskGroup pools (iMessage rescan & WeChat historical replay).
    public func persistAnalyzedResults(
        _ results: [DealAnalysisResult],
        envelope: RawIngestEnvelope,
        persistedImagePaths: [String],
        settings: AppSettings,
        options: IngestOptions,
        didEnrichBareURL: Bool = false,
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

            // Level-3 Gray-Zone LLM Adjudication (only when Level-1/2 returns `.unique`).
            if options.enableGrayZoneJudge {
                let preview = DealIngestionPipeline.buildDealItem(
                    from: analyzed,
                    input: itemInput,
                    persistedImagePaths: resolvedImagePaths,
                    contentHashOverride: itemHash,
                    companionSources: envelope.companionSources,
                    now: now
                )
                if case .unique = DeduplicationService.findDuplicate(
                    for: preview,
                    in: activeDeals,
                    now: envelope.receivedAt
                ) {
                    let grayZone = DeduplicationService.findGrayZoneCandidates(
                        for: preview,
                        in: activeDeals,
                        now: envelope.receivedAt
                    )
                    var handledByGrayZone = false
                    for cand in grayZone {
                        let isSame = await aiPipeline.judgeSameOffer(
                            candidate: preview,
                            existing: cand.existing,
                            settings: settings
                        )
                        if isSame {
                            if options.duplicatePolicy == .reportDuplicate {
                                duplicateMatches.append(cand.existing)
                                duplicatePairs.append(IngestDuplicatePair(existing: cand.existing, candidate: preview))
                                primaryLinkedDealID = primaryLinkedDealID ?? cand.existing.id
                                logReasons.append("灰区语义判重命中已有活动：\(cand.existing.title)")
                            } else {
                                let merged = DeduplicationService.merge(incoming: preview, into: cand.existing)
                                let persistedMerged: DealItem
                                if let (hydrated, _) = try? await repository.upsertLocalDeal(
                                    merged,
                                    origin: options.mutationOrigin,
                                    preserveExistingLedger: true
                                ) {
                                    persistedMerged = hydrated
                                } else {
                                    persistedMerged = merged
                                }
                                if let existingIdx = activeDeals.firstIndex(where: { $0.id == cand.existing.id }) {
                                    activeDeals[existingIdx] = persistedMerged
                                }
                                mergedDeals.append(persistedMerged)
                                primaryLinkedDealID = primaryLinkedDealID ?? persistedMerged.id
                                logReasons.append("灰区语义判重已合并到：\(cand.existing.title)")

                                // Ensure gray-zone merges of completion notices never bypass campaign auto-completion.
                                var completionProbe = preview
                                completionProbe.id = persistedMerged.id
                                if let completed = DealIngestionPipeline.autoCompleteMatchingCampaign(
                                    for: completionProbe,
                                    completionHint: analyzed.completedCampaignHint,
                                    isCompletionNotice: analyzed.isCompletionNotice,
                                    deals: &activeDeals,
                                    eventTime: envelope.receivedAt,
                                    now: now
                                ) {
                                    let persistedCompleted: DealItem
                                    if let (hydrated, _) = try? await repository.upsertLocalDeal(
                                        completed,
                                        origin: options.mutationOrigin,
                                        preserveExistingLedger: false
                                    ) {
                                        persistedCompleted = hydrated
                                    } else {
                                        persistedCompleted = completed
                                    }
                                    if let cIdx = activeDeals.firstIndex(where: { $0.id == persistedCompleted.id }) {
                                        activeDeals[cIdx] = persistedCompleted
                                    }
                                    autoCompletedCampaigns.append(persistedCompleted)
                                }
                            }
                            handledByGrayZone = true
                            break
                        }
                    }
                    if handledByGrayZone { continue }
                }
            }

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
        let result = try await aiPipeline.analyze(
            input: input,
            settings: settings,
            overrideMode: overrideMode
        )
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
        let parsed = try await aiPipeline.analyzeProgressUpdate(
            campaign: deal,
            text: text,
            imageURLs: persistedURLs,
            settings: settings
        )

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
            sourceMessageID: envelope.sourceMessageID,
            userHint: envelope.userHint,
            feedbackExamples: feedback,
            document: envelope.document,
            activeDealContexts: activeDeals
        )

        let decisionEnvelope = try await aiPipeline.decide(
            input: input,
            activeDeals: activeDeals,
            settings: settings,
            overrideMode: options.overrideMode,
            precomputedOCR: envelope.precomputedOCR
        )

        var postOptions = options
        postOptions.persistAttachments = false
        let baseHash = envelope.contentHashOverride
            ?? DeduplicationService.contentHash(text: envelope.text, imagePaths: persistedImagePaths)

        switch decisionEnvelope.decision {
        case .reject(_, let reason):
            let logReason = reason.isEmpty ? "状态机判定为非目标优惠" : reason
            let logged = options.recordScanLog
                ? await persistScanLogs(
                    for: envelope,
                    resolvedSender: resolvedSender,
                    persistedImagePaths: persistedImagePaths,
                    contentHash: baseHash,
                    outcome: .notDeal,
                    reason: logReason,
                    errorMessage: nil,
                    providerName: decisionEnvelope.providerName,
                    linkedDealID: nil,
                    stateAction: .reject,
                    routingTier: decisionEnvelope.routingTier,
                    validationTrace: decisionEnvelope.validationTrace,
                    deduplicateFailed: false,
                    now: now
                )
                : []
            return (
                decisionEnvelope,
                IngestOutcome(
                    rejectedReason: logReason,
                    scanLogEntry: logged.first,
                    scanLogEntries: logged,
                    persistedImagePaths: persistedImagePaths,
                    logReason: logReason
                )
            )

        case .createNew(let offer):
            let outcome = await persistAnalyzedResults(
                [offer],
                envelope: envelope,
                persistedImagePaths: persistedImagePaths,
                settings: settings,
                options: postOptions,
                now: now
            )
            return (decisionEnvelope, outcome)

        case .mergeInto(let targetDealID, _, let delta, let fallbackOffer):
            guard var existing = await repository.loadDeal(id: targetDealID) else {
                let outcome = await persistAnalyzedResults(
                    [fallbackOffer],
                    envelope: envelope,
                    persistedImagePaths: persistedImagePaths,
                    settings: settings,
                    options: postOptions,
                    now: now
                )
                return (decisionEnvelope, outcome)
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
            return (
                decisionEnvelope,
                IngestOutcome(
                    mergedDeals: [mergedDeal],
                    scanLogEntry: logged.first,
                    scanLogEntries: logged,
                    persistedImagePaths: persistedImagePaths,
                    logReason: reason,
                    primaryLinkedDealID: mergedDeal.id
                )
            )

        case .progressUpdate(let targetDealID, _, let snapshot):
            guard let existing = await repository.loadDeal(id: targetDealID) else {
                return (decisionEnvelope, IngestOutcome(rejectedReason: "未找到目标追踪活动", persistedImagePaths: persistedImagePaths))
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
            return (
                decisionEnvelope,
                IngestOutcome(
                    mergedDeals: [updatedDeal],
                    scanLogEntry: logged.first,
                    scanLogEntries: logged,
                    persistedImagePaths: persistedImagePaths,
                    logReason: reason,
                    primaryLinkedDealID: updatedDeal.id
                )
            )

        case .completeAndReward(let targetDealID, _, let completionNote, let newReward):
            var insertedRewards: [DealItem] = []
            var autoCompleted: [DealItem] = []

            if let newReward, newReward.isDeal {
                var rewardOptions = postOptions
                rewardOptions.recordScanLog = false
                let rewardOutcome = await persistAnalyzedResults(
                    [newReward],
                    envelope: envelope,
                    persistedImagePaths: persistedImagePaths,
                    settings: settings,
                    options: rewardOptions,
                    now: now
                )
                insertedRewards = rewardOutcome.insertedDeals + rewardOutcome.mergedDeals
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
            return (
                decisionEnvelope,
                IngestOutcome(
                    insertedDeals: insertedRewards,
                    autoCompletedCampaigns: autoCompleted,
                    scanLogEntry: logged.first,
                    scanLogEntries: logged,
                    persistedImagePaths: persistedImagePaths,
                    logReason: reason,
                    primaryLinkedDealID: primaryID
                )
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
