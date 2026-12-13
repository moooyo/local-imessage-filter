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

                let envelopes: [RawIngestEnvelope] = messages.map { message in
                    RawIngestEnvelope(
                        sender: message.sender,
                        text: message.text,
                        imageURLs: message.attachmentPaths.map { URL(fileURLWithPath: $0) },
                        receivedAt: message.date,
                        sourceKind: .messages,
                        sourceMessageID: message.sourceMessageID
                    )
                }

                let summary = await ingestionEngine.ingestBatch(
                    envelopes,
                    rescanMode: mode,
                    settings: settings,
                    fallbackProviderName: activeEngineLabel,
                    isPaused: { [weak self] in
                        await MainActor.run { self?.scanProgress?.isPaused == true }
                    },
                    onProgress: { [weak self] progress in
                        await MainActor.run {
                            guard let self else { return }
                            self.scanProgress?.completed = progress.completed
                            self.scanProgress?.newlyFound = progress.newlyFound
                            if progress.newlyFound > 0 && self.selectedDealID == nil {
                                self.syncSelectionWithFilteredList()
                            }
                            if self.settings.aiEngineMode == .cloudAPI,
                               progress.consecutiveFailures >= 5,
                               let errText = progress.lastErrorDescription {
                                self.globalErrorBanner = "信息扫描失败：\(errText)"
                            }
                            if !progress.newlyLoggedEntries.isEmpty {
                                let newFailures = progress.newlyLoggedEntries.filter { $0.outcome == .failed }.count
                                if newFailures > 0 && self.selectedDestination != .scanLog {
                                    self.failedScanLogsCount += newFailures
                                }
                                if self.selectedDestination == .scanLog {
                                    let visible = progress.newlyLoggedEntries.filter { self.matchesCurrentScanLogFilters($0) }
                                    if !visible.isEmpty {
                                        self.scanLogs.insert(contentsOf: visible, at: 0)
                                        if self.scanLogs.count > 500 {
                                            self.scanLogs = Array(self.scanLogs.prefix(500))
                                        }
                                    }
                                }
                            }
                        }
                    }
                )

                await reloadScanLogsFromDisk()

                if let maxRow = messages.map(\.rowID).max() {
                    let currentCursor = (await repository.loadLastMessageRowID()) ?? 0
                    if maxRow > currentCursor {
                        try? await repository.saveLastMessageRowID(maxRow)
                    }
                }

                scanProgress = nil
                let failedSuffix = summary.failed > 0 ? "（\(summary.failed) 条失败，可在扫描记录重扫）" : ""
                let toastText: String
                if summary.wasCancelled {
                    toastText = "已取消扫描：分析 \(summary.analyzed) 条，发现 \(summary.newlyFound) 条优惠\(failedSuffix)"
                } else if summary.skipped > 0 && summary.analyzed == 0 {
                    toastText = "共 \(summary.skipped) 条均已扫描过，如需重跑请选「含此前判定非优惠项」或「全量重新分析」"
                } else if summary.skipped > 0 {
                    toastText = "扫描完成：分析 \(summary.analyzed) 条（跳过 \(summary.skipped) 条已扫），发现 \(summary.newlyFound) 条优惠\(failedSuffix)"
                } else {
                    toastText = "扫描完成：分析 \(summary.analyzed) 条，发现 \(summary.newlyFound) 条优惠\(failedSuffix)"
                }
                showToast(toastText)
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

            let summary = await ingestionEngine.retryFailedScanLogs(
                targets,
                settings: settings,
                onProgress: { [weak self] progress in
                    await MainActor.run {
                        self?.scanProgress?.completed = progress.completed
                        self?.scanProgress?.newlyFound = progress.newlyFound
                    }
                }
            )

            await reloadScanLogsFromDisk()
            if selectedDestination == .failedLogs {
                syncSelectionWithFilteredList()
            }
            scanProgress = nil
            showToast("重试完成：成功 \(summary.resolved) 条（新收录 \(summary.newlyFound) 条），仍失败 \(summary.stillFailed) 条")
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
