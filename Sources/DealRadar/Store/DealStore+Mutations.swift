import DealRadarCore
import Foundation

extension DealStore {

    // MARK: - Deal & Campaign Mutations (Pure DealRepository Writes -> Reactive ValueObservation Updates)

    public func selectDeal(_ id: UUID?) {
        selectedDealID = id
        guard let id else { return }
        if let summary = dealSummaries.first(where: { $0.id == id }), !summary.isRead {
            Task { [repository] in
                try? await repository.markRead(dealID: id)
            }
        }
    }

    public func markCurrentListAsRead() {
        let unreadIDs = dealSummaries.filter { !$0.isRead }.map(\.id)
        guard !unreadIDs.isEmpty else { return }
        Task { [weak self, repository] in
            if let count = try? await repository.markAllRead(ids: unreadIDs), count > 0 {
                self?.showToast("已将 \(count) 条优惠标为已读")
            }
        }
    }

    public func transitionDealLifecycle(
        _ dealID: UUID,
        to lifecycle: DealLifecycle,
        explicitRestore: Bool = false
    ) {
        let visibleBefore = dealSummaries.map(\.id)
        let priorIndex = visibleBefore.firstIndex(of: dealID)
        let summaryKind = dealSummaries.first(where: { $0.id == dealID })?.offerKind
            ?? selectedDealDetail?.deal.offerKind
            ?? .reward

        Task { [weak self, repository] in
            if let (persisted, _) = try? await repository.transitionLifecycle(
                dealID: dealID,
                to: lifecycle,
                explicitRestore: explicitRestore
            ) {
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
                if self?.selectedDealID == dealID, let priorIndex {
                    self?.advanceSelectionAfterRemoval(removedID: dealID, priorIndex: priorIndex)
                }
            }
        }

        if lifecycle.isTerminalDone {
            showToast(summaryKind == .campaign ? "活动已标为完成，不再提醒" : "已标为已使用，不再提醒")
        } else if lifecycle.isIgnored {
            showToast("已忽略此优惠")
        } else {
            showToast("已恢复为待处理")
        }
    }

    public func markDealAsUsed(_ dealID: UUID) {
        let kind = offerKind(for: dealID)
        let target: DealLifecycle = kind == .campaign ? .campaign(.completed) : .reward(.redeemed)
        transitionDealLifecycle(dealID, to: target)
    }

    public func markDealAsIgnored(_ dealID: UUID) {
        let kind = offerKind(for: dealID)
        let target: DealLifecycle = kind == .campaign ? .campaign(.ignored) : .reward(.ignored)
        transitionDealLifecycle(dealID, to: target)
    }

    public func restoreDealToActive(_ dealID: UUID) {
        let kind = offerKind(for: dealID)
        let target: DealLifecycle = kind == .campaign ? .campaign(.inProgress) : .reward(.available)
        transitionDealLifecycle(dealID, to: target, explicitRestore: true)
    }

    public func convertOfferKind(_ dealID: UUID, to kind: OfferKind) {
        Task { [repository] in
            if let (persisted, _) = try? await repository.convertOfferKind(dealID: dealID, to: kind) {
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
        let wasDone = (selectedDealDetail?.deal.id == dealID ? selectedDealDetail?.deal.isDone : dealSummaries.first(where: { $0.id == dealID })?.isDone) ?? false
        Task { [repository] in
            _ = try? await repository.transitionLifecycle(
                dealID: dealID,
                to: .campaign(lifecycle),
                explicitRestore: wasDone && lifecycle != .completed
            )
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
        Task { [weak self, repository] in
            if let (_, derived, _) = try? await repository.appendProgressCheckpoint(
                dealID: dealID,
                authoritativeValue: currentValue,
                asOf: asOf,
                origin: origin,
                targetOverride: targetOverride,
                note: note,
                sourceLabel: sourceLabel,
                forceCompleted: forceCompleted
            ) {
                self?.showToast((forceCompleted || derived.reachedTarget) ? "已达标，进度已推进至「待发奖」" : "活动进度已更新")
            }
        }
    }

    public func addCampaignProgressDelta(_ dealID: UUID, delta: Double, note: String = "") {
        Task { [weak self, repository] in
            if let (_, derived, _) = try? await repository.appendProgressDelta(
                dealID: dealID,
                signedDelta: delta,
                effectiveAt: Date(),
                origin: .manualDelta,
                note: note,
                sourceLabel: "手动记账"
            ) {
                self?.showToast(derived.reachedTarget ? "已达标，进度已推进至「待发奖」" : "活动进度已更新")
            }
        }
    }

    public func setCampaignProgressEventExcluded(_ dealID: UUID, eventID: UUID, isExcluded: Bool) {
        Task { [repository] in
            _ = try? await repository.setProgressEventExcluded(
                dealID: dealID,
                eventID: eventID,
                isExcluded: isExcluded
            )
        }
        showToast(isExcluded ? "已排除此条记录并重算进度" : "已恢复计入此条记录")
    }

    public func replaceCampaignCheckpointCutoff(_ dealID: UUID, checkpointEventID: UUID, newAsOf: Date) {
        Task { [weak self, repository] in
            if let (_, derived, _) = try? await repository.replaceCheckpointCutoff(
                dealID: dealID,
                oldEventID: checkpointEventID,
                newAsOf: newAsOf
            ) {
                self?.showToast(derived.reachedTarget ? "已调整对账截止时间，进度已达标" : "已调整对账截止时间并重算进度")
            }
        }
    }

    public func advanceCampaignToNextPeriod(
        _ dealID: UUID,
        earnedValueCNY: Double? = nil,
        earnedSummary: String = "",
        note: String = ""
    ) {
        Task { [repository] in
            _ = try? await repository.advanceCampaignToNextPeriod(
                dealID: dealID,
                earnedValueCNY: earnedValueCNY,
                earnedSummary: earnedSummary,
                note: note
            )
        }
        showToast("已归档上期记录并开启新一期追踪")
    }

    public func deleteCampaignCycleRecord(_ dealID: UUID, cycleID: UUID) {
        Task { [repository] in
            _ = try? await repository.deleteCampaignCycle(dealID: dealID, cycleID: cycleID)
        }
    }

    /// Way 1: Parse a pasted screenshot or text from a Bank/Payment/Airline App to update campaign progress.
    public func updateCampaignProgressFromInput(
        _ dealID: UUID,
        text: String,
        imageURLs: [URL]
    ) async -> Result<ProgressUpdateResult, Error> {
        guard let deal = await repository.loadDeal(id: dealID) else {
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
            if let (_, derived, _) = try? await repository.appendProgressCheckpoint(
                dealID: dealID,
                authoritativeValue: newValue,
                asOf: Date(),
                origin: origin,
                targetOverride: parsed.targetValue,
                note: parsed.summaryNote,
                sourceLabel: sourceLabel,
                forceCompleted: parsed.isCompleted
            ) {
                showToast((parsed.isCompleted || derived.reachedTarget) ? "已达标，进度已推进至「待发奖」" : "活动进度已更新")
            }
            return .success(parsed)
        } catch {
            return .failure(error)
        }
    }

    public func saveEditedDeal(_ updated: DealItem, editedCurrentValue: Double? = nil) {
        var deal = updated
        deal.userEdited = true
        Task { [repository] in
            if let (persisted, _) = try? await repository.upsertLocalDeal(deal, origin: .localUser) {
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
                if let newVal = editedCurrentValue {
                    _ = try? await repository.appendProgressCheckpoint(
                        dealID: persisted.id,
                        authoritativeValue: newVal,
                        asOf: Date(),
                        origin: .manualCheckpoint,
                        note: "编辑修改当前进度",
                        sourceLabel: "手动编辑"
                    )
                }
            }
        }
        showToast("已保存修改")
    }

    public func deleteDeal(_ dealID: UUID) {
        let visibleBefore = dealSummaries.map(\.id)
        let priorIndex = visibleBefore.firstIndex(of: dealID)
        let titlePreview = dealSummaries.first(where: { $0.id == dealID })?.title
            ?? selectedDealDetail?.deal.title
            ?? "优惠"

        Task { [weak self, repository] in
            let removed = await repository.loadDeal(id: dealID)
            _ = try? await repository.softDeleteDeals(ids: [dealID])
            guard let self else { return }
            self.recentlyDeletedDeal = removed
            if case .issuer(let domain, let name) = self.selectedDestination,
               !self.dynamicTabs(for: domain).contains(where: { $0.name == name }) {
                self.selectedDestination = .pendingRewards
            }
            if self.selectedDealID == dealID, let priorIndex {
                self.advanceSelectionAfterRemoval(removedID: dealID, priorIndex: priorIndex)
            }
            self.showToast("已删除「\(String(titlePreview.prefix(18)))」", duration: 5, showsUndoDelete: removed != nil)
        }
    }

    public func undoDeleteDeal() {
        guard let restored = recentlyDeletedDeal else { return }
        recentlyDeletedDeal = nil
        selectedDealID = restored.id
        Task { [repository] in
            _ = try? await repository.restoreSoftDeletedDeal(id: restored.id)
        }
        showToast("已恢复「\(String(restored.title.prefix(18)))」")
    }

    public func undoLastReanalysis() {
        guard let pending = pendingUndoDeal else { return }
        let previous = pending.previous
        pendingUndoDeal = nil
        Task { [repository] in
            _ = try? await repository.upsertLocalDeal(previous, origin: .localUser)
        }
        showToast("已撤销到上一版识别结果")
    }

    public func clearExpiredDeals() {
        Task { [weak self, repository] in
            let expiredIDs = (try? await repository.loadExpiredDealIDs()) ?? []
            if !expiredIDs.isEmpty {
                _ = try? await repository.softDeleteDeals(ids: expiredIDs, origin: .maintenance)
            }
            self?.showToast("已清理 \(expiredIDs.count) 条过期优惠")
        }
    }

    public func resetAllLocalData() {
        scanLogs = []
        failedScanLogs = []
        failedScanLogsCount = 0
        userCards = []
        mileageAccounts = []
        selectedMileageAccountID = nil
        selectedDealID = nil
        selectedLogID = nil
        selectedDestination = .pendingRewards
        KeychainService.deleteAllAirlineCredentials()
        KeychainService.deleteWeChatConfig()
        stopWeChatMonitoring()
        weChatConfig = WeChatSyncConfig()
        weChatSessions = []
        lastWeChatSyncAt = nil
        lastWeChatSyncSummary = nil
        refreshAirlineCredentialCache()
        Task { [repository, weChatReader] in
            await weChatReader.clearDecryptedCache()
            try? await repository.resetAllData()
        }
        showToast("已清空全部本地数据")
    }

    public func rolloverRecurringCampaignsIfNeeded(now: Date = Date()) async {
        _ = try? await repository.rolloverRecurringCampaignsIfNeeded(now: now)
    }

    private func offerKind(for dealID: UUID) -> OfferKind {
        if let row = dealSummaries.first(where: { $0.id == dealID }) {
            return row.offerKind
        }
        if let row = menuBarHighlights.first(where: { $0.id == dealID }) {
            return row.offerKind
        }
        if selectedDealDetail?.deal.id == dealID {
            return selectedDealDetail?.deal.offerKind ?? .reward
        }
        return .reward
    }

    private func advanceSelectionAfterRemoval(removedID: UUID, priorIndex: Int) {
        let remaining = dealSummaries.filter { $0.id != removedID }
        if priorIndex < remaining.count {
            selectedDealID = remaining[priorIndex].id
        } else {
            selectedDealID = remaining.last?.id
        }
    }

    // MARK: - Unified Deal Ingestion Side-Effects

    @discardableResult
    func applyIngestionSideEffects(
        _ outcome: DealIngestionPipeline.Outcome,
        notifyUser: Bool
    ) async -> String? {
        if let dealToPersist = outcome.dealToPersist {
            _ = try? await repository.upsertLocalDeal(
                dealToPersist,
                origin: .localIngestion,
                preserveExistingLedger: true
            )
        }
        if let completedCampaign = outcome.autoCompletedCampaign {
            _ = try? await repository.upsertLocalDeal(
                completedCampaign,
                origin: .localIngestion,
                preserveExistingLedger: false
            )
        }
        if outcome.shouldNotifyNewDeal && notifyUser && settings.notifyNewDeals,
           case .inserted(let deal) = outcome.action {
            notifications.notifyNewDeal(deal)
        }
        return outcome.autoCompletedCampaign?.title
    }
}
