import AppKit
import DealRadarCore
import Foundation

public enum RescanSourceScope: String, CaseIterable, Identifiable, Sendable {
    case messages = "messages"
    case wechat = "wechat"
    case both = "both"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .messages: "仅信息"
        case .wechat: "仅微信"
        case .both: "信息 + 微信"
        }
    }
}

private struct PrecomputedWeChatOCRResult: Sendable {
    let bundleID: String
    let persistedPaths: [String]
    let ocrText: String
    let qrCodes: [DetectedQRCode]
    let combinedTriageText: String
    let rejectedAsNoise: Bool
}

extension DealStore {
    private static let maxAutomaticWeChatRetries = 3

    // MARK: - WeChat Config, Account Discovery & Connection Testing

    public func loadWeChatInitialState() async {
        let loaded = await repository.loadWeChatConfig()
        weChatConfig = loaded
        refreshWeChatAccounts()
        if loaded.monitoringEnabled && loaded.hasValidDBKey && !loaded.monitoredTargets.isEmpty && permissionStatus == .authorized {
            startWeChatMonitoring(initialGapLookback: true)
        }
    }

    public func refreshWeChatAccounts() {
        weChatAccountCandidates = WeChatDatabaseReader.discoverAccounts(
            customRootPath: weChatConfig.customDataDirectoryPath
        )
    }

    public func saveWeChatConfig(_ updated: WeChatSyncConfig, showSavedToast: Bool = true) {
        Task { [weak self, repository] in
            guard let self else { return }
            do {
                let saved = try await repository.saveWeChatConfig(updated, markSyncDirty: true, origin: .localUser)
                self.weChatConfig = saved
                self.weChatAutoRetryCounts.removeAll()
                self.refreshWeChatAccounts()
                if saved.monitoringEnabled && saved.hasValidDBKey && !saved.monitoredTargets.isEmpty && self.permissionStatus == .authorized {
                    self.startWeChatMonitoring(initialGapLookback: true)
                } else {
                    self.stopWeChatMonitoring()
                }
                if showSavedToast {
                    let syncNote = self.settings.cloudKitSyncEnabled ? "并已排队加密同步到 iCloud" : "（本机 Keychain 已保存）"
                    self.showToast("微信监听配置已保存\(syncNote)")
                }
            } catch {
                self.showToast("保存微信配置失败：\(error.localizedDescription)")
            }
        }
    }

    public func testWeChatConnectionAndLoadSessions(using draftConfig: WeChatSyncConfig) async -> Result<WeChatDatabaseReader.ConnectionTestSummary, Error> {
        isLoadingWeChatSessions = true
        defer { isLoadingWeChatSessions = false }
        do {
            let summary = try await weChatReader.testConnection(config: draftConfig)
            let account = try WeChatDatabaseReader.resolveAccount(config: draftConfig)
            let creds = draftConfig.credentials(for: account.id)
            let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: creds.dbKeyHex)
            let sessions = try await weChatReader.loadSessionsAndContacts(account: account, rawKey: rawKey)
            weChatSessions = sessions
            return .success(summary)
        } catch {
            return .failure(error)
        }
    }

    public func previewWeChatMessages(for session: WeChatSessionSummary, config: WeChatSyncConfig) async -> Result<[WeChatDecodedMessage], Error> {
        do {
            let account = try WeChatDatabaseReader.resolveAccount(config: config)
            let creds = config.credentials(for: account.id)
            let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: creds.dbKeyHex)
            let target = WeChatMonitoredTarget(
                username: session.username,
                displayName: session.displayName,
                category: session.category
            )
            let msgs = try await weChatReader.fetchLatestPreview(
                target: target,
                limit: 3,
                account: account,
                config: config,
                rawKey: rawKey
            )
            return .success(msgs)
        } catch {
            return .failure(error)
        }
    }

    public func clearWeChatLocalCache() {
        Task { [weak self, weChatReader] in
            await weChatReader.clearDecryptedCache()
            WeChatSQLCipherDecryptor.clearKeyCache()
            self?.weChatAutoRetryCounts.removeAll()
            self?.showToast("已清理微信密钥与临时图片缓存")
        }
    }

    // MARK: - Live Gap-Resilient WeChat Watcher (Off-MainActor Stat + Burst Settle + Exponential Backoff)

    public func startWeChatMonitoring(initialGapLookback: Bool = false) {
        stopWeChatMonitoring()
        guard weChatConfig.monitoringEnabled,
              weChatConfig.hasValidDBKey,
              !weChatConfig.monitoredTargets.isEmpty,
              permissionStatus == .authorized else {
            return
        }

        weChatWatcherGeneration &+= 1
        let myGen = weChatWatcherGeneration

        weChatWatcherTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.weChatWatcherGeneration == myGen {
                    self.weChatWatcherTask = nil
                }
            }

            var lastFingerprint = ""
            var wasWeChatRunning = Self.isWeChatProcessRunning()
            var pendingGapLookback = initialGapLookback
            var pendingForceAllShards = false
            var consecutiveFailures = 0
            let backoffSeconds: [Int] = [5, 15, 60, 300, 900]

            while !Task.isCancelled && self.weChatWatcherGeneration == myGen {
                guard self.weChatConfig.monitoringEnabled,
                      self.weChatConfig.hasValidDBKey,
                      !self.weChatConfig.monitoredTargets.isEmpty else {
                    break
                }

                // Detect WeChat quit -> relaunch (offline messages may pour in out of order!).
                let isRunningNow = Self.isWeChatProcessRunning()
                if isRunningNow && !wasWeChatRunning {
                    pendingGapLookback = true
                }
                wasWeChatRunning = isRunningNow

                // Run POSIX `lstat()` fingerprinting off `@MainActor` inside `weChatReader`.
                let currentFingerprint = await self.weChatReader.computeChangeFingerprint(config: self.weChatConfig)

                var sleepDelay = 5
                if pendingGapLookback || pendingForceAllShards || (!currentFingerprint.isEmpty && currentFingerprint != lastFingerprint) {
                    let triggerLookback = pendingGapLookback
                    let forceShards = pendingForceAllShards
                    let result = await self.pollWeChatIncremental(
                        forceGapLookback: triggerLookback,
                        forceAllShards: forceShards,
                        useGroupBurstSettle: true,
                        notifyUser: true
                    )
                    if result.succeeded {
                        consecutiveFailures = 0
                        pendingGapLookback = false
                        pendingForceAllShards = result.hasPendingImages
                        // Keep fingerprint stale while recent images or group bursts are settling so we re-check in 5s!
                        if !result.hasPendingImages && !currentFingerprint.isEmpty {
                            lastFingerprint = currentFingerprint
                        }
                    } else {
                        consecutiveFailures += 1
                        pendingForceAllShards = true
                        let idx = min(consecutiveFailures, backoffSeconds.count - 1)
                        sleepDelay = backoffSeconds[idx]
                    }
                }

                try? await Task.sleep(for: .seconds(sleepDelay))
            }
        }
    }

    public func stopWeChatMonitoring() {
        weChatWatcherGeneration &+= 1
        weChatWatcherTask?.cancel()
        weChatWatcherTask = nil
    }

    /// Runs a single gap-resilient incremental sync cycle across all monitored WeChat groups and subscriptions.
    /// Bundles consecutive same-sender group messages (e.g. text + follow-up screenshot/path) before AI analysis
    /// and advances per-talker cursors strictly in `sortSeq ASC` order.
    @discardableResult
    public func pollWeChatIncremental(
        forceGapLookback: Bool = false,
        forceAllShards: Bool = false,
        useGroupBurstSettle: Bool = false,
        notifyUser: Bool = true
    ) async -> (processed: Int, foundDeals: Int, succeeded: Bool, hasPendingImages: Bool) {
        guard !isWeChatPollingNow,
              scanProgress == nil,
              permissionStatus == .authorized,
              weChatConfig.hasValidDBKey,
              !weChatConfig.monitoredTargets.isEmpty else {
            return (0, 0, false, false)
        }

        isWeChatPollingNow = true
        defer { isWeChatPollingNow = false }

        do {
            let batch = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
                config: weChatConfig,
                reader: weChatReader,
                repository: repository,
                forceGapLookback: forceGapLookback,
                forceAllShards: forceAllShards,
                groupBurstSettleSeconds: useGroupBurstSettle ? WeChatGapResilientSyncService.defaultGroupBurstSettleSeconds : 0,
                decodeImages: false
            )
            let resolvedAccount = batch.account ?? (try? WeChatDatabaseReader.resolveAccount(config: weChatConfig))
            let priorTextSnapshot = recentWeChatGroupTextsBySender
            let bundles = settings.aiEngineMode == .appleOnDevice
                ? WeChatMessageBundler.bundleForOnDeviceAI(batch.newMessages, priorTextBySender: priorTextSnapshot)
                : WeChatMessageBundler.bundle(batch.newMessages, priorTextBySender: priorTextSnapshot)
            WeChatMessageBundler.updatePriorTextMemory(&recentWeChatGroupTextsBySender, with: batch.newMessages)

            var foundDeals = 0
            var processedCount = 0
            var failedTalkers = Set<String>()
            var safeCursorsByTalker: [String: WeChatSyncCursor] = [:]
            var wasCancelled = false

            let byTalker = Dictionary(grouping: bundles, by: \.talker)
            let orderedTalkers = byTalker.keys.sorted()

            for talker in orderedTalkers {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }
                let talkerBundles = (byTalker[talker] ?? []).sorted { lhs, rhs in
                    if lhs.maxSortSeq != rhs.maxSortSeq { return lhs.maxSortSeq < rhs.maxSortSeq }
                    return lhs.primaryMessageID < rhs.primaryMessageID
                }

                for bundle in talkerBundles {
                    if Task.isCancelled {
                        wasCancelled = true
                        break
                    }
                    let priorFailures = weChatAutoRetryCounts[bundle.primaryMessageID] ?? 0
                    if priorFailures >= Self.maxAutomaticWeChatRetries {
                        continue
                    }

                    let outcome = await processWeChatBundle(
                        bundle,
                        account: resolvedAccount,
                        rescanMode: .unscannedAndFailed,
                        notifyUser: notifyUser,
                        deduplicateFailedLog: true
                    )
                    processedCount += bundle.messages.count
                    switch outcome {
                    case .foundDeal(let count):
                        foundDeals += count
                        globalErrorBanner = nil
                        weChatAutoRetryCounts.removeValue(forKey: bundle.primaryMessageID)
                    case .failed:
                        let nextFail = priorFailures + 1
                        weChatAutoRetryCounts[bundle.primaryMessageID] = nextFail
                        if nextFail < Self.maxAutomaticWeChatRetries {
                            failedTalkers.insert(bundle.talker)
                        }
                    case .skipped, .analyzedNoDeal:
                        weChatAutoRetryCounts.removeValue(forKey: bundle.primaryMessageID)
                    }

                    if !failedTalkers.contains(bundle.talker) {
                        if let existing = safeCursorsByTalker[bundle.talker] {
                            safeCursorsByTalker[bundle.talker] = WeChatSyncCursor(
                                accountID: batch.accountID,
                                talker: bundle.talker,
                                lastSortSeq: max(existing.lastSortSeq, bundle.maxSortSeq),
                                lastCreateTime: max(existing.lastCreateTime, bundle.maxCreateTime),
                                lastServerID: max(existing.lastServerID, bundle.maxServerID),
                                updatedAt: Date()
                            )
                        } else {
                            safeCursorsByTalker[bundle.talker] = WeChatSyncCursor(
                                accountID: batch.accountID,
                                talker: bundle.talker,
                                lastSortSeq: bundle.maxSortSeq,
                                lastCreateTime: bundle.maxCreateTime,
                                lastServerID: bundle.maxServerID,
                                updatedAt: Date()
                            )
                        }
                    }
                }
            }

            let existingCursors = (try? await repository.loadWeChatCursors(accountID: batch.accountID)) ?? [:]
            var finalCursorsToAdvance: [WeChatSyncCursor] = []
            for precomputed in batch.cursorsToAdvance {
                if failedTalkers.contains(precomputed.talker) || wasCancelled {
                    if var safe = safeCursorsByTalker[precomputed.talker] {
                        if let prev = existingCursors[precomputed.talker] {
                            safe.updatedAt = prev.updatedAt
                        }
                        finalCursorsToAdvance.append(safe)
                    }
                } else {
                    finalCursorsToAdvance.append(precomputed)
                }
            }
            if !finalCursorsToAdvance.isEmpty {
                try? await repository.advanceWeChatCursors(finalCursorsToAdvance)
            }

            lastWeChatSyncAt = Date()
            let cleanCompletion = !wasCancelled && failedTalkers.isEmpty
            if cleanCompletion && !batch.hasPendingImages {
                await WeChatGapResilientSyncService.commitCleanSyncCheckpoints(for: batch, reader: weChatReader)
            }
            if !batch.initializedTalkers.isEmpty && processedCount == 0 {
                lastWeChatSyncSummary = "已初始化 \(batch.initializedTalkers.count) 个会话水位线"
            } else if !failedTalkers.isEmpty {
                lastWeChatSyncSummary = "同步 \(processedCount) 条（部分失败，退避后自动重试）"
            } else if batch.hasPendingImages {
                lastWeChatSyncSummary = foundDeals > 0
                    ? "同步 \(processedCount) 条，新增 \(foundDeals) 条优惠（等待图片/连续消息聚合…）"
                    : "检测到新消息/图片，等待聚合完成后分析…"
            } else if foundDeals > 0 {
                lastWeChatSyncSummary = "同步 \(processedCount) 条，新增 \(foundDeals) 条优惠"
            } else if processedCount > 0 {
                lastWeChatSyncSummary = "同步 \(processedCount) 条（无新优惠）"
            } else {
                lastWeChatSyncSummary = batch.ranGapLookback ? "空档回看完成，无遗漏新消息" : "已是最新"
            }
            return (processedCount, foundDeals, cleanCompletion, batch.hasPendingImages)
        } catch {
            lastWeChatSyncSummary = "同步失败：\(error.localizedDescription)"
            return (0, 0, false, false)
        }
    }

    // MARK: - Historical WeChat Replay (Group Context Bundling + Batch Triage + Concurrent Pool)

    public func startCombinedRescan(
        from startDate: Date,
        to endDate: Date,
        mode: RescanMode,
        scope: RescanSourceScope,
        maxWeChatMessages: Int? = nil
    ) {
        switch scope {
        case .messages:
            startManualRescan(from: startDate, to: endDate, mode: mode)
        case .wechat:
            startWeChatReplay(from: startDate, to: endDate, mode: mode, maxMessages: maxWeChatMessages)
        case .both:
            startUnifiedMessagesAndWeChatReplay(
                from: startDate,
                to: endDate,
                mode: mode,
                maxWeChatMessages: maxWeChatMessages
            )
        }
    }

    public func startWeChatReplay(
        from startDate: Date,
        to endDate: Date,
        mode: RescanMode,
        maxMessages: Int? = nil
    ) {
        guard permissionStatus == .authorized else {
            globalErrorBanner = "未获得「完全磁盘访问权限」，无法读取微信本地数据库。"
            return
        }
        guard weChatConfig.hasValidDBKey else {
            showToast("请先在「设置 → 微信监听」填写 64 位微信数据库密钥")
            return
        }
        guard !weChatConfig.monitoredTargets.isEmpty else {
            showToast("请先在「设置 → 微信监听」勾选要回放的微信群或订阅号")
            return
        }

        batchScanTask?.cancel()
        batchScanTask = Task { [weak self] in
            guard let self else { return }
            do {
                scanProgress = ScanProgress(total: 0, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在按页只读扫描微信历史消息…")
                globalErrorBanner = nil

                let (account, accountID, allMessages, totalBeforeCap) = try await WeChatGapResilientSyncService.fetchReplayMessages(
                    config: weChatConfig,
                    from: startDate,
                    to: endDate,
                    reader: weChatReader,
                    decodeImages: false,
                    maxMessages: maxMessages
                )
                if Task.isCancelled {
                    scanProgress = nil
                    return
                }
                if allMessages.isEmpty {
                    scanProgress = nil
                    showToast("所选时间范围内没有监听会话的微信消息")
                    return
                }

                let (foundCount, skippedCount, failedCount) = await runWeChatReplayPipeline(
                    messages: allMessages,
                    account: account,
                    accountID: accountID,
                    mode: mode
                )
                scanProgress = nil
                await reloadScanLogsFromDisk()

                let capNote = totalBeforeCap > allMessages.count ? "（区间共 \(totalBeforeCap) 条，已取最近 \(allMessages.count) 条）" : ""
                if failedCount > 0 {
                    showToast("微信回放完成\(capNote)：新增 \(foundCount) 条优惠，跳过 \(skippedCount) 组，失败 \(failedCount) 组")
                } else {
                    showToast("微信回放完成\(capNote)：新增 \(foundCount) 条优惠（跳过 \(skippedCount) 组已扫描）")
                }
            } catch {
                scanProgress = nil
                globalErrorBanner = "微信历史回放失败：\(error.localizedDescription)"
            }
        }
    }

    private func startUnifiedMessagesAndWeChatReplay(
        from startDate: Date,
        to endDate: Date,
        mode: RescanMode,
        maxWeChatMessages: Int? = nil
    ) {
        guard permissionStatus == .authorized else {
            globalErrorBanner = "未获得「完全磁盘访问权限」，无法读取信息与微信数据。"
            return
        }
        batchScanTask?.cancel()
        batchScanTask = Task { [weak self] in
            guard let self else { return }
            do {
                scanProgress = ScanProgress(total: 0, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在读取信息与微信历史…")
                let smsMessages = (try? await messagesReader.fetchMessagesAsync(from: startDate, to: endDate, limit: 500_000)) ?? []
                var wxAccount: WeChatAccountCandidate?
                var wxAccountID = weChatConfig.accountID
                var wxMessages: [WeChatDecodedMessage] = []
                if weChatConfig.hasValidDBKey && !weChatConfig.monitoredTargets.isEmpty {
                    let wxResult = try await WeChatGapResilientSyncService.fetchReplayMessages(
                        config: weChatConfig,
                        from: startDate,
                        to: endDate,
                        reader: weChatReader,
                        decodeImages: false,
                        maxMessages: maxWeChatMessages
                    )
                    wxAccount = wxResult.account
                    wxAccountID = wxResult.accountID
                    wxMessages = wxResult.messages
                }
                if Task.isCancelled {
                    scanProgress = nil
                    return
                }
                let wxBundleCount = WeChatMessageBundler.bundle(wxMessages).count
                let totalCount = smsMessages.count + wxBundleCount
                if totalCount == 0 {
                    scanProgress = nil
                    showToast("所选时间内没有新信息或微信消息")
                    return
                }

                var foundTotal = 0
                var skippedTotal = 0
                var failedTotal = 0

                if !smsMessages.isEmpty {
                    scanProgress = ScanProgress(total: totalCount, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在扫描信息")
                    for (idx, msg) in smsMessages.enumerated() {
                        if Task.isCancelled { break }
                        while scanProgress?.isPaused == true {
                            if Task.isCancelled { break }
                            try? await Task.sleep(for: .milliseconds(200))
                        }
                        let outcome = await processIncomingMessage(msg, rescanMode: mode, notifyUser: false)
                        switch outcome {
                        case .foundDeal: foundTotal += 1
                        case .skipped: skippedTotal += 1
                        case .analyzedNoDeal: break
                        }
                        scanProgress?.completed = idx + 1
                        scanProgress?.newlyFound = foundTotal
                    }
                }

                if !Task.isCancelled && !wxMessages.isEmpty {
                    let (wxFound, wxSkipped, wxFailed) = await runWeChatReplayPipeline(
                        messages: wxMessages,
                        account: wxAccount,
                        accountID: wxAccountID,
                        mode: mode,
                        progressBaseCompleted: smsMessages.count,
                        progressTotalOverride: totalCount,
                        progressBaseFound: foundTotal
                    )
                    foundTotal += wxFound
                    skippedTotal += wxSkipped
                    failedTotal += wxFailed
                }

                scanProgress = nil
                await reloadScanLogsFromDisk()
                showToast("联合回放完成：新增 \(foundTotal) 条优惠（跳过 \(skippedTotal) 项，失败 \(failedTotal) 项）")
            } catch {
                scanProgress = nil
                globalErrorBanner = "联合回放失败：\(error.localizedDescription)"
            }
        }
    }

    private enum WeChatReplayPoolEvent: Sendable {
        case triageCompleted(rejected: [WeChatMessageBundle], hits: [WeChatMessageBundle], failures: [(WeChatMessageBundle, String)])
        case extractionCompleted(WeChatMessageBundle, WeChatPreparedExtraction, isLocalImageLane: Bool)
    }

    private func runWeChatReplayPipeline(
        messages: [WeChatDecodedMessage],
        account: WeChatAccountCandidate?,
        accountID: String,
        mode: RescanMode,
        progressBaseCompleted: Int = 0,
        progressTotalOverride: Int? = nil,
        progressBaseFound: Int = 0
    ) async -> (found: Int, skipped: Int, failed: Int) {
        // Use crisp 1-by-1 + QR-context bundling for 3B Apple On-Device AI, and full burst bundling for 35B/Cloud AI!
        let bundles = settings.aiEngineMode == .appleOnDevice
            ? WeChatMessageBundler.bundleForOnDeviceAI(messages)
            : WeChatMessageBundler.bundle(messages)
        let total = progressTotalOverride ?? bundles.count
        scanProgress = ScanProgress(
            total: total,
            completed: progressBaseCompleted,
            newlyFound: progressBaseFound,
            isPaused: false,
            statusLabel: "已将 \(messages.count) 条微信消息聚合为 \(bundles.count) 组会话上下文…"
        )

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
            let shouldSkip: Bool = switch mode {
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
        scanProgress?.completed = progressBaseCompleted + completed

        let isCloudMode = settings.aiEngineMode == .cloudAPI
        let useOCRTextOnlyToCloud = isCloudMode && settings.cloudVisionStrategy == .ocrTextOnlyToCloud
        let useDedicatedLocalImageLane = isCloudMode && settings.cloudVisionStrategy == .routeImagesToLocalAI
        let primaryMaxConcurrency = isCloudMode ? settings.clampedCloudConcurrency : 2
        let localImageMaxConcurrency = 2
        let batchMaxCount = isCloudMode ? settings.clampedCloudBatchSize : 6
        let batchMaxChars = isCloudMode ? settings.cloudBatchMaxChars : 1100

        let textOnlyBundles = pendingBundles.filter { !$0.hasImages }
        let imageBundles = pendingBundles.filter(\.hasImages)

        // When using `ocrTextOnlyToCloud`, decode `.dat` images into scratch files, run Vision OCR/QR ONCE,
        // and apply the 2-case local noise pre-filter BEFORE copying into `AttachmentStore` so memes and
        // payment receipts never touch disk storage and Vision OCR never runs twice!
        var precomputedTriageOCRByBundleID: [String: String] = [:]
        var precomputedOCRTupleByBundleID: [String: (ocrText: String, qrCodes: [DetectedQRCode])] = [:]
        var precomputedPathsByBundleID: [String: [String]] = [:]
        var noiseRejectedBundleIDs = Set<String>()

        if useOCRTextOnlyToCloud && !imageBundles.isEmpty {
            scanProgress?.statusLabel = "正在对 \(imageBundles.count) 组含图消息进行本地 Vision OCR 与噪音预筛…"
            let accCopy = account
            let cfgCopy = weChatConfig
            let settingsCopy = settings
            let readerCopy = weChatReader
            let repoCopy = repository
            await withTaskGroup(of: PrecomputedWeChatOCRResult.self) { ocrGroup in
                for bundle in imageBundles {
                    ocrGroup.addTask {
                        var decodedPayloads: [Data] = []
                        for imgMsg in bundle.imageMessages {
                            let imgData: Data?
                            if let existingPath = imgMsg.decodedImagePath {
                                imgData = try? Data(contentsOf: URL(fileURLWithPath: existingPath))
                                try? FileManager.default.removeItem(atPath: existingPath)
                            } else if let accCopy {
                                imgData = await readerCopy.decodeImageData(for: imgMsg, account: accCopy, config: cfgCopy)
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
                                combinedTriageText: "",
                                rejectedAsNoise: false
                            )
                        }

                        async let ocrTask = VisionOCRService.recognizeText(from: scratchURLs)
                        async let qrTask = VisionOCRService.detectQRCodes(from: scratchURLs)
                        let ocr = await ocrTask.trimmingCharacters(in: .whitespacesAndNewlines)
                        let qrs = await qrTask

                        let shouldPreFilter = WeChatMessageBundler.shouldRunLocalGroupImagePreFilter(
                            talkerCategory: bundle.talkerCategory,
                            settings: settingsCopy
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
                                        combinedTriageText: "",
                                        rejectedAsNoise: true
                                    )
                                }
                                // Keep accompanying non-image text, drop noise image before touching AttachmentStore.
                                return PrecomputedWeChatOCRResult(
                                    bundleID: bundle.primaryMessageID,
                                    persistedPaths: [],
                                    ocrText: "",
                                    qrCodes: [],
                                    combinedTriageText: "",
                                    rejectedAsNoise: false
                                )
                            }
                        }

                        // Passed filter (or pre-filter disabled): ingest into AttachmentStore & remap QR image paths.
                        var persistedPaths: [String] = []
                        var seen = Set<String>()
                        var scratchToPersisted: [String: String] = [:]
                        for tmpURL in scratchURLs {
                            if let data = dataByScratchPath[tmpURL.path],
                               let stored = try? await repoCopy.attachments.ingestImageData(data) {
                                scratchToPersisted[tmpURL.path] = stored.fileURL.path
                                if seen.insert(stored.fileURL.path).inserted {
                                    persistedPaths.append(stored.fileURL.path)
                                }
                            }
                        }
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
                        providerName: activeEngineLabel,
                        linkedDealID: nil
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
            scanProgress?.completed = min(total, progressBaseCompleted + completed)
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

        let triageChunks: [[WeChatMessageBundle]] = (settings.aiEngineMode == .applePCC)
            ? []
            : AIAnalyzerService.makeDenseTriageChunks(
                items: bundlesForTriage,
                maxCount: batchMaxCount,
                maxChars: batchMaxChars,
                textLength: { triageTextForBundle($0).count }
            )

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
        scanProgress?.statusLabel = "正在并行分析微信消息\(laneDesc)…"

        var found = 0
        var failed = 0
        var minFailedSeqByTalker: [String: Int64] = [:]

        let aiSettingsSnapshot = settings
        let weChatConfigSnapshot = weChatConfig
        let analyzer = self.aiAnalyzer
        let repo = self.repository
        let reader = self.weChatReader
        let skipTriageFlag = (settings.aiEngineMode != .applePCC)

        // Continuous sliding dual-pool TaskGroup (matches DealStore+Scanning.swift throughput!):
        // Saturates ALL `primaryMaxConcurrency` slots with BOTH Stage-1 dense triage chunks and Stage-2 extractions
        // simultaneously, while running local Apple AI image bundles in parallel on a dedicated 2-way ANE lane!
        await withTaskGroup(of: WeChatReplayPoolEvent.self) { group in
            var nextChunkIdx = 0
            var activePrimary = 0
            var activeLocalImages = 0

            func enqueueTriageChunk(_ chunk: [WeChatMessageBundle], into group: inout TaskGroup<WeChatReplayPoolEvent>) {
                activePrimary += 1
                group.addTask {
                    let items = chunk.map { (sender: $0.talkerDisplayName, text: triageTextForBundle($0)) }
                    let verdicts: [Result<Bool, Error>] = if isCloudMode {
                        await analyzer.triageChunkWithCloudAPI(items: items, settings: aiSettingsSnapshot)
                    } else {
                        await analyzer.triageChunkWithAppleOnDevice(items: items, settings: aiSettingsSnapshot)
                    }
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
                group.addTask {
                    let extraction = await Self.extractWeChatBundleConcurrently(
                        bundle,
                        account: account,
                        weChatConfig: weChatConfigSnapshot,
                        rescanMode: mode,
                        skipStage1AlreadyPassed: stage1Passed,
                        preIngestedImagePaths: prePaths,
                        precomputedOCR: preOCR,
                        settings: aiSettingsSnapshot,
                        repository: repo,
                        reader: reader,
                        analyzer: analyzer
                    )
                    return .extractionCompleted(bundle, extraction, isLocalImageLane: isLocalImageLane)
                }
            }

            func fillPools(isPaused: Bool, into group: inout TaskGroup<WeChatReplayPoolEvent>) {
                guard !Task.isCancelled && !isPaused else { return }
                while activePrimary < primaryMaxConcurrency {
                    if !pendingPrimaryStage2.isEmpty {
                        let nextBundle = pendingPrimaryStage2.removeFirst()
                        enqueueExtraction(nextBundle, isLocalImageLane: false, into: &group)
                    } else if nextChunkIdx < triageChunks.count {
                        let chunk = triageChunks[nextChunkIdx]
                        nextChunkIdx += 1
                        enqueueTriageChunk(chunk, into: &group)
                    } else {
                        break
                    }
                }
                while activeLocalImages < localImageMaxConcurrency && !pendingLocalImageStage2.isEmpty {
                    let nextImgBundle = pendingLocalImageStage2.removeFirst()
                    enqueueExtraction(nextImgBundle, isLocalImageLane: true, into: &group)
                }
            }

            fillPools(isPaused: scanProgress?.isPaused == true, into: &group)

            while let event = await group.next() {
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
                                    providerName: activeEngineLabel,
                                    linkedDealID: nil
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
                        }
                    }
                    if !hits.isEmpty {
                        pendingPrimaryStage2.append(contentsOf: hits)
                    }
                    for (bundle, _) in failures {
                        // Fall back to direct Stage-2 extraction if triage chunk failed transiently.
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
                            notifyUser: false,
                            deduplicateFailedLog: true
                        )
                        completed += 1
                        switch outcome {
                        case .foundDeal(let count):
                            found += count
                            if selectedDealID == nil { syncSelectionWithFilteredList() }
                        case .skipped:
                            skipped += 1
                        case .failed:
                            failed += 1
                            let currentMin = minFailedSeqByTalker[bundle.talker] ?? Int64.max
                            minFailedSeqByTalker[bundle.talker] = min(currentMin, bundle.maxSortSeq)
                        case .analyzedNoDeal:
                            break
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

                scanProgress?.completed = min(total, progressBaseCompleted + completed)
                scanProgress?.newlyFound = progressBaseFound + found

                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                while scanProgress?.isPaused == true {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if !Task.isCancelled {
                    fillPools(isPaused: scanProgress?.isPaused == true, into: &group)
                }
            }
        }

        // Advance each talker's cursor strictly below any failed bundle's `sortSeq` (safe under out-of-order completion!).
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
        return (found, skipped, failed)
    }

    // MARK: - Unified Bundle Extraction, Multi-Offer Splitting & Cross-Source Dedup

    private enum WeChatProcessOutcome {
        case foundDeal(Int)
        case skipped
        case analyzedNoDeal
        case failed
    }

    private enum WeChatPreparedExtraction: Sendable {
        case skipped
        case stage1Rejected(input: DealAnalysisInput, contentHash: String, persistedPaths: [String])
        case analyzed(input: DealAnalysisInput, contentHash: String, persistedPaths: [String], results: [DealAnalysisResult])
        case failed(input: DealAnalysisInput, contentHash: String, persistedPaths: [String], errorDescription: String)
    }

    private static func extractWeChatBundleConcurrently(
        _ bundle: WeChatMessageBundle,
        account: WeChatAccountCandidate?,
        weChatConfig: WeChatSyncConfig,
        rescanMode: RescanMode,
        skipStage1AlreadyPassed: Bool,
        preIngestedImagePaths: [String]? = nil,
        precomputedOCR precomputedOCRInput: (ocrText: String, qrCodes: [DetectedQRCode])? = nil,
        settings: AppSettings,
        repository: DealRepository,
        reader: WeChatDatabaseReader,
        analyzer: AIAnalyzerService
    ) async -> WeChatPreparedExtraction {
        let engine = IngestionEngine(repository: repository, aiAnalyzer: analyzer)
        var allInDealsByID = true
        var allInLogsByID = true
        for id in bundle.allSourceMessageIDs {
            if allInDealsByID {
                if !(await repository.hasDealMatching(sourceMessageID: id, contentHash: "")) {
                    allInDealsByID = false
                }
            }
            if allInLogsByID {
                if !(await engine.hasProcessedNonFailedScanLog(sourceMessageID: id, contentHash: "")) {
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

        // Decode `.dat` images and run the deterministic 2-case group image pre-filter BEFORE ingesting into
        // `AttachmentStore`, so memes and payment/repayment receipts NEVER touch disk storage and Vision OCR/QR
        // only runs ONCE per kept image!
        var persistedImagePaths: [String] = []
        var precomputedOCR: (ocrText: String, qrCodes: [DetectedQRCode])? = precomputedOCRInput

        if let preIngestedImagePaths {
            persistedImagePaths = preIngestedImagePaths
            // Only run OCR here if caller supplied pre-ingested paths without already precomputing OCR/QR.
            if precomputedOCR == nil && !persistedImagePaths.isEmpty && shouldRunLocalImagePreFilter {
                let urls = persistedImagePaths.map { URL(fileURLWithPath: $0) }
                async let ocrT = VisionOCRService.recognizeText(from: urls)
                async let qrT = VisionOCRService.detectQRCodes(from: urls)
                let ocr = await ocrT
                let qrs = await qrT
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
                    async let ocrT = VisionOCRService.recognizeText(from: scratchURLs)
                    async let qrT = VisionOCRService.detectQRCodes(from: scratchURLs)
                    let ocr = await ocrT
                    let qrs = await qrT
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
                        // Passed 2-case filter (`.qrCode` or `.promoPoster`): ingest into AttachmentStore & remap QR paths.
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
        let alreadyInLogsByHash = await engine.hasProcessedNonFailedScanLog(sourceMessageID: nil, contentHash: contentHash)
        let shouldSkipByHash: Bool = switch rescanMode {
        case .unscannedAndFailed: alreadyInDealsByHash || alreadyInLogsByHash
        case .includeNotDeals: alreadyInDealsByHash
        case .full: false
        }
        if shouldSkipByHash {
            return .skipped
        }

        let input = DealAnalysisInput(
            sender: bundle.talkerDisplayName,
            text: aiText,
            imageURLs: persistedImagePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: bundle.createTime,
            sourceKind: .wechat,
            sourceMessageID: bundle.primaryMessageID,
            feedbackExamples: (try? await repository.retrieveFeedbackExamples(for: aiText)) ?? []
        )

        do {
            if persistedImagePaths.isEmpty && !skipStage1AlreadyPassed {
                let triageVerdict: Result<Bool, Error> = switch settings.aiEngineMode {
                case .appleOnDevice:
                    (await analyzer.triageChunkWithAppleOnDevice(items: [(sender: bundle.talkerDisplayName, text: aiText)], settings: settings)).first ?? .success(true)
                case .cloudAPI:
                    (await analyzer.triageChunkWithCloudAPI(items: [(sender: bundle.talkerDisplayName, text: aiText)], settings: settings)).first ?? .success(true)
                case .applePCC:
                    .success(true)
                }
                if case .success(false) = triageVerdict {
                    return .stage1Rejected(input: input, contentHash: contentHash, persistedPaths: persistedImagePaths)
                }
            }

            let useMultiOffer = !persistedImagePaths.isEmpty || bundle.messages.count > 1 || aiText.count >= 120
            let results: [DealAnalysisResult]
            if useMultiOffer {
                results = try await analyzer.analyzeMultiple(
                    input: input,
                    settings: settings,
                    precomputedOCR: precomputedOCR
                )
            } else {
                results = [try await analyzer.analyze(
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

    private func processWeChatBundle(
        _ bundle: WeChatMessageBundle,
        account: WeChatAccountCandidate?,
        rescanMode: RescanMode,
        notifyUser: Bool,
        skipStage1AlreadyPassed: Bool = false,
        deduplicateFailedLog: Bool = true
    ) async -> WeChatProcessOutcome {
        let extraction = await Self.extractWeChatBundleConcurrently(
            bundle,
            account: account,
            weChatConfig: weChatConfig,
            rescanMode: rescanMode,
            skipStage1AlreadyPassed: skipStage1AlreadyPassed,
            settings: settings,
            repository: repository,
            reader: weChatReader,
            analyzer: aiAnalyzer
        )
        return await finalizeWeChatBundleExtraction(
            bundle: bundle,
            extraction: extraction,
            notifyUser: notifyUser,
            deduplicateFailedLog: deduplicateFailedLog
        )
    }

    private func finalizeWeChatBundleExtraction(
        bundle: WeChatMessageBundle,
        extraction: WeChatPreparedExtraction,
        notifyUser: Bool,
        deduplicateFailedLog: Bool
    ) async -> WeChatProcessOutcome {
        switch extraction {
        case .skipped:
            return .skipped

        case .stage1Rejected(let input, let contentHash, let persistedImagePaths):
            await persistBundleScanLogs(
                bundle: bundle,
                input: input,
                contentHash: contentHash,
                persistedPaths: persistedImagePaths,
                outcome: .notDeal,
                reason: "阶段一快筛判定非目标优惠",
                errorMessage: nil,
                providerName: activeEngineLabel,
                linkedDealID: nil,
                deduplicateFailed: false
            )
            return .analyzedNoDeal

        case .failed(let input, let contentHash, let persistedImagePaths, let errorDescription):
            await persistBundleScanLogs(
                bundle: bundle,
                input: input,
                contentHash: contentHash,
                persistedPaths: persistedImagePaths,
                outcome: .failed,
                reason: "",
                errorMessage: errorDescription,
                providerName: activeEngineLabel,
                linkedDealID: nil,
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
            options.persistAttachments = false // Already persisted into AttachmentStore during concurrent extraction.
            options.fallbackProviderName = activeEngineLabel

            let outcome = await ingestionEngine.persistAnalyzedResults(
                results,
                envelope: envelope,
                persistedImagePaths: persistedImagePaths,
                settings: settings,
                options: options
            )
            if notifyUser && settings.notifyNewDeals {
                for deal in outcome.insertedDeals {
                    notifications.notifyNewDeal(deal)
                }
            }
            if selectedDestination == .scanLog {
                await reloadScanLogsFromDisk()
            }
            return outcome.insertedDeals.isEmpty ? .analyzedNoDeal : .foundDeal(outcome.insertedDeals.count)
        }
    }

    private func persistBundleScanLogs(
        bundle: WeChatMessageBundle,
        input: DealAnalysisInput,
        contentHash: String,
        persistedPaths: [String],
        outcome: ScanOutcome,
        reason: String,
        errorMessage: String?,
        providerName: String,
        linkedDealID: UUID?,
        deduplicateFailed: Bool
    ) async {
        // Record every constituent message ID so future polls/replays never re-analyze follow-up images/notes!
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
                linkedDealID: linkedDealID
            )
            if deduplicateFailed && outcome == .failed {
                try? await repository.upsertDeduplicatedFailedScanLog(entry)
            } else {
                try? await repository.upsertScanLog(entry)
            }
        }
        if selectedDestination == .scanLog {
            await reloadScanLogsFromDisk()
        }
    }

    private static func isWeChatProcessRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.tencent.xinWeChat"
        }
    }
}
