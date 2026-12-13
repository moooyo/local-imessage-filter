import AppKit
import DealRadarCore
import DealRadarMacIngestion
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

                let isRunningNow = Self.isWeChatProcessRunning()
                if isRunningNow && !wasWeChatRunning {
                    pendingGapLookback = true
                }
                wasWeChatRunning = isRunningNow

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

                    let outcome = await ingestionEngine.ingestWeChatBundle(
                        bundle,
                        account: resolvedAccount,
                        weChatConfig: weChatConfig,
                        reader: weChatReader,
                        rescanMode: .unscannedAndFailed,
                        settings: settings,
                        fallbackProviderName: activeEngineLabel,
                        notifyUser: notifyUser,
                        deduplicateFailedLog: true
                    )
                    processedCount += bundle.messages.count
                    switch outcome {
                    case .foundDeal(let insertedDeals):
                        foundDeals += insertedDeals.count
                        globalErrorBanner = nil
                        weChatAutoRetryCounts.removeValue(forKey: bundle.primaryMessageID)
                        if notifyUser && settings.notifyNewDeals {
                            for deal in insertedDeals {
                                notifications.notifyNewDeal(deal)
                            }
                        }
                        if selectedDestination == .scanLog {
                            await reloadScanLogsFromDisk()
                        }
                    case .failed:
                        let nextFail = priorFailures + 1
                        weChatAutoRetryCounts[bundle.primaryMessageID] = nextFail
                        if nextFail < Self.maxAutomaticWeChatRetries {
                            failedTalkers.insert(bundle.talker)
                        }
                        if selectedDestination == .scanLog {
                            await reloadScanLogsFromDisk()
                        }
                    case .analyzedNoDeal:
                        weChatAutoRetryCounts.removeValue(forKey: bundle.primaryMessageID)
                        if selectedDestination == .scanLog {
                            await reloadScanLogsFromDisk()
                        }
                    case .skipped:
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

    // MARK: - Historical WeChat Replay & Unified Multi-Channel Replay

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

                let summary = await runWeChatReplayPipeline(
                    messages: allMessages,
                    account: account,
                    accountID: accountID,
                    mode: mode
                )
                scanProgress = nil
                await reloadScanLogsFromDisk()

                let capNote = totalBeforeCap > allMessages.count ? "（区间共 \(totalBeforeCap) 条，已取最近 \(allMessages.count) 条）" : ""
                if summary.failed > 0 {
                    showToast("微信回放完成\(capNote)：新增 \(summary.found) 条优惠，跳过 \(summary.skipped) 组，失败 \(summary.failed) 组")
                } else {
                    showToast("微信回放完成\(capNote)：新增 \(summary.found) 条优惠（跳过 \(summary.skipped) 组已扫描）")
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
                let wxBundleCount = (settings.aiEngineMode == .appleOnDevice
                    ? WeChatMessageBundler.bundleForOnDeviceAI(wxMessages)
                    : WeChatMessageBundler.bundle(wxMessages)).count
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
                    scanProgress = ScanProgress(total: totalCount, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在并发扫描信息…")
                    let smsEnvelopes: [RawIngestEnvelope] = smsMessages.map { msg in
                        RawIngestEnvelope(
                            sender: msg.sender,
                            text: msg.text,
                            imageURLs: msg.attachmentPaths.map { URL(fileURLWithPath: $0) },
                            receivedAt: msg.date,
                            sourceKind: .messages,
                            sourceMessageID: msg.sourceMessageID
                        )
                    }
                    let smsSummary = await ingestionEngine.ingestBatch(
                        smsEnvelopes,
                        rescanMode: mode,
                        settings: settings,
                        fallbackProviderName: activeEngineLabel,
                        isPaused: { [weak self] in
                            await MainActor.run { self?.scanProgress?.isPaused == true }
                        },
                        onProgress: { [weak self] progress in
                            await MainActor.run {
                                guard let self else { return }
                                self.scanProgress?.completed = min(totalCount, progress.completed)
                                self.scanProgress?.newlyFound = progress.newlyFound
                                if progress.newlyFound > 0 && self.selectedDealID == nil {
                                    self.syncSelectionWithFilteredList()
                                }
                            }
                        }
                    )
                    foundTotal += smsSummary.newlyFound
                    skippedTotal += smsSummary.skipped
                    failedTotal += smsSummary.failed
                }

                if !Task.isCancelled && !wxMessages.isEmpty {
                    let wxSummary = await runWeChatReplayPipeline(
                        messages: wxMessages,
                        account: wxAccount,
                        accountID: wxAccountID,
                        mode: mode,
                        progressBaseCompleted: smsMessages.count,
                        progressTotalOverride: totalCount,
                        progressBaseFound: foundTotal
                    )
                    foundTotal += wxSummary.found
                    skippedTotal += wxSummary.skipped
                    failedTotal += wxSummary.failed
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

    private func runWeChatReplayPipeline(
        messages: [WeChatDecodedMessage],
        account: WeChatAccountCandidate?,
        accountID: String,
        mode: RescanMode,
        progressBaseCompleted: Int = 0,
        progressTotalOverride: Int? = nil,
        progressBaseFound: Int = 0
    ) async -> WeChatReplaySummary {
        await ingestionEngine.ingestWeChatReplay(
            messages: messages,
            account: account,
            accountID: accountID,
            weChatConfig: weChatConfig,
            reader: weChatReader,
            rescanMode: mode,
            settings: settings,
            fallbackProviderName: activeEngineLabel,
            isPaused: { [weak self] in
                await MainActor.run { self?.scanProgress?.isPaused == true }
            },
            onProgress: { [weak self] progress in
                await MainActor.run {
                    guard let self else { return }
                    let effectiveTotal = progressTotalOverride ?? progress.totalBundles
                    if self.scanProgress == nil {
                        self.scanProgress = ScanProgress(
                            total: effectiveTotal,
                            completed: min(effectiveTotal, progressBaseCompleted + progress.completedBundles),
                            newlyFound: progressBaseFound + progress.newlyFound,
                            isPaused: false,
                            statusLabel: progress.statusLabel ?? "正在并行分析微信消息…"
                        )
                    } else {
                        self.scanProgress?.total = effectiveTotal
                        self.scanProgress?.completed = min(effectiveTotal, progressBaseCompleted + progress.completedBundles)
                        self.scanProgress?.newlyFound = progressBaseFound + progress.newlyFound
                        if let label = progress.statusLabel {
                            self.scanProgress?.statusLabel = label
                        }
                    }
                    if progress.newlyFound > 0 && self.selectedDealID == nil {
                        self.syncSelectionWithFilteredList()
                    }
                }
            }
        )
    }

    private static func isWeChatProcessRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.tencent.xinWeChat"
        }
    }
}
