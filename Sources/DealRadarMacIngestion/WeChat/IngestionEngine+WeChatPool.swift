import DealRadarCore
import Foundation

// MARK: - WeChat Bundle & Replay Progress / Summary Contracts

public enum WeChatBundleOutcome: Sendable {
    case foundDeal([DealItem])
    case skipped
    case analyzedNoDeal
    case failed
}

public struct WeChatReplayProgress: Sendable {
    public let totalBundles: Int
    public let completedBundles: Int
    public let newlyFound: Int
    public let skipped: Int
    public let failed: Int
    public let statusLabel: String?
    public let didRecordScanLogs: Bool

    public init(
        totalBundles: Int,
        completedBundles: Int,
        newlyFound: Int,
        skipped: Int,
        failed: Int,
        statusLabel: String? = nil,
        didRecordScanLogs: Bool = false
    ) {
        self.totalBundles = totalBundles
        self.completedBundles = completedBundles
        self.newlyFound = newlyFound
        self.skipped = skipped
        self.failed = failed
        self.statusLabel = statusLabel
        self.didRecordScanLogs = didRecordScanLogs
    }
}

public struct WeChatReplaySummary: Equatable, Sendable {
    public let totalBundles: Int
    public let found: Int
    public let skipped: Int
    public let failed: Int
    public let wasCancelled: Bool

    public init(
        totalBundles: Int,
        found: Int,
        skipped: Int,
        failed: Int,
        wasCancelled: Bool
    ) {
        self.totalBundles = totalBundles
        self.found = found
        self.skipped = skipped
        self.failed = failed
        self.wasCancelled = wasCancelled
    }
}

// MARK: - Internal Concurrency Pool Types

private struct PrecomputedWeChatOCRResult: Sendable {
    let bundleID: String
    let persistedPaths: [String]
    let ocrText: String
    let qrCodes: [DetectedQRCode]
    let analyzedImages: [AnalyzedPosterImage]
    let combinedTriageText: String
    let rejectedAsNoise: Bool
}

private enum WeChatPreparedExtraction: Sendable {
    case skipped
    case stage1Rejected(input: DealAnalysisInput, contentHash: String, persistedPaths: [String])
    case analyzed(input: DealAnalysisInput, contentHash: String, persistedPaths: [String], results: [DealAnalysisResult])
    case stateMachineCommitted(WeChatBundleOutcome)
    case failed(input: DealAnalysisInput, contentHash: String, persistedPaths: [String], errorDescription: String)
}

private func summarizeAnalyzedPosters(
    _ images: [AnalyzedPosterImage]
) -> (ocrText: String, qrCodes: [DetectedQRCode]) {
    let ocrText = images
        .map { $0.renderedText.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n---\n")
    var seen = Set<String>()
    var qrs: [DetectedQRCode] = []
    for img in images {
        for qr in img.qrCodes where !qr.payload.isEmpty && seen.insert(qr.payload).inserted {
            qrs.append(qr.asDetectedQRCode)
        }
    }
    return (ocrText, qrs)
}

private func remapAnalyzedPosterImages(
    _ images: [AnalyzedPosterImage],
    pathMap: [String: String]
) -> [AnalyzedPosterImage] {
    images.map { img in
        let mappedImgPath = pathMap[img.imagePath] ?? img.imagePath
        let mappedQRs = img.qrCodes.map { qr in
            SpatialQRCode(
                payload: qr.payload,
                box: qr.box,
                imagePath: pathMap[qr.imagePath] ?? mappedImgPath
            )
        }
        let mappedRegions = img.regions.map { region in
            PosterLayoutRegion(
                index: region.index,
                boundingBox: region.boundingBox,
                lines: region.lines,
                formattedText: region.formattedText,
                boundQRCodes: region.boundQRCodes.map { qr in
                    SpatialQRCode(
                        payload: qr.payload,
                        box: qr.box,
                        imagePath: pathMap[qr.imagePath] ?? mappedImgPath
                    )
                },
                detectedIssuer: region.detectedIssuer
            )
        }
        return AnalyzedPosterImage(
            imagePath: mappedImgPath,
            rawTextBoxes: img.rawTextBoxes,
            qrCodes: mappedQRs,
            regions: mappedRegions,
            renderedText: img.renderedText,
            droppedNoiseBoxCount: img.droppedNoiseBoxCount
        )
    }
}

private enum WeChatReplayPoolEvent: Sendable {
    case triageCompleted(rejected: [WeChatMessageBundle], hits: [WeChatMessageBundle], failures: [(WeChatMessageBundle, String)])
    case extractionCompleted(WeChatMessageBundle, WeChatPreparedExtraction, isLocalImageLane: Bool)
}

// MARK: - IngestionEngine WeChat Incremental & Historical Replay Pool

public extension IngestionEngine {

    /// Processes a single WeChat context bundle (incremental watcher or direct replay item):
    /// SQLite skip check, on-demand `.dat` image decode + 2-case local noise pre-filter before touching
    /// `AttachmentStore`, Stage-1 triage with `SemanticFeedbackStore` FN-rescue injection, multi-offer /
    /// single-offer extraction, and unified post-AI persistence + multi-message scan logging.
    func ingestWeChatBundle(
        _ bundle: WeChatMessageBundle,
        account: WeChatAccountCandidate?,
        weChatConfig: WeChatSyncConfig,
        reader: WeChatDatabaseReader,
        rescanMode: RescanMode,
        settings: AppSettings,
        fallbackProviderName: String = "",
        skipStage1AlreadyPassed: Bool = false,
        notifyUser: Bool = false,
        deduplicateFailedLog: Bool = true
    ) async -> WeChatBundleOutcome {
        let extraction = await extractWeChatBundleConcurrently(
            bundle,
            account: account,
            weChatConfig: weChatConfig,
            rescanMode: rescanMode,
            skipStage1AlreadyPassed: skipStage1AlreadyPassed,
            enableStateMachine: IngestOptions.wechatBundle.enableStateMachine,
            notifyUser: notifyUser,
            fallbackProviderName: fallbackProviderName,
            settings: settings,
            reader: reader
        )
        return await finalizeWeChatBundleExtraction(
            bundle: bundle,
            extraction: extraction,
            settings: settings,
            fallbackProviderName: fallbackProviderName,
            notifyUser: notifyUser,
            deduplicateFailedLog: deduplicateFailedLog
        )
    }

    /// Runs the full historical WeChat replay pipeline across a batch of decoded messages:
    /// - Mode-adaptive context bundling (`bundleForOnDeviceAI` for 3B vs full burst `bundle` for 35B/Cloud),
    /// - Authoritative SQLite skip filtering across all constituent `sourceMessageID`s + text hash,
    /// - Single-pass local Vision OCR + 2-case group noise pre-filter under `ocrTextOnlyToCloud`,
    /// - Continuous dual-lane sliding `TaskGroup` pool (primary lane for Stage-1 dense triage + recall
    ///   injection + Stage-2 extraction; dedicated 2-way ANE lane for `routeImagesToLocalAI`),
    /// - Out-of-order safe per-talker `WeChatSyncCursor` advancement strictly below any failed bundle's `sortSeq`.
    func ingestWeChatReplay(
        messages: [WeChatDecodedMessage],
        account: WeChatAccountCandidate?,
        accountID: String,
        weChatConfig: WeChatSyncConfig,
        reader: WeChatDatabaseReader,
        rescanMode: RescanMode,
        settings: AppSettings,
        fallbackProviderName: String = "",
        isPaused: @escaping @Sendable () async -> Bool = { false },
        onProgress: @escaping @Sendable (WeChatReplayProgress) async -> Void = { _ in }
    ) async -> WeChatReplaySummary {
        guard !messages.isEmpty else {
            return WeChatReplaySummary(totalBundles: 0, found: 0, skipped: 0, failed: 0, wasCancelled: false)
        }

        let bundles = settings.aiEngineMode == .appleOnDevice
            ? WeChatMessageBundler.bundleForOnDeviceAI(messages)
            : WeChatMessageBundler.bundle(messages)

        await onProgress(WeChatReplayProgress(
            totalBundles: bundles.count,
            completedBundles: 0,
            newlyFound: 0,
            skipped: 0,
            failed: 0,
            statusLabel: "已将 \(messages.count) 条微信消息聚合为 \(bundles.count) 组会话上下文…"
        ))

        let dealKeys = await repository.loadDealDeduplicationKeys()
        let logKeys = await repository.loadProcessedNonFailedKeys()
        var pendingBundles: [WeChatMessageBundle] = []
        var skipped = 0
        var completed = 0

        for bundle in bundles {
            let allInDeals = bundle.allSourceMessageIDs.allSatisfy { dealKeys.messageIDs.contains($0) }
            let allInLogs = bundle.allSourceMessageIDs.allSatisfy { logKeys.messageIDs.contains($0) }
            let textHash = !bundle.hasImages
                ? DeduplicationService.contentHash(text: bundle.canonicalContentForHash, imagePaths: [])
                : ""
            let inDeals = allInDeals || (!textHash.isEmpty && dealKeys.contentHashes.contains(textHash))
            let inLogs = allInLogs || (!textHash.isEmpty && logKeys.contentHashes.contains(textHash))
            let shouldSkip: Bool = switch rescanMode {
            case .unscannedAndFailed: inDeals || inLogs
            case .includeNotDeals: inDeals
            case .full: false
            }
            if shouldSkip {
                skipped += 1
                completed += 1
            } else {
                pendingBundles.append(bundle)
            }
        }

        await onProgress(WeChatReplayProgress(
            totalBundles: bundles.count,
            completedBundles: completed,
            newlyFound: 0,
            skipped: skipped,
            failed: 0
        ))

        guard !pendingBundles.isEmpty else {
            return WeChatReplaySummary(
                totalBundles: bundles.count,
                found: 0,
                skipped: skipped,
                failed: 0,
                wasCancelled: Task.isCancelled
            )
        }

        let isCloudMode = settings.aiEngineMode == .cloudAPI
        let useOCRTextOnlyToCloud = isCloudMode && settings.cloudVisionStrategy == .ocrTextOnlyToCloud
        let useDedicatedLocalImageLane = isCloudMode && settings.cloudVisionStrategy == .routeImagesToLocalAI
        let primaryMaxConcurrency = isCloudMode ? settings.clampedCloudConcurrency : 2
        let localImageMaxConcurrency = 2
        let batchMaxCount = isCloudMode ? settings.clampedCloudBatchSize : 6
        let batchMaxChars = isCloudMode ? settings.cloudBatchMaxChars : 1100

        let textOnlyBundles = pendingBundles.filter { !$0.hasImages }
        let imageBundles = pendingBundles.filter(\.hasImages)

        var precomputedTriageOCRByBundleID: [String: String] = [:]
        var precomputedOCRTupleByBundleID: [String: (ocrText: String, qrCodes: [DetectedQRCode])] = [:]
        var precomputedAnalyzedImagesByBundleID: [String: [AnalyzedPosterImage]] = [:]
        var precomputedPathsByBundleID: [String: [String]] = [:]
        var noiseRejectedBundleIDs = Set<String>()

        if useOCRTextOnlyToCloud && !imageBundles.isEmpty {
            await onProgress(WeChatReplayProgress(
                totalBundles: bundles.count,
                completedBundles: completed,
                newlyFound: 0,
                skipped: skipped,
                failed: 0,
                statusLabel: "正在对 \(imageBundles.count) 组含图消息进行本地 Vision OCR 与噪音预筛…"
            ))
            let repo = self.repository
            let pipeline = self.aiPipeline
            await withTaskGroup(of: PrecomputedWeChatOCRResult.self) { ocrGroup in
                for bundle in imageBundles {
                    ocrGroup.addTask {
                        var decodedPayloads: [Data] = []
                        for imgMsg in bundle.imageMessages {
                            let imgData: Data?
                            if let existingPath = imgMsg.decodedImagePath {
                                imgData = try? Data(contentsOf: URL(fileURLWithPath: existingPath))
                                try? FileManager.default.removeItem(atPath: existingPath)
                            } else if let account {
                                imgData = await reader.decodeImageData(for: imgMsg, account: account, config: weChatConfig)
                            } else {
                                imgData = nil
                            }
                            if let imgData {
                                decodedPayloads.append(imgData)
                            }
                        }
                        guard !decodedPayloads.isEmpty else {
                            return PrecomputedWeChatOCRResult(
                                bundleID: bundle.primaryMessageID,
                                persistedPaths: [],
                                ocrText: "",
                                qrCodes: [],
                                analyzedImages: [],
                                combinedTriageText: "",
                                rejectedAsNoise: false
                            )
                        }

                        let scratchDir = FileManager.default.temporaryDirectory
                            .appendingPathComponent("dealradar-wx-ocr-\(UUID().uuidString)", isDirectory: true)
                        try? FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
                        defer { try? FileManager.default.removeItem(at: scratchDir) }

                        var scratchURLs: [URL] = []
                        var dataByScratchPath: [String: Data] = [:]
                        for (idx, data) in decodedPayloads.enumerated() {
                            let tmpURL = scratchDir.appendingPathComponent("img_\(idx).bin")
                            if (try? data.write(to: tmpURL, options: .atomic)) != nil {
                                scratchURLs.append(tmpURL)
                                dataByScratchPath[tmpURL.path] = data
                            }
                        }
                        guard !scratchURLs.isEmpty else {
                            return PrecomputedWeChatOCRResult(
                                bundleID: bundle.primaryMessageID,
                                persistedPaths: [],
                                ocrText: "",
                                qrCodes: [],
                                analyzedImages: [],
                                combinedTriageText: "",
                                rejectedAsNoise: false
                            )
                        }

                        let analyzedPosters = await pipeline.analyzePosterImages(from: scratchURLs)
                        let (rawOCR, qrs) = summarizeAnalyzedPosters(analyzedPosters)
                        let ocr = rawOCR.trimmingCharacters(in: .whitespacesAndNewlines)

                        let shouldPreFilter = WeChatMessageBundler.shouldRunLocalGroupImagePreFilter(
                            talkerCategory: bundle.talkerCategory,
                            settings: settings
                        )
                        if shouldPreFilter {
                            let imgKind = WeChatMessageBundler.classifyImageRelevance(
                                ocrText: ocr,
                                qrPayloads: qrs.map(\.payload)
                            )
                            if imgKind == .noise {
                                let textWithoutImgMarker = bundle.messages
                                    .filter { $0.imageMD5 == nil && $0.decodedImagePath == nil }
                                    .map(\.formattedForAI)
                                    .joined(separator: "\n")
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                if textWithoutImgMarker.isEmpty || bundle.messages.count == 1 {
                                    return PrecomputedWeChatOCRResult(
                                        bundleID: bundle.primaryMessageID,
                                        persistedPaths: [],
                                        ocrText: ocr,
                                        qrCodes: [],
                                        analyzedImages: [],
                                        combinedTriageText: "",
                                        rejectedAsNoise: true
                                    )
                                }
                                return PrecomputedWeChatOCRResult(
                                    bundleID: bundle.primaryMessageID,
                                    persistedPaths: [],
                                    ocrText: "",
                                    qrCodes: [],
                                    analyzedImages: [],
                                    combinedTriageText: "",
                                    rejectedAsNoise: false
                                )
                            }
                        }

                        var persistedPaths: [String] = []
                        var seen = Set<String>()
                        var scratchToPersisted: [String: String] = [:]
                        for tmpURL in scratchURLs {
                            if let data = dataByScratchPath[tmpURL.path],
                               let stored = try? await repo.attachments.ingestImageData(data) {
                                scratchToPersisted[tmpURL.path] = stored.fileURL.path
                                if seen.insert(stored.fileURL.path).inserted {
                                    persistedPaths.append(stored.fileURL.path)
                                }
                            }
                        }
                        let remappedAnalyzed = remapAnalyzedPosterImages(analyzedPosters, pathMap: scratchToPersisted)
                        let remappedQRs = qrs.map { qr in
                            DetectedQRCode(
                                payload: qr.payload,
                                imagePath: scratchToPersisted[qr.imagePath] ?? qr.imagePath
                            )
                        }
                        var combined = ocr
                        if !remappedQRs.isEmpty {
                            combined += "\n【二维码】" + remappedQRs.map(\.payload).joined(separator: " ")
                        }
                        return PrecomputedWeChatOCRResult(
                            bundleID: bundle.primaryMessageID,
                            persistedPaths: persistedPaths,
                            ocrText: ocr,
                            qrCodes: remappedQRs,
                            analyzedImages: remappedAnalyzed,
                            combinedTriageText: combined.trimmingCharacters(in: .whitespacesAndNewlines),
                            rejectedAsNoise: false
                        )
                    }
                }
                for await res in ocrGroup {
                    if res.rejectedAsNoise {
                        noiseRejectedBundleIDs.insert(res.bundleID)
                    } else {
                        precomputedPathsByBundleID[res.bundleID] = res.persistedPaths
                        precomputedOCRTupleByBundleID[res.bundleID] = (ocrText: res.ocrText, qrCodes: res.qrCodes)
                        if !res.analyzedImages.isEmpty {
                            precomputedAnalyzedImagesByBundleID[res.bundleID] = res.analyzedImages
                        }
                        if !res.combinedTriageText.isEmpty {
                            precomputedTriageOCRByBundleID[res.bundleID] = res.combinedTriageText
                        }
                    }
                }
            }
        }

        var succeededCursorsByTalker: [String: [WeChatSyncCursor]] = [:]
        let existingCursorTalkers = Set(((try? await repository.loadWeChatCursors(accountID: accountID)) ?? [:]).keys)

        if !noiseRejectedBundleIDs.isEmpty {
            let now = Date()
            var noiseLogs: [ScanLogEntry] = []
            for bundle in imageBundles where noiseRejectedBundleIDs.contains(bundle.primaryMessageID) {
                completed += 1
                let hash = DeduplicationService.contentHash(text: bundle.canonicalContentForHash, imagePaths: [])
                let aiText = bundle.formattedForAI
                for msgID in bundle.allSourceMessageIDs {
                    noiseLogs.append(ScanLogEntry(
                        timestamp: now,
                        messageDate: bundle.createTime,
                        sourceKind: .wechat,
                        sender: bundle.talkerDisplayName,
                        sourceMessageID: msgID,
                        contentHash: hash,
                        snippet: String(aiText.prefix(120)),
                        rawText: aiText,
                        imageFilePaths: [],
                        outcome: .notDeal,
                        aiReason: "本地图片预筛判定为非活动噪音图片",
                        errorMessage: nil,
                        providerName: fallbackProviderName,
                        linkedDealID: nil,
                        stateAction: .reject
                    ))
                }
                if existingCursorTalkers.contains(bundle.talker) {
                    succeededCursorsByTalker[bundle.talker, default: []].append(WeChatSyncCursor(
                        accountID: accountID,
                        talker: bundle.talker,
                        lastSortSeq: bundle.maxSortSeq,
                        lastCreateTime: bundle.maxCreateTime,
                        lastServerID: bundle.maxServerID,
                        updatedAt: now
                    ))
                }
            }
            if !noiseLogs.isEmpty {
                try? await repository.upsertScanLogs(noiseLogs)
            }
            await onProgress(WeChatReplayProgress(
                totalBundles: bundles.count,
                completedBundles: completed,
                newlyFound: 0,
                skipped: skipped,
                failed: 0,
                didRecordScanLogs: !noiseLogs.isEmpty
            ))
        }

        let bundlesForTriage = useOCRTextOnlyToCloud
            ? pendingBundles.filter { !noiseRejectedBundleIDs.contains($0.primaryMessageID) }
            : textOnlyBundles
        let triageTextForBundle: @Sendable (WeChatMessageBundle) -> String = { [precomputedTriageOCRByBundleID] bundle in
            if let ocr = precomputedTriageOCRByBundleID[bundle.primaryMessageID], !ocr.isEmpty {
                return bundle.formattedForAI + "\n【图片OCR】" + String(ocr.prefix(800))
            }
            return bundle.formattedForAI
        }

        // Bucket Stage-1 triage chunks by `ChannelProfile` (`.wechatSubscription` vs `.wechatGroup`)
        // so subscription pushes and noisy group chats each get their own tailored static prompt & 100% KV cache hit.
        let triageChunks: [(ChannelProfile, [WeChatMessageBundle])] = (settings.aiEngineMode == .applePCC)
            ? []
            : [ChannelProfile.wechatSubscription, ChannelProfile.wechatGroup].flatMap { profile in
                let bucket = bundlesForTriage.filter { $0.channelProfile == profile }
                guard !bucket.isEmpty else { return [(ChannelProfile, [WeChatMessageBundle])]() }
                return TriageBatchChunker.makeDenseChunks(
                    items: bucket,
                    maxCount: batchMaxCount,
                    maxChars: batchMaxChars,
                    textLength: { triageTextForBundle($0).count }
                ).map { (profile, $0) }
            }

        var pendingPrimaryStage2: [WeChatMessageBundle] = []
        if settings.aiEngineMode == .applePCC {
            pendingPrimaryStage2.append(contentsOf: textOnlyBundles)
        }
        var pendingLocalImageStage2: [WeChatMessageBundle] = []
        if useDedicatedLocalImageLane {
            pendingLocalImageStage2.append(contentsOf: imageBundles)
        } else if !useOCRTextOnlyToCloud {
            pendingPrimaryStage2.append(contentsOf: imageBundles)
        }

        let laneDesc: String = if useOCRTextOnlyToCloud {
            "（本地 OCR + 上游 \(primaryMaxConcurrency) 路全并发）"
        } else if useDedicatedLocalImageLane {
            "（文本 \(primaryMaxConcurrency) 路 + 本机图片 \(localImageMaxConcurrency) 路并行）"
        } else {
            "（\(primaryMaxConcurrency) 路并发）"
        }
        await onProgress(WeChatReplayProgress(
            totalBundles: bundles.count,
            completedBundles: completed,
            newlyFound: 0,
            skipped: skipped,
            failed: 0,
            statusLabel: "正在并行分析微信消息\(laneDesc)…"
        ))

        var found = 0
        var failed = 0
        var minFailedSeqByTalker: [String: Int64] = [:]

        let feedbackStore = SemanticFeedbackStore(repository: repository)
        let pipeline = self.aiPipeline
        let skipTriageFlag = (settings.aiEngineMode != .applePCC)

        await withTaskGroup(of: WeChatReplayPoolEvent.self) { group in
            var nextChunkIdx = 0
            var activePrimary = 0
            var activeLocalImages = 0

            func enqueueTriageChunk(
                profile: ChannelProfile,
                chunk: [WeChatMessageBundle],
                into group: inout TaskGroup<WeChatReplayPoolEvent>
            ) {
                activePrimary += 1
                group.addTask {
                    let items = chunk.map { (sender: $0.talkerDisplayName, text: triageTextForBundle($0)) }
                    let recallExamples = (try? await feedbackStore.retrieveTriageRecallExamples(
                        for: items.map(\.text),
                        limit: 2
                    )) ?? []
                    let verdicts = await pipeline.triageChunk(
                        items: items,
                        settings: settings,
                        overrideMode: nil,
                        recallExamples: recallExamples,
                        channelProfile: profile
                    ).results
                    var rejected: [WeChatMessageBundle] = []
                    var hits: [WeChatMessageBundle] = []
                    var failures: [(WeChatMessageBundle, String)] = []
                    for (bundle, verdict) in zip(chunk, verdicts) {
                        switch verdict {
                        case .success(false): rejected.append(bundle)
                        case .success(true): hits.append(bundle)
                        case .failure(let err): failures.append((bundle, err.localizedDescription))
                        }
                    }
                    return .triageCompleted(rejected: rejected, hits: hits, failures: failures)
                }
            }

            func enqueueExtraction(
                _ bundle: WeChatMessageBundle,
                isLocalImageLane: Bool,
                into group: inout TaskGroup<WeChatReplayPoolEvent>
            ) {
                if isLocalImageLane {
                    activeLocalImages += 1
                } else {
                    activePrimary += 1
                }
                let stage1Passed = ((!bundle.hasImages || useOCRTextOnlyToCloud) && skipTriageFlag)
                let prePaths = precomputedPathsByBundleID[bundle.primaryMessageID]
                let preOCR = precomputedOCRTupleByBundleID[bundle.primaryMessageID]
                let preAnalyzedImages = precomputedAnalyzedImagesByBundleID[bundle.primaryMessageID] ?? []
                group.addTask {
                    let extraction = await self.extractWeChatBundleConcurrently(
                        bundle,
                        account: account,
                        weChatConfig: weChatConfig,
                        rescanMode: rescanMode,
                        skipStage1AlreadyPassed: stage1Passed,
                        preIngestedImagePaths: prePaths,
                        precomputedOCR: preOCR,
                        precomputedAnalyzedImages: preAnalyzedImages,
                        enableStateMachine: false,
                        notifyUser: false,
                        fallbackProviderName: fallbackProviderName,
                        settings: settings,
                        reader: reader
                    )
                    return .extractionCompleted(bundle, extraction, isLocalImageLane: isLocalImageLane)
                }
            }

            func fillPools(paused: Bool, into group: inout TaskGroup<WeChatReplayPoolEvent>) {
                guard !Task.isCancelled && !paused else { return }
                while activePrimary < primaryMaxConcurrency {
                    if !pendingPrimaryStage2.isEmpty {
                        let nextBundle = pendingPrimaryStage2.removeFirst()
                        enqueueExtraction(nextBundle, isLocalImageLane: false, into: &group)
                    } else if nextChunkIdx < triageChunks.count {
                        let (profile, chunk) = triageChunks[nextChunkIdx]
                        nextChunkIdx += 1
                        enqueueTriageChunk(profile: profile, chunk: chunk, into: &group)
                    } else {
                        break
                    }
                }
                while activeLocalImages < localImageMaxConcurrency && !pendingLocalImageStage2.isEmpty {
                    let nextImgBundle = pendingLocalImageStage2.removeFirst()
                    enqueueExtraction(nextImgBundle, isLocalImageLane: true, into: &group)
                }
            }

            fillPools(paused: await isPaused(), into: &group)

            while let event = await group.next() {
                var recordedLogs = false
                switch event {
                case .triageCompleted(let rejected, let hits, let failures):
                    activePrimary -= 1
                    if !rejected.isEmpty {
                        var rejectedLogs: [ScanLogEntry] = []
                        let now = Date()
                        for bundle in rejected {
                            completed += 1
                            let hash = DeduplicationService.contentHash(text: bundle.canonicalContentForHash, imagePaths: [])
                            let aiText = bundle.formattedForAI
                            for msgID in bundle.allSourceMessageIDs {
                                rejectedLogs.append(ScanLogEntry(
                                    timestamp: now,
                                    messageDate: bundle.createTime,
                                    sourceKind: .wechat,
                                    sender: bundle.talkerDisplayName,
                                    sourceMessageID: msgID,
                                    contentHash: hash,
                                    snippet: String(aiText.prefix(120)),
                                    rawText: aiText,
                                    imageFilePaths: [],
                                    outcome: .notDeal,
                                    aiReason: "阶段一批量快筛判定非目标优惠",
                                    errorMessage: nil,
                                    providerName: fallbackProviderName,
                                    linkedDealID: nil,
                                    stateAction: .reject
                                ))
                            }
                            if existingCursorTalkers.contains(bundle.talker) {
                                succeededCursorsByTalker[bundle.talker, default: []].append(WeChatSyncCursor(
                                    accountID: accountID,
                                    talker: bundle.talker,
                                    lastSortSeq: bundle.maxSortSeq,
                                    lastCreateTime: bundle.maxCreateTime,
                                    lastServerID: bundle.maxServerID,
                                    updatedAt: now
                                ))
                            }
                        }
                        if !rejectedLogs.isEmpty {
                            try? await repository.upsertScanLogs(rejectedLogs)
                            recordedLogs = true
                        }
                    }
                    if !hits.isEmpty {
                        pendingPrimaryStage2.append(contentsOf: hits)
                    }
                    for (bundle, _) in failures {
                        pendingPrimaryStage2.append(bundle)
                    }

                case .extractionCompleted(let bundle, let extraction, let isLocalImageLane):
                    if isLocalImageLane {
                        activeLocalImages -= 1
                    } else {
                        activePrimary -= 1
                    }
                    if !Task.isCancelled {
                        let outcome = await finalizeWeChatBundleExtraction(
                            bundle: bundle,
                            extraction: extraction,
                            settings: settings,
                            fallbackProviderName: fallbackProviderName,
                            notifyUser: false,
                            deduplicateFailedLog: true
                        )
                        completed += 1
                        switch outcome {
                        case .foundDeal(let deals):
                            found += deals.count
                            recordedLogs = true
                        case .skipped:
                            skipped += 1
                        case .failed:
                            failed += 1
                            recordedLogs = true
                            let currentMin = minFailedSeqByTalker[bundle.talker] ?? Int64.max
                            minFailedSeqByTalker[bundle.talker] = min(currentMin, bundle.maxSortSeq)
                        case .analyzedNoDeal:
                            recordedLogs = true
                        }

                        if case .failed = outcome {
                            // Do not record cursor for failed bundle.
                        } else if existingCursorTalkers.contains(bundle.talker) {
                            succeededCursorsByTalker[bundle.talker, default: []].append(WeChatSyncCursor(
                                accountID: accountID,
                                talker: bundle.talker,
                                lastSortSeq: bundle.maxSortSeq,
                                lastCreateTime: bundle.maxCreateTime,
                                lastServerID: bundle.maxServerID,
                                updatedAt: Date()
                            ))
                        }
                    }
                }

                await onProgress(WeChatReplayProgress(
                    totalBundles: bundles.count,
                    completedBundles: completed,
                    newlyFound: found,
                    skipped: skipped,
                    failed: failed,
                    didRecordScanLogs: recordedLogs
                ))

                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                while await isPaused() {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if !Task.isCancelled {
                    fillPools(paused: await isPaused(), into: &group)
                }
            }
        }

        // Advance each talker's cursor strictly below any failed bundle's `sortSeq`.
        var safeCursors: [WeChatSyncCursor] = []
        for (talker, cursors) in succeededCursorsByTalker {
            let ceiling = minFailedSeqByTalker[talker] ?? Int64.max
            let eligible = cursors.filter { $0.lastSortSeq < ceiling }
            if let best = eligible.max(by: { $0.lastSortSeq < $1.lastSortSeq }) {
                safeCursors.append(best)
            }
        }
        if !safeCursors.isEmpty {
            try? await repository.advanceWeChatCursors(safeCursors)
        }

        return WeChatReplaySummary(
            totalBundles: bundles.count,
            found: found,
            skipped: skipped,
            failed: failed,
            wasCancelled: Task.isCancelled
        )
    }

    // MARK: - Private Bundle Extraction & Finalization Helpers

    private func extractWeChatBundleConcurrently(
        _ bundle: WeChatMessageBundle,
        account: WeChatAccountCandidate?,
        weChatConfig: WeChatSyncConfig,
        rescanMode: RescanMode,
        skipStage1AlreadyPassed: Bool,
        preIngestedImagePaths: [String]? = nil,
        precomputedOCR precomputedOCRInput: (ocrText: String, qrCodes: [DetectedQRCode])? = nil,
        precomputedAnalyzedImages precomputedAnalyzedInput: [AnalyzedPosterImage] = [],
        enableStateMachine: Bool = false,
        notifyUser: Bool = false,
        fallbackProviderName: String = "",
        settings: AppSettings,
        reader: WeChatDatabaseReader
    ) async -> WeChatPreparedExtraction {
        var allInDealsByID = true
        var allInLogsByID = true
        for id in bundle.allSourceMessageIDs {
            if allInDealsByID {
                if !(await repository.hasDealMatching(sourceMessageID: id, contentHash: "")) {
                    allInDealsByID = false
                }
            }
            if allInLogsByID {
                if !(await hasProcessedNonFailedScanLog(sourceMessageID: id, contentHash: "")) {
                    allInLogsByID = false
                }
            }
            if !allInDealsByID && !allInLogsByID {
                break
            }
        }
        let shouldSkipByID: Bool = switch rescanMode {
        case .unscannedAndFailed: allInDealsByID || allInLogsByID
        case .includeNotDeals: allInDealsByID
        case .full: false
        }
        if shouldSkipByID {
            return .skipped
        }

        let shouldRunLocalImagePreFilter = WeChatMessageBundler.shouldRunLocalGroupImagePreFilter(
            talkerCategory: bundle.talkerCategory,
            settings: settings
        )

        var persistedImagePaths: [String] = []
        var precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])? = precomputedOCRInput
        var analyzedPosterImages: [AnalyzedPosterImage] = precomputedAnalyzedInput

        if let preIngestedImagePaths {
            persistedImagePaths = preIngestedImagePaths
            if precomputedOCR == nil && !persistedImagePaths.isEmpty && shouldRunLocalImagePreFilter {
                let urls = persistedImagePaths.map { URL(fileURLWithPath: $0) }
                let posters = await aiPipeline.analyzePosterImages(from: urls)
                let (ocr, qrs) = summarizeAnalyzedPosters(posters)
                let imgKind = WeChatMessageBundler.classifyImageRelevance(ocrText: ocr, qrPayloads: qrs.map(\.payload))
                if imgKind == .noise {
                    let textWithoutImgMarker = bundle.messages
                        .filter { $0.imageMD5 == nil && $0.decodedImagePath == nil }
                        .map(\.formattedForAI)
                        .joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if textWithoutImgMarker.isEmpty || bundle.messages.count == 1 {
                        let noiseInput = DealAnalysisInput(
                            sender: bundle.talkerDisplayName,
                            text: bundle.formattedForAI,
                            imageURLs: [],
                            receivedAt: bundle.createTime,
                            sourceKind: .wechat,
                            sourceMessageID: bundle.primaryMessageID
                        )
                        let hash = DeduplicationService.contentHash(text: bundle.canonicalContentForHash, imagePaths: persistedImagePaths)
                        return .stage1Rejected(input: noiseInput, contentHash: hash, persistedPaths: [])
                    }
                    persistedImagePaths = []
                } else {
                    analyzedPosterImages = posters
                    precomputedOCR = (ocrText: ocr, qrCodes: qrs)
                }
            }
        } else if !bundle.imageMessages.isEmpty {
            var decodedPayloads: [Data] = []
            for imgMsg in bundle.imageMessages {
                let imgData: Data?
                if let existingPath = imgMsg.decodedImagePath {
                    imgData = try? Data(contentsOf: URL(fileURLWithPath: existingPath))
                    try? FileManager.default.removeItem(atPath: existingPath)
                } else if let account {
                    imgData = await reader.decodeImageData(for: imgMsg, account: account, config: weChatConfig)
                } else {
                    imgData = nil
                }
                if let imgData {
                    decodedPayloads.append(imgData)
                }
            }

            if !decodedPayloads.isEmpty && shouldRunLocalImagePreFilter {
                let scratchDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("dealradar-wx-imgfilter-\(UUID().uuidString)", isDirectory: true)
                try? FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: scratchDir) }

                var scratchURLs: [URL] = []
                var dataByScratchPath: [String: Data] = [:]
                for (idx, data) in decodedPayloads.enumerated() {
                    let tmpURL = scratchDir.appendingPathComponent("img_\(idx).bin")
                    if (try? data.write(to: tmpURL, options: .atomic)) != nil {
                        scratchURLs.append(tmpURL)
                        dataByScratchPath[tmpURL.path] = data
                    }
                }

                if !scratchURLs.isEmpty {
                    let posters = await aiPipeline.analyzePosterImages(from: scratchURLs)
                    let (ocr, qrs) = summarizeAnalyzedPosters(posters)
                    let imgKind = WeChatMessageBundler.classifyImageRelevance(ocrText: ocr, qrPayloads: qrs.map(\.payload))
                    if imgKind == .noise {
                        let textWithoutImgMarker = bundle.messages
                            .filter { $0.imageMD5 == nil && $0.decodedImagePath == nil }
                            .map(\.formattedForAI)
                            .joined(separator: "\n")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if textWithoutImgMarker.isEmpty || bundle.messages.count == 1 {
                            let noiseInput = DealAnalysisInput(
                                sender: bundle.talkerDisplayName,
                                text: bundle.formattedForAI,
                                imageURLs: [],
                                receivedAt: bundle.createTime,
                                sourceKind: .wechat,
                                sourceMessageID: bundle.primaryMessageID
                            )
                            let hash = DeduplicationService.contentHash(text: bundle.canonicalContentForHash, imagePaths: [])
                            return .stage1Rejected(input: noiseInput, contentHash: hash, persistedPaths: [])
                        }
                    } else {
                        var seenPaths = Set<String>()
                        var scratchToPersisted: [String: String] = [:]
                        for tmpURL in scratchURLs {
                            if let data = dataByScratchPath[tmpURL.path],
                               let stored = try? await repository.attachments.ingestImageData(data) {
                                scratchToPersisted[tmpURL.path] = stored.fileURL.path
                                if seenPaths.insert(stored.fileURL.path).inserted {
                                    persistedImagePaths.append(stored.fileURL.path)
                                }
                            }
                        }
                        analyzedPosterImages = remapAnalyzedPosterImages(posters, pathMap: scratchToPersisted)
                        let remappedQRs = qrs.map { qr in
                            DetectedQRCode(
                                payload: qr.payload,
                                imagePath: scratchToPersisted[qr.imagePath] ?? qr.imagePath
                            )
                        }
                        precomputedOCR = (ocrText: ocr, qrCodes: remappedQRs)
                    }
                }
            } else {
                var seenPaths = Set<String>()
                for imgData in decodedPayloads {
                    if let stored = try? await repository.attachments.ingestImageData(imgData) {
                        if seenPaths.insert(stored.fileURL.path).inserted {
                            persistedImagePaths.append(stored.fileURL.path)
                        }
                    }
                }
            }
        }

        let aiText = bundle.formattedForAI
        let contentHash = DeduplicationService.contentHash(text: bundle.canonicalContentForHash, imagePaths: persistedImagePaths)
        let alreadyInDealsByHash = await repository.hasDealMatching(sourceMessageID: nil, contentHash: contentHash)
        let alreadyInLogsByHash = await hasProcessedNonFailedScanLog(sourceMessageID: nil, contentHash: contentHash)
        let shouldSkipByHash: Bool = switch rescanMode {
        case .unscannedAndFailed: alreadyInDealsByHash || alreadyInLogsByHash
        case .includeNotDeals: alreadyInDealsByHash
        case .full: false
        }
        if shouldSkipByHash {
            return .skipped
        }

        var normalizedDoc = bundle.toNormalizedDocument()
        if !analyzedPosterImages.isEmpty {
            normalizedDoc.analyzedImages = analyzedPosterImages
        }

        let input = DealAnalysisInput(
            sender: bundle.talkerDisplayName,
            text: aiText,
            imageURLs: persistedImagePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: bundle.createTime,
            sourceKind: .wechat,
            channelProfile: bundle.channelProfile,
            sourceMessageID: bundle.primaryMessageID,
            feedbackExamples: (try? await repository.retrieveFeedbackExamples(for: aiText)) ?? [],
            document: normalizedDoc
        )

        do {
            if persistedImagePaths.isEmpty && !skipStage1AlreadyPassed && settings.aiEngineMode != .applePCC {
                let recallExamples = (try? await SemanticFeedbackStore(repository: repository).retrieveTriageRecallExamples(
                    for: [aiText],
                    limit: 2
                )) ?? []
                let triageVerdict = (await aiPipeline.triageChunk(
                    items: [(sender: bundle.talkerDisplayName, text: aiText)],
                    settings: settings,
                    overrideMode: nil,
                    recallExamples: recallExamples,
                    channelProfile: bundle.channelProfile
                ).results).first ?? .success(true)
                if case .success(false) = triageVerdict {
                    return .stage1Rejected(input: input, contentHash: contentHash, persistedPaths: persistedImagePaths)
                }
            }

            // Route live single-card WeChat bundles directly through the M3 Active-Deal RAG State Machine
            // (`create_new`, `merge_into`, `progress_update`, `complete_and_reward`, `reject`).
            let totalPosterRegions = analyzedPosterImages.reduce(0) { $0 + $1.regions.count }
            let isSingleCardShape = persistedImagePaths.count <= 1
                && normalizedDoc.structuredCardCount < 2
                && IssuerRegistry.extractOrderedURLs(from: aiText).count < 2
                && totalPosterRegions < 2
            if enableStateMachine && isSingleCardShape {
                let companionSources: [AssociatedSource] = bundle.messages.dropFirst().map { companion in
                    AssociatedSource(
                        sourceKind: .wechat,
                        sender: bundle.talkerDisplayName,
                        sourceMessageID: companion.sourceMessageID,
                        rawText: companion.formattedForAI,
                        receivedAt: companion.createTime
                    )
                }
                let envelope = RawIngestEnvelope(
                    sender: bundle.talkerDisplayName,
                    text: aiText,
                    imageURLs: persistedImagePaths.map { URL(fileURLWithPath: $0) },
                    receivedAt: bundle.createTime,
                    sourceKind: .wechat,
                    channelProfile: bundle.channelProfile,
                    sourceMessageID: bundle.primaryMessageID,
                    precomputedOCR: precomputedOCR,
                    companionSources: companionSources,
                    contentHashOverride: contentHash,
                    allSourceMessageIDsForLog: bundle.allSourceMessageIDs,
                    document: normalizedDoc
                )
                var smOptions = IngestOptions.wechatBundle
                smOptions.notifyUser = notifyUser
                smOptions.persistAttachments = false
                smOptions.fallbackProviderName = fallbackProviderName
                let (_, smOutcome) = try await ingestWithStateMachine(
                    envelope,
                    settings: settings,
                    options: smOptions
                )
                return .stateMachineCommitted(
                    smOutcome.insertedDeals.isEmpty ? .analyzedNoDeal : .foundDeal(smOutcome.insertedDeals)
                )
            }

            let useMultiOffer = !persistedImagePaths.isEmpty || bundle.messages.count > 1 || aiText.count >= 120
            let results: [DealAnalysisResult]
            if useMultiOffer {
                results = try await aiPipeline.analyzeMultiple(
                    input: input,
                    settings: settings,
                    precomputedOCR: precomputedOCR
                )
            } else {
                results = [try await aiPipeline.analyze(
                    input: input,
                    settings: settings,
                    skipStage1Triage: true,
                    precomputedOCR: precomputedOCR
                )]
            }
            return .analyzed(input: input, contentHash: contentHash, persistedPaths: persistedImagePaths, results: results)
        } catch {
            return .failed(
                input: input,
                contentHash: contentHash,
                persistedPaths: persistedImagePaths,
                errorDescription: error.localizedDescription
            )
        }
    }

    private func finalizeWeChatBundleExtraction(
        bundle: WeChatMessageBundle,
        extraction: WeChatPreparedExtraction,
        settings: AppSettings,
        fallbackProviderName: String,
        notifyUser: Bool,
        deduplicateFailedLog: Bool
    ) async -> WeChatBundleOutcome {
        switch extraction {
        case .skipped:
            return .skipped

        case .stateMachineCommitted(let outcome):
            return outcome

        case .stage1Rejected(let input, let contentHash, let persistedImagePaths):
            await persistWeChatBundleScanLogs(
                bundle: bundle,
                input: input,
                contentHash: contentHash,
                persistedPaths: persistedImagePaths,
                outcome: .notDeal,
                reason: "阶段一快筛判定非目标优惠",
                errorMessage: nil,
                providerName: fallbackProviderName,
                linkedDealID: nil,
                stateAction: .reject,
                deduplicateFailed: false
            )
            return .analyzedNoDeal

        case .failed(let input, let contentHash, let persistedImagePaths, let errorDescription):
            await persistWeChatBundleScanLogs(
                bundle: bundle,
                input: input,
                contentHash: contentHash,
                persistedPaths: persistedImagePaths,
                outcome: .failed,
                reason: "",
                errorMessage: errorDescription,
                providerName: fallbackProviderName,
                linkedDealID: nil,
                stateAction: nil,
                deduplicateFailed: deduplicateFailedLog
            )
            return .failed

        case .analyzed(let input, let contentHash, let persistedImagePaths, let results):
            let companionSources: [AssociatedSource] = bundle.messages.dropFirst().map { companion in
                AssociatedSource(
                    sourceKind: .wechat,
                    sender: bundle.talkerDisplayName,
                    sourceMessageID: companion.sourceMessageID,
                    rawText: companion.formattedForAI,
                    receivedAt: companion.createTime
                )
            }
            let envelope = RawIngestEnvelope(
                sender: input.sender,
                text: input.text,
                imageURLs: persistedImagePaths.map { URL(fileURLWithPath: $0) },
                receivedAt: bundle.createTime,
                sourceKind: .wechat,
                sourceMessageID: bundle.primaryMessageID,
                companionSources: companionSources,
                contentHashOverride: contentHash,
                allSourceMessageIDsForLog: bundle.allSourceMessageIDs
            )
            var options = IngestOptions.wechatBundle
            options.notifyUser = notifyUser
            options.persistAttachments = false
            options.fallbackProviderName = fallbackProviderName

            let outcome = await persistAnalyzedResults(
                results,
                envelope: envelope,
                persistedImagePaths: persistedImagePaths,
                settings: settings,
                options: options
            )
            return outcome.insertedDeals.isEmpty ? .analyzedNoDeal : .foundDeal(outcome.insertedDeals)
        }
    }

    private func persistWeChatBundleScanLogs(
        bundle: WeChatMessageBundle,
        input: DealAnalysisInput,
        contentHash: String,
        persistedPaths: [String],
        outcome: ScanOutcome,
        reason: String,
        errorMessage: String?,
        providerName: String,
        linkedDealID: UUID?,
        stateAction: OfferDecisionActionKind?,
        deduplicateFailed: Bool
    ) async {
        for (idx, msgID) in bundle.allSourceMessageIDs.enumerated() {
            let entry = ScanLogEntry(
                timestamp: Date(),
                messageDate: bundle.createTime,
                sourceKind: .wechat,
                sender: input.sender,
                sourceMessageID: msgID,
                contentHash: contentHash,
                snippet: String(input.text.prefix(120)),
                rawText: idx == 0 ? input.text : "（已合并至主消息 \(bundle.primaryMessageID)）",
                imageFilePaths: idx == 0 ? persistedPaths : [],
                outcome: outcome,
                aiReason: reason,
                errorMessage: errorMessage,
                providerName: providerName,
                linkedDealID: linkedDealID,
                stateAction: stateAction
            )
            if deduplicateFailed && outcome == .failed {
                try? await repository.upsertDeduplicatedFailedScanLog(entry)
            } else {
                try? await repository.upsertScanLog(entry)
            }
        }
    }
}
