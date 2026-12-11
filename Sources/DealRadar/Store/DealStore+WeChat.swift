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

    // MARK: - Live Gap-Resilient WeChat Watcher (Off-MainActor Stat + Exponential Backoff)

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
                        notifyUser: true
                    )
                    if result.succeeded {
                        consecutiveFailures = 0
                        pendingGapLookback = false
                        pendingForceAllShards = result.hasPendingImages
                        // Keep fingerprint stale while recent images are still downloading so we re-check in 5s!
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
    /// Advances per-talker cursors strictly in `sortSeq ASC` order up to contiguous successfully processed messages.
    @discardableResult
    public func pollWeChatIncremental(
        forceGapLookback: Bool = false,
        forceAllShards: Bool = false,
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
                decodeImages: false
            )
            let resolvedAccount = batch.account ?? (try? WeChatDatabaseReader.resolveAccount(config: weChatConfig))

            var foundDeals = 0
            var processedCount = 0
            var failedTalkers = Set<String>()
            var safeCursorsByTalker: [String: WeChatSyncCursor] = [:]
            var wasCancelled = false

            // Group messages by talker and process strictly in `sortSeq ASC` order so contiguous cursor tracking is exact!
            let byTalker = Dictionary(grouping: batch.newMessages, by: \.talker)
            let orderedTalkers = byTalker.keys.sorted()

            for talker in orderedTalkers {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }
                let talkerMessages = (byTalker[talker] ?? []).sorted { lhs, rhs in
                    if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
                    return lhs.sourceMessageID < rhs.sourceMessageID
                }

                for msg in talkerMessages {
                    if Task.isCancelled {
                        wasCancelled = true
                        break
                    }
                    // Cap automatic retries for persistently failing messages so we never spin in a retry storm.
                    let priorFailures = weChatAutoRetryCounts[msg.sourceMessageID] ?? 0
                    if priorFailures >= Self.maxAutomaticWeChatRetries {
                        continue
                    }

                    let outcome = await processDecodedWeChatMessage(
                        msg,
                        account: resolvedAccount,
                        rescanMode: .unscannedAndFailed,
                        notifyUser: notifyUser,
                        deduplicateFailedLog: true
                    )
                    processedCount += 1
                    switch outcome {
                    case .foundDeal(let count):
                        foundDeals += count
                        globalErrorBanner = nil
                        weChatAutoRetryCounts.removeValue(forKey: msg.sourceMessageID)
                    case .failed:
                        let nextFail = priorFailures + 1
                        weChatAutoRetryCounts[msg.sourceMessageID] = nextFail
                        if nextFail < Self.maxAutomaticWeChatRetries {
                            failedTalkers.insert(msg.talker)
                        }
                    case .skipped, .analyzedNoDeal:
                        weChatAutoRetryCounts.removeValue(forKey: msg.sourceMessageID)
                    }

                    if !failedTalkers.contains(msg.talker) {
                        let ts = Int64(msg.createTime.timeIntervalSince1970)
                        if let existing = safeCursorsByTalker[msg.talker] {
                            safeCursorsByTalker[msg.talker] = WeChatSyncCursor(
                                accountID: batch.accountID,
                                talker: msg.talker,
                                lastSortSeq: max(existing.lastSortSeq, msg.sortSeq),
                                lastCreateTime: max(existing.lastCreateTime, ts),
                                lastServerID: max(existing.lastServerID, msg.serverID),
                                updatedAt: Date()
                            )
                        } else {
                            safeCursorsByTalker[msg.talker] = WeChatSyncCursor(
                                accountID: batch.accountID,
                                talker: msg.talker,
                                lastSortSeq: msg.sortSeq,
                                lastCreateTime: ts,
                                lastServerID: msg.serverID,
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
                        // Preserve existing `updatedAt` so next tick keeps gap awareness!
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
                    ? "同步 \(processedCount) 条，新增 \(foundDeals) 条优惠（等待图片下载完成…）"
                    : "检测到新图片消息，等待微信下载完成后分析…"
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

    // MARK: - Historical WeChat Replay (Dense Batch Triage + Concurrent Pool)

    public func startCombinedRescan(
        from startDate: Date,
        to endDate: Date,
        mode: RescanMode,
        scope: RescanSourceScope
    ) {
        switch scope {
        case .messages:
            startManualRescan(from: startDate, to: endDate, mode: mode)
        case .wechat:
            startWeChatReplay(from: startDate, to: endDate, mode: mode)
        case .both:
            startUnifiedMessagesAndWeChatReplay(from: startDate, to: endDate, mode: mode)
        }
    }

    public func startWeChatReplay(from startDate: Date, to endDate: Date, mode: RescanMode) {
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

                let (account, accountID, allMessages) = try await WeChatGapResilientSyncService.fetchReplayMessages(
                    config: weChatConfig,
                    from: startDate,
                    to: endDate,
                    reader: weChatReader,
                    decodeImages: false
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

                if failedCount > 0 {
                    showToast("微信回放完成：新增 \(foundCount) 条优惠，跳过 \(skippedCount) 条，失败 \(failedCount) 条")
                } else {
                    showToast("微信回放完成：新增 \(foundCount) 条优惠（跳过 \(skippedCount) 条已扫描）")
                }
            } catch {
                scanProgress = nil
                globalErrorBanner = "微信历史回放失败：\(error.localizedDescription)"
            }
        }
    }

    private func startUnifiedMessagesAndWeChatReplay(from startDate: Date, to endDate: Date, mode: RescanMode) {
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
                        decodeImages: false
                    )
                    wxAccount = wxResult.account
                    wxAccountID = wxResult.accountID
                    wxMessages = wxResult.messages
                }
                if Task.isCancelled {
                    scanProgress = nil
                    return
                }
                let totalCount = smsMessages.count + wxMessages.count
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
                showToast("联合回放完成：新增 \(foundTotal) 条优惠（跳过 \(skippedTotal) 条，失败 \(failedTotal) 条）")
            } catch {
                scanProgress = nil
                globalErrorBanner = "联合回放失败：\(error.localizedDescription)"
            }
        }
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
        let total = progressTotalOverride ?? messages.count
        scanProgress = ScanProgress(
            total: total,
            completed: progressBaseCompleted,
            newlyFound: progressBaseFound,
            isPaused: false,
            statusLabel: "正在筛选微信消息"
        )

        // Pre-filter already processed messages in a single DB query before calling Stage-1 triage!
        let dealKeys = await repository.loadDealDeduplicationKeys()
        let logKeys = await repository.loadProcessedNonFailedKeys()
        var pendingMessages: [WeChatDecodedMessage] = []
        var skipped = 0
        var completed = 0

        for msg in messages {
            let msgID = msg.sourceMessageID
            let textHash = msg.imageMD5 == nil
                ? DeduplicationService.contentHash(text: msg.canonicalContentForHash, imagePaths: [])
                : ""
            let inDeals = dealKeys.messageIDs.contains(msgID) || (!textHash.isEmpty && dealKeys.contentHashes.contains(textHash))
            let inLogs = logKeys.messageIDs.contains(msgID) || (!textHash.isEmpty && logKeys.contentHashes.contains(textHash))
            let shouldSkip: Bool = switch mode {
            case .unscannedAndFailed: inDeals || inLogs
            case .includeNotDeals: inDeals
            case .full: false
            }
            if shouldSkip {
                skipped += 1
                completed += 1
            } else {
                pendingMessages.append(msg)
            }
        }
        scanProgress?.completed = progressBaseCompleted + completed

        // Dense Stage-1 batch triage (20 text-only messages per LLM call!) cuts replay cost & latency by ~15x!
        var candidatesForDeepAnalysis: [WeChatDecodedMessage] = []
        let textOnlyBatch = pendingMessages.filter { $0.imageMD5 == nil }
        let imageMessages = pendingMessages.filter { $0.imageMD5 != nil }
        candidatesForDeepAnalysis.append(contentsOf: imageMessages)

        if !textOnlyBatch.isEmpty && settings.aiEngineMode != .applePCC {
            scanProgress?.statusLabel = "正在批量快筛 \(textOnlyBatch.count) 条微信文本消息…"
            let chunkSize = settings.aiEngineMode == .cloudAPI ? 20 : 8
            var idx = 0
            while idx < textOnlyBatch.count {
                if Task.isCancelled { break }
                while scanProgress?.isPaused == true {
                    if Task.isCancelled { break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if Task.isCancelled { break }

                let end = min(idx + chunkSize, textOnlyBatch.count)
                let slice = Array(textOnlyBatch[idx..<end])
                let items = slice.map { (sender: $0.talkerDisplayName, text: $0.formattedForAI) }
                let verdicts: [Result<Bool, Error>] = switch settings.aiEngineMode {
                case .cloudAPI:
                    await aiAnalyzer.triageChunkWithCloudAPI(items: items, settings: settings)
                case .appleOnDevice:
                    await aiAnalyzer.triageChunkWithAppleOnDevice(items: items, settings: settings)
                case .applePCC:
                    items.map { _ in .success(true) }
                }

                var rejectedLogs: [ScanLogEntry] = []
                for (offset, msg) in slice.enumerated() {
                    let verdict = offset < verdicts.count ? verdicts[offset] : .success(true)
                    if case .success(false) = verdict {
                        completed += 1
                        let hash = DeduplicationService.contentHash(text: msg.canonicalContentForHash, imagePaths: [])
                        rejectedLogs.append(ScanLogEntry(
                            timestamp: Date(),
                            messageDate: msg.createTime,
                            sourceKind: .wechat,
                            sender: msg.talkerDisplayName,
                            sourceMessageID: msg.sourceMessageID,
                            contentHash: hash,
                            snippet: String(msg.formattedForAI.prefix(120)),
                            rawText: msg.formattedForAI,
                            imageFilePaths: [],
                            outcome: .notDeal,
                            aiReason: "阶段一批量快筛判定非目标优惠",
                            errorMessage: nil,
                            providerName: activeEngineLabel,
                            linkedDealID: nil
                        ))
                    } else {
                        candidatesForDeepAnalysis.append(msg)
                    }
                }
                if !rejectedLogs.isEmpty {
                    try? await repository.upsertScanLogs(rejectedLogs)
                }
                scanProgress?.completed = progressBaseCompleted + completed
                idx = end
            }
        } else {
            candidatesForDeepAnalysis.append(contentsOf: textOnlyBatch)
        }

        // Deep Stage-2 analysis using bounded concurrent AI extraction (4 workers for Cloud API, 1 for On-Device FM)
        // followed by deterministic `sortSeq`-ordered ingestion & cross-source deduplication on `@MainActor`.
        candidatesForDeepAnalysis.sort { lhs, rhs in
            if lhs.talker == rhs.talker && lhs.sortSeq != rhs.sortSeq {
                return lhs.sortSeq < rhs.sortSeq
            }
            if lhs.createTime != rhs.createTime { return lhs.createTime < rhs.createTime }
            return lhs.sourceMessageID < rhs.sourceMessageID
        }

        let workerConcurrency = settings.aiEngineMode == .cloudAPI ? 4 : 1
        scanProgress?.statusLabel = workerConcurrency > 1
            ? "正在 \(workerConcurrency) 路并发深度提取 \(candidatesForDeepAnalysis.count) 条微信候选消息…"
            : "正在深度提取 \(candidatesForDeepAnalysis.count) 条微信候选消息…"

        var found = 0
        var failed = 0
        var failedTalkers = Set<String>()
        var maxCursorsByTalker: [String: WeChatSyncCursor] = [:]
        let existingCursorTalkers = Set(((try? await repository.loadWeChatCursors(accountID: accountID)) ?? [:]).keys)

        let aiSettingsSnapshot = settings
        let weChatConfigSnapshot = weChatConfig
        let skipTriageFlag = (settings.aiEngineMode != .applePCC)

        var windowStart = 0
        while windowStart < candidatesForDeepAnalysis.count {
            if Task.isCancelled { break }
            while scanProgress?.isPaused == true {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            if Task.isCancelled { break }

            let windowEnd = min(windowStart + workerConcurrency, candidatesForDeepAnalysis.count)
            let windowSlice = Array(candidatesForDeepAnalysis[windowStart..<windowEnd])

            // Phase 2a: Run image decoding, hash checks, and AI extraction concurrently across the window!
            let preparedBatch: [(offset: Int, msg: WeChatDecodedMessage, extraction: WeChatPreparedExtraction)] =
                await withTaskGroup(of: (Int, WeChatDecodedMessage, WeChatPreparedExtraction).self) { group in
                    for (offset, msg) in windowSlice.enumerated() {
                        let repo = self.repository
                        let reader = self.weChatReader
                        let analyzer = self.aiAnalyzer
                        let modeCopy = mode
                        let accCopy = account
                        let cfgCopy = weChatConfigSnapshot
                        let settingsCopy = aiSettingsSnapshot
                        let stage1AlreadyPassed = (msg.imageMD5 == nil && skipTriageFlag)
                        group.addTask {
                            let extraction = await Self.extractWeChatMessageConcurrently(
                                msg,
                                account: accCopy,
                                weChatConfig: cfgCopy,
                                rescanMode: modeCopy,
                                skipStage1AlreadyPassed: stage1AlreadyPassed,
                                settings: settingsCopy,
                                repository: repo,
                                reader: reader,
                                analyzer: analyzer
                            )
                            return (offset, msg, extraction)
                        }
                    }
                    var collected: [(Int, WeChatDecodedMessage, WeChatPreparedExtraction)] = []
                    collected.reserveCapacity(windowSlice.count)
                    for await item in group {
                        collected.append(item)
                    }
                    return collected.sorted { $0.0 < $1.0 }
                }

            // Phase 2b: Apply cross-source dedup, ingestion, and monotonic cursor advancement in deterministic order!
            for (_, msg, extraction) in preparedBatch {
                if Task.isCancelled { break }
                let outcome = await finalizeWeChatExtraction(
                    msg: msg,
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
                    failedTalkers.insert(msg.talker)
                case .analyzedNoDeal:
                    break
                }

                if existingCursorTalkers.contains(msg.talker) && !failedTalkers.contains(msg.talker) {
                    let ts = Int64(msg.createTime.timeIntervalSince1970)
                    if let existing = maxCursorsByTalker[msg.talker] {
                        maxCursorsByTalker[msg.talker] = WeChatSyncCursor(
                            accountID: accountID,
                            talker: msg.talker,
                            lastSortSeq: max(existing.lastSortSeq, msg.sortSeq),
                            lastCreateTime: max(existing.lastCreateTime, ts),
                            lastServerID: max(existing.lastServerID, msg.serverID),
                            updatedAt: Date()
                        )
                    } else {
                        maxCursorsByTalker[msg.talker] = WeChatSyncCursor(
                            accountID: accountID,
                            talker: msg.talker,
                            lastSortSeq: msg.sortSeq,
                            lastCreateTime: ts,
                            lastServerID: msg.serverID,
                            updatedAt: Date()
                        )
                    }
                }

                scanProgress?.completed = min(total, progressBaseCompleted + completed)
                scanProgress?.newlyFound = progressBaseFound + found
            }

            windowStart = windowEnd
        }

        if !maxCursorsByTalker.isEmpty {
            try? await repository.advanceWeChatCursors(Array(maxCursorsByTalker.values))
        }
        return (found, skipped, failed)
    }

    // MARK: - Unified WeChat Message Ingestion, Multi-Offer Splitting & Cross-Source Dedup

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

    /// Runs off-MainActor image decoding, idempotency checks, optional Stage-1 triage, and Stage-2 AI extraction
    /// so historical replays can safely execute up to 4 concurrent Cloud API extractions in parallel.
    private static func extractWeChatMessageConcurrently(
        _ msg: WeChatDecodedMessage,
        account: WeChatAccountCandidate?,
        weChatConfig: WeChatSyncConfig,
        rescanMode: RescanMode,
        skipStage1AlreadyPassed: Bool,
        settings: AppSettings,
        repository: DealRepository,
        reader: WeChatDatabaseReader,
        analyzer: AIAnalyzerService
    ) async -> WeChatPreparedExtraction {
        let processedKeys = await repository.loadProcessedNonFailedKeys()
        let alreadyInDealsByID = await repository.hasDealMatching(sourceMessageID: msg.sourceMessageID, contentHash: "")
        let alreadyInLogsByID = processedKeys.messageIDs.contains(msg.sourceMessageID)
        let shouldSkipByID: Bool = switch rescanMode {
        case .unscannedAndFailed: alreadyInDealsByID || alreadyInLogsByID
        case .includeNotDeals: alreadyInDealsByID
        case .full: false
        }
        if shouldSkipByID {
            return .skipped
        }

        var persistedImagePaths: [String] = []
        if msg.imageMD5 != nil {
            let imgData: Data?
            if let existingPath = msg.decodedImagePath {
                imgData = try? Data(contentsOf: URL(fileURLWithPath: existingPath))
                try? FileManager.default.removeItem(atPath: existingPath)
            } else if let account {
                imgData = await reader.decodeImageData(for: msg, account: account, config: weChatConfig)
            } else {
                imgData = nil
            }
            if let imgData, let stored = try? await repository.attachments.ingestImageData(imgData) {
                persistedImagePaths = [stored.fileURL.path]
            }
        }

        let aiText = msg.formattedForAI
        let contentHash = DeduplicationService.contentHash(text: msg.canonicalContentForHash, imagePaths: persistedImagePaths)
        let alreadyInDealsByHash = await repository.hasDealMatching(sourceMessageID: nil, contentHash: contentHash)
        let alreadyInLogsByHash = processedKeys.contentHashes.contains(contentHash)
        let shouldSkipByHash: Bool = switch rescanMode {
        case .unscannedAndFailed: alreadyInDealsByHash || alreadyInLogsByHash
        case .includeNotDeals: alreadyInDealsByHash
        case .full: false
        }
        if shouldSkipByHash {
            return .skipped
        }

        let input = DealAnalysisInput(
            sender: msg.talkerDisplayName,
            text: aiText,
            imageURLs: persistedImagePaths.map { URL(fileURLWithPath: $0) },
            receivedAt: msg.createTime,
            sourceKind: .wechat,
            sourceMessageID: msg.sourceMessageID,
            feedbackExamples: (try? await repository.retrieveFeedbackExamples(for: aiText)) ?? []
        )

        do {
            if persistedImagePaths.isEmpty && !skipStage1AlreadyPassed {
                let triageVerdict: Result<Bool, Error> = switch settings.aiEngineMode {
                case .appleOnDevice:
                    (await analyzer.triageChunkWithAppleOnDevice(items: [(sender: msg.talkerDisplayName, text: aiText)], settings: settings)).first ?? .success(true)
                case .cloudAPI:
                    (await analyzer.triageChunkWithCloudAPI(items: [(sender: msg.talkerDisplayName, text: aiText)], settings: settings)).first ?? .success(true)
                case .applePCC:
                    .success(true)
                }
                if case .success(false) = triageVerdict {
                    return .stage1Rejected(input: input, contentHash: contentHash, persistedPaths: persistedImagePaths)
                }
            }

            let useMultiOffer = !persistedImagePaths.isEmpty || aiText.count >= 120
            let results: [DealAnalysisResult]
            if useMultiOffer {
                results = try await analyzer.analyzeMultiple(input: input, settings: settings)
            } else {
                results = [try await analyzer.analyze(input: input, settings: settings, skipStage1Triage: true)]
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

    private func processDecodedWeChatMessage(
        _ msg: WeChatDecodedMessage,
        account: WeChatAccountCandidate?,
        rescanMode: RescanMode,
        notifyUser: Bool,
        skipStage1AlreadyPassed: Bool = false,
        deduplicateFailedLog: Bool = true
    ) async -> WeChatProcessOutcome {
        let extraction = await Self.extractWeChatMessageConcurrently(
            msg,
            account: account,
            weChatConfig: weChatConfig,
            rescanMode: rescanMode,
            skipStage1AlreadyPassed: skipStage1AlreadyPassed,
            settings: settings,
            repository: repository,
            reader: weChatReader,
            analyzer: aiAnalyzer
        )
        return await finalizeWeChatExtraction(
            msg: msg,
            extraction: extraction,
            notifyUser: notifyUser,
            deduplicateFailedLog: deduplicateFailedLog
        )
    }

    private func finalizeWeChatExtraction(
        msg: WeChatDecodedMessage,
        extraction: WeChatPreparedExtraction,
        notifyUser: Bool,
        deduplicateFailedLog: Bool
    ) async -> WeChatProcessOutcome {
        switch extraction {
        case .skipped:
            return .skipped

        case .stage1Rejected(let input, let contentHash, let persistedImagePaths):
            await persistWeChatScanLog(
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
            await persistWeChatScanLog(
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
            let positiveDeals = results.filter(\.isDeal)
            guard !positiveDeals.isEmpty else {
                let first = results.first
                await persistWeChatScanLog(
                    input: input,
                    contentHash: contentHash,
                    persistedPaths: persistedImagePaths,
                    outcome: .notDeal,
                    reason: first?.reason ?? "非目标银行/航司优惠",
                    errorMessage: nil,
                    providerName: first?.providerName ?? activeEngineLabel,
                    linkedDealID: nil,
                    deduplicateFailed: false
                )
                return .analyzedNoDeal
            }

            // Full 3-level cross-source deduplication per extracted offer (WeChat <-> SMS <-> Manual).
            var activeDeals = (try? await repository.loadAllDeals()) ?? []
            var insertedCount = 0
            var firstLinkedID: UUID?
            var logReasons: [String] = []

            for (offerIdx, analyzed) in positiveDeals.enumerated() {
                let itemMsgID = positiveDeals.count > 1 ? "\(msg.sourceMessageID)#\(offerIdx)" : msg.sourceMessageID
                let itemHash = positiveDeals.count > 1 ? "\(contentHash)#\(offerIdx)" : contentHash
                var itemInput = input
                itemInput.sourceMessageID = itemMsgID

                let preview = DealIngestionPipeline.buildDealItem(
                    from: analyzed,
                    input: itemInput,
                    persistedImagePaths: persistedImagePaths,
                    contentHashOverride: itemHash
                )

                var mergedViaSemanticJudge = false
                if case .unique = DeduplicationService.findDuplicate(for: preview, in: activeDeals) {
                    let grayZone = DeduplicationService.findGrayZoneCandidates(for: preview, in: activeDeals)
                    for candidate in grayZone {
                        if await aiAnalyzer.judgeSameOffer(candidate: preview, existing: candidate.existing, settings: settings) {
                            let merged = DeduplicationService.merge(incoming: preview, into: candidate.existing)
                            _ = try? await repository.upsertLocalDeal(merged, origin: .localIngestion)
                            if let existingIdx = activeDeals.firstIndex(where: { $0.id == candidate.existing.id }) {
                                activeDeals[existingIdx] = merged
                            }
                            firstLinkedID = firstLinkedID ?? candidate.existing.id
                            logReasons.append("跨源语义判重合并：\(candidate.existing.title)")
                            mergedViaSemanticJudge = true
                            break
                        }
                    }
                }
                if mergedViaSemanticJudge { continue }

                let ingested = DealIngestionPipeline.ingest(
                    result: analyzed,
                    input: itemInput,
                    persistedImagePaths: persistedImagePaths,
                    deals: &activeDeals,
                    duplicateHandling: .autoMerge,
                    notifyUser: notifyUser
                )
                await applyIngestionSideEffects(ingested, notifyUser: notifyUser)
                firstLinkedID = firstLinkedID ?? ingested.linkedDealID
                logReasons.append(ingested.logReason)
                if case .inserted = ingested.action {
                    insertedCount += 1
                }
            }

            await persistWeChatScanLog(
                input: input,
                contentHash: contentHash,
                persistedPaths: persistedImagePaths,
                outcome: .archived,
                reason: logReasons.joined(separator: "；"),
                errorMessage: nil,
                providerName: positiveDeals.first?.providerName ?? activeEngineLabel,
                linkedDealID: firstLinkedID,
                deduplicateFailed: false
            )
            return insertedCount > 0 ? .foundDeal(insertedCount) : .analyzedNoDeal
        }
    }

    private func persistWeChatScanLog(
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
        let entry = ScanLogEntry(
            timestamp: Date(),
            messageDate: input.receivedAt,
            sourceKind: .wechat,
            sender: input.sender,
            sourceMessageID: input.sourceMessageID,
            contentHash: contentHash,
            snippet: String(input.text.prefix(120)),
            rawText: input.text,
            imageFilePaths: persistedPaths,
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
