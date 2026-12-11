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

    public func transitionDealLifecycle(
        _ dealID: UUID,
        to lifecycle: DealLifecycle,
        explicitRestore: Bool = false
    ) {
        let visibleBefore = filteredDeals.map(\.id)
        let priorIndex = visibleBefore.firstIndex(of: dealID)

        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let now = Date()
        deals[idx].lifecycle = lifecycle
        deals[idx].lifecycleChangedAt = now
        if explicitRestore {
            deals[idx].restoreEpoch += 1
        }
        deals[idx].isRead = true
        deals[idx].userEdited = true
        deals[idx].updatedAt = now
        try? database.upsertDeal(deals[idx])
        notifySyncDirtyIfEnabled()

        if lifecycle.isTerminalDone {
            notifications.cancelReminders(for: dealID)
            showToast(deals[idx].offerKind == .campaign ? "活动已标为完成，不再提醒" : "已标为已使用，不再提醒")
        } else if lifecycle.isIgnored {
            notifications.cancelReminders(for: dealID)
            showToast("已忽略此优惠")
        } else {
            notifications.scheduleExpiryReminder(for: deals[idx], leadHours: settings.expiryReminderLeadTime.rawValue)
            showToast("已恢复为待处理")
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
        guard let deal = deals.first(where: { $0.id == dealID }) else { return }
        let target: DealLifecycle = deal.offerKind == .campaign ? .campaign(.completed) : .reward(.redeemed)
        transitionDealLifecycle(dealID, to: target)
    }

    public func markDealAsIgnored(_ dealID: UUID) {
        guard let deal = deals.first(where: { $0.id == dealID }) else { return }
        let target: DealLifecycle = deal.offerKind == .campaign ? .campaign(.ignored) : .reward(.ignored)
        transitionDealLifecycle(dealID, to: target)
    }

    public func restoreDealToActive(_ dealID: UUID) {
        guard let deal = deals.first(where: { $0.id == dealID }) else { return }
        let target: DealLifecycle = deal.offerKind == .campaign ? .campaign(.inProgress) : .reward(.available)
        transitionDealLifecycle(dealID, to: target, explicitRestore: true)
    }

    public func convertOfferKind(_ dealID: UUID, to kind: OfferKind) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        guard deals[idx].offerKind != kind else { return }
        let wasDone = deals[idx].isDone
        let wasIgnored = deals[idx].isIgnored
        deals[idx].offerKind = kind
        deals[idx].userEdited = true
        if kind == .campaign {
            if deals[idx].campaign == nil {
                deals[idx].campaign = CampaignDetails(rewardDescription: deals[idx].benefitSummary)
            }
            if wasDone {
                deals[idx].lifecycle = .campaign(.completed)
            } else if wasIgnored {
                deals[idx].lifecycle = .campaign(.ignored)
            } else {
                deals[idx].lifecycle = .campaign(.inProgress)
            }
        } else {
            if wasDone {
                deals[idx].lifecycle = .reward(.redeemed)
            } else if wasIgnored {
                deals[idx].lifecycle = .reward(.ignored)
            } else {
                deals[idx].lifecycle = .reward(.available)
            }
        }
        try? database.upsertDeal(deals[idx])
        notifySyncDirtyIfEnabled()
        showToast("已切换为「\(kind.displayName)」")
    }

    public func updateCampaignLifecycle(_ dealID: UUID, lifecycle: CampaignLifecycle) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let now = Date()
        let wasDone = deals[idx].isDone
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        let hlc = HybridLogicalClock.tick(
            previous: deals[idx].hlcTimestamp.flatMap(HybridLogicalClock.parse),
            now: now,
            nodeID: "mac"
        ).encodedString
        if (lifecycle == .awaitingPayout || lifecycle == .completed),
           details.effectiveTarget > 0,
           details.currentValue < details.effectiveTarget {
            let cp = CampaignProgressEvent.checkpoint(
                dealID: dealID,
                periodKey: details.periodKey,
                authoritativeValue: details.effectiveTarget,
                asOf: now,
                origin: .manualCheckpoint,
                note: "手动切换至「\(lifecycle.displayName)」",
                sourceLabel: "阶段切换",
                createdAt: now,
                hlcTimestamp: hlc
            )
            details.progressEvents.insert(cp, at: 0)
            details.recomputeDerivedProgress()
        }
        deals[idx].campaign = details
        deals[idx].lifecycle = .campaign(lifecycle)
        deals[idx].lifecycleChangedAt = now
        if wasDone && lifecycle != .completed {
            deals[idx].restoreEpoch += 1
        }
        deals[idx].hlcTimestamp = hlc
        deals[idx].updatedAt = now
        deals[idx].userEdited = true

        if lifecycle == .completed {
            notifications.cancelReminders(for: dealID)
            showToast("活动已完成，不再提醒")
        } else {
            showToast("活动阶段已更新为「\(lifecycle.displayName)」")
        }
        try? database.upsertDeal(deals[idx])
        notifySyncDirtyIfEnabled()
    }

    public func setCampaignProgress(
        _ dealID: UUID,
        currentValue: Double,
        targetOverride: Double? = nil,
        note: String = "",
        sourceLabel: String = "手动校准",
        origin: ProgressEventOrigin = .manualCheckpoint,
        asOf: Date = Date(),
        forceCompleted: Bool = false
    ) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let now = Date()
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        if let targetOverride, targetOverride > 0 {
            details.targetValue = targetOverride
            if details.progressUnit == .checklist {
                details.progressUnit = .cny
            }
        }
        let clamped = max(0, currentValue)
        let target = details.effectiveTarget
        let resolvedValue = (forceCompleted && target > 0 && clamped < target) ? target : clamped

        let hlc = HybridLogicalClock.tick(
            previous: deals[idx].hlcTimestamp.flatMap(HybridLogicalClock.parse),
            now: now,
            nodeID: "mac"
        ).encodedString

        let checkpoint = CampaignProgressEvent.checkpoint(
            dealID: dealID,
            periodKey: details.periodKey,
            authoritativeValue: resolvedValue,
            asOf: asOf,
            origin: origin,
            note: note,
            sourceLabel: sourceLabel,
            createdAt: now,
            hlcTimestamp: hlc
        )
        details.progressEvents.insert(checkpoint, at: 0)
        let derived = details.recomputeDerivedProgress()

        let currentLifecycle = deals[idx].campaignLifecycle ?? .inProgress
        let reachedTarget = forceCompleted || derived.reachedTarget
        let nextLifecycle: CampaignLifecycle
        if reachedTarget && (currentLifecycle == .pendingEnrollment || currentLifecycle == .inProgress) {
            nextLifecycle = .awaitingPayout
        } else if !reachedTarget && currentLifecycle == .pendingEnrollment && derived.currentValue > 0 {
            nextLifecycle = .inProgress
        } else {
            nextLifecycle = CampaignProgressLedger.reconcileCampaignLifecycle(
                current: currentLifecycle,
                derived: derived
            )
        }

        deals[idx].campaign = details
        deals[idx].lifecycle = .campaign(nextLifecycle)
        deals[idx].hlcTimestamp = hlc
        deals[idx].updatedAt = now
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        notifySyncDirtyIfEnabled()
        showToast(reachedTarget ? "已达标，进度已推进至「待发奖」" : "活动进度已更新")
    }

    public func addCampaignProgressDelta(_ dealID: UUID, delta: Double, note: String = "") {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let now = Date()
        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        let hlc = HybridLogicalClock.tick(
            previous: deals[idx].hlcTimestamp.flatMap(HybridLogicalClock.parse),
            now: now,
            nodeID: "mac"
        ).encodedString
        let event = CampaignProgressEvent.delta(
            dealID: dealID,
            periodKey: details.periodKey,
            signedDelta: delta,
            effectiveAt: now,
            origin: .manualDelta,
            note: note,
            sourceLabel: "手动记账",
            createdAt: now,
            hlcTimestamp: hlc
        )
        details.progressEvents.insert(event, at: 0)
        let derived = details.recomputeDerivedProgress()
        let currentLifecycle = deals[idx].campaignLifecycle ?? .inProgress
        let nextLifecycle: CampaignLifecycle = {
            if currentLifecycle == .pendingEnrollment && derived.currentValue > 0 {
                return derived.reachedTarget ? .awaitingPayout : .inProgress
            }
            return CampaignProgressLedger.reconcileCampaignLifecycle(current: currentLifecycle, derived: derived)
        }()
        deals[idx].campaign = details
        deals[idx].lifecycle = .campaign(nextLifecycle)
        deals[idx].hlcTimestamp = hlc
        deals[idx].updatedAt = now
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        notifySyncDirtyIfEnabled()
        showToast(derived.reachedTarget ? "已达标，进度已推进至「待发奖」" : "活动进度已更新")
    }

    public func setCampaignProgressEventExcluded(_ dealID: UUID, eventID: UUID, isExcluded: Bool) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }),
              var details = deals[idx].campaign,
              let eventIdx = details.progressEvents.firstIndex(where: { $0.id == eventID }) else { return }
        let now = Date()
        let hlc = HybridLogicalClock.tick(
            previous: deals[idx].hlcTimestamp.flatMap(HybridLogicalClock.parse),
            now: now,
            nodeID: "mac"
        ).encodedString
        details.progressEvents[eventIdx].isExcluded = isExcluded
        details.progressEvents[eventIdx].hlcTimestamp = hlc
        let derived = details.recomputeDerivedProgress()
        let currentLifecycle = deals[idx].campaignLifecycle ?? .inProgress
        let nextLifecycle = CampaignProgressLedger.reconcileCampaignLifecycle(current: currentLifecycle, derived: derived)
        deals[idx].campaign = details
        deals[idx].lifecycle = .campaign(nextLifecycle)
        deals[idx].hlcTimestamp = hlc
        deals[idx].updatedAt = now
        try? database.upsertDeal(deals[idx])
        notifySyncDirtyIfEnabled()
        showToast(isExcluded ? "已排除此条记录并重算进度" : "已恢复计入此条记录")
    }

    public func advanceCampaignToNextPeriod(
        _ dealID: UUID,
        earnedValueCNY: Double? = nil,
        earnedSummary: String = "",
        note: String = ""
    ) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }),
              var details = deals[idx].campaign else { return }

        let now = Date()
        // Archive the finished period into the campaign's cycle ledger before resetting progress.
        let summaryText = earnedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSummary = summaryText.isEmpty ? details.rewardDescription : summaryText
        let cycleRecord = CampaignCycleRecord(
            id: CampaignCalendar.deterministicCycleID(dealID: dealID, periodKey: details.periodKey),
            periodKey: details.periodKey,
            completedAt: now,
            finalValue: details.currentValue,
            targetValue: details.effectiveTarget,
            lifecycleAtClose: deals[idx].campaignLifecycle ?? .inProgress,
            earnedValueCNY: earnedValueCNY.flatMap { $0 > 0 ? $0 : nil },
            earnedSummary: effectiveSummary,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        details.completedCycles.removeAll(where: { $0.periodKey == cycleRecord.periodKey })
        details.completedCycles.insert(cycleRecord, at: 0)

        let nextPeriod = CampaignCalendar.periodKey(for: details.recurrence, date: now, timeZoneID: details.timezoneID)
        let hlc = HybridLogicalClock.tick(
            previous: deals[idx].hlcTimestamp.flatMap(HybridLogicalClock.parse),
            now: now,
            nodeID: "mac"
        ).encodedString
        details.periodKey = nextPeriod
        let seed = CampaignProgressEvent.checkpoint(
            dealID: dealID,
            periodKey: nextPeriod,
            authoritativeValue: 0,
            asOf: now,
            origin: .cycleSeedCheckpoint,
            note: "已归档 \(cycleRecord.periodKey)，开启新周期 \(nextPeriod)",
            sourceLabel: "周期重置",
            createdAt: now,
            hlcTimestamp: hlc
        )
        details.progressEvents.insert(seed, at: 0)
        details.recomputeDerivedProgress()
        deals[idx].campaign = details
        deals[idx].lifecycle = .campaign(.inProgress)
        deals[idx].hlcTimestamp = hlc
        deals[idx].updatedAt = now
        deals[idx].userEdited = true
        try? database.upsertDeal(deals[idx])
        notifySyncDirtyIfEnabled()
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
                origin: persistedURLs.isEmpty ? .manualCheckpoint : .screenshotCheckpoint,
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
        let now = Date()
        let expiredIDs = deals.filter { $0.isEffectivelyExpired(now: now) }.map(\.id)
        for id in expiredIDs {
            notifications.cancelReminders(for: id)
            try? database.deleteDeal(id: id)
        }
        deals.removeAll(where: { expiredIDs.contains($0.id) })
        if !expiredIDs.isEmpty {
            notifySyncDirtyIfEnabled()
        }
        showToast("已清理 \(expiredIDs.count) 条过期优惠")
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

    public func rolloverRecurringCampaignsIfNeeded(now: Date = Date()) {
        var changed = false
        for idx in deals.indices {
            if CampaignProgressLedger.rolloverRecurringCampaignIfNeeded(&deals[idx], now: now) {
                try? database.upsertDeal(deals[idx])
                changed = true
            }
        }
        if changed {
            notifySyncDirtyIfEnabled()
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
            if completedCampaign.isDone {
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
