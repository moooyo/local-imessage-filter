import Foundation

/// Unified, deterministic ingestion pipeline shared by live Messages monitoring,
/// historical batch rescans, failed-log retries, log re-analysis, and manual quick imports.
public enum DealIngestionPipeline {
    public enum DuplicateHandling: Sendable {
        /// Automatically merge similar deals and refresh unedited exact messages.
        case autoMerge
        /// Do not mutate existing deals; report the duplicate to the caller (e.g. interactive Quick Import).
        case reportDuplicate
    }

    public enum Action: Sendable {
        case inserted(DealItem)
        case updatedExact(DealItem)
        case mergedSimilar(DealItem)
        case duplicateFound(existing: DealItem, candidate: DealItem)
    }

    public struct Outcome: Sendable {
        public let action: Action
        public let linkedDealID: UUID?
        public let autoCompletedCampaign: DealItem?
        public let dealToPersist: DealItem?
        public let shouldNotifyNewDeal: Bool
        public let dealToScheduleReminder: DealItem?
        public let logReason: String
    }

    /// Builds a normalized `DealItem` from an AI analysis result and its source input.
    public static func buildDealItem(
        from result: DealAnalysisResult,
        input: DealAnalysisInput,
        persistedImagePaths: [String],
        parentDealID: UUID? = nil,
        contentHashOverride: String? = nil,
        now: Date = Date()
    ) -> DealItem {
        let hash = contentHashOverride ?? DeduplicationService.contentHash(text: input.text, imagePaths: persistedImagePaths)
        let title = result.title.isEmpty
            ? String((input.text.isEmpty ? result.ocrText : input.text).prefix(32))
            : result.title
        let isRecurringCampaign = result.offerKind == .campaign
            && (result.campaignDetails?.recurrence ?? .oneTime) != .oneTime
        let status: DealStatus = {
            if let expire = result.expireTime, expire < now {
                return .expired
            }
            let staleDays = isRecurringCampaign
                ? DealItem.staleUndatedRecurringAgeDays
                : DealItem.staleUndatedAgeDays
            if result.expireTime == nil && now.timeIntervalSince(input.receivedAt) > staleDays * 86_400 {
                return .expired
            }
            return .unused
        }()

        return DealItem(
            offerKind: result.offerKind,
            campaign: result.campaignDetails,
            issuerName: result.issuerName,
            domain: result.domain,
            title: title,
            benefitSummary: result.benefitSummary,
            conditions: result.conditions,
            startTime: result.startTime,
            expireTime: result.expireTime,
            rawTimeText: result.rawTimeText,
            actionEntries: result.actionEntries,
            confidence: result.confidence,
            needsReview: result.needsReview,
            aiReason: result.reason,
            status: status,
            isRead: false,
            sourceKind: input.sourceKind,
            sender: input.sender,
            sourceMessageID: input.sourceMessageID,
            contentHash: hash,
            rawText: input.text,
            imageFilePaths: persistedImagePaths,
            ocrText: result.ocrText,
            discoveredAt: input.receivedAt,
            userEdited: false,
            associatedSources: [],
            parentDealID: parentDealID
        )
    }

    /// Applies deduplication, merging, and active-campaign auto-completion against the in-memory deals array.
    /// Returns a structured `Outcome` describing all side effects (DB writes, reminder scheduling, notifications)
    /// so every entry point executes identical domain rules.
    public static func ingest(
        result: DealAnalysisResult,
        input: DealAnalysisInput,
        persistedImagePaths: [String],
        deals: inout [DealItem],
        duplicateHandling: DuplicateHandling = .autoMerge,
        notifyUser: Bool = false,
        parentDealID: UUID? = nil,
        contentHashOverride: String? = nil,
        now: Date = Date()
    ) -> Outcome {
        let candidate = buildDealItem(
            from: result,
            input: input,
            persistedImagePaths: persistedImagePaths,
            parentDealID: parentDealID,
            contentHashOverride: contentHashOverride,
            now: now
        )

        switch DeduplicationService.findDuplicate(for: candidate, in: deals) {
        case .unique:
            deals.insert(candidate, at: 0)
            let completedCampaign = autoCompleteMatchingCampaign(
                for: candidate,
                completionHint: result.completedCampaignHint,
                isCompletionNotice: result.isCompletionNotice,
                deals: &deals
            )
            return Outcome(
                action: .inserted(candidate),
                linkedDealID: candidate.id,
                autoCompletedCampaign: completedCampaign,
                dealToPersist: candidate,
                shouldNotifyNewDeal: notifyUser,
                dealToScheduleReminder: candidate.status == .unused ? candidate : nil,
                logReason: result.reason
            )

        case .exactMessage(let existing):
            if duplicateHandling == .reportDuplicate {
                return Outcome(
                    action: .duplicateFound(existing: existing, candidate: candidate),
                    linkedDealID: existing.id,
                    autoCompletedCampaign: nil,
                    dealToPersist: nil,
                    shouldNotifyNewDeal: false,
                    dealToScheduleReminder: nil,
                    logReason: result.reason
                )
            }

            var persisted: DealItem?
            if !existing.userEdited, let idx = deals.firstIndex(where: { $0.id == existing.id }) {
                var updated = candidate
                updated.id = existing.id
                updated.status = existing.status
                updated.isRead = existing.isRead
                updated.associatedSources = existing.associatedSources
                if let existingCampaign = existing.campaign, var newCampaign = updated.campaign {
                    newCampaign.currentValue = existingCampaign.currentValue
                    newCampaign.stage = existingCampaign.stage
                    newCampaign.progressHistory = existingCampaign.progressHistory
                    newCampaign.linkedRewardDealIDs = existingCampaign.linkedRewardDealIDs
                    newCampaign.completedCycles = existingCampaign.completedCycles
                    updated.campaign = newCampaign
                }
                deals[idx] = updated
                persisted = updated
            }
            return Outcome(
                action: .updatedExact(persisted ?? existing),
                linkedDealID: existing.id,
                autoCompletedCampaign: nil,
                dealToPersist: persisted,
                shouldNotifyNewDeal: false,
                dealToScheduleReminder: nil,
                logReason: result.reason
            )

        case .similarDeal(let existing):
            if duplicateHandling == .reportDuplicate {
                return Outcome(
                    action: .duplicateFound(existing: existing, candidate: candidate),
                    linkedDealID: existing.id,
                    autoCompletedCampaign: nil,
                    dealToPersist: nil,
                    shouldNotifyNewDeal: false,
                    dealToScheduleReminder: nil,
                    logReason: "已自动合并到相似活动：\(existing.title)"
                )
            }

            var persisted: DealItem?
            if let idx = deals.firstIndex(where: { $0.id == existing.id }) {
                var merged = DeduplicationService.merge(incoming: candidate, into: deals[idx])
                if merged.status == .unused && !merged.isDone && merged.isExpiredOrStale(now: now) {
                    merged.status = .expired
                }
                deals[idx] = merged
                persisted = merged
            }
            return Outcome(
                action: .mergedSimilar(persisted ?? existing),
                linkedDealID: existing.id,
                autoCompletedCampaign: nil,
                dealToPersist: persisted,
                shouldNotifyNewDeal: false,
                dealToScheduleReminder: nil,
                logReason: "已自动合并到相似活动：\(existing.title)"
            )
        }
    }

    /// Matches an incoming completion/reward notice against active campaigns from the same issuer,
    /// advancing progress to 100% and linking the reward deal.
    @discardableResult
    public static func autoCompleteMatchingCampaign(
        for incoming: DealItem,
        completionHint: String,
        isCompletionNotice: Bool,
        deals: inout [DealItem]
    ) -> DealItem? {
        let textSignalsCompletion = isCompletionNotice
            || incoming.rawText.contains("已达标")
            || incoming.rawText.contains("达标档位")
            || incoming.rawText.contains("活动达标")
            || incoming.rawText.contains("已完成活动")

        guard textSignalsCompletion else { return nil }
        guard let matched = DeduplicationService.findMatchingActiveCampaign(
            issuerName: incoming.issuerName,
            completionHint: completionHint,
            incomingTitle: incoming.title,
            incomingRawText: incoming.rawText,
            in: deals
        ),
        matched.id != incoming.id,
        let idx = deals.firstIndex(where: { $0.id == matched.id }) else {
            return nil
        }

        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        let target = details.effectiveTarget
        if target > 0 {
            details.currentValue = max(details.currentValue, target)
        }
        let hasImmediateVoucher = incoming.offerKind == .reward && !incoming.actionEntries.isEmpty
        details.stage = hasImmediateVoucher ? .completed : .awaitingPayout
        if !details.linkedRewardDealIDs.contains(incoming.id) {
            details.linkedRewardDealIDs.append(incoming.id)
        }
        details.progressHistory.insert(
            ProgressEntry(
                valueAfter: details.currentValue,
                note: "识别到达标消息「\(incoming.title)」，已自动标记达标",
                sourceLabel: "达标消息自动完成"
            ),
            at: 0
        )

        deals[idx].campaign = details
        if hasImmediateVoucher {
            deals[idx].status = .used
        }
        return deals[idx]
    }
}
