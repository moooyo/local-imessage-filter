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
            let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: draftConfig.dbKeyHex)
            let account = try WeChatDatabaseReader.resolveAccount(config: draftConfig)
            let sessions = try await weChatReader.loadSessionsAndContacts(account: account, rawKey: rawKey)
            weChatSessions = sessions
            return .success(summary)
        } catch {
            return .failure(error)
        }
    }

    public func previewWeChatMessages(for session: WeChatSessionSummary, config: WeChatSyncConfig) async -> Result<[WeChatDecodedMessage], Error> {
        do {
            let rawKey = try WeChatSQLCipherDecryptor.parseRawKey(hex: config.dbKeyHex)
            let account = try WeChatDatabaseReader.resolveAccount(config: config)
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
            self?.showToast("已清理微信解密缓存，下次同步时将重新解密")
        }
    }

    // MARK: - Live Gap-Resilient WeChat Watcher

    public func startWeChatMonitoring(initialGapLookback: Bool = false) {
        stopWeChatMonitoring()
        guard weChatConfig.monitoringEnabled,
              weChatConfig.hasValidDBKey,
              !weChatConfig.monitoredTargets.isEmpty,
              permissionStatus == .authorized else {
            return
        }

        weChatWatcherTask = Task { [weak self] in
            guard let self else { return }
            var lastFingerprint = ""
            var wasWeChatRunning = Self.isWeChatProcessRunning()
            var pendingGapLookback = initialGapLookback

            while !Task.isCancelled {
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

                let currentFingerprint: String = {
                    guard let account = try? WeChatDatabaseReader.resolveAccount(config: self.weChatConfig) else {
                        return ""
                    }
                    return WeChatDatabaseReader.computeDirectoryChangeFingerprint(dbStorageURL: account.dbStorageURL)
                }()

                if pendingGapLookback || (!currentFingerprint.isEmpty && currentFingerprint != lastFingerprint) {
                    let triggerLookback = pendingGapLookback
                    let result = await self.pollWeChatIncremental(forceGapLookback: triggerLookback, notifyUser: true)
                    // Only clear lookback flag & advance fingerprint when the poll actually ran cleanly!
                    if result.succeeded {
                        pendingGapLookback = false
                        if !currentFingerprint.isEmpty {
                            lastFingerprint = currentFingerprint
                        }
                    }
                }

                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    public func stopWeChatMonitoring() {
        weChatWatcherTask?.cancel()
        weChatWatcherTask = nil
    }

    /// Runs a single gap-resilient incremental sync cycle across all monitored WeChat groups and subscriptions.
    /// Advances per-talker cursors strictly up to contiguous successfully processed messages (never past cancelled or failed items).
    @discardableResult
    public func pollWeChatIncremental(forceGapLookback: Bool = false, notifyUser: Bool = true) async -> (processed: Int, foundDeals: Int, succeeded: Bool) {
        guard !isWeChatPollingNow,
              scanProgress == nil,
              permissionStatus == .authorized,
              weChatConfig.hasValidDBKey,
              !weChatConfig.monitoredTargets.isEmpty else {
            return (0, 0, false)
        }

        isWeChatPollingNow = true
        defer { isWeChatPollingNow = false }

        do {
            let batch = try await WeChatGapResilientSyncService.fetchIncrementalBatch(
                config: weChatConfig,
                reader: weChatReader,
                repository: repository,
                forceGapLookback: forceGapLookback,
                decodeImages: true
            )

            var foundDeals = 0
            var processedCount = 0
            var failedTalkers = Set<String>()
            var safeCursorsByTalker: [String: WeChatSyncCursor] = [:]
            var wasCancelled = false

            for msg in batch.newMessages {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }
                let outcome = await processDecodedWeChatMessage(msg, rescanMode: .unscannedAndFailed, notifyUser: notifyUser)
                processedCount += 1
                switch outcome {
                case .foundDeal:
                    foundDeals += 1
                    globalErrorBanner = nil
                case .failed:
                    failedTalkers.insert(msg.talker)
                case .skipped, .analyzedNoDeal:
                    break
                }

                // Only advance cursor monotonically while this talker has had zero failures in this batch.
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

            // For talkers with zero new messages (or all processed cleanly without cancellation/failure),
            // advance their precomputed cursors so `updatedAt` refreshes cleanly.
            var finalCursorsToAdvance: [WeChatSyncCursor] = []
            for precomputed in batch.cursorsToAdvance {
                if failedTalkers.contains(precomputed.talker) {
                    if let safe = safeCursorsByTalker[precomputed.talker] {
                        finalCursorsToAdvance.append(safe)
                    }
                } else if wasCancelled {
                    if let safe = safeCursorsByTalker[precomputed.talker] {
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
            if !batch.initializedTalkers.isEmpty && processedCount == 0 {
                lastWeChatSyncSummary = "已初始化 \(batch.initializedTalkers.count) 个会话水位线"
            } else if !failedTalkers.isEmpty {
                lastWeChatSyncSummary = "同步 \(processedCount) 条（部分失败，将自动重试）"
            } else if foundDeals > 0 {
                lastWeChatSyncSummary = "同步 \(processedCount) 条，新增 \(foundDeals) 条优惠"
            } else if processedCount > 0 {
                lastWeChatSyncSummary = "同步 \(processedCount) 条（无新优惠）"
            } else {
                lastWeChatSyncSummary = batch.ranGapLookback ? "空档回看完成，无遗漏新消息" : "已是最新"
            }
            return (processedCount, foundDeals, cleanCompletion)
        } catch {
            lastWeChatSyncSummary = "同步失败：\(error.localizedDescription)"
            return (0, 0, false)
        }
    }

    // MARK: - Historical WeChat Replay (Single-Source or Combined with Messages)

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
                scanProgress = ScanProgress(total: 0, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在解密并读取微信历史消息…")
                globalErrorBanner = nil

                let (accountID, allMessages) = try await WeChatGapResilientSyncService.fetchReplayMessages(
                    config: weChatConfig,
                    from: startDate,
                    to: endDate,
                    reader: weChatReader,
                    decodeImages: true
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
        // Run Messages scan first, then chain WeChat replay seamlessly if configured.
        batchScanTask?.cancel()
        batchScanTask = Task { [weak self] in
            guard let self else { return }
            // Step 1: Messages
            do {
                scanProgress = ScanProgress(total: 0, completed: 0, newlyFound: 0, isPaused: false, statusLabel: "正在读取信息与微信历史…")
                let smsMessages = (try? await messagesReader.fetchMessagesAsync(from: startDate, to: endDate, limit: 500_000)) ?? []
                var wxAccountID = weChatConfig.accountID
                var wxMessages: [WeChatDecodedMessage] = []
                if weChatConfig.hasValidDBKey && !weChatConfig.monitoredTargets.isEmpty {
                    let wxResult = try await WeChatGapResilientSyncService.fetchReplayMessages(
                        config: weChatConfig,
                        from: startDate,
                        to: endDate,
                        reader: weChatReader,
                        decodeImages: true
                    )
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
            statusLabel: "正在分析微信消息"
        )

        var found = 0
        var skipped = 0
        var failed = 0
        var failedTalkers = Set<String>()
        var maxCursorsByTalker: [String: WeChatSyncCursor] = [:]
        // Only advance cursors for talkers that ALREADY have an initialized cursor so replaying an older historical
        // date range never poisons a brand-new talker with a stale past cursor!
        let existingCursorTalkers = Set(((try? await repository.loadWeChatCursors(accountID: accountID)) ?? [:]).keys)

        for (idx, msg) in messages.enumerated() {
            if Task.isCancelled { break }
            while scanProgress?.isPaused == true {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            if Task.isCancelled { break }

            let outcome = await processDecodedWeChatMessage(msg, rescanMode: mode, notifyUser: false)
            switch outcome {
            case .foundDeal:
                found += 1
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

            scanProgress?.completed = progressBaseCompleted + idx + 1
            scanProgress?.newlyFound = progressBaseFound + found
        }

        // Advance cursors monotonically (never regresses existing newer watermarks).
        if !maxCursorsByTalker.isEmpty {
            try? await repository.advanceWeChatCursors(Array(maxCursorsByTalker.values))
        }
        return (found, skipped, failed)
    }

    // MARK: - Unified WeChat Message Ingestion & Cross-Source Deduplication

    private enum WeChatProcessOutcome {
        case foundDeal
        case skipped
        case analyzedNoDeal
        case failed
    }

    private func processDecodedWeChatMessage(
        _ msg: WeChatDecodedMessage,
        rescanMode: RescanMode,
        notifyUser: Bool
    ) async -> WeChatProcessOutcome {
        // Persist decoded WeChat image into content-addressed `AttachmentStore` FIRST so identical posters
        // forwarded across multiple WeChat groups produce the exact same SHA-256 & `contentHash`!
        var persistedImagePaths: [String] = []
        if let rawPath = msg.decodedImagePath,
           let imgData = try? Data(contentsOf: URL(fileURLWithPath: rawPath)),
           let stored = try? await repository.attachments.ingestImageData(imgData) {
            persistedImagePaths = [stored.fileURL.path]
        }

        let aiText = msg.formattedForAI
        let contentHash = DeduplicationService.contentHash(text: aiText, imagePaths: persistedImagePaths)
        let alreadyInDeals = await repository.hasDealMatching(sourceMessageID: msg.sourceMessageID, contentHash: contentHash)
        let processedKeys = await repository.loadProcessedNonFailedKeys()
        let alreadyInLogs = processedKeys.messageIDs.contains(msg.sourceMessageID) || processedKeys.contentHashes.contains(contentHash)

        let shouldSkip: Bool = switch rescanMode {
        case .unscannedAndFailed: alreadyInDeals || alreadyInLogs
        case .includeNotDeals: alreadyInDeals
        case .full: false
        }
        if shouldSkip {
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
            // Fast Stage-1 text triage when there is no image attachment (cuts cost on chatty WeChat groups!).
            if persistedImagePaths.isEmpty {
                let triageVerdict: Result<Bool, Error> = switch settings.aiEngineMode {
                case .appleOnDevice:
                    (await aiAnalyzer.triageChunkWithAppleOnDevice(items: [(sender: msg.talkerDisplayName, text: aiText)], settings: settings)).first ?? .success(true)
                case .cloudAPI:
                    (await aiAnalyzer.triageChunkWithCloudAPI(items: [(sender: msg.talkerDisplayName, text: aiText)], settings: settings)).first ?? .success(true)
                case .applePCC:
                    .success(true)
                }
                if case .success(false) = triageVerdict {
                    recordLog(
                        for: input,
                        persistedPaths: persistedImagePaths,
                        outcome: .notDeal,
                        reason: "阶段一快筛判定非目标优惠",
                        errorMessage: nil,
                        providerName: activeEngineLabel,
                        linkedDealID: nil,
                        updateMemoryList: selectedDestination == .scanLog
                    )
                    return .analyzedNoDeal
                }
            }

            let analyzed = try await aiAnalyzer.analyze(input: input, settings: settings, skipStage1Triage: true)
            guard analyzed.isDeal else {
                recordLog(
                    for: input,
                    persistedPaths: persistedImagePaths,
                    outcome: .notDeal,
                    reason: analyzed.reason,
                    errorMessage: nil,
                    providerName: analyzed.providerName,
                    linkedDealID: nil,
                    updateMemoryList: selectedDestination == .scanLog
                )
                return .analyzedNoDeal
            }

            // Full 3-level cross-source deduplication (WeChat <-> SMS <-> Manual Paste/Screenshot):
            // Level 1: exact messageID/contentHash; Level 2: canonical URL (mp.weixin.qq.com) / campaign target / title similarity;
            // Level 3: AI semantic gray-zone judge for differently phrased descriptions of the same offer!
            var activeDeals = (try? await repository.loadAllDeals()) ?? []
            let preview = DealIngestionPipeline.buildDealItem(
                from: analyzed,
                input: input,
                persistedImagePaths: persistedImagePaths,
                contentHashOverride: contentHash
            )

            if case .unique = DeduplicationService.findDuplicate(for: preview, in: activeDeals) {
                let grayZone = DeduplicationService.findGrayZoneCandidates(for: preview, in: activeDeals)
                for candidate in grayZone {
                    if await aiAnalyzer.judgeSameOffer(candidate: preview, existing: candidate.existing, settings: settings) {
                        let merged = DeduplicationService.merge(incoming: preview, into: candidate.existing)
                        _ = try? await repository.upsertLocalDeal(merged, origin: .localIngestion)
                        recordLog(
                            for: input,
                            persistedPaths: persistedImagePaths,
                            outcome: .archived,
                            reason: "跨源语义判重已合并到：\(candidate.existing.title)",
                            errorMessage: nil,
                            providerName: analyzed.providerName,
                            linkedDealID: candidate.existing.id,
                            updateMemoryList: selectedDestination == .scanLog
                        )
                        return .analyzedNoDeal
                    }
                }
            }

            let ingested = DealIngestionPipeline.ingest(
                result: analyzed,
                input: input,
                persistedImagePaths: persistedImagePaths,
                deals: &activeDeals,
                duplicateHandling: .autoMerge,
                notifyUser: notifyUser
            )
            await applyIngestionSideEffects(ingested, notifyUser: notifyUser)
            recordLog(
                for: input,
                persistedPaths: persistedImagePaths,
                outcome: .archived,
                reason: ingested.logReason,
                errorMessage: nil,
                providerName: analyzed.providerName,
                linkedDealID: ingested.linkedDealID,
                updateMemoryList: selectedDestination == .scanLog
            )
            if case .inserted = ingested.action {
                return .foundDeal
            }
            return .analyzedNoDeal
        } catch {
            recordLog(
                for: input,
                persistedPaths: persistedImagePaths,
                outcome: .failed,
                reason: "",
                errorMessage: error.localizedDescription,
                providerName: activeEngineLabel,
                linkedDealID: nil,
                updateMemoryList: selectedDestination == .scanLog
            )
            return .failed
        }
    }

    private static func isWeChatProcessRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.tencent.xinWeChat"
        }
    }
}
