import Foundation

// MARK: - Batch Scanning & Retry Progress / Summary Contracts

public struct BatchIngestProgress: Sendable {
    public let total: Int
    public let skipped: Int
    public let analyzed: Int
    public let newlyFound: Int
    public let failed: Int
    public let consecutiveFailures: Int
    public let lastErrorDescription: String?
    public let newlyLoggedEntries: [ScanLogEntry]

    public var completed: Int { skipped + analyzed }

    public init(
        total: Int,
        skipped: Int,
        analyzed: Int,
        newlyFound: Int,
        failed: Int,
        consecutiveFailures: Int,
        lastErrorDescription: String? = nil,
        newlyLoggedEntries: [ScanLogEntry] = []
    ) {
        self.total = total
        self.skipped = skipped
        self.analyzed = analyzed
        self.newlyFound = newlyFound
        self.failed = failed
        self.consecutiveFailures = consecutiveFailures
        self.lastErrorDescription = lastErrorDescription
        self.newlyLoggedEntries = newlyLoggedEntries
    }
}

public struct BatchIngestSummary: Equatable, Sendable {
    public let total: Int
    public let skipped: Int
    public let analyzed: Int
    public let newlyFound: Int
    public let failed: Int
    public let wasCancelled: Bool

    public init(
        total: Int,
        skipped: Int,
        analyzed: Int,
        newlyFound: Int,
        failed: Int,
        wasCancelled: Bool
    ) {
        self.total = total
        self.skipped = skipped
        self.analyzed = analyzed
        self.newlyFound = newlyFound
        self.failed = failed
        self.wasCancelled = wasCancelled
    }
}

public struct FailedLogRetryProgress: Sendable {
    public let total: Int
    public let completed: Int
    public let resolved: Int
    public let newlyFound: Int
    public let stillFailed: Int
}

public struct FailedLogRetrySummary: Equatable, Sendable {
    public let total: Int
    public let resolved: Int
    public let newlyFound: Int
    public let stillFailed: Int
    public let wasCancelled: Bool
}

// MARK: - IngestionEngine Unified Batch Concurrency Pool

public extension IngestionEngine {
    /// Unified Stage-1 dense batch triage + Stage-2 full extraction concurrency pool for historical
    /// SMS & multi-message backfills.
    ///
    /// - Performs authoritative SQLite skip filtering (`rescanMode`) before dispatching any AI calls.
    /// - Shares all worker slots across Stage-1 triage chunks (with `SemanticFeedbackStore` FN-rescue
    ///   injection) and Stage-2 extractions with zero head-of-line blocking, prioritizing Stage-2 so
    ///   discovered offers stream to the UI immediately.
    /// - Supports cooperative pause/resume (`isPaused`) and Swift structured cancellation (`Task.isCancelled`).
    func ingestBatch(
        _ envelopes: [RawIngestEnvelope],
        rescanMode: RescanMode,
        settings: AppSettings,
        fallbackProviderName: String = "",
        isPaused: @escaping @Sendable () async -> Bool = { false },
        onProgress: @escaping @Sendable (BatchIngestProgress) async -> Void = { _ in }
    ) async -> BatchIngestSummary {
        guard !envelopes.isEmpty else {
            return BatchIngestSummary(total: 0, skipped: 0, analyzed: 0, newlyFound: 0, failed: 0, wasCancelled: false)
        }

        // 1. Authoritative SQLite skip filter spanning all deals + non-failed scan logs.
        let persistedProcessed = await repository.loadProcessedNonFailedKeys()
        let dealKeys = await repository.loadDealDeduplicationKeys()
        let dealMessageIDs = dealKeys.messageIDs
        let dealHashes = dealKeys.contentHashes

        var toAnalyze: [RawIngestEnvelope] = []
        var skippedCount = 0
        for env in envelopes {
            let paths = env.imageURLs.map(\.path)
            let hash = env.contentHashOverride ?? DeduplicationService.contentHash(text: env.text, imagePaths: paths)
            let msgID = env.sourceMessageID ?? ""
            let inDeals = (!msgID.isEmpty && dealMessageIDs.contains(msgID)) || dealHashes.contains(hash)
            let inProcessedLogs = (!msgID.isEmpty && persistedProcessed.messageIDs.contains(msgID)) || persistedProcessed.contentHashes.contains(hash)
            let shouldSkip: Bool = switch rescanMode {
            case .unscannedAndFailed: inDeals || inProcessedLogs
            case .includeNotDeals: inDeals
            case .full: false
            }
            if shouldSkip {
                skippedCount += 1
            } else {
                toAnalyze.append(env)
            }
        }

        await onProgress(BatchIngestProgress(
            total: envelopes.count,
            skipped: skippedCount,
            analyzed: 0,
            newlyFound: 0,
            failed: 0,
            consecutiveFailures: 0
        ))

        guard !toAnalyze.isEmpty else {
            return BatchIngestSummary(
                total: envelopes.count,
                skipped: skippedCount,
                analyzed: 0,
                newlyFound: 0,
                failed: 0,
                wasCancelled: Task.isCancelled
            )
        }

        let maxConcurrency: Int = switch settings.aiEngineMode {
        case .appleOnDevice: 2
        case .applePCC: 3
        case .cloudAPI: settings.clampedCloudConcurrency
        }

        var foundCount = 0
        var analyzedCount = 0
        var failedCount = 0
        var consecutiveFailures = 0
        var lastProgressFlush = Date.distantPast

        let feedbackStore = SemanticFeedbackStore(repository: repository)
        let pipeline = self.aiPipeline
        let totalCount = envelopes.count

        func waitWhilePaused() async -> Bool {
            if Task.isCancelled { return true }
            while await isPaused() {
                if Task.isCancelled { return true }
                try? await Task.sleep(for: .milliseconds(200))
            }
            return Task.isCancelled
        }

        let retriever = ActiveDealContextRetriever(repository: repository)

        func commitDecision(
            _ result: Result<OfferDecisionEnvelope, Error>,
            for envelope: RawIngestEnvelope
        ) async -> (found: Bool, errorText: String?, logs: [ScanLogEntry]) {
            switch result {
            case .success(let decisionEnvelope):
                let opts = IngestOptions(
                    enableURLMetadataEnrichment: false,
                    enableMultiOfferSplit: false,
                    enableFeedbackMemory: false,
                    duplicatePolicy: .mergeIntoExisting,
                    persistAttachments: true,
                    recordScanLog: true,
                    skipStage1Triage: true,
                    mutationOrigin: .localIngestion,
                    notifyUser: false,
                    fallbackProviderName: fallbackProviderName
                )
                let outcome = await commitDecisions(
                    [decisionEnvelope],
                    envelope: envelope,
                    persistedImagePaths: [],
                    settings: settings,
                    options: opts
                )
                return (!outcome.insertedDeals.isEmpty, nil, outcome.scanLogEntries)

            case .failure(let err):
                let entry = await recordFailedScanLog(
                    for: envelope,
                    persistedImagePaths: envelope.imageURLs.map(\.path),
                    errorDescription: err.localizedDescription,
                    providerName: fallbackProviderName
                )
                return (false, err.localizedDescription, [entry])
            }
        }

        if settings.aiEngineMode == .appleOnDevice || settings.aiEngineMode == .cloudAPI {
            enum BatchPoolEvent: Sendable {
                case triageCompleted(
                    rejected: [RawIngestEnvelope],
                    hits: [RawIngestEnvelope],
                    failures: [(RawIngestEnvelope, Error)]
                )
                case extractionCompleted(RawIngestEnvelope, Result<OfferDecisionEnvelope, Error>)
            }

            let isCloudMode = (settings.aiEngineMode == .cloudAPI)
            let batchMaxCount = isCloudMode ? settings.clampedCloudBatchSize : 6
            let batchMaxChars = isCloudMode ? settings.cloudBatchMaxChars : 1200

            let textOnly = toAnalyze.filter { $0.imageURLs.isEmpty }
            let imageItems = toAnalyze.filter { !$0.imageURLs.isEmpty }
            // Bucket text-only messages by `ChannelProfile` before dense chunking so every triage batch
            // compiles a single channel-specialized static prompt with 100% KV prefix cache hits.
            let triageChunks: [(ChannelProfile, [RawIngestEnvelope])] = ChannelProfile.allCases.flatMap { profile in
                let bucket = textOnly.filter { $0.channelProfile == profile }
                guard !bucket.isEmpty else { return [(ChannelProfile, [RawIngestEnvelope])]() }
                return TriageBatchChunker.makeDenseChunks(
                    items: bucket,
                    maxCount: batchMaxCount,
                    maxChars: batchMaxChars,
                    textLength: { $0.text.count }
                ).map { (profile, $0) }
            }

            await withTaskGroup(of: BatchPoolEvent.self) { group in
                var nextChunkIndex = 0
                var pendingStage2: [RawIngestEnvelope] = imageItems
                var activeTasks = 0

                func enqueueExtraction(_ env: RawIngestEnvelope, into group: inout TaskGroup<BatchPoolEvent>) {
                    activeTasks += 1
                    group.addTask {
                        let ocrHint = env.precomputedOCR?.ocrText ?? env.document?.combinedOCRText ?? ""
                        let activeDeals = await retriever.retrieveTopCandidates(
                            sender: env.resolvedSender,
                            text: env.text,
                            ocrText: ocrHint,
                            receivedAt: env.receivedAt,
                            limit: 4
                        )
                        let input = DealAnalysisInput(
                            sender: env.resolvedSender,
                            text: env.text,
                            imageURLs: env.imageURLs,
                            receivedAt: env.receivedAt,
                            sourceKind: env.sourceKind,
                            channelProfile: env.channelProfile,
                            sourceMessageID: env.sourceMessageID,
                            userHint: env.userHint,
                            document: env.document,
                            activeDealContexts: activeDeals
                        )
                        do {
                            let envResult = try await pipeline.decide(
                                input: input,
                                activeDeals: activeDeals,
                                scope: .automatic,
                                settings: settings,
                                overrideMode: nil,
                                precomputedOCR: env.precomputedOCR
                            )
                            return .extractionCompleted(env, .success(envResult))
                        } catch {
                            return .extractionCompleted(env, .failure(error))
                        }
                    }
                }

                func enqueueTriageChunk(
                    profile: ChannelProfile,
                    chunk: [RawIngestEnvelope],
                    into group: inout TaskGroup<BatchPoolEvent>
                ) {
                    activeTasks += 1
                    group.addTask {
                        let triageItems = chunk.map { (sender: $0.resolvedSender, text: $0.text) }
                        let recallExamples = (try? await feedbackStore.retrieveTriageRecallExamples(
                            for: chunk.map(\.text),
                            limit: 2
                        )) ?? []
                        let verdicts = await pipeline.triageChunk(
                            items: triageItems,
                            settings: settings,
                            overrideMode: nil,
                            recallExamples: recallExamples,
                            channelProfile: profile
                        ).results

                        var rejected: [RawIngestEnvelope] = []
                        var hits: [RawIngestEnvelope] = []
                        var failures: [(RawIngestEnvelope, Error)] = []
                        for (env, verdict) in zip(chunk, verdicts) {
                            switch verdict {
                            case .success(false): rejected.append(env)
                            case .success(true): hits.append(env)
                            case .failure(let err): failures.append((env, err))
                            }
                        }
                        return .triageCompleted(rejected: rejected, hits: hits, failures: failures)
                    }
                }

                func fillPool(into group: inout TaskGroup<BatchPoolEvent>) {
                    while activeTasks < maxConcurrency {
                        if !pendingStage2.isEmpty {
                            let nextEnv = pendingStage2.removeFirst()
                            enqueueExtraction(nextEnv, into: &group)
                        } else if nextChunkIndex < triageChunks.count {
                            let (profile, chunk) = triageChunks[nextChunkIndex]
                            nextChunkIndex += 1
                            enqueueTriageChunk(profile: profile, chunk: chunk, into: &group)
                        } else {
                            break
                        }
                    }
                }

                fillPool(into: &group)

                while let event = await group.next() {
                    activeTasks -= 1
                    var foundNewDeal = false
                    var lastErr: String?
                    var freshLogs: [ScanLogEntry] = []

                    switch event {
                    case .triageCompleted(let rejected, let hits, let failures):
                        if !rejected.isEmpty || !hits.isEmpty {
                            consecutiveFailures = 0
                        }
                        if !rejected.isEmpty {
                            analyzedCount += rejected.count
                            let now = Date()
                            let rejectedLogs: [ScanLogEntry] = rejected.map { env in
                                let paths = env.imageURLs.map(\.path)
                                let baseText = env.text.isEmpty ? "[图片] \(paths.count) 张" : env.text
                                let snippet = baseText.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                                return ScanLogEntry(
                                    timestamp: now,
                                    messageDate: env.receivedAt,
                                    sourceKind: env.sourceKind,
                                    sender: env.resolvedSender,
                                    sourceMessageID: env.sourceMessageID,
                                    contentHash: env.contentHashOverride ?? DeduplicationService.contentHash(text: env.text, imagePaths: paths),
                                    snippet: String(snippet.prefix(120)),
                                    rawText: env.text,
                                    imageFilePaths: paths,
                                    outcome: .notDeal,
                                    aiReason: "批量快筛判定为非目标优惠",
                                    errorMessage: nil,
                                    providerName: fallbackProviderName,
                                    linkedDealID: nil,
                                    stateAction: .reject
                                )
                            }
                            try? await repository.upsertScanLogs(rejectedLogs)
                            freshLogs.append(contentsOf: rejectedLogs)
                        }
                        for (env, err) in failures {
                            analyzedCount += 1
                            failedCount += 1
                            consecutiveFailures += 1
                            lastErr = err.localizedDescription
                            let entry = await recordFailedScanLog(
                                for: env,
                                persistedImagePaths: env.imageURLs.map(\.path),
                                errorDescription: err.localizedDescription,
                                providerName: fallbackProviderName
                            )
                            freshLogs.append(entry)
                        }
                        if !hits.isEmpty {
                            pendingStage2.append(contentsOf: hits)
                        }

                    case .extractionCompleted(let env, let result):
                        analyzedCount += 1
                        switch result {
                        case .success: consecutiveFailures = 0
                        case .failure:
                            failedCount += 1
                            consecutiveFailures += 1
                        }
                        let committed = await commitDecision(result, for: env)
                        if committed.found {
                            foundCount += 1
                            foundNewDeal = true
                        }
                        if let e = committed.errorText { lastErr = e }
                        freshLogs.append(contentsOf: committed.logs)
                    }

                    let now = Date()
                    if foundNewDeal || !freshLogs.isEmpty || now.timeIntervalSince(lastProgressFlush) >= 0.25 || (skippedCount + analyzedCount) == totalCount {
                        await onProgress(BatchIngestProgress(
                            total: totalCount,
                            skipped: skippedCount,
                            analyzed: analyzedCount,
                            newlyFound: foundCount,
                            failed: failedCount,
                            consecutiveFailures: consecutiveFailures,
                            lastErrorDescription: lastErr,
                            newlyLoggedEntries: freshLogs
                        ))
                        lastProgressFlush = now
                    }

                    if await waitWhilePaused() {
                        group.cancelAll()
                        break
                    }
                    fillPool(into: &group)
                    await Task.yield()
                }
            }
        } else {
            // Apple PCC direct Stage-2 sliding pool.
            await withTaskGroup(of: (RawIngestEnvelope, Result<OfferDecisionEnvelope, Error>).self) { group in
                var nextIndex = 0
                func enqueueNext(into group: inout TaskGroup<(RawIngestEnvelope, Result<OfferDecisionEnvelope, Error>)>) {
                    guard nextIndex < toAnalyze.count else { return }
                    let env = toAnalyze[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let ocrHint = env.precomputedOCR?.ocrText ?? env.document?.combinedOCRText ?? ""
                        let activeDeals = await retriever.retrieveTopCandidates(
                            sender: env.resolvedSender,
                            text: env.text,
                            ocrText: ocrHint,
                            receivedAt: env.receivedAt,
                            limit: 4
                        )
                        let input = DealAnalysisInput(
                            sender: env.resolvedSender,
                            text: env.text,
                            imageURLs: env.imageURLs,
                            receivedAt: env.receivedAt,
                            sourceKind: env.sourceKind,
                            channelProfile: env.channelProfile,
                            sourceMessageID: env.sourceMessageID,
                            userHint: env.userHint,
                            document: env.document,
                            activeDealContexts: activeDeals
                        )
                        do {
                            let res = try await pipeline.decide(
                                input: input,
                                activeDeals: activeDeals,
                                scope: .automatic,
                                settings: settings,
                                overrideMode: nil,
                                precomputedOCR: env.precomputedOCR
                            )
                            return (env, .success(res))
                        } catch {
                            return (env, .failure(error))
                        }
                    }
                }

                for _ in 0..<min(maxConcurrency, toAnalyze.count) {
                    enqueueNext(into: &group)
                }

                while let (env, result) = await group.next() {
                    analyzedCount += 1
                    switch result {
                    case .success: consecutiveFailures = 0
                    case .failure:
                        failedCount += 1
                        consecutiveFailures += 1
                    }
                    let committed = await commitDecision(result, for: env)
                    if committed.found { foundCount += 1 }

                    let now = Date()
                    if committed.found || now.timeIntervalSince(lastProgressFlush) >= 0.25 || (skippedCount + analyzedCount) == totalCount {
                        await onProgress(BatchIngestProgress(
                            total: totalCount,
                            skipped: skippedCount,
                            analyzed: analyzedCount,
                            newlyFound: foundCount,
                            failed: failedCount,
                            consecutiveFailures: consecutiveFailures,
                            lastErrorDescription: committed.errorText,
                            newlyLoggedEntries: committed.logs
                        ))
                        lastProgressFlush = now
                    }

                    if await waitWhilePaused() {
                        group.cancelAll()
                        break
                    }
                    enqueueNext(into: &group)
                }
            }
        }

        return BatchIngestSummary(
            total: totalCount,
            skipped: skippedCount,
            analyzed: analyzedCount,
            newlyFound: foundCount,
            failed: failedCount,
            wasCancelled: Task.isCancelled
        )
    }

    /// Retries a list of `.failed` `ScanLogEntry` rows concurrently through `aiPipeline`, persisting
    /// recovered offers and updating each `ScanLogEntry` row in SQLite.
    func retryFailedScanLogs(
        _ targets: [ScanLogEntry],
        settings: AppSettings,
        onProgress: @escaping @Sendable (FailedLogRetryProgress) async -> Void = { _ in }
    ) async -> FailedLogRetrySummary {
        guard !targets.isEmpty else {
            return FailedLogRetrySummary(total: 0, resolved: 0, newlyFound: 0, stillFailed: 0, wasCancelled: false)
        }

        let pipeline = self.aiPipeline
        let retriever = ActiveDealContextRetriever(repository: repository)
        let maxConcurrency: Int = switch settings.aiEngineMode {
        case .appleOnDevice: 2
        case .applePCC: 3
        case .cloudAPI: min(12, settings.clampedCloudConcurrency)
        }

        var resolvedCount = 0
        var newlyFoundCount = 0
        var stillFailedCount = 0
        var completedCount = 0

        await withTaskGroup(of: (ScanLogEntry, Result<OfferDecisionEnvelope, Error>).self) { group in
            var nextIdx = 0
            func enqueueNext(into group: inout TaskGroup<(ScanLogEntry, Result<OfferDecisionEnvelope, Error>)>) {
                guard nextIdx < targets.count else { return }
                let entry = targets[nextIdx]
                nextIdx += 1
                group.addTask {
                    let activeDeals = await retriever.retrieveTopCandidates(
                        sender: entry.sender,
                        text: entry.rawText,
                        receivedAt: entry.effectiveMessageDate,
                        limit: 4
                    )
                    let input = DealAnalysisInput(
                        sender: entry.sender,
                        text: entry.rawText,
                        imageURLs: entry.imageFilePaths.map { URL(fileURLWithPath: $0) },
                        receivedAt: entry.effectiveMessageDate,
                        sourceKind: entry.sourceKind,
                        sourceMessageID: entry.sourceMessageID,
                        activeDealContexts: activeDeals
                    )
                    do {
                        let res = try await pipeline.decide(
                            input: input,
                            activeDeals: activeDeals,
                            scope: .automatic,
                            settings: settings,
                            overrideMode: nil,
                            precomputedOCR: nil
                        )
                        return (entry, .success(res))
                    } catch {
                        return (entry, .failure(error))
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, targets.count) {
                enqueueNext(into: &group)
            }

            while let (entry, outcome) = await group.next() {
                completedCount += 1
                var updated = entry
                switch outcome {
                case .success(let decisionEnvelope):
                    resolvedCount += 1
                    updated.errorMessage = nil
                    updated.providerName = decisionEnvelope.providerName
                    updated.routingTier = decisionEnvelope.routingTier
                    updated.validationTrace = decisionEnvelope.validationTrace
                    updated.stateAction = decisionEnvelope.decision.actionKind

                    if case .reject(_, let reason) = decisionEnvelope.decision {
                        updated.aiReason = reason
                        updated.outcome = .notDeal
                    } else {
                        let envelope = RawIngestEnvelope(
                            sender: entry.sender,
                            text: entry.rawText,
                            imageURLs: entry.imageFilePaths.map { URL(fileURLWithPath: $0) },
                            receivedAt: entry.effectiveMessageDate,
                            sourceKind: entry.sourceKind,
                            sourceMessageID: entry.sourceMessageID
                        )
                        let retryOptions = IngestOptions(
                            enableURLMetadataEnrichment: false,
                            enableMultiOfferSplit: false,
                            enableFeedbackMemory: false,
                            duplicatePolicy: .mergeIntoExisting,
                            persistAttachments: true,
                            recordScanLog: false,
                            skipStage1Triage: true,
                            mutationOrigin: .localIngestion,
                            notifyUser: false,
                            fallbackProviderName: decisionEnvelope.providerName
                        )
                        let ingested = await commitDecisions(
                            [decisionEnvelope],
                            envelope: envelope,
                            persistedImagePaths: entry.imageFilePaths,
                            settings: settings,
                            options: retryOptions
                        )
                        newlyFoundCount += ingested.insertedDeals.count
                        updated.aiReason = ingested.logReason.isEmpty ? decisionEnvelope.asDealAnalysisResult.reason : ingested.logReason
                        updated.linkedDealID = ingested.primaryLinkedDealID
                        if !ingested.persistedImagePaths.isEmpty {
                            updated.imageFilePaths = ingested.persistedImagePaths
                        }
                        updated.outcome = .archived
                    }
                    try? await repository.upsertScanLog(updated)

                case .failure(let err):
                    stillFailedCount += 1
                    updated.errorMessage = err.localizedDescription
                    try? await repository.upsertScanLog(updated)
                }

                await onProgress(FailedLogRetryProgress(
                    total: targets.count,
                    completed: completedCount,
                    resolved: resolvedCount,
                    newlyFound: newlyFoundCount,
                    stillFailed: stillFailedCount
                ))
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                enqueueNext(into: &group)
            }
        }

        return FailedLogRetrySummary(
            total: targets.count,
            resolved: resolvedCount,
            newlyFound: newlyFoundCount,
            stillFailed: stillFailedCount,
            wasCancelled: Task.isCancelled
        )
    }
}
