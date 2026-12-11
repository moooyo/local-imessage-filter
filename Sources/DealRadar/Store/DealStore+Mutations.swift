import DealRadarCore
import Foundation

extension DealStore {

    // MARK: - Deal & Campaign Mutations

    public func selectDeal(_ id: UUID?) {
        selectedDealID = id
        guard let id, let idx = deals.firstIndex(where: { $0.id == id }) else { return }
        if !deals[idx].isRead {
            deals[idx].isRead = true
            try? database.upsertDeal(deals[idx])
        }
    }

    public func updateDealStatus(_ dealID: UUID, status: DealStatus) {
        let visibleBefore = filteredDeals.map(\.id)
        let priorIndex = visibleBefore.firstIndex(of: dealID)

        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        deals[idx].status = status
        deals[idx].isRead = true
        deals[idx].userEdited = true
        if deals[idx].offerKind == .campaign {
            if status == .used {
                deals[idx].campaign?.stage = .completed
            } else if status == .unused, deals[idx].campaign?.stage == .completed {
                deals[idx].campaign?.stage = .inProgress
            }
        }
        try? database.upsertDeal(deals[idx])
        notifySyncDirtyIfEnabled()

        switch status {
        case .used:
            notifications.cancelReminders(for: dealID)
            showToast(deals[idx].offerKind == .campaign ? "活动已标为完成，不再提醒" : "已标为已使用，不再提醒")
        case .ignored:
            notifications.cancelReminders(for: dealID)
            showToast("已忽略此优惠")
        case .unused:
            notifications.scheduleExpiryReminder(for: deals[idx], leadHours: settings.expiryReminderLeadTime.rawValue)
            showToast("已恢复为待处理")
        case .expired:
            notifications.cancelReminders(for: dealID)
        }

        // Advance selection smoothly to the next remaining item in the current view.
        if selectedDealID == dealID {
            let visibleAfter = filteredDeals
            if !visibleAfter.contains(where: { $0.id == dealID }) {
                if let priorIndex, priorIndex < visibleAfter.count {
                    selectedDealID = visibleAfter[priorIndex].id
                } else {
                    selectedDealID = visibleAfter.last?.id
                }
            }
        }
    }

    public func markDealAsUsed(_ dealID: UUID) {
        updateDealStatus(dealID, status: .used)
    }

    public func convertOfferKind(_ dealID: UUID, to kind: OfferKind) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        guard deals[idx].offerKind != kind else { return }
        deals[idx].offerKind = kind
        deals[idx].userEdited = true
        if kind == .campaign && deals[idx].campaign == nil {
            deals[idx].campaign = CampaignDetails(
                stage: deals[idx].status == .used ? .completed : .inProgress,
                rewardDescription: deals[idx].benefitSummary
            )
        }
        try? database.upsertDeal(deals[idx])
        showToast("已切换为「\(kind.displayName)」")
    }

    public func updateCampaignStage(_ dealID: UUID, stage: CampaignStage) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        details.stage = stage
        if (stage == .awaitingPayout || stage == .completed) && details.effectiveTarget > 0 && details.currentValue < details.effectiveTarget {
            details.currentValue = details.effectiveTarget
        }
        deals[idx].campaign = details
        deals[idx].userEdited = true

        if stage == .completed {
            deals[idx].status = .used
            notifications.cancelReminders(for: dealID)
            showToast("活动已完成，不再提醒")
        } else {
            if deals[idx].status == .used || deals[idx].status == .expired {
                deals[idx].status = .unused
            }
            showToast("活动阶段已更新为「\(stage.displayName)」")
        }
        try? database.upsertDeal(deals[idx])
    }

    public func setCampaignProgress(
        _ dealID: UUID,
        currentValue: Double,
        targetOverride: Double? = nil,
        note: String = "",
        sourceLabel: String = "手动更新",
        forceCompleted: Bool = false
    ) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        if let targetOverride, targetOverride > 0 {
            details.targetValue = targetOverride
            if details.progressUnit == .checklist {
                details.progressUnit = .cny
            }
        }
        let clamped = max(0, currentValue)
        let delta = clamped - details.currentValue
        details.currentValue = clamped

        let entry = ProgressEntry(
            valueAfter: clamped,
            delta: delta != 0 ? delta : nil,
            note: note,
            sourceLabel: sourceLabel
        )
        details.progressHistory.insert(entry, at: 0)

        let target = details.effectiveTarget
        let reachedTarget = forceCompleted || (target > 0 && clamped >= target)
        if reachedTarget {
            if details.stage == .pendingEnrollment || details.stage == .inProgress {
                details.stage = .awaitingPayout
            }
            if target > 0 && details.currentValue < target {
                details.currentValue = target
            }
        } else if details.stage == .pendingEnrollment && clamped > 0 {
            details.stage = .inProgress
        }

        deals[idx].campaign = details
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        showToast(reachedTarget ? "已达标，进度已推进至「待发奖」" : "活动进度已更新")
    }

    public func addCampaignProgressDelta(_ dealID: UUID, delta: Double, note: String = "") {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let current = deals[idx].campaign?.currentValue ?? 0
        setCampaignProgress(dealID, currentValue: current + delta, note: note, sourceLabel: "手动记账")
    }

    public func deleteCampaignProgressEntry(_ dealID: UUID, entryID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }),
              var details = deals[idx].campaign else { return }
        details.progressHistory.removeAll(where: { $0.id == entryID })
        if let latest = details.progressHistory.first {
            details.currentValue = latest.valueAfter
        } else {
            details.currentValue = 0
        }
        deals[idx].campaign = details
        try? database.upsertDeal(deals[idx])
    }

    public func advanceCampaignToNextPeriod(
        _ dealID: UUID,
        earnedValueCNY: Double? = nil,
        earnedSummary: String = "",
        note: String = ""
    ) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }),
              var details = deals[idx].campaign else { return }

        // Archive the finished period into the campaign's cycle ledger before resetting progress.
        let summaryText = earnedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSummary = summaryText.isEmpty ? details.rewardDescription : summaryText
        let cycleRecord = CampaignCycleRecord(
            periodKey: details.periodKey,
            completedAt: Date(),
            finalValue: details.currentValue,
            targetValue: details.effectiveTarget,
            stageAtClose: details.stage,
            earnedValueCNY: earnedValueCNY.flatMap { $0 > 0 ? $0 : nil },
            earnedSummary: effectiveSummary,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        details.completedCycles.insert(cycleRecord, at: 0)

        details.currentValue = 0
        details.stage = .inProgress
        details.periodKey = details.recurrence.currentPeriodKey(date: Date())
        details.progressHistory.insert(
            ProgressEntry(valueAfter: 0, note: "已归档 \(cycleRecord.periodKey)，开启新周期 \(details.periodKey)", sourceLabel: "周期重置"),
            at: 0
        )
        deals[idx].campaign = details
        deals[idx].status = .unused
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        showToast("已归档上期记录并开启新一期追踪")
    }

    public func deleteCampaignCycleRecord(_ dealID: UUID, cycleID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }),
              var details = deals[idx].campaign else { return }
        details.completedCycles.removeAll(where: { $0.id == cycleID })
        deals[idx].campaign = details
        try? database.upsertDeal(deals[idx])
    }

    /// Way 1: Parse a pasted screenshot or text from a Bank/Payment/Airline App to update campaign progress.
    public func updateCampaignProgressFromInput(
        _ dealID: UUID,
        text: String,
        imageURLs: [URL]
    ) async -> Result<ProgressUpdateResult, Error> {
        guard let deal = deals.first(where: { $0.id == dealID }) else {
            return .failure(NSError(domain: "DealRadar", code: 404, userInfo: [NSLocalizedDescriptionKey: "未找到该活动"]))
        }
        let persistedPaths = persistAttachments(from: imageURLs)
        let persistedURLs = persistedPaths.map { URL(fileURLWithPath: $0) }

        do {
            let parsed = try await aiAnalyzer.analyzeProgressUpdate(
                campaign: deal,
                text: text,
                imageURLs: persistedURLs,
                settings: settings
            )

            let existingValue = deal.campaign?.currentValue ?? 0
            let effectiveTarget = parsed.targetValue ?? deal.campaign?.effectiveTarget ?? 0
            let newValue: Double
            if let v = parsed.currentValue {
                newValue = v
            } else if parsed.isCompleted && effectiveTarget > 0 {
                newValue = effectiveTarget
            } else {
                newValue = existingValue
            }

            let sourceLabel = persistedURLs.isEmpty ? "粘贴文本解析" : "截图识别更新"
            setCampaignProgress(
                dealID,
                currentValue: newValue,
                targetOverride: parsed.targetValue,
                note: parsed.summaryNote,
                sourceLabel: sourceLabel,
                forceCompleted: parsed.isCompleted
            )
            return .success(parsed)
        } catch {
            return .failure(error)
        }
    }

    public func saveEditedDeal(_ updated: DealItem) {
        var deal = updated
        deal.userEdited = true
        if let idx = deals.firstIndex(where: { $0.id == deal.id }) {
            deals[idx] = deal
        } else {
            deals.insert(deal, at: 0)
        }
        try? database.upsertDeal(deal)
        showToast("已保存修改")
    }

    public func deleteDeal(_ dealID: UUID) {
        let visibleBefore = filteredDeals.map(\.id)
        let priorIndex = visibleBefore.firstIndex(of: dealID)
        guard let removed = deals.first(where: { $0.id == dealID }) else { return }

        notifications.cancelReminders(for: dealID)
        deals.removeAll(where: { $0.id == dealID })
        try? database.deleteDeal(id: dealID)

        if case .issuer(let domain, let name) = selectedDestination,
           !dynamicTabs(for: domain).contains(where: { $0.name == name }) {
            selectedDestination = .pendingRewards
        }

        if selectedDealID == dealID {
            let visibleAfter = filteredDeals
            if let priorIndex, priorIndex < visibleAfter.count {
                selectedDealID = visibleAfter[priorIndex].id
            } else {
                selectedDealID = visibleAfter.last?.id
            }
        }

        recentlyDeletedDeal = removed
        showToast("已删除「\(String(removed.title.prefix(18)))」", duration: 5, keepUndoDelete: true)
    }

    public func undoDeleteDeal() {
        guard let restored = recentlyDeletedDeal else { return }
        recentlyDeletedDeal = nil
        deals.insert(restored, at: 0)
        try? database.upsertDeal(restored)
        selectedDealID = restored.id
        showToast("已恢复「\(String(restored.title.prefix(18)))」")
    }

    public func undoLastReanalysis() {
        guard let pending = pendingUndoDeal,
              let idx = deals.firstIndex(where: { $0.id == pending.id }) else {
            return
        }
        deals[idx] = pending.previous
        try? database.upsertDeal(pending.previous)
        pendingUndoDeal = nil
        showToast("已撤销到上一版识别结果")
    }

    public func clearExpiredDeals() {
        let removed = (try? database.deleteExpiredDeals()) ?? 0
        deals.removeAll(where: { $0.status == .expired })
        showToast("已清理 \(removed) 条过期优惠")
    }

    public func resetAllLocalData() {
        try? database.resetAllData()
        deals = []
        scanLogs = []
        failedScanLogs = []
        failedScanLogsCount = 0
        selectedDealID = nil
        selectedLogID = nil
        selectedDestination = .pendingRewards
        showToast("已清空全部本地数据")
    }

    public func refreshExpiredStatuses(now: Date = Date()) {
        var changed = false
        for idx in deals.indices {
            if deals[idx].status == .unused && !deals[idx].isDone && deals[idx].isExpiredOrStale(now: now) {
                deals[idx].status = .expired
                try? database.upsertDeal(deals[idx])
                changed = true
            }
        }
        if changed {
            deals.sort { $0.discoveredAt > $1.discoveredAt }
        }
    }

    // MARK: - Unified Deal Ingestion Side-Effects

    @discardableResult
    func applyIngestionSideEffects(
        _ outcome: DealIngestionPipeline.Outcome,
        notifyUser: Bool
    ) -> String? {
        if let dealToPersist = outcome.dealToPersist {
            try? database.upsertDeal(dealToPersist)
            notifySyncDirtyIfEnabled()
        }
        if let completedCampaign = outcome.autoCompletedCampaign {
            try? database.upsertDeal(completedCampaign)
            notifySyncDirtyIfEnabled()
            if completedCampaign.status == .used {
                notifications.cancelReminders(for: completedCampaign.id)
            }
        }
        if outcome.shouldNotifyNewDeal && notifyUser && settings.notifyNewDeals,
           case .inserted(let deal) = outcome.action {
            notifications.notifyNewDeal(deal)
        }
        if let reminderDeal = outcome.dealToScheduleReminder {
            notifications.scheduleExpiryReminder(for: reminderDeal, leadHours: settings.expiryReminderLeadTime.rawValue)
        }
        return outcome.autoCompletedCampaign?.title
    }
}
