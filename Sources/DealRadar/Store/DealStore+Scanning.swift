import DealRadarCore
import Foundation

extension DealStore {

    // MARK: - Messages Auto-Monitoring

    public func startMessagesMonitoring() {
        guard permissionStatus == .authorized else { return }
        Task { [weak self, repository, messagesReader] in
            guard self != nil else { return }
            if await repository.loadLastMessageRowID() == nil {
                if let latest = try? messagesReader.latestRowID() {
                    try? await repository.saveLastMessageRowID(latest)
                }
            }
        }
        messagesReader.startMonitoring { [weak self] in
            Task { @MainActor [weak self] in
                await self?.pollNewMessages()
            }
        }
    }

    public func pollNewMessages(force: Bool = false) async {
        guard (force || settings.messagesMonitoringEnabled),
              permissionStatus == .authorized,
              !isMonitoringPollActive,
              scanProgress == nil else {
            return
        }

        isMonitoringPollActive = true
        if force {
            isManualPollingNow = true
            lastManualPollSummary = nil
        }
        defer {
            isMonitoringPollActive = false
            if force {
                isManualPollingNow = false
            }
        }

        var cursor: Int64
        if let saved = await repository.loadLastMessageRowID() {
            cursor = saved
        } else {
            cursor = (try? messagesReader.latestRowID()) ?? 0
        }
        let pageSize = 100
        let maxPagesPerPoll = 10
        var checkedCount = 0
        var foundCount = 0

        for _ in 0..<maxPagesPerPoll {
            guard (force || settings.messagesMonitoringEnabled), scanProgress == nil else { break }
            guard let page = try? await messagesReader.fetchMessagePageAsync(afterRowID: cursor, limit: pageSize),
                  page.rawRowCount > 0 else {
                break
            }

            var maxRowID = max(cursor, page.maxScannedRowID)
            for message in page.messages {
                maxRowID = max(maxRowID, message.rowID)
                checkedCount += 1
                // Strictly local (<1ms) transaction auto-progress check runs alongside offer scanning.
                // Airline mileage balances/expiry are synced authoritatively via Keychain Token/API (not noisy spend SMS).
                _ = await ingestTransactionFromMessage(message)
                let outcome = await processIncomingMessage(message, rescanMode: .unscannedAndFailed, notifyUser: true)
                if case .foundDeal = outcome {
                    foundCount += 1
                    globalErrorBanner = nil
                }
            }
            cursor = maxRowID
            try? await repository.saveLastMessageRowID(cursor)
            if page.rawRowCount < pageSize {
                break
            }
        }

        if force {
            if checkedCount == 0 {
                lastManualPollSummary = "已是最新，无新消息"
            } else if foundCount > 0 {
                lastManualPollSummary = "已检查 \(checkedCount) 条，发现 \(foundCount) 条新优惠"
            } else {
                lastManualPollSummary = "已检查 \(checkedCount) 条，无新优惠"
            }
        }
    }

    // MARK: - Manual Batch Rescan

    public func estimateMessageCount(from startDate: Date, to endDate: Date) -> Int {
        guard permissionStatus == .authorized else { return 0 }
        return (try? messagesReader.countMessages(from: startDate, to: endDate)) ?? 0
    }

    public func startManualRescan(from startDate: Date, to endDate: Date, mode: RescanMode) {
        guard permissionStatus == .authorized else {
            globalErrorBanner = "未获得「完全磁盘访问权限」，无法读取 macOS 信息。"
            return
        }
        batchScanTask?.cancel()

        batchScanTask = Task { [weak self] in
            guard let self else { return }
            do {
                scanProgress = ScanProgress(total: 0, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在读取信息库…")
                globalErrorBanner = nil
                let messages = try await messagesReader.fetchMessagesAsync(from: startDate, to: endDate, limit: 500_000)
                if Task.isCancelled {
                    scanProgress = nil
                    return
                }
                if messages.isEmpty {
                    scanProgress = nil
                    showToast("所选时间范围内没有新消息")
                    return
                }

                scanProgress = ScanProgress(total: messages.count, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在本地回扫动账短信…")

                // Strictly local (<1ms/msg) historical transaction backfill runs before AI offer scanning
                // so previously received spend/refund SMS also populate sliding-window transactions & progress matches.
                let txnBatch = messages.map {
                    RawTransactionMessage(
                        sender: $0.sender,
                        text: $0.text,
                        receivedAt: $0.date,
                        sourceMessageID: $0.sourceMessageID,
                        rowID: $0.rowID
                    )
                }
                _ = await transactionIngestion.ingestMessagesBatch(
                    txnBatch,
                    mode: settings.transactionAutoProgressMode
                )

                scanProgress = ScanProgress(total: messages.count, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在扫描")

                var foundCount = 0
                var analyzedCount = 0
                var skippedCount = 0
                var failedCount = 0
                var consecutiveFailures = 0

                let persistedProcessed = await repository.loadProcessedNonFailedKeys()
                let dealKeys = await repository.loadDealDeduplicationKeys()
                let dealMessageIDs = dealKeys.messageIDs
                let dealHashes = dealKeys.contentHashes

                var toAnalyze: [IncomingMessage] = []
                for message in messages {
                    let hash = DeduplicationService.contentHash(text: message.text, imagePaths: message.attachmentPaths)
                    let inDeals = dealMessageIDs.contains(message.sourceMessageID) || dealHashes.contains(hash)
                    let inProcessedLogs = persistedProcessed.messageIDs.contains(message.sourceMessageID) || persistedProcessed.contentHashes.contains(hash)
                    let shouldSkip: Bool = switch mode {
                    case .unscannedAndFailed: inDeals || inProcessedLogs
                    case .includeNotDeals: inDeals
                    case .full: false
                    }
                    if shouldSkip {
                        skippedCount += 1
                    } else {
                        toAnalyze.append(message)
                    }
                }
                scanProgress?.completed = skippedCount

                let settingsSnapshot = settings
                let analyzer = aiAnalyzer
                let providerFallback = activeEngineLabel
                let maxConcurrency: Int = switch settingsSnapshot.aiEngineMode {
                case .appleOnDevice: 2
                case .applePCC: 3
                case .cloudAPI: settingsSnapshot.clampedCloudConcurrency
                }

                if settingsSnapshot.aiEngineMode == .appleOnDevice || settingsSnapshot.aiEngineMode == .cloudAPI {
                    // Decoupled unified concurrency pool: Stage-1 dense/compact batch triage and Stage-2 full
                    // extraction share all worker slots so high-speed LAN/Cloud APIs stay 100% saturated
                    // with zero head-of-line blocking when multiple deals hit in the same batch.
                    enum BatchPoolEvent: Sendable {
                        case triageCompleted(
                            rejected: [IncomingMessage],
                            hits: [IncomingMessage],
                            failures: [(IncomingMessage, Error)]
                        )
                        case extractionCompleted(IncomingMessage, Result<DealAnalysisResult, Error>)
                    }

                    let isCloudMode = settingsSnapshot.aiEngineMode == .cloudAPI
                    let batchMaxCount = isCloudMode ? settingsSnapshot.clampedCloudBatchSize : 6
                    let batchMaxChars = isCloudMode ? settingsSnapshot.cloudBatchMaxChars : 1200

                    let textOnlyMessages = toAnalyze.filter { $0.attachmentPaths.isEmpty }
                    let imageMessages = toAnalyze.filter { !$0.attachmentPaths.isEmpty }

                    let triageChunks: [[IncomingMessage]] = AIAnalyzerService.makeDenseTriageChunks(
                        items: textOnlyMessages,
                        maxCount: batchMaxCount,
                        maxChars: batchMaxChars,
                        textLength: { $0.text.count }
                    )

                    await withTaskGroup(of: BatchPoolEvent.self) { group in
                        var nextChunkIndex = 0
                        var pendingStage2: [IncomingMessage] = imageMessages
                        var activeTasks = 0
                        var lastProgressFlush = Date.distantPast

                        func enqueueExtraction(_ message: IncomingMessage, into group: inout TaskGroup<BatchPoolEvent>) {
                            activeTasks += 1
                            group.addTask {
                                let input = DealAnalysisInput(
                                    sender: message.sender,
                                    text: message.text,
                                    imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
                                    receivedAt: message.date,
                                    sourceKind: .messages,
                                    sourceMessageID: message.sourceMessageID
                                )
                                do {
                                    let res = try await analyzer.analyze(input: input, settings: settingsSnapshot, skipStage1Triage: true)
                                    return .extractionCompleted(message, .success(res))
                                } catch {
                                    return .extractionCompleted(message, .failure(error))
                                }
                            }
                        }

                        func enqueueTriageChunk(_ chunk: [IncomingMessage], into group: inout TaskGroup<BatchPoolEvent>) {
                            activeTasks += 1
                            group.addTask {
                                let triageItems = chunk.map { (sender: $0.sender, text: $0.text) }
                                let verdicts: [Result<Bool, Error>] = if isCloudMode {
                                    await analyzer.triageChunkWithCloudAPI(
                                        items: triageItems,
                                        settings: settingsSnapshot
                                    )
                                } else {
                                    await analyzer.triageChunkWithAppleOnDevice(
                                        items: triageItems,
                                        settings: settingsSnapshot
                                    )
                                }

                                var rejected: [IncomingMessage] = []
                                var hits: [IncomingMessage] = []
                                var failures: [(IncomingMessage, Error)] = []
                                for (message, verdict) in zip(chunk, verdicts) {
                                    switch verdict {
                                    case .success(false): rejected.append(message)
                                    case .success(true): hits.append(message)
                                    case .failure(let err): failures.append((message, err))
                                    }
                                }
                                return .triageCompleted(rejected: rejected, hits: hits, failures: failures)
                            }
                        }

                        func fillPool(into group: inout TaskGroup<BatchPoolEvent>) {
                            while activeTasks < maxConcurrency {
                                // Prioritize Stage-2 extractions so discovered deals stream into the UI immediately.
                                if !pendingStage2.isEmpty {
                                    let nextMsg = pendingStage2.removeFirst()
                                    enqueueExtraction(nextMsg, into: &group)
                                } else if nextChunkIndex < triageChunks.count {
                                    let chunk = triageChunks[nextChunkIndex]
                                    nextChunkIndex += 1
                                    enqueueTriageChunk(chunk, into: &group)
                                } else {
                                    break
                                }
                            }
                        }

                        fillPool(into: &group)

                        while let event = await group.next() {
                            activeTasks -= 1
                            var foundNewDeal = false

                            switch event {
                            case .triageCompleted(let rejected, let hits, let failures):
                                if !rejected.isEmpty || !hits.isEmpty {
                                    consecutiveFailures = 0
                                }
                                if !rejected.isEmpty {
                                    analyzedCount += rejected.count
                                    let now = Date()
                                    let rejectedLogs: [ScanLogEntry] = rejected.map { message in
                                        let baseText = message.text.isEmpty ? "[图片] \(message.attachmentPaths.count) 张" : message.text
                                        let snippet = baseText.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                                        return ScanLogEntry(
                                            timestamp: now,
                                            messageDate: message.date,
                                            sourceKind: .messages,
                                            sender: message.sender,
                                            sourceMessageID: message.sourceMessageID,
                                            contentHash: DeduplicationService.contentHash(text: message.text, imagePaths: message.attachmentPaths),
                                            snippet: String(snippet.prefix(120)),
                                            rawText: message.text,
                                            imageFilePaths: message.attachmentPaths,
                                            outcome: .notDeal,
                                            aiReason: "批量快筛判定为非目标优惠",
                                            errorMessage: nil,
                                            providerName: providerFallback,
                                            linkedDealID: nil
                                        )
                                    }
                                    try? await repository.upsertScanLogs(rejectedLogs)
                                    if selectedDestination == .scanLog {
                                        let visibleRejected = rejectedLogs.filter { matchesCurrentScanLogFilters($0) }
                                        if !visibleRejected.isEmpty {
                                            scanLogs.insert(contentsOf: visibleRejected, at: 0)
                                            if scanLogs.count > 500 {
                                                scanLogs = Array(scanLogs.prefix(500))
                                            }
                                        }
                                    }
                                }
                                for (message, err) in failures {
                                    analyzedCount += 1
                                    failedCount += 1
                                    consecutiveFailures += 1
                                    _ = await applyAnalysisResult(
                                        .failure(err),
                                        for: message,
                                        notifyUser: false,
                                        fallbackProviderName: providerFallback,
                                        deferLogUIRefresh: selectedDestination != .scanLog,
                                        suppressGlobalErrorBanner: consecutiveFailures < 5
                                    )
                                }
                                if !hits.isEmpty {
                                    pendingStage2.append(contentsOf: hits)
                                }

                            case .extractionCompleted(let message, let result):
                                analyzedCount += 1
                                switch result {
                                case .success:
                                    consecutiveFailures = 0
                                case .failure:
                                    failedCount += 1
                                    consecutiveFailures += 1
                                }
                                let found = await applyAnalysisResult(
                                    result,
                                    for: message,
                                    notifyUser: false,
                                    fallbackProviderName: providerFallback,
                                    deferLogUIRefresh: selectedDestination != .scanLog,
                                    suppressGlobalErrorBanner: consecutiveFailures < 5
                                )
                                if found {
                                    foundCount += 1
                                    foundNewDeal = true
                                    if selectedDealID == nil {
                                        syncSelectionWithFilteredList()
                                    }
                                }
                            }

                            let now = Date()
                            if foundNewDeal || now.timeIntervalSince(lastProgressFlush) >= 0.25 || (skippedCount + analyzedCount) == messages.count {
                                scanProgress?.completed = skippedCount + analyzedCount
                                scanProgress?.newlyFound = foundCount
                                lastProgressFlush = now
                            }

                            if Task.isCancelled {
                                group.cancelAll()
                                break
                            }
                            while scanProgress?.isPaused == true {
                                if Task.isCancelled { break }
                                try? await Task.sleep(for: .milliseconds(200))
                            }
                            if Task.isCancelled {
                                group.cancelAll()
                                break
                            }

                            fillPool(into: &group)
                            await Task.yield()
                        }
                    }
                } else {
                    await withTaskGroup(of: (IncomingMessage, Result<DealAnalysisResult, Error>).self) { group in
                        var nextIndex = 0

                        while nextIndex < toAnalyze.count || !group.isEmpty {
                            if Task.isCancelled {
                                group.cancelAll()
                                break
                            }
                            while scanProgress?.isPaused == true {
                                if Task.isCancelled { break }
                                try? await Task.sleep(for: .milliseconds(200))
                            }
                            if Task.isCancelled {
                                group.cancelAll()
                                break
                            }

                            var activeWorkers = 0
                            while activeWorkers < maxConcurrency && nextIndex < toAnalyze.count {
                                let message = toAnalyze[nextIndex]
                                nextIndex += 1
                                activeWorkers += 1
                                let input = DealAnalysisInput(
                                    sender: message.sender,
                                    text: message.text,
                                    imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
                                    receivedAt: message.date,
                                    sourceKind: .messages,
                                    sourceMessageID: message.sourceMessageID
                                )
                                group.addTask {
                                    do {
                                        let res = try await analyzer.analyze(input: input, settings: settingsSnapshot)
                                        return (message, .success(res))
                                    } catch {
                                        return (message, .failure(error))
                                    }
                                }
                            }

                            var lastProgressFlush = Date.distantPast
                            while let (message, result) = await group.next() {
                                analyzedCount += 1
                                switch result {
                                case .success: consecutiveFailures = 0
                                case .failure:
                                    failedCount += 1
                                    consecutiveFailures += 1
                                }
                                let found = await applyAnalysisResult(
                                    result,
                                    for: message,
                                    notifyUser: false,
                                    fallbackProviderName: providerFallback,
                                    deferLogUIRefresh: selectedDestination != .scanLog,
                                    suppressGlobalErrorBanner: consecutiveFailures < 5
                                )
                                if found { foundCount += 1 }

                                let now = Date()
                                if found || now.timeIntervalSince(lastProgressFlush) >= 0.25 || (skippedCount + analyzedCount) == messages.count {
                                    scanProgress?.completed = skippedCount + analyzedCount
                                    scanProgress?.newlyFound = foundCount
                                    lastProgressFlush = now
                                }

                                if Task.isCancelled {
                                    group.cancelAll()
                                    break
                                }
                                while scanProgress?.isPaused == true {
                                    if Task.isCancelled { break }
                                    try? await Task.sleep(for: .milliseconds(200))
                                }
                                if Task.isCancelled {
                                    group.cancelAll()
                                    break
                                }

                                if nextIndex < toAnalyze.count {
                                    let nextMessage = toAnalyze[nextIndex]
                                    nextIndex += 1
                                    let nextInput = DealAnalysisInput(
                                        sender: nextMessage.sender,
                                        text: nextMessage.text,
                                        imageURLs: nextMessage.attachmentPaths.map { URL(fileURLWithPath: $0) },
                                        receivedAt: nextMessage.date,
                                        sourceKind: .messages,
                                        sourceMessageID: nextMessage.sourceMessageID
                                    )
                                    group.addTask {
                                        do {
                                            let res = try await analyzer.analyze(input: nextInput, settings: settingsSnapshot)
                                            return (nextMessage, .success(res))
                                        } catch {
                                            return (nextMessage, .failure(error))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                await reloadScanLogsFromDisk()

                if let maxRow = messages.map(\.rowID).max() {
                    let currentCursor = (await repository.loadLastMessageRowID()) ?? 0
                    if maxRow > currentCursor {
                        try? await repository.saveLastMessageRowID(maxRow)
                    }
                }

                let finalFound = scanProgress?.newlyFound ?? 0
                scanProgress = nil
                let failedSuffix = failedCount > 0 ? "（\(failedCount) 条失败，可在扫描记录重扫）" : ""
                let summary: String
                if Task.isCancelled {
                    summary = "已取消扫描：分析 \(analyzedCount) 条，发现 \(finalFound) 条优惠\(failedSuffix)"
                } else if skippedCount > 0 && analyzedCount == 0 {
                    summary = "共 \(skippedCount) 条均已扫描过，如需重跑请选「含此前判定非优惠项」或「全量重新分析」"
                } else if skippedCount > 0 {
                    summary = "扫描完成：分析 \(analyzedCount) 条（跳过 \(skippedCount) 条已扫），发现 \(finalFound) 条优惠\(failedSuffix)"
                } else {
                    summary = "扫描完成：分析 \(analyzedCount) 条，发现 \(finalFound) 条优惠\(failedSuffix)"
                }
                showToast(summary)
            } catch {
                scanProgress = nil
                globalErrorBanner = "读取信息失败：\(error.localizedDescription)"
            }
        }
    }

    public func retryAllFailedLogs() {
        batchScanTask?.cancel()
        batchScanTask = Task { [weak self] in
            guard let self else { return }
            await reloadScanLogsFromDisk()
            let targets = failedScanLogs
            guard !targets.isEmpty else {
                showToast("当前没有待重试的失败记录")
                return
            }
            scanProgress = ScanProgress(total: targets.count, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在重试失败项")
            let settingsSnapshot = settings
            let analyzer = aiAnalyzer
            let maxConcurrency: Int = switch settingsSnapshot.aiEngineMode {
            case .appleOnDevice: 2
            case .applePCC: 3
            case .cloudAPI: min(12, settingsSnapshot.clampedCloudConcurrency)
            }

            var resolvedCount = 0
            var newlyFoundCount = 0
            var stillFailedCount = 0
            var completedCount = 0

            await withTaskGroup(of: (ScanLogEntry, Result<DealAnalysisResult, Error>).self) { group in
                var nextIdx = 0
                func enqueueNext(into group: inout TaskGroup<(ScanLogEntry, Result<DealAnalysisResult, Error>)>) {
                    guard nextIdx < targets.count else { return }
                    let entry = targets[nextIdx]
                    nextIdx += 1
                    let input = DealAnalysisInput(
                        sender: entry.sender,
                        text: entry.rawText,
                        imageURLs: entry.imageFilePaths.map { URL(fileURLWithPath: $0) },
                        receivedAt: entry.effectiveMessageDate,
                        sourceKind: entry.sourceKind,
                        sourceMessageID: entry.sourceMessageID
                    )
                    group.addTask {
                        do {
                            let res = try await analyzer.analyze(input: input, settings: settingsSnapshot, skipStage1Triage: true)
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
                    case .success(let result):
                        resolvedCount += 1
                        updated.aiReason = result.reason
                        updated.errorMessage = nil
                        updated.providerName = result.providerName
                        if result.isDeal {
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
                                enableGrayZoneJudge: true,
                                enableFeedbackMemory: false,
                                duplicatePolicy: .mergeIntoExisting,
                                persistAttachments: true,
                                recordScanLog: false,
                                skipStage1Triage: true,
                                mutationOrigin: .localIngestion,
                                notifyUser: false,
                                fallbackProviderName: result.providerName
                            )
                            let ingested = await ingestionEngine.persistAnalyzedResults(
                                [result],
                                envelope: envelope,
                                persistedImagePaths: entry.imageFilePaths,
                                settings: settingsSnapshot,
                                options: retryOptions
                            )
                            newlyFoundCount += ingested.insertedDeals.count
                            updated.aiReason = ingested.logReason.isEmpty ? result.reason : ingested.logReason
                            updated.linkedDealID = ingested.primaryLinkedDealID
                            if !ingested.persistedImagePaths.isEmpty {
                                updated.imageFilePaths = ingested.persistedImagePaths
                            }
                            updated.outcome = .archived
                        } else {
                            updated.outcome = .notDeal
                        }
                        try? await repository.upsertScanLog(updated)
                    case .failure(let err):
                        stillFailedCount += 1
                        updated.errorMessage = err.localizedDescription
                        try? await repository.upsertScanLog(updated)
                    }

                    scanProgress?.completed = completedCount
                    scanProgress?.newlyFound = newlyFoundCount
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    enqueueNext(into: &group)
                }
            }

            await reloadScanLogsFromDisk()
            if selectedDestination == .failedLogs {
                syncSelectionWithFilteredList()
            }
            scanProgress = nil
            showToast("重试完成：成功 \(resolvedCount) 条（新收录 \(newlyFoundCount) 条），仍失败 \(stillFailedCount) 条")
        }
    }

    public func dismissFailedLog(_ entry: ScanLogEntry) {
        var updated = entry
        updated.outcome = .notDeal
        updated.errorMessage = nil
        updated.aiReason = "用户已人工核对，标记为非目标优惠"
        failedScanLogs.removeAll { $0.id == entry.id }
        failedScanLogsCount = failedScanLogs.count
        if selectedLogID == entry.id {
            selectedLogID = failedScanLogs.first?.id
        }
        Task { [weak self, repository] in
            try? await repository.upsertScanLog(updated)
            await self?.reloadScanLogsFromDisk()
        }
        showToast("已移出失败列表")
    }

    public func togglePauseScan() {
        scanProgress?.isPaused.toggle()
    }

    public func cancelBatchScan() {
        batchScanTask?.cancel()
        batchScanTask = nil
        scanProgress = nil
    }
}
