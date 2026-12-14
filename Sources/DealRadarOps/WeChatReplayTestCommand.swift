import Darwin
import DealRadarAI
import DealRadarCore
import DealRadarMacIngestion
import Foundation

extension DealRadarOpsMain {
    private enum ReplayPoolEvent: Sendable {
        case triageCompleted(rejected: [WeChatMessageBundle], hits: [WeChatMessageBundle], failed: [WeChatMessageBundle])
        case extractionCompleted(
            bundle: WeChatMessageBundle,
            results: [DealAnalysisResult],
            error: String?
        )
    }

    static func runWeChatReplay(args: [String]) async {
        setbuf(stdout, nil)

        var fromISO = "2026-11-29T00:00:00+08:00"
        var maxMessages = 1000
        var baocodeProviderID = "llama-lan"
        var concurrency = 16
        var batchSize = 20
        var writeLive = false
        var fetchOnly = false
        var appleSimple = false
        var diagnoseApple = false

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--from":
                if i + 1 < args.count { fromISO = args[i + 1]; i += 1 }
            case "--limit":
                if i + 1 < args.count, let n = Int(args[i + 1]) { maxMessages = n; i += 1 }
            case "--baocode-provider":
                if i + 1 < args.count { baocodeProviderID = args[i + 1]; i += 1 }
            case "--concurrency":
                if i + 1 < args.count, let n = Int(args[i + 1]) { concurrency = max(1, min(32, n)); i += 1 }
            case "--batch-size":
                if i + 1 < args.count, let n = Int(args[i + 1]) { batchSize = max(1, min(24, n)); i += 1 }
            case "--write-live":
                writeLive = true
            case "--fetch-only":
                fetchOnly = true
            case "--apple-simple":
                appleSimple = true
            case "--diagnose-apple":
                diagnoseApple = true
            default:
                break
            }
            i += 1
        }

        let isoParser = ISO8601DateFormatter()
        isoParser.formatOptions = [.withInternetDateTime]
        guard let startDate = isoParser.date(from: fromISO) else {
            printError("Invalid --from ISO8601 date: \(fromISO)")
            exit(1)
        }
        let endDate = Date()

        guard let config = KeychainService.loadWeChatConfig() else {
            printError("Could not load WeChatSyncConfig from macOS Keychain (`com.dealradar.wechat.config`).")
            exit(1)
        }
        guard config.hasValidDBKey else {
            printError("WeChat DB key in Keychain is missing or invalid.")
            exit(1)
        }
        guard !config.monitoredTargets.isEmpty else {
            printError("No monitored WeChat targets saved in Keychain.")
            exit(1)
        }

        let providerCfg = loadBaoCodeProvider(id: baocodeProviderID)
        var settings = AppSettings()
        settings.aiEngineMode = .cloudAPI
        settings.cloudProvider = .openAICompatible
        settings.cloudBaseURL = providerCfg?.openAIBaseURL ?? "http://10.0.0.250:8080/v1"
        settings.cloudModel = providerCfg?.model ?? "qwen4-35b-a3b-custom-sc117-ud-iq4-xs"
        settings.cloudConcurrency = concurrency
        settings.cloudBatchSize = batchSize
        settings.cloudVisionStrategy = .ocrTextOnlyToCloud

        let injectedKey = providerCfg?.apiKey.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let keyPlan = CloudAPIKeyResolver.CLICloudAPIKeyPlan(
            shouldSetSkipKeychainLAN: true,
            resolvedAPIKeyToCache: injectedKey.isEmpty ? nil : injectedKey,
            errorMessage: nil
        )

        let analyzer = OfferIntelligenceEngine(
            executionConfig: AIExecutionConfig(
                apiKeyResolver: CloudAPIKeyResolver.makeResolver(for: keyPlan)
            )
        )
        print("=== DealRadar WeChat Vision-OCR -> 4090 Real-DB Replay Test ===")
        print("Account: \(config.accountID) | Targets: \(config.monitoredTargets.count)")
        print("Window: \(fromISO) -> \(isoParser.string(from: endDate)) | Cap: latest \(maxMessages) messages")
        print("Engine: Local Vision OCR/QR -> \(settings.cloudModel) @ \(settings.cloudBaseURL) (concurrency=\(concurrency), batch=\(batchSize))")
        print("Mode: \(writeLive ? "LIVE DB" : "ISOLATED SANDBOX (read-only cross-source dedup vs live deals)")")
        print("")

        let reader = WeChatDatabaseReader()
        let fetchStart = Date()
        let fetched: (account: WeChatAccountCandidate, accountID: String, messages: [WeChatDecodedMessage], totalBeforeCap: Int)
        do {
            fetched = try await WeChatGapResilientSyncService.fetchReplayMessages(
                config: config,
                from: startDate,
                to: endDate,
                reader: reader,
                decodeImages: false,
                maxMessages: maxMessages
            )
        } catch {
            printError("Failed to read WeChat DB: \(error.localizedDescription)")
            exit(1)
        }
        let fetchMs = Int(Date().timeIntervalSince(fetchStart) * 1000)

        let bundles = WeChatMessageBundler.bundle(fetched.messages)
        let multiMsgBundles = bundles.filter { $0.messages.count > 1 }
        let textImageCombinedBundles = multiMsgBundles.filter { $0.hasImages && $0.messages.contains(where: { $0.imageMD5 == nil }) }
        let imageBundles = bundles.filter(\.hasImages)

        print("VFS Fetch: \(fetched.messages.count) msgs (of \(fetched.totalBeforeCap) total) in \(fetchMs) ms -> \(bundles.count) logical bundles (\(multiMsgBundles.count) multi-msg, \(textImageCombinedBundles.count) text+image, \(imageBundles.count) with images)")

        if fetchOnly { return }

        if appleSimple {
            await runAppleSimpleTest(
                messages: fetched.messages,
                account: fetched.account,
                config: config,
                reader: reader,
                analyzer: analyzer
            )
            return
        }

        if diagnoseApple {
            await runDiagnoseAppleMissed(messages: fetched.messages, analyzer: analyzer)
            return
        }

        let sandboxDir = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-wx-replay-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: sandboxDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandboxDir) }

        let repo: DealRepository
        do {
            if writeLive {
                repo = try DealRepository()
            } else {
                repo = try DealRepository(container: DatabaseContainer(databaseURL: sandboxDir.appendingPathComponent("sandbox.sqlite")))
            }
        } catch {
            printError("Failed to initialize repository: \(error.localizedDescription)")
            exit(1)
        }

        var activeDeals: [DealItem] = []
        if let liveRepo = try? DealRepository(), let liveDeals = try? await liveRepo.loadAllDeals() {
            activeDeals = liveDeals
        }

        // Phase 1: Bounded-parallel (8-way) `.dat` decode to temp scratch + Apple Vision OCR/QR on image bundles!
        // Only images belonging to confirmed `isDeal == true` bundles are later ingested into live `AttachmentStore`,
        // keeping `Application Support/DealRadar/Attachments` 100% free of chat memes & bill screenshots.
        let ocrStart = Date()
        let tempImgDir = sandboxDir.appendingPathComponent("ocr_scratch", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempImgDir, withIntermediateDirectories: true)

        // When `--write-live` is active, skip bundles already recorded in live `deals` or non-failed `scan_logs`.
        var activeBundles = bundles
        var skippedExistingCount = 0
        if writeLive {
            let dealKeys = await repo.loadDealDeduplicationKeys()
            let logKeys = await repo.loadProcessedNonFailedKeys()
            var filtered: [WeChatMessageBundle] = []
            filtered.reserveCapacity(bundles.count)
            for b in bundles {
                let allInDeals = b.allSourceMessageIDs.allSatisfy { dealKeys.messageIDs.contains($0) }
                let allInLogs = b.allSourceMessageIDs.allSatisfy { logKeys.messageIDs.contains($0) }
                if allInDeals || allInLogs {
                    skippedExistingCount += 1
                } else {
                    filtered.append(b)
                }
            }
            activeBundles = filtered
            if skippedExistingCount > 0 {
                print("Idempotency Skip (live DB): skipped \(skippedExistingCount) already-processed bundles, remaining \(activeBundles.count)")
            }
        }
        let activeImageBundles = activeBundles.filter(\.hasImages)

        var ocrByBundleID: [String: String] = [:]
        var tempPathsByBundleID: [String: [String]] = [:]
        var totalImageAttempts = 0
        var totalImageDecoded = 0
        var totalQRCodes = 0
        let accountSnap = fetched.account

        await withTaskGroup(of: (String, [String], String, Int, Int, Int).self) { ocrGroup in
            var nextImgIdx = 0
            var activeOCR = 0
            let maxOCRConcurrency = 8

            func fillOCR(into ocrGroup: inout TaskGroup<(String, [String], String, Int, Int, Int)>) {
                while activeOCR < maxOCRConcurrency && nextImgIdx < activeImageBundles.count {
                    let bundle = activeImageBundles[nextImgIdx]
                    nextImgIdx += 1
                    activeOCR += 1
                    ocrGroup.addTask {
                        var scratchPaths: [String] = []
                        var attempted = 0
                        var decoded = 0
                        for (idx, imgMsg) in bundle.imageMessages.enumerated() {
                            attempted += 1
                            if let imgData = await reader.decodeImageData(for: imgMsg, account: accountSnap, config: config) {
                                decoded += 1
                                let fmt = WeChatImageDecoder.detectImageFormat(imgData)
                                let outURL = tempImgDir.appendingPathComponent("\(imgMsg.imageMD5 ?? UUID().uuidString)_\(idx).\(fmt.fileExtension)")
                                if !FileManager.default.fileExists(atPath: outURL.path) {
                                    try? imgData.write(to: outURL)
                                }
                                scratchPaths.append(outURL.path)
                            }
                        }
                        guard !scratchPaths.isEmpty else { return (bundle.primaryMessageID, [], "", attempted, decoded, 0) }
                        let urls = scratchPaths.map { URL(fileURLWithPath: $0) }
                        async let ocrTask = VisionOCRService.recognizeText(from: urls)
                        async let qrTask = VisionOCRService.detectQRCodes(from: urls)
                        let ocr = await ocrTask.trimmingCharacters(in: .whitespacesAndNewlines)
                        let qrs = await qrTask
                        var combined = ocr
                        if !qrs.isEmpty {
                            combined += "\n【二维码】" + qrs.map(\.payload).joined(separator: " ")
                        }
                        return (bundle.primaryMessageID, scratchPaths, combined.trimmingCharacters(in: .whitespacesAndNewlines), attempted, decoded, qrs.count)
                    }
                }
            }

            fillOCR(into: &ocrGroup)
            var ocrDone = 0
            while let (id, paths, ocr, att, dec, qrCnt) = await ocrGroup.next() {
                activeOCR -= 1
                ocrDone += 1
                totalImageAttempts += att
                totalImageDecoded += dec
                totalQRCodes += qrCnt
                tempPathsByBundleID[id] = paths
                if !ocr.isEmpty { ocrByBundleID[id] = ocr }
                if ocrDone % 250 == 0 || ocrDone == activeImageBundles.count {
                    print(String(format: "  OCR Progress: %d/%d image bundles (%d decoded, %d with text, %d QRs)",
                                 ocrDone, activeImageBundles.count, totalImageDecoded, ocrByBundleID.count, totalQRCodes))
                }
                fillOCR(into: &ocrGroup)
            }
        }
        let ocrSec = Date().timeIntervalSince(ocrStart)
        print(String(format: "Local Vision OCR/QR: %d/%d .dat decoded, %d OCR bundles, %d QR codes in %.2fs",
                     totalImageDecoded, totalImageAttempts, ocrByBundleID.count, totalQRCodes, ocrSec))

        // Phase 2: Unified 16-way 4090 pool for ALL active bundles (Stage-1 dense batch triage + Stage-2 extraction)!
        let ocrSnapshot = ocrByBundleID
        let pathsSnapshot = tempPathsByBundleID
        let triageTextFor: @Sendable (WeChatMessageBundle) -> String = { bundle in
            if let ocr = ocrSnapshot[bundle.primaryMessageID], !ocr.isEmpty {
                return bundle.formattedForAI + "\n【图片OCR】" + String(ocr.prefix(800))
            }
            return bundle.formattedForAI
        }

        let triageChunks = TriageBatchChunker.makeDenseChunks(
            items: activeBundles,
            maxCount: settings.clampedCloudBatchSize,
            maxChars: settings.cloudBatchMaxChars,
            textLength: { triageTextFor($0).count }
        )
        print("Launching Unified 4090 Pool: \(triageChunks.count) dense triage chunks covering ALL \(activeBundles.count) bundles @ \(concurrency)x...")

        let llmStart = Date()
        let settingsSnap = settings
        var triageRejected = 0
        var triagePassed = 0
        var triageFailed = 0
        var completedBundles = 0
        var lastProgressPrint = 0
        var insertedDeals: [(deal: DealItem, bundle: WeChatMessageBundle, engine: String)] = []
        var mergedCount = 0
        var notDealCount = 0
        var errorCount = 0
        var sampleErrors: [String] = []
        var pendingRejectedLogs: [ScanLogEntry] = []

        await withTaskGroup(of: ReplayPoolEvent.self) { group in
            var nextChunkIdx = 0
            var pendingStage2: [WeChatMessageBundle] = []
            var active4090 = 0

            func enqueueTriage(_ chunk: [WeChatMessageBundle], into group: inout TaskGroup<ReplayPoolEvent>) {
                active4090 += 1
                group.addTask {
                    let items = chunk.map { (sender: $0.talkerDisplayName, text: triageTextFor($0)) }
                    let verdicts = await analyzer.triageChunk(items: items, settings: settingsSnap, overrideMode: .cloudAPI).results
                    var rej: [WeChatMessageBundle] = []
                    var hits: [WeChatMessageBundle] = []
                    var failed: [WeChatMessageBundle] = []
                    for (bundle, v) in zip(chunk, verdicts) {
                        switch v {
                        case .success(false): rej.append(bundle)
                        case .success(true): hits.append(bundle)
                        case .failure: failed.append(bundle)
                        }
                    }
                    return .triageCompleted(rejected: rej, hits: hits, failed: failed)
                }
            }

            func enqueueStage2(_ bundle: WeChatMessageBundle, into group: inout TaskGroup<ReplayPoolEvent>) {
                active4090 += 1
                let paths = pathsSnapshot[bundle.primaryMessageID] ?? []
                group.addTask {
                    let input = DealAnalysisInput(
                        sender: bundle.talkerDisplayName,
                        text: bundle.formattedForAI,
                        imageURLs: paths.map { URL(fileURLWithPath: $0) },
                        receivedAt: bundle.createTime,
                        sourceKind: .wechat,
                        sourceMessageID: bundle.primaryMessageID
                    )
                    do {
                        let useMulti = !paths.isEmpty || bundle.messages.count > 1 || bundle.formattedForAI.count >= 120
                        let decisions = useMulti
                            ? try await analyzer.decideMultiple(input: input, activeDealsProvider: { _, _ in [] }, settings: settingsSnap)
                            : [try await analyzer.decide(input: input, activeDeals: [], scope: .automatic, settings: settingsSnap)]
                        let res = decisions.map(\.asDealAnalysisResult)
                        return .extractionCompleted(bundle: bundle, results: res, error: nil)
                    } catch {
                        return .extractionCompleted(bundle: bundle, results: [], error: error.localizedDescription)
                    }
                }
            }

            func fillPool(into group: inout TaskGroup<ReplayPoolEvent>) {
                while active4090 < concurrency {
                    if !pendingStage2.isEmpty {
                        enqueueStage2(pendingStage2.removeFirst(), into: &group)
                    } else if nextChunkIdx < triageChunks.count {
                        let chunk = triageChunks[nextChunkIdx]
                        nextChunkIdx += 1
                        enqueueTriage(chunk, into: &group)
                    } else {
                        break
                    }
                }
            }

            fillPool(into: &group)

            while let event = await group.next() {
                active4090 -= 1
                switch event {
                case .triageCompleted(let rejBundles, let hits, let failed):
                    triageRejected += rejBundles.count
                    triagePassed += hits.count
                    triageFailed += failed.count
                    completedBundles += rejBundles.count
                    pendingStage2.append(contentsOf: hits)
                    pendingStage2.append(contentsOf: failed)

                    if writeLive && !rejBundles.isEmpty {
                        let now = Date()
                        for b in rejBundles {
                            let hash = DeduplicationService.contentHash(text: b.canonicalContentForHash, imagePaths: [])
                            let txt = b.formattedForAI
                            for msgID in b.allSourceMessageIDs {
                                pendingRejectedLogs.append(ScanLogEntry(
                                    timestamp: now,
                                    messageDate: b.createTime,
                                    sourceKind: .wechat,
                                    sender: b.talkerDisplayName,
                                    sourceMessageID: msgID,
                                    contentHash: hash,
                                    snippet: String(txt.prefix(120)),
                                    rawText: txt,
                                    imageFilePaths: [],
                                    outcome: .notDeal,
                                    aiReason: "阶段一批量快筛判定非目标优惠",
                                    errorMessage: nil,
                                    providerName: "局域网 AI · \(settingsSnap.cloudModel)",
                                    linkedDealID: nil
                                ))
                            }
                        }
                        if pendingRejectedLogs.count >= 200 {
                            try? await repo.upsertScanLogs(pendingRejectedLogs)
                            pendingRejectedLogs.removeAll(keepingCapacity: true)
                        }
                    }

                case .extractionCompleted(let bundle, let results, let err):
                    completedBundles += 1
                    if let err {
                        errorCount += 1
                        if sampleErrors.count < 5 {
                            sampleErrors.append("[\(bundle.talkerDisplayName)] \(err)")
                        }
                    } else {
                        let positives = results.filter(\.isDeal)
                        if positives.isEmpty {
                            notDealCount += 1
                            if writeLive {
                                let now = Date()
                                let hash = DeduplicationService.contentHash(text: bundle.canonicalContentForHash, imagePaths: [])
                                let txt = bundle.formattedForAI
                                let rawReason = results.first?.reason.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                                let reason = rawReason.isEmpty ? "非目标银行/航司优惠" : rawReason
                                for msgID in bundle.allSourceMessageIDs {
                                    pendingRejectedLogs.append(ScanLogEntry(
                                        timestamp: now,
                                        messageDate: bundle.createTime,
                                        sourceKind: .wechat,
                                        sender: bundle.talkerDisplayName,
                                        sourceMessageID: msgID,
                                        contentHash: hash,
                                        snippet: String(txt.prefix(120)),
                                        rawText: txt,
                                        imageFilePaths: [],
                                        outcome: .notDeal,
                                        aiReason: reason,
                                        errorMessage: nil,
                                        providerName: results.first?.providerName ?? "局域网 AI",
                                        linkedDealID: nil
                                    ))
                                }
                            }
                        } else {
                            // Only ingest poster images into live `AttachmentStore` for confirmed deals!
                            let scratchPaths = pathsSnapshot[bundle.primaryMessageID] ?? []
                            var persistedPaths: [String] = []
                            if writeLive {
                                var seen = Set<String>()
                                for p in scratchPaths {
                                    if let d = try? Data(contentsOf: URL(fileURLWithPath: p)),
                                       let stored = try? await repo.attachments.ingestImageData(d),
                                       seen.insert(stored.fileURL.path).inserted {
                                        persistedPaths.append(stored.fileURL.path)
                                    }
                                }
                            } else {
                                persistedPaths = scratchPaths
                            }

                            let companionSources: [AssociatedSource] = bundle.messages.dropFirst().map { companion in
                                AssociatedSource(
                                    sourceKind: .wechat,
                                    sender: bundle.talkerDisplayName,
                                    sourceMessageID: companion.sourceMessageID,
                                    rawText: companion.formattedForAI,
                                    receivedAt: companion.createTime
                                )
                            }

                            var firstLinkedID: UUID?
                            var logReasons: [String] = []
                            let bundleContentHash = DeduplicationService.contentHash(
                                text: bundle.canonicalContentForHash,
                                imagePaths: persistedPaths
                            )
                            for (offerIdx, analyzed) in positives.enumerated() {
                                let itemMsgID = positives.count > 1 ? "\(bundle.primaryMessageID)#\(offerIdx)" : bundle.primaryMessageID
                                let itemHash = positives.count > 1 ? "\(bundleContentHash)#\(offerIdx)" : bundleContentHash
                                let input = DealAnalysisInput(
                                    sender: bundle.talkerDisplayName,
                                    text: bundle.formattedForAI,
                                    imageURLs: persistedPaths.map { URL(fileURLWithPath: $0) },
                                    receivedAt: bundle.createTime,
                                    sourceKind: .wechat,
                                    sourceMessageID: itemMsgID
                                )
                                let ingested = DealIngestionPipeline.ingest(
                                    result: analyzed,
                                    input: input,
                                    persistedImagePaths: persistedPaths,
                                    deals: &activeDeals,
                                    duplicateHandling: .autoMerge,
                                    notifyUser: false,
                                    contentHashOverride: itemHash
                                )
                                firstLinkedID = firstLinkedID ?? ingested.linkedDealID
                                logReasons.append(ingested.logReason)

                                if writeLive, var toSave = ingested.dealToPersist {
                                    for src in companionSources where !toSave.associatedSources.contains(where: { $0.sourceMessageID == src.sourceMessageID }) {
                                        toSave.associatedSources.append(src)
                                    }
                                    _ = try? await repo.upsertLocalDeal(toSave, origin: .localIngestion)
                                }

                                switch ingested.action {
                                case .inserted(let deal):
                                    insertedDeals.append((deal, bundle, analyzed.providerName))
                                case .mergedSimilar, .updatedExact, .duplicateFound:
                                    mergedCount += 1
                                }
                            }

                            if writeLive {
                                let now = Date()
                                let hash = DeduplicationService.contentHash(text: bundle.canonicalContentForHash, imagePaths: persistedPaths)
                                let txt = bundle.formattedForAI
                                let logs: [ScanLogEntry] = bundle.allSourceMessageIDs.enumerated().map { idx, msgID in
                                    ScanLogEntry(
                                        timestamp: now,
                                        messageDate: bundle.createTime,
                                        sourceKind: .wechat,
                                        sender: bundle.talkerDisplayName,
                                        sourceMessageID: msgID,
                                        contentHash: hash,
                                        snippet: String(txt.prefix(120)),
                                        rawText: idx == 0 ? txt : "（已合并至主消息 \(bundle.primaryMessageID)）",
                                        imageFilePaths: idx == 0 ? persistedPaths : [],
                                        outcome: .archived,
                                        aiReason: logReasons.joined(separator: "；"),
                                        errorMessage: nil,
                                        providerName: positives.first?.providerName ?? "局域网 AI",
                                        linkedDealID: firstLinkedID
                                    )
                                }
                                try? await repo.upsertScanLogs(logs)
                            }
                        }
                    }
                }

                if completedBundles - lastProgressPrint >= 200 || completedBundles == activeBundles.count {
                    lastProgressPrint = completedBundles
                    let elapsed = Date().timeIntervalSince(llmStart)
                    let rate = elapsed > 0 ? Double(completedBundles) / elapsed : 0
                    print(String(format: "  Progress: %d/%d bundles (%.1f bundles/s) | 4090 active=%d | deals=%d, merged=%d",
                                 completedBundles, activeBundles.count, rate, active4090, insertedDeals.count, mergedCount))
                }

                fillPool(into: &group)
            }
        }

        if writeLive && !pendingRejectedLogs.isEmpty {
            try? await repo.upsertScanLogs(pendingRejectedLogs)
            pendingRejectedLogs.removeAll()
        }

        let llmSec = Date().timeIntervalSince(llmStart)
        let totalSec = Date().timeIntervalSince(fetchStart)
        print("")
        print("=== Replay Summary (Vision OCR -> 4090) ===")
        print(String(format: "VFS: %.2fs | Local OCR/QR: %.2fs | 4090 LLM: %.2fs | TOTAL: %.2fs (%.1f raw msgs/s)",
                     Double(fetchMs) / 1000.0, ocrSec, llmSec, totalSec, Double(fetched.messages.count) / max(0.01, totalSec)))
        print("Stage-1 Triage (4090): \(triagePassed) passed, \(triageRejected) filtered out, \(triageFailed) errors")
        print("Deals Found: \(insertedDeals.count) unique new | \(mergedCount) deduplicated/merged | \(notDealCount) stage-2 non-deals | \(errorCount) errors")
        if !sampleErrors.isEmpty {
            print("Sample Errors:")
            for e in sampleErrors { print("  ! \(e)") }
        }

        print("")
        print("=== Extracted Unique Deals (\(insertedDeals.count)) ===")
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        for (idx, item) in insertedDeals.enumerated() {
            let d = item.deal
            let kindTag = d.offerKind == .campaign ? "活动" : "权益"
            let bundleTag = item.bundle.messages.count > 1 ? " [合并\(item.bundle.messages.count)条\(item.bundle.hasImages ? "+图" : "")]" : (item.bundle.hasImages ? " [含图]" : "")
            let expStr = d.expireTime.map { df.string(from: $0) } ?? (d.rawTimeText.isEmpty ? "无截止" : d.rawTimeText)
            let actionsStr = d.actionEntries.prefix(2).compactMap { entry -> String? in
                let val = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if val.isEmpty && entry.imagePath != nil { return "附图海报" }
                return val.isEmpty ? nil : "\(entry.kind.displayName):\(val.prefix(40))"
            }.joined(separator: " | ")
            print("\(idx + 1). [\(kindTag)][\(d.issuerName)] \(d.title)\(bundleTag)")
            print("    来源: \(item.bundle.talkerDisplayName) (\(df.string(from: item.bundle.createTime))) | 置信度: \(Int(d.confidence * 100))% | 截止: \(expStr)")
            if !d.benefitSummary.isEmpty {
                print("    利益: \(d.benefitSummary)")
            }
            if !actionsStr.isEmpty {
                print("    路径: \(actionsStr)")
            }
        }
    }

    private struct BaoCodeProviderConfig {
        let openAIBaseURL: String
        let model: String
        let apiKey: String
    }

    private static func loadBaoCodeProvider(id: String) -> BaoCodeProviderConfig? {
        let settingsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/BaoCode/User/settings.json")
        guard let data = try? Data(contentsOf: settingsURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providers = root["models.providers"] as? [[String: Any]],
              let match = providers.first(where: { ($0["id"] as? String) == id }),
              let rawBase = match["baseUrl"] as? String, !rawBase.isEmpty else {
            return nil
        }
        let cleanBase = rawBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let openAIBase = cleanBase.hasSuffix("/v1") ? cleanBase : "\(cleanBase)/v1"
        let roles = match["roles"] as? [String: Any]
        let models = match["models"] as? [[String: Any]]
        let modelID = (roles?["main"] as? String)
            ?? (models?.first?["id"] as? String)
            ?? "qwen4-35b-a3b-custom-sc117-ud-iq4-xs"
        var apiKey = ""
        if let auth = match["auth"] as? [String: Any] {
            apiKey = (auth["apiKey"] as? String) ?? (auth["token"] as? String) ?? (auth["value"] as? String) ?? ""
        } else if let authStr = match["auth"] as? String {
            apiKey = authStr
        }
        return BaoCodeProviderConfig(openAIBaseURL: openAIBase, model: modelID, apiKey: apiKey)
    }

    /// Evaluates pure Apple On-Device AI with 1-by-1 text processing + 2-case image filter:
    /// (1) QR code image -> attach same sender's preceding 1-2 text messages within 180s;
    /// (2) Promo poster image (OCR has promo keywords & not a pure receipt) -> analyze standalone;
    /// All other images (memes, payment/repayment receipts, chat screenshots) are skipped deterministically.
    private static func runAppleSimpleTest(
        messages: [WeChatDecodedMessage],
        account: WeChatAccountCandidate,
        config: WeChatSyncConfig,
        reader: WeChatDatabaseReader,
        analyzer: OfferIntelligenceEngine
    ) async {
        let start = Date()
        var settings = AppSettings()
        settings.aiEngineMode = .appleOnDevice

        let sandboxDir = FileManager.default.temporaryDirectory.appendingPathComponent("dealradar-afm-simple-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: sandboxDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandboxDir) }
        guard let repo = try? DealRepository(container: DatabaseContainer(databaseURL: sandboxDir.appendingPathComponent("s.sqlite"))) else {
            return
        }

        let promoOCRKeywords = ["立减", "满减", "返现", "立减金", "消费券", "优惠券", "刷卡金", "抽奖", "里程", "积分", "活动期", "有效期", "达标", "领券", "福利", "专享", "好礼", "免费领", "回馈"]
        let receiptOCRKeywords = ["交易详情", "账单详情", "支付成功", "付款成功", "还款成功", "转账成功", "交易单号", "商户单号", "当前状态", "收款方"]

        // Partition 1-by-1: text messages vs image messages
        let textMsgs = messages.filter { $0.imageMD5 == nil }
        let imgMsgs = messages.filter { $0.imageMD5 != nil }

        // Index text messages by `(talker, sender)` for QR-code lookback context!
        var textBySender: [String: [WeChatDecodedMessage]] = [:]
        for m in textMsgs {
            let k = "\(m.talker)::\(m.senderUsername)"
            textBySender[k, default: []].append(m)
        }

        // Pre-filter images using the exact 2-case rule (QR code OR promo poster)
        var qrImageInputs: [(WeChatDecodedMessage, DealAnalysisInput)] = []
        var posterImageInputs: [(WeChatDecodedMessage, DealAnalysisInput)] = []
        var skippedImages = 0
        var undecodedImages = 0

        for imgMsg in imgMsgs {
            guard let imgData = await reader.decodeImageData(for: imgMsg, account: account, config: config),
                  let stored = try? await repo.attachments.ingestImageData(imgData) else {
                undecodedImages += 1
                continue
            }
            let url = stored.fileURL
            async let ocrT = VisionOCRService.recognizeText(from: [url])
            async let qrT = VisionOCRService.detectQRCodes(from: [url])
            let ocr = await ocrT
            let qrs = await qrT

            if !qrs.isEmpty {
                // Case 1: Image contains QR code -> attach same sender's preceding up to 2 text msgs within 180s
                let k = "\(imgMsg.talker)::\(imgMsg.senderUsername)"
                let prior = (textBySender[k] ?? []).filter {
                    let delta = imgMsg.createTime.timeIntervalSince($0.createTime)
                    return delta >= 0 && delta <= 180
                }.suffix(2)
                var textParts = prior.map(\.formattedForAI)
                textParts.append(imgMsg.formattedForAI)
                let input = DealAnalysisInput(
                    sender: imgMsg.talkerDisplayName,
                    text: textParts.joined(separator: "\n"),
                    imageURLs: [url],
                    receivedAt: imgMsg.createTime,
                    sourceKind: .wechat,
                    sourceMessageID: imgMsg.sourceMessageID
                )
                qrImageInputs.append((imgMsg, input))
            } else {
                let promoHits = promoOCRKeywords.filter { ocr.contains($0) }.count
                let isReceipt = receiptOCRKeywords.contains { ocr.contains($0) }
                // Case 2: Promo poster (strong promo OCR cues, not a pure payment/repayment receipt)
                if promoHits >= 2 && !(isReceipt && promoHits < 4) {
                    let input = DealAnalysisInput(
                        sender: imgMsg.talkerDisplayName,
                        text: imgMsg.formattedForAI,
                        imageURLs: [url],
                        receivedAt: imgMsg.createTime,
                        sourceKind: .wechat,
                        sourceMessageID: imgMsg.sourceMessageID
                    )
                    posterImageInputs.append((imgMsg, input))
                } else {
                    skippedImages += 1
                }
            }
        }

        print("=== Pure Apple AI (1-by-1 + 2-Case Image Filter) Test on \(messages.count) Real Messages ===")
        print("Text msgs: \(textMsgs.count) | Images: \(imgMsgs.count) -> QR=\(qrImageInputs.count), Poster=\(posterImageInputs.count), SkippedNoise=\(skippedImages), Undecoded=\(undecodedImages)")

        // Stage-1 Apple AI batch triage on 1-by-1 text messages (2-way concurrent, 6 per batch)
        var textHits: [WeChatDecodedMessage] = []
        var textFiltered = 0
        let chunks = TriageBatchChunker.makeDenseChunks(items: textMsgs, maxCount: 6, maxChars: 1100, textLength: { $0.formattedForAI.count })
        let settingsSnap = settings
        await withTaskGroup(of: (Int, [WeChatDecodedMessage], Int).self) { tGroup in
            var nextIdx = 0
            var active = 0
            while nextIdx < chunks.count || active > 0 {
                while active < 2 && nextIdx < chunks.count {
                    let ci = nextIdx
                    let chunk = chunks[ci]
                    nextIdx += 1
                    active += 1
                    tGroup.addTask {
                        let items = chunk.map { (sender: $0.talkerDisplayName, text: $0.formattedForAI) }
                        let verdicts = await analyzer.triageChunk(items: items, settings: settingsSnap, overrideMode: .appleOnDevice).results
                        var hits: [WeChatDecodedMessage] = []
                        var rej = 0
                        for (m, v) in zip(chunk, verdicts) {
                            if case .success(false) = v { rej += 1 } else { hits.append(m) }
                        }
                        return (ci, hits, rej)
                    }
                }
                if let (_, hits, rej) = await tGroup.next() {
                    active -= 1
                    textHits.append(contentsOf: hits)
                    textFiltered += rej
                }
            }
        }
        print("Apple AI Stage-1 Text Triage: \(textHits.count) passed, \(textFiltered) filtered out")

        var activeDeals: [DealItem] = []
        var found: [(DealItem, String, String)] = []
        var errors = 0
        var stage2NonDeals = 0

        // Stage-2: 2-way concurrent Apple AI extraction on text hits + Case 1 (QR) + Case 2 (Poster) images
        var stage2Queue: [(tag: String, sender: String, input: DealAnalysisInput)] = textHits.map { m in
            ("纯文本", m.talkerDisplayName, DealAnalysisInput(sender: m.talkerDisplayName, text: m.formattedForAI, receivedAt: m.createTime, sourceKind: .wechat, sourceMessageID: m.sourceMessageID))
        }
        for (m, inp) in qrImageInputs { stage2Queue.append(("二维码+前文", m.talkerDisplayName, inp)) }
        for (m, inp) in posterImageInputs { stage2Queue.append(("活动海报", m.talkerDisplayName, inp)) }

        await withTaskGroup(of: (String, String, DealAnalysisInput, Result<DealAnalysisResult, Error>).self) { s2Group in
            var nextIdx = 0
            var active = 0
            while nextIdx < stage2Queue.count || active > 0 {
                while active < 2 && nextIdx < stage2Queue.count {
                    let item = stage2Queue[nextIdx]
                    nextIdx += 1
                    active += 1
                    s2Group.addTask {
                        do {
                            let res = try await analyzer.decide(input: item.input, activeDeals: [], scope: .automatic, settings: settingsSnap).asDealAnalysisResult
                            return (item.tag, item.sender, item.input, .success(res))
                        } catch {
                            return (item.tag, item.sender, item.input, .failure(error))
                        }
                    }
                }
                if let (tag, src, input, outcome) = await s2Group.next() {
                    active -= 1
                    switch outcome {
                    case .success(let res):
                        if res.isDeal {
                            let ing = DealIngestionPipeline.ingest(result: res, input: input, persistedImagePaths: [], deals: &activeDeals, duplicateHandling: .autoMerge, notifyUser: false)
                            if case .inserted(let d) = ing.action { found.append((d, src, tag)) }
                        } else {
                            stage2NonDeals += 1
                        }
                    case .failure:
                        errors += 1
                    }
                }
            }
        }

        let elapsed = Date().timeIntervalSince(start)
        print(String(format: "Elapsed: %.2fs | Found: %d deals | Stage-2 Non-Deals: %d | Errors: %d", elapsed, found.count, stage2NonDeals, errors))
        for (idx, (d, src, tag)) in found.enumerated() {
            print("\(idx + 1). [\(tag)][\(d.offerKind == .campaign ? "活动" : "权益")][\(d.issuerName)] \(d.title) | 来源: \(src) | 利益: \(d.benefitSummary.prefix(50))")
        }
    }

    private static func runDiagnoseAppleMissed(
        messages: [WeChatDecodedMessage],
        analyzer: OfferIntelligenceEngine
    ) async {
        var settings = AppSettings()
        settings.aiEngineMode = .appleOnDevice
        let keywords = ["内购惠", "HB04", "汽车卡", "加油券", "浦发", "华夏", "万事达"]
        let targets = messages.filter { msg in
            let s = msg.formattedForAI
            return keywords.contains { s.contains($0) }
        }
        print("=== Diagnosing \(targets.count) Target Messages on Apple AI ===")
        for (idx, m) in targets.enumerated() {
            let txt = m.formattedForAI
            let snippet = txt.replacingOccurrences(of: "\n", with: " // ")
            print("\n[\(idx + 1)] \(m.talkerDisplayName) | msgType=\(m.msgType) | text=\(snippet.prefix(160))")
            let isPureTxn = OfferGuardPredicates.isPureTransactionNotification(sender: m.talkerDisplayName, text: txt)
            print("    PureTxnGuard: \(isPureTxn)")
            let triage = (await analyzer.triageChunk(items: [(sender: m.talkerDisplayName, text: txt)], settings: settings, overrideMode: .appleOnDevice).results).first
            print("    Stage-1 Triage: \(String(describing: triage))")
            let input = DealAnalysisInput(sender: m.talkerDisplayName, text: txt, receivedAt: m.createTime, sourceKind: .wechat, sourceMessageID: m.sourceMessageID)
            do {
                let res = try await analyzer.decide(input: input, activeDeals: [], scope: .automatic, settings: settings).asDealAnalysisResult
                print("    Stage-2 Result: isDeal=\(res.isDeal) | issuer=\(res.issuerName) | title=\(res.title) | conf=\(res.confidence) | reason=\(res.reason)")
            } catch {
                print("    Stage-2 ERROR: \(error.localizedDescription)")
            }
        }
    }

    /// Cleans up existing live WeChat deals in `dealradar.sqlite`:
    /// 1. Soft-deletes verified false positives (generic/POS issuers, bragging "已到账/已领取", new-card onboarding, loan disbursement).
    /// 2. Canonicalizes issuer names & fixes bank-mislabeled-as-payment attributions.
    /// 3. Deterministically merges duplicate clusters via the upgraded `DeduplicationService`, preserving all provenance & attachments.
    static func runWeChatCleanup(args: [String]) async {
        setbuf(stdout, nil)
        let dryRun = args.contains("--dry-run")
        guard let repo = try? DealRepository(),
              let allDeals = try? await repo.loadAllDeals() else {
            printError("Failed to load live DealRepository")
            exit(1)
        }
        let wechatDeals = allDeals.filter { $0.sourceKind == .wechat }
        print("=== DealRadar Live WeChat Cleanup (\(dryRun ? "DRY RUN" : "APPLYING LIVE")) ===")
        print("Loaded \(wechatDeals.count) active WeChat deals (out of \(allDeals.count) total active deals)")

        var falsePositives: [(DealItem, String)] = []
        var kept: [DealItem] = []

        for var deal in wechatDeals {
            // 1. Canonicalize issuer + fix payment-channel misattribution when title explicitly names a bank.
            let resolved = IssuerRegistry.resolve(rawIssuer: deal.issuerName, modelDomain: deal.domain)
            deal.issuerName = resolved.issuerName
            deal.domain = resolved.domain
            if deal.domain == .payment,
               let bankInTitle = IssuerRegistry.findFirstKnownIssuer(in: deal.title),
               bankInTitle.domain == .bank {
                deal.issuerName = bankInTitle.canonicalName
                deal.domain = .bank
            }
            // Handle "中银聚实惠" specifically (中银 == 中国银行)
            if deal.domain == .payment && deal.title.contains("中银") {
                deal.issuerName = "中国银行"
                deal.domain = .bank
            }

            // 2. Identify verified false positives
            let title = deal.title
            let benefit = deal.benefitSummary
            let combo = "\(title) \(benefit)"
            var fpReason: String?
            if OfferGuardPredicates.isGenericOrSuspiciousIssuer(deal.issuerName) {
                fpReason = "占位或非目标POS收单机构 (\(deal.issuerName))"
            } else if deal.issuerName == "京东金融" {
                fpReason = "非目标机构 (京东金融)"
            } else if (title.contains("已到账") || title.contains("已领取"))
                && !title.contains("待领") && !title.contains("到期") && !title.contains("过期") {
                fpReason = "已到账/已领取晒单记录"
            } else if title.contains("新客礼") || (combo.contains("新户启卡") && !combo.contains("老户")) {
                fpReason = "办新卡新户推销"
            } else if combo.contains("放款≥") || (combo.contains("惠农分期") && combo.contains("放款")) {
                fpReason = "需办理大额分期放款"
            }

            if let fpReason {
                falsePositives.append((deal, fpReason))
            } else {
                kept.append(deal)
            }
        }

        print("\n--- False Positives To Soft-Delete: \(falsePositives.count) ---")
        for (d, r) in falsePositives {
            print("  - [\(d.issuerName)] \(d.title)  =>  \(r)")
        }

        // 3. Deterministic deduplication pass (prefer higher confidence, explicit expiry, links, and earlier discovery as winner).
        let sortedCandidates = kept.sorted { lhs, rhs in
            let lScore = (lhs.confidence * 10) + (lhs.expireTime != nil ? 2 : 0) + (lhs.actionEntries.contains(where: { $0.kind == .link }) ? 2 : 0) + Double(lhs.imageFilePaths.count)
            let rScore = (rhs.confidence * 10) + (rhs.expireTime != nil ? 2 : 0) + (rhs.actionEntries.contains(where: { $0.kind == .link }) ? 2 : 0) + Double(rhs.imageFilePaths.count)
            if abs(lScore - rScore) > 0.05 { return lScore > rScore }
            return lhs.discoveredAt < rhs.discoveredAt
        }

        var winners: [DealItem] = []
        var mergedPairs: [(loser: DealItem, winnerTitle: String)] = []
        var updatedWinners = Set<UUID>()
        let now = Date()

        for candidate in sortedCandidates {
            switch DeduplicationService.findDuplicate(for: candidate, in: winners, now: now) {
            case .unique:
                winners.append(candidate)
            case .exactMessage(let existing), .similarDeal(let existing):
                if let idx = winners.firstIndex(where: { $0.id == existing.id }) {
                    winners[idx] = DeduplicationService.merge(incoming: candidate, into: winners[idx])
                    updatedWinners.insert(winners[idx].id)
                    mergedPairs.append((candidate, winners[idx].title))
                }
            }
        }

        print("\n--- Duplicate Deals To Merge & Soft-Delete: \(mergedPairs.count) ---")
        for (loser, wTitle) in mergedPairs {
            print("  - [\(loser.issuerName)] \(loser.title)  ==>  \(wTitle)")
        }

        print("\nSummary: \(wechatDeals.count) -> \(winners.count) clean unique WeChat deals (removed \(falsePositives.count) false positives + merged \(mergedPairs.count) duplicates)")

        guard !dryRun else { return }

        // Persist canonicalized / merged winners and soft-delete losers + false positives cleanly!
        let originalByID = Dictionary(uniqueKeysWithValues: wechatDeals.map { ($0.id, $0) })
        var persistedUpdates = 0
        for winner in winners {
            let orig = originalByID[winner.id]
            let issuerChanged = orig?.issuerName != winner.issuerName || orig?.domain != winner.domain
            if issuerChanged || updatedWinners.contains(winner.id) {
                _ = try? await repo.upsertLocalDeal(winner, origin: .maintenance)
                persistedUpdates += 1
            }
        }
        let idsToDelete = falsePositives.map(\.0.id) + mergedPairs.map(\.loser.id)
        if !idsToDelete.isEmpty {
            _ = try? await repo.softDeleteDeals(ids: idsToDelete, origin: .maintenance)
        }
        print("Applied live: updated \(persistedUpdates) winner deals, soft-deleted \(idsToDelete.count) deals cleanly.")
    }

    /// Re-analyzes specific `scan_logs` UUIDs with the current AI engine and ingests any newly confirmed
    /// deals into the live database (updating each recovered `scan_logs` row to `outcome = archived`).
    static func runRecoverLogs(args: [String]) async {
        var idsArg = ""
        var baseURL = "http://10.0.0.250:8080/v1"
        var model = "qwen4-35b-a3b-custom-sc117-ud-iq4-xs"
        var apiKey: String?
        var dryRun = false

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--ids":
                i += 1
                if i < args.count { idsArg = args[i] }
            case "--base-url":
                i += 1
                if i < args.count { baseURL = args[i] }
            case "--model":
                i += 1
                if i < args.count { model = args[i] }
            case "--api-key":
                i += 1
                if i < args.count { apiKey = args[i] }
            case "--dry-run":
                dryRun = true
            default:
                if idsArg.isEmpty && !args[i].hasPrefix("-") {
                    idsArg = args[i]
                }
            }
            i += 1
        }

        let targetIDs = idsArg
            .split(separator: ",")
            .compactMap { UUID(uuidString: String($0).trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard !targetIDs.isEmpty else {
            print("Usage: DealRadarOps recover-logs --ids <uuid1,uuid2,...> [--base-url URL] [--model MODEL] [--api-key KEY] [--dry-run]")
            exit(1)
        }

        let dbURL: URL
        do {
            dbURL = try DatabaseContainer.defaultDatabaseURL()
        } catch {
            print("Failed to resolve default DB URL: \(error)")
            exit(1)
        }
        guard let repo = try? DealRepository(databaseURL: dbURL) else {
            print("Failed to open DealRepository at \(dbURL.path)")
            exit(1)
        }

        let entries: [ScanLogEntry]
        do {
            entries = try await repo.loadScanLogs(ids: targetIDs)
        } catch {
            print("Failed to load scan logs: \(error)")
            exit(1)
        }
        print("=== Recover Scan Logs (\(entries.count)/\(targetIDs.count) loaded, dryRun=\(dryRun)) ===")

        var settings = await repo.loadSettings()
        settings.aiEngineMode = .cloudAPI
        settings.cloudProvider = .openAICompatible
        settings.cloudBaseURL = baseURL
        settings.cloudModel = model
        settings.cloudVisionStrategy = .ocrTextOnlyToCloud

        let keyPlan = CloudAPIKeyResolver.prepareCLICloudAPIKeyPlan(settings: settings, cliAPIKey: apiKey)
        if let err = keyPlan.errorMessage {
            printError(err)
            exit(1)
        }

        let ai = OfferIntelligenceEngine(
            executionConfig: AIExecutionConfig(
                apiKeyResolver: CloudAPIKeyResolver.makeResolver(for: keyPlan)
            )
        )
        var deals = (try? await repo.loadAllDeals()) ?? []
        var recoveredCount = 0
        var mergedCount = 0
        var rejectedCount = 0

        for entry in entries {
            let input = DealAnalysisInput(
                sender: entry.sender,
                text: entry.rawText,
                imageURLs: entry.imageFilePaths.map { URL(fileURLWithPath: $0) },
                receivedAt: entry.effectiveMessageDate,
                sourceKind: entry.sourceKind,
                sourceMessageID: entry.sourceMessageID
            )
            do {
                let results = try await ai.decideMultiple(input: input, activeDealsProvider: { _, _ in [] }, settings: settings).map(\.asDealAnalysisResult)
                let positives = results.filter(\.isDeal)
                if positives.isEmpty {
                    rejectedCount += 1
                    print("  [REJECTED] \(entry.id.uuidString.prefix(8)) | \(entry.sender) | \(results.first?.reason ?? "not deal")")
                    continue
                }
                for (idx, res) in positives.enumerated() {
                    let hashOverride = idx == 0 ? (entry.contentHash.isEmpty ? nil : entry.contentHash) : "\(entry.contentHash)#\(idx)"
                    let outcome = DealIngestionPipeline.ingest(
                        result: res,
                        input: input,
                        persistedImagePaths: entry.imageFilePaths,
                        deals: &deals,
                        duplicateHandling: .autoMerge,
                        notifyUser: false,
                        contentHashOverride: hashOverride
                    )
                    switch outcome.action {
                    case .inserted(let d):
                        recoveredCount += 1
                        print("  [NEW] [\(d.regionScope)] \(d.issuerName) | \(d.title) | \(d.benefitSummary)")
                    case .mergedSimilar(let d), .updatedExact(let d):
                        mergedCount += 1
                        print("  [MERGED] [\(d.regionScope)] \(d.issuerName) | \(d.title)")
                    case .duplicateFound(let existing, _):
                        mergedCount += 1
                        print("  [DUP] \(existing.issuerName) | \(existing.title)")
                    }
                    if !dryRun, let toPersist = outcome.dealToPersist {
                        _ = try? await repo.upsertLocalDeal(toPersist, origin: .localIngestion)
                    }
                    if !dryRun, let linkedID = outcome.linkedDealID {
                        var updatedLog = entry
                        updatedLog.outcome = .archived
                        updatedLog.linkedDealID = linkedID
                        updatedLog.aiReason = res.reason.isEmpty ? "已重新分析并捞回" : res.reason
                        updatedLog.providerName = res.providerName
                        try? await repo.upsertScanLog(updatedLog)
                    }
                }
            } catch {
                print("  [ERROR] \(entry.id.uuidString.prefix(8)) | \(error.localizedDescription)")
            }
        }

        print("=== Done: \(recoveredCount) new deals recovered, \(mergedCount) merged into existing, \(rejectedCount) still non-deals ===")
    }

    /// Re-runs specific existing live `deals` UUIDs through the updated AI attribution pipeline,
    /// printing BEFORE -> AFTER issuer/domain/verdict and optionally applying the updates/merges/deletions.
    static func runRecheckDeals(args: [String]) async {
        var idsArg = ""
        var baseURL = "http://10.0.0.250:8080/v1"
        var model = "qwen4-35b-a3b-custom-sc117-ud-iq4-xs"
        var apiKey: String?
        var apply = false

        var i = 0
        while i < args.count {
            switch args[i] {
            case "--ids":
                i += 1
                if i < args.count { idsArg = args[i] }
            case "--base-url":
                i += 1
                if i < args.count { baseURL = args[i] }
            case "--model":
                i += 1
                if i < args.count { model = args[i] }
            case "--api-key":
                i += 1
                if i < args.count { apiKey = args[i] }
            case "--apply":
                apply = true
            default:
                if idsArg.isEmpty && !args[i].hasPrefix("-") {
                    idsArg = args[i]
                }
            }
            i += 1
        }

        let targetIDs = idsArg
            .split(separator: ",")
            .compactMap { UUID(uuidString: String($0).trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard !targetIDs.isEmpty else {
            print("Usage: DealRadarOps recheck-deals --ids <uuid1,uuid2,...> [--base-url URL] [--model MODEL] [--api-key KEY] [--apply]")
            exit(1)
        }

        guard let dbURL = try? DatabaseContainer.defaultDatabaseURL(),
              let repo = try? DealRepository(databaseURL: dbURL) else {
            print("Failed to open DealRepository")
            exit(1)
        }

        var settings = await repo.loadSettings()
        settings.aiEngineMode = .cloudAPI
        settings.cloudProvider = .openAICompatible
        settings.cloudBaseURL = baseURL
        settings.cloudModel = model
        settings.cloudVisionStrategy = .ocrTextOnlyToCloud

        let keyPlan = CloudAPIKeyResolver.prepareCLICloudAPIKeyPlan(settings: settings, cliAPIKey: apiKey)
        if let err = keyPlan.errorMessage {
            printError(err)
            exit(1)
        }

        let ai = OfferIntelligenceEngine(
            executionConfig: AIExecutionConfig(
                apiKeyResolver: CloudAPIKeyResolver.makeResolver(for: keyPlan)
            )
        )
        let allDeals = (try? await repo.loadAllDeals()) ?? []
        let byID = Dictionary(uniqueKeysWithValues: allDeals.map { ($0.id, $0) })
        var otherDeals = allDeals.filter { !targetIDs.contains($0.id) }

        print("=== Recheck Deals (\(targetIDs.count) requested, apply=\(apply)) ===")
        var updatedCount = 0
        var mergedCount = 0
        var deletedCount = 0

        for id in targetIDs {
            guard let deal = byID[id] else {
                print("  [MISSING] \(id.uuidString)")
                continue
            }
            let imageURLs = deal.imageFilePaths
                .filter { FileManager.default.fileExists(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }
            // Pass existing OCR text if image file was omitted or to keep exact fidelity.
            let combinedText: String = {
                if imageURLs.isEmpty && !deal.ocrText.isEmpty {
                    return deal.rawText.isEmpty ? deal.ocrText : "\(deal.rawText)\n\n\(deal.ocrText)"
                }
                return deal.rawText
            }()
            let input = DealAnalysisInput(
                sender: deal.sender,
                text: combinedText,
                imageURLs: imageURLs,
                receivedAt: deal.discoveredAt,
                sourceKind: deal.sourceKind,
                sourceMessageID: deal.sourceMessageID
            )
            do {
                let res = try await ai.decide(input: input, activeDeals: [], scope: .automatic, settings: settings).asDealAnalysisResult
                if !res.isDeal {
                    print("  [REJECT] \(deal.domain.rawValue)/\(deal.issuerName)「\(deal.title)」 ==> NOT DEAL (\(res.reason))")
                    if apply {
                        _ = try? await repo.softDeleteDeals(ids: [deal.id], origin: .maintenance)
                        deletedCount += 1
                    }
                    continue
                }
                var updated = deal
                updated.issuerName = res.issuerName
                updated.domain = res.domain
                updated.regionScope = res.regionScope
                if !res.title.isEmpty { updated.title = res.title }
                if !res.benefitSummary.isEmpty { updated.benefitSummary = res.benefitSummary }

                if case .similarDeal(let existing) = DeduplicationService.findDuplicate(for: updated, in: otherDeals) {
                    print("  [MERGE ] \(deal.domain.rawValue)/\(deal.issuerName)「\(deal.title)」 ==> \(res.domain.rawValue)/\(res.issuerName) (merged into「\(existing.title)」)")
                    if apply {
                        let merged = DeduplicationService.merge(incoming: updated, into: existing)
                        _ = try? await repo.upsertLocalDeal(merged, origin: .maintenance)
                        _ = try? await repo.softDeleteDeals(ids: [deal.id], origin: .maintenance)
                        if let idx = otherDeals.firstIndex(where: { $0.id == existing.id }) {
                            otherDeals[idx] = merged
                        }
                        mergedCount += 1
                    }
                } else {
                    print("  [REATTR] \(deal.domain.rawValue)/\(deal.issuerName)「\(deal.title)」 ==> \(res.domain.rawValue)/\(res.issuerName) [\(res.regionScope)]「\(updated.title)」")
                    otherDeals.append(updated)
                    if apply {
                        _ = try? await repo.upsertLocalDeal(updated, origin: .maintenance)
                        updatedCount += 1
                    }
                }
            } catch {
                print("  [ERROR ] \(deal.issuerName)「\(deal.title)」: \(error.localizedDescription)")
            }
        }
        print("=== Done: \(updatedCount) updated, \(mergedCount) merged, \(deletedCount) soft-deleted ===")
    }
}
