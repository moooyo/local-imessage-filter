import DealRadarCore
import Foundation

extension DealStore {

    // MARK: - Local Wallet & Transaction Auto-Progress (Reactive via ValueObservation)

    public func reloadTransactionState() async {
        userCards = (try? await repository.loadUserCards()) ?? []
    }

    public func pendingMatches(for dealID: UUID) -> [(match: TransactionMatchRecord, transaction: TransactionEvent?)] {
        if selectedDealDetail?.deal.id == dealID, let detail = selectedDealDetail {
            return detail.pendingMatches.map { ($0.match, $0.transaction) }
        }
        return pendingTransactionMatchProjections
            .filter { $0.match.dealID == dealID }
            .map { ($0.match, $0.transaction) }
    }

    public var totalPendingTransactionMatchesCount: Int {
        bucketCounts.pendingTransactionMatches
    }

    /// Strictly local (<1ms) transaction SMS ingestion. Never sends transaction SMS to Cloud AI
    /// and never syncs raw transaction records to CloudKit — only confirmed aggregate campaign progress syncs.
    @discardableResult
    public func ingestTransactionFromMessage(_ message: IncomingMessage) async -> Int {
        let raw = RawTransactionMessage(
            sender: message.sender,
            text: message.text,
            receivedAt: message.date,
            sourceMessageID: message.sourceMessageID,
            rowID: message.rowID
        )
        let summary = await transactionIngestion.ingestMessage(
            raw,
            mode: settings.transactionAutoProgressMode
        )

        if summary.appliedMatchCount > 0 {
            showToast("动账自动更新 \(summary.appliedMatchCount) 个活动进度")
        } else if summary.pendingMatchCount > 0 {
            showToast("检测到 \(summary.pendingMatchCount) 条待确认动账进度")
        }
        return summary.totalProposalCount
    }

    /// Backfills local transaction events & campaign progress proposals from the last `days` of macOS Messages.
    /// Runs strictly locally (<1ms/msg) with zero AI or network calls.
    public func backfillTransactionsFromMessages(days: Int = 30) {
        guard permissionStatus == .authorized else {
            globalErrorBanner = "未获得「完全磁盘访问权限」，无法读取 macOS 信息进行动账回扫。"
            return
        }
        guard !isBackfillingTransactions else { return }

        isBackfillingTransactions = true
        lastTransactionBackfillSummary = "正在本地扫描近 \(days) 天动账短信…"
        let mode = settings.transactionAutoProgressMode

        Task { [weak self, messagesReader, transactionIngestion] in
            guard let self else { return }
            defer { self.isBackfillingTransactions = false }

            let endDate = Date()
            let clampedDays = max(1, min(365, days))
            let startDate = Calendar.current.date(byAdding: .day, value: -clampedDays, to: endDate)
                ?? endDate.addingTimeInterval(-Double(clampedDays) * 86400)

            do {
                let messages = try await messagesReader.fetchMessagesAsync(from: startDate, to: endDate, limit: 200_000)
                let rawBatch = messages.map {
                    RawTransactionMessage(
                        sender: $0.sender,
                        text: $0.text,
                        receivedAt: $0.date,
                        sourceMessageID: $0.sourceMessageID,
                        rowID: $0.rowID
                    )
                }
                let summary = await transactionIngestion.ingestMessagesBatch(rawBatch, mode: mode)
                let text = Self.formatBackfillSummary(summary, days: clampedDays)
                self.lastTransactionBackfillSummary = text
                self.showToast(text)
            } catch {
                let errText = "动账回扫失败：\(error.localizedDescription)"
                self.lastTransactionBackfillSummary = errText
                self.showToast(errText)
            }
        }
    }

    /// Re-evaluates already-ingested local transactions from the last `days` days against current active campaigns
    /// (or a single campaign), without re-reading Messages `chat.db`.
    public func reEvaluateRecentTransactions(days: Int = 30, targetDealID: UUID? = nil, silentIfEmpty: Bool = false) {
        let mode = settings.transactionAutoProgressMode
        Task { [weak self, transactionIngestion] in
            guard let self else { return }
            let summary = await transactionIngestion.reEvaluateRecentTransactions(
                days: days,
                targetDealID: targetDealID,
                mode: mode
            )
            if summary.totalProposalCount > 0 {
                let msg = Self.formatReEvaluationSummary(summary)
                if targetDealID == nil {
                    self.lastTransactionBackfillSummary = msg
                }
                self.showToast(msg)
            } else if !silentIfEmpty {
                let msg = "已重算近 \(days) 天 \(summary.scannedCount) 条本地动账，无新增匹配"
                if targetDealID == nil {
                    self.lastTransactionBackfillSummary = msg
                }
                self.showToast(msg)
            }
        }
    }

    public func setTransactionAutoProgressMode(_ mode: AutoProgressMode) {
        updateSettings { $0.transactionAutoProgressMode = mode }
        showToast(mode == .autoApply ? "已开启高置信度动账自动入账" : "已切换为动账先待确认模式")
    }

    private static func formatBackfillSummary(_ s: TransactionIngestionSummary, days: Int) -> String {
        var parts = ["近 \(days) 天扫描 \(s.scannedCount) 条短信，识别 \(s.extractedCount) 笔动账"]
        if s.mergedCount > 0 {
            parts.append("合并双提醒 \(s.mergedCount) 笔")
        }
        if s.appliedMatchCount > 0 {
            parts.append("自动入账 \(s.appliedMatchCount) 条")
        }
        if s.pendingMatchCount > 0 {
            parts.append("待确认 \(s.pendingMatchCount) 条")
        } else if s.appliedMatchCount == 0 {
            parts.append("无新增匹配")
        }
        return parts.joined(separator: " · ")
    }

    private static func formatReEvaluationSummary(_ s: TransactionIngestionSummary) -> String {
        var parts: [String] = ["重算本地动账"]
        if s.appliedMatchCount > 0 {
            parts.append("自动入账 \(s.appliedMatchCount) 条")
        }
        if s.pendingMatchCount > 0 {
            parts.append("新增待确认 \(s.pendingMatchCount) 条")
        }
        return parts.joined(separator: " · ")
    }

    /// Confirms a pending transaction match and applies its delta to the target campaign via `DealRepository`.
    public func confirmTransactionMatch(_ matchID: UUID) {
        let dealTitle = selectedDealDetail?.deal.title ?? "活动"
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.confirmTransactionMatch(matchID: matchID) {
                self?.showToast("已确认入账到「\(persisted.title)」")
            } else {
                self?.showToast("已确认入账到「\(dealTitle)」")
            }
        }
    }

    /// Rejects a pending transaction match so it never prompts again for this campaign/period.
    public func rejectTransactionMatch(_ matchID: UUID) {
        Task { [repository] in
            try? await repository.rejectTransactionMatch(matchID: matchID)
        }
        showToast("已忽略该条动账匹配")
    }

    /// Updates per-campaign transaction auto-matching rules (card last-4, channel, min amount, auto-apply toggle)
    /// and immediately re-evaluates recent local transactions against this campaign.
    public func updateCampaignAutoMatchRules(_ dealID: UUID, rules: CampaignAutoMatchRules) {
        var sanitized = rules
        if sanitized.requiresManualConfirm {
            sanitized.autoApply = false
        }
        let mode = settings.transactionAutoProgressMode
        Task { [weak self, repository, transactionIngestion] in
            guard var deal = await repository.loadDeal(id: dealID) else { return }
            var campaign = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
            campaign.autoMatchRules = sanitized
            deal.campaign = campaign
            deal.userEdited = true
            _ = try? await repository.upsertLocalDeal(deal, origin: .localUser)
            let summary = await transactionIngestion.reEvaluateRecentTransactions(
                days: 30,
                targetDealID: dealID,
                mode: mode
            )
            if summary.totalProposalCount > 0 {
                self?.showToast("规则已更新 · \(Self.formatReEvaluationSummary(summary))")
            }
        }
        showToast("已更新动账匹配规则")
    }

    /// Adds or updates a card in the strictly local "My Wallet" profile and re-evaluates recent local transactions.
    public func saveUserCard(_ card: UserCard) {
        let canonical = IssuerRegistry.canonicalName(for: card.issuerName)
        var normalized = card
        normalized.issuerName = canonical.isEmpty ? card.issuerName : canonical
        if let idx = userCards.firstIndex(where: { $0.id == normalized.id }) {
            userCards[idx] = normalized
        } else {
            userCards.append(normalized)
        }
        let mode = settings.transactionAutoProgressMode
        Task { [weak self, repository, transactionIngestion] in
            try? await repository.upsertUserCard(normalized)
            let summary = await transactionIngestion.reEvaluateRecentTransactions(days: 30, mode: mode)
            if summary.totalProposalCount > 0 {
                self?.showToast("已保存卡片 · \(Self.formatReEvaluationSummary(summary))")
            }
        }
        showToast("已保存卡片 \(normalized.issuerName) *\(normalized.cardLast4)")
    }

    public func deleteUserCard(_ id: UUID) {
        userCards.removeAll { $0.id == id }
        Task { [repository] in
            try? await repository.deleteUserCard(id: id)
        }
        showToast("已移除卡片")
    }
}
