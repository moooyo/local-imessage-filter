import DealRadarCore
import Foundation

extension DealStore {

    // MARK: - Deal & Campaign Mutations (Single Chokepoint via DealRepository)

    public func selectDeal(_ id: UUID?) {
        selectedDealID = id
        guard let id, let idx = deals.firstIndex(where: { $0.id == id }) else { return }
        if !deals[idx].isRead {
            deals[idx].isRead = true
            Task { [repository] in
                try? await repository.markRead(dealID: id)
            }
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

        let snapshot = deals[idx]
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.transitionLifecycle(
                dealID: dealID,
                to: lifecycle,
                explicitRestore: explicitRestore
            ) {
                self?.replaceDealInMemory(persisted)
                if lifecycle.isIgnored {
                    let snippet = persisted.rawText.isEmpty ? persisted.title : persisted.rawText
                    try? await repository.recordAIFeedback(AIFeedbackRecord(
                        dealID: persisted.id,
                        snippet: snippet,
                        isDeal: false,
                        issuerName: persisted.issuerName,
                        domain: persisted.domain,
                        offerKind: persisted.offerKind,
                        correctionKind: .ignored
                    ))
                }
            }
        }

        if lifecycle.isTerminalDone {
            showToast(snapshot.offerKind == .campaign ? "活动已标为完成，不再提醒" : "已标为已使用，不再提醒")
        } else if lifecycle.isIgnored {
            showToast("已忽略此优惠")
        } else {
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
            deals[idx].lifecycle = .campaign(wasDone ? .completed : (wasIgnored ? .ignored : .inProgress))
        } else {
            deals[idx].campaign = nil
            deals[idx].lifecycle = .reward(wasDone ? .redeemed : (wasIgnored ? .ignored : .available))
        }

        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.convertOfferKind(dealID: dealID, to: kind) {
                self?.replaceDealInMemory(persisted)
                let snippet = persisted.rawText.isEmpty ? persisted.title : persisted.rawText
                try? await repository.recordAIFeedback(AIFeedbackRecord(
                    dealID: persisted.id,
                    snippet: snippet,
                    isDeal: true,
                    issuerName: persisted.issuerName,
                    domain: persisted.domain,
                    offerKind: persisted.offerKind,
                    correctionKind: .reclassified
                ))
            }
        }
        showToast("已切换为「\(kind.displayName)」")
    }

    public func updateCampaignLifecycle(_ dealID: UUID, lifecycle: CampaignLifecycle) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        let wasDone = deals[idx].isDone
        deals[idx].lifecycle = .campaign(lifecycle)
        deals[idx].userEdited = true
        if wasDone && lifecycle != .completed {
            deals[idx].restoreEpoch += 1
        }
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.transitionLifecycle(
                dealID: dealID,
                to: .campaign(lifecycle),
                explicitRestore: wasDone && lifecycle != .completed
            ) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast(lifecycle == .completed ? "活动已完成，不再提醒" : "活动阶段已更新为「\(lifecycle.displayName)」")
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
        let target = targetOverride ?? deals[idx].campaign?.effectiveTarget ?? 0
        let reachedPreview = forceCompleted || (target > 0 && currentValue >= target)

        Task { [weak self, repository] in
            if let (persisted, _, _) = try? await repository.appendProgressCheckpoint(
                dealID: dealID,
                authoritativeValue: currentValue,
                asOf: asOf,
                origin: origin,
                targetOverride: targetOverride,
                note: note,
                sourceLabel: sourceLabel,
                forceCompleted: forceCompleted
            ) {
                self?.replaceDealInMemory(persisted)
                await self?.reloadTransactionState()
            }
        }
        showToast(reachedPreview ? "已达标，进度已推进至「待发奖」" : "活动进度已更新")
    }

    public func addCampaignProgressDelta(_ dealID: UUID, delta: Double, note: String = "") {
        guard deals.contains(where: { $0.id == dealID }) else { return }
        Task { [weak self, repository] in
            if let (persisted, derived, _) = try? await repository.appendProgressDelta(
                dealID: dealID,
                signedDelta: delta,
                effectiveAt: Date(),
                origin: .manualDelta,
                note: note,
                sourceLabel: "手动记账"
            ) {
                self?.replaceDealInMemory(persisted)
                self?.showToast(derived.reachedTarget ? "已达标，进度已推进至「待发奖」" : "活动进度已更新")
            }
        }
    }

    public func setCampaignProgressEventExcluded(_ dealID: UUID, eventID: UUID, isExcluded: Bool) {
        guard deals.contains(where: { $0.id == dealID }) else { return }
        Task { [weak self, repository] in
            if let (persisted, _, _) = try? await repository.setProgressEventExcluded(
                dealID: dealID,
                eventID: eventID,
                isExcluded: isExcluded
            ) {
                self?.replaceDealInMemory(persisted)
                await self?.reloadTransactionState()
            }
        }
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
        let summaryText = earnedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cycleRecord = CampaignCycleRecord(
            id: CampaignCalendar.deterministicCycleID(dealID: dealID, periodKey: details.periodKey),
            periodKey: details.periodKey,
            completedAt: now,
            finalValue: details.currentValue,
            targetValue: details.effectiveTarget,
            lifecycleAtClose: deals[idx].campaignLifecycle ?? .inProgress,
            earnedValueCNY: earnedValueCNY.flatMap { $0 > 0 ? $0 : nil },
            earnedSummary: summaryText.isEmpty ? details.rewardDescription : summaryText,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        details.completedCycles.removeAll { $0.periodKey == cycleRecord.periodKey }
        details.completedCycles.insert(cycleRecord, at: 0)
        details.periodKey = CampaignCalendar.periodKey(for: details.recurrence, date: now, timeZoneID: details.timezoneID)
        details.currentValue = 0
        details.verifiedValue = 0
        details.estimatedDelta = 0
        deals[idx].campaign = details
        deals[idx].lifecycle = .campaign(.inProgress)
        deals[idx].userEdited = true

        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.advanceCampaignToNextPeriod(
                dealID: dealID,
                earnedValueCNY: earnedValueCNY,
                earnedSummary: earnedSummary,
                note: note
            ) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast("已归档上期记录并开启新一期追踪")
    }

    public func deleteCampaignCycleRecord(_ dealID: UUID, cycleID: UUID) {
        guard let idx = deals.firstIndex(where: { $0.id == dealID }) else { return }
        deals[idx].campaign?.completedCycles.removeAll { $0.id == cycleID }
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.deleteCampaignCycle(dealID: dealID, cycleID: cycleID) {
                self?.replaceDealInMemory(persisted)
            }
        }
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
        let persistedPaths = await persistAttachments(from: imageURLs)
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
            let origin: ProgressEventOrigin = persistedURLs.isEmpty ? .manualCheckpoint : .screenshotCheckpoint
            if let (persisted, derived, _) = try? await repository.appendProgressCheckpoint(
                dealID: dealID,
                authoritativeValue: newValue,
                asOf: Date(),
                origin: origin,
                targetOverride: parsed.targetValue,
                note: parsed.summaryNote,
                sourceLabel: sourceLabel,
                forceCompleted: parsed.isCompleted
            ) {
                replaceDealInMemory(persisted)
                await reloadTransactionState()
                showToast((parsed.isCompleted || derived.reachedTarget) ? "已达标，进度已推进至「待发奖」" : "活动进度已更新")
            }
            return .success(parsed)
        } catch {
            return .failure(error)
        }
    }

    public func saveEditedDeal(_ updated: DealItem) {
        var deal = updated
        deal.userEdited = true
        replaceDealInMemory(deal, insertIfMissing: true)
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.upsertLocalDeal(deal, origin: .localUser) {
                self?.replaceDealInMemory(persisted)
                let snippet = persisted.rawText.isEmpty ? persisted.title : persisted.rawText
                try? await repository.recordAIFeedback(AIFeedbackRecord(
                    dealID: persisted.id,
                    snippet: snippet,
                    isDeal: !persisted.isIgnored,
                    issuerName: persisted.issuerName,
                    domain: persisted.domain,
                    offerKind: persisted.offerKind,
                    correctionKind: .editedMetadata
                ))
            }
        }
        showToast("已保存修改")
    }

    public func deleteDeal(_ dealID: UUID) {
        let visibleBefore = filteredDeals.map(\.id)
        let priorIndex = visibleBefore.firstIndex(of: dealID)
        guard let removed = deals.first(where: { $0.id == dealID }) else { return }

        deals.removeAll(where: { $0.id == dealID })
        Task { [repository] in
            _ = try? await repository.softDeleteDeals(ids: [dealID])
        }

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
        selectedDealID = restored.id
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.restoreSoftDeletedDeal(id: restored.id) {
                self?.replaceDealInMemory(persisted, insertIfMissing: true)
            }
        }
        showToast("已恢复「\(String(restored.title.prefix(18)))」")
    }

    public func undoLastReanalysis() {
        guard let pending = pendingUndoDeal,
              let idx = deals.firstIndex(where: { $0.id == pending.id }) else {
            return
        }
        deals[idx] = pending.previous
        let previous = pending.previous
        pendingUndoDeal = nil
        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.upsertLocalDeal(previous, origin: .localUser) {
                self?.replaceDealInMemory(persisted)
            }
        }
        showToast("已撤销到上一版识别结果")
    }

    public func clearExpiredDeals() {
        let now = Date()
        let expiredIDs = deals.filter { $0.isEffectivelyExpired(now: now) }.map(\.id)
        deals.removeAll(where: { expiredIDs.contains($0.id) })
        if !expiredIDs.isEmpty {
            Task { [repository] in
                _ = try? await repository.softDeleteDeals(ids: expiredIDs, origin: .maintenance)
            }
        }
        showToast("已清理 \(expiredIDs.count) 条过期优惠")
    }

    public func resetAllLocalData() {
        deals = []
        scanLogs = []
        failedScanLogs = []
        failedScanLogsCount = 0
        userCards = []
        pendingTransactionMatches = []
        recentTransactionsByID = [:]
        selectedDealID = nil
        selectedLogID = nil
        selectedDestination = .pendingRewards
        Task { [repository] in
            try? await repository.resetAllData()
        }
        showToast("已清空全部本地数据")
    }

    public func rolloverRecurringCampaignsIfNeeded(now: Date = Date()) async {
        let rolled = (try? await repository.rolloverRecurringCampaignsIfNeeded(now: now)) ?? []
        if !rolled.isEmpty {
            await reloadDealsFromRepository()
        }
    }

    func replaceDealInMemory(_ deal: DealItem, insertIfMissing: Bool = false) {
        if let idx = deals.firstIndex(where: { $0.id == deal.id }) {
            deals[idx] = deal
        } else if insertIfMissing {
            deals.insert(deal, at: 0)
        }
    }

    // MARK: - Unified Deal Ingestion Side-Effects

    @discardableResult
    func applyIngestionSideEffects(
        _ outcome: DealIngestionPipeline.Outcome,
        notifyUser: Bool
    ) -> String? {
        if let dealToPersist = outcome.dealToPersist {
            Task { [weak self, repository] in
                if let (persisted, _) = try? await repository.upsertLocalDeal(
                    dealToPersist,
                    origin: .localIngestion,
                    preserveExistingLedger: true
                ) {
                    self?.replaceDealInMemory(persisted, insertIfMissing: true)
                }
            }
        }
        if let completedCampaign = outcome.autoCompletedCampaign {
            Task { [weak self, repository] in
                if let (persisted, _) = try? await repository.upsertLocalDeal(
                    completedCampaign,
                    origin: .localIngestion,
                    preserveExistingLedger: false
                ) {
                    self?.replaceDealInMemory(persisted)
                }
            }
        }
        if outcome.shouldNotifyNewDeal && notifyUser && settings.notifyNewDeals,
           case .inserted(let deal) = outcome.action {
            notifications.notifyNewDeal(deal)
        }
        return outcome.autoCompletedCampaign?.title
    }
}
