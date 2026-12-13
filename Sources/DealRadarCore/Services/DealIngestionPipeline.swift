import Foundation

/// Unified, deterministic ingestion pipeline shared by live Messages monitoring,
/// historical batch rescans, failed-log retries, log re-analysis, and manual quick imports.
public enum DealIngestionPipeline {
    public enum DuplicateHandling: Sendable, Equatable {
        /// Automatically merge similar deals and refresh unedited exact messages.
        case autoMerge
        /// Do not mutate existing deals; report the duplicate to the caller (e.g. interactive Quick Import).
        case reportDuplicate

        /// Semantic alias for `.autoMerge` used by `IngestionEngine`.
        public static let mergeIntoExisting: DuplicateHandling = .autoMerge
    }

    public typealias DuplicatePolicy = DuplicateHandling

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
    /// Expiration is derived purely at query/render time and never persisted into `lifecycle`.
    public static func buildDealItem(
        from result: DealAnalysisResult,
        input: DealAnalysisInput,
        persistedImagePaths: [String],
        contentHashOverride: String? = nil,
        companionSources: [AssociatedSource] = [],
        now: Date = Date()
    ) -> DealItem {
        let hash = contentHashOverride ?? DeduplicationService.contentHash(text: input.text, imagePaths: persistedImagePaths)
        let title = result.title.isEmpty
            ? String((input.text.isEmpty ? result.ocrText : input.text).prefix(32))
            : result.title
        let initialLifecycle: DealLifecycle = result.offerKind == .campaign
            ? .campaign(result.suggestedCampaignLifecycle)
            : .reward(.available)

        return DealItem(
            offerKind: result.offerKind,
            campaign: result.campaignDetails,
            issuerName: result.issuerName,
            domain: result.domain,
            title: title,
            benefitSummary: result.benefitSummary,
            regionScope: result.regionScope,
            conditions: result.conditions,
            startTime: result.startTime,
            expireTime: result.expireTime,
            rawTimeText: result.rawTimeText,
            actionEntries: result.actionEntries,
            confidence: result.confidence,
            needsReview: result.needsReview,
            aiReason: result.reason,
            lifecycle: initialLifecycle,
            isRead: now.timeIntervalSince(input.receivedAt) > 24 * 3600,
            sourceKind: input.sourceKind,
            sender: input.sender,
            sourceMessageID: input.sourceMessageID,
            contentHash: hash,
            rawText: input.text,
            imageFilePaths: persistedImagePaths,
            ocrText: result.ocrText,
            discoveredAt: input.receivedAt,
            userEdited: false,
            associatedSources: companionSources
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
        contentHashOverride: String? = nil,
        companionSources: [AssociatedSource] = [],
        eventTime: Date? = nil,
        now: Date = Date()
    ) -> Outcome {
        let candidate = buildDealItem(
            from: result,
            input: input,
            persistedImagePaths: persistedImagePaths,
            contentHashOverride: contentHashOverride,
            companionSources: companionSources,
            now: now
        )
        let effectiveEventTime = eventTime ?? candidate.discoveredAt

        switch DeduplicationService.findDuplicate(for: candidate, in: deals, now: effectiveEventTime) {
        case .unique:
            deals.insert(candidate, at: 0)
            let completedCampaign = autoCompleteMatchingCampaign(
                for: candidate,
                completionHint: result.completedCampaignHint,
                isCompletionNotice: result.isCompletionNotice,
                deals: &deals,
                eventTime: effectiveEventTime,
                now: now
            )
            return Outcome(
                action: .inserted(candidate),
                linkedDealID: candidate.id,
                autoCompletedCampaign: completedCampaign,
                dealToPersist: candidate,
                shouldNotifyNewDeal: notifyUser,
                dealToScheduleReminder: (candidate.isActionable && !candidate.isEffectivelyExpired(now: now)) ? candidate : nil,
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
                updated.lifecycle = existing.lifecycle
                updated.lifecycleChangedAt = existing.lifecycleChangedAt
                updated.restoreEpoch = existing.restoreEpoch
                updated.isRead = existing.isRead
                updated.associatedSources = existing.associatedSources
                for src in companionSources where !updated.associatedSources.contains(where: { $0.sourceMessageID == src.sourceMessageID }) {
                    updated.associatedSources.append(src)
                }
                if let existingCampaign = existing.campaign, var newCampaign = updated.campaign {
                    newCampaign.periodKey = existingCampaign.periodKey
                    newCampaign.progressEvents = existingCampaign.progressEvents
                    newCampaign.verifiedValue = existingCampaign.verifiedValue
                    newCampaign.verifiedAsOf = existingCampaign.verifiedAsOf
                    newCampaign.estimatedDelta = existingCampaign.estimatedDelta
                    newCampaign.currentValue = existingCampaign.currentValue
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
                let merged = DeduplicationService.merge(incoming: candidate, into: deals[idx])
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
    /// appending a `.completionNoticeCheckpoint` (or completing the prior archived cycle when a
    /// delayed monthly completion SMS arrives during the first 7 days of a new period) and linking the reward.
    @discardableResult
    public static func autoCompleteMatchingCampaign(
        for incoming: DealItem,
        completionHint: String,
        isCompletionNotice: Bool,
        deals: inout [DealItem],
        eventTime: Date? = nil,
        now: Date = Date()
    ) -> DealItem? {
        let textSignalsCompletion = isCompletionNotice
            || incoming.rawText.contains("已达标")
            || incoming.rawText.contains("达标档位")
            || incoming.rawText.contains("活动达标")
            || incoming.rawText.contains("已完成活动")

        guard textSignalsCompletion else { return nil }
        let effectiveEventTime = eventTime ?? incoming.discoveredAt

        guard let matched = DeduplicationService.findMatchingActiveCampaign(
            issuerName: incoming.issuerName,
            completionHint: completionHint,
            incomingTitle: incoming.title,
            incomingRawText: incoming.rawText,
            in: deals,
            now: effectiveEventTime
        ),
        matched.id != incoming.id,
        let idx = deals.firstIndex(where: { $0.id == matched.id }) else {
            return nil
        }

        var details = deals[idx].campaign ?? CampaignDetails(rewardDescription: deals[idx].benefitSummary)
        let target = details.effectiveTarget
        let hasImmediateVoucher = incoming.offerKind == .reward && !incoming.actionEntries.isEmpty

        // Historical backfill / cross-period completion notice routing evaluated against `effectiveEventTime`:
        // 1) If this recurring campaign has already rolled past `effectiveEventTime`'s period, complete the
        //    archived cycle matching `effectiveEventTime`'s own period key.
        // 2) If `effectiveEventTime` falls within the first 7 days of a new period with 0 current progress
        //    (or a prior period key), complete the immediately preceding archived cycle.
        if details.recurrence != .oneTime {
            let eventPeriodKey = CampaignCalendar.periodKey(
                for: details.recurrence,
                date: effectiveEventTime,
                timeZoneID: details.timezoneID
            )
            if eventPeriodKey != details.periodKey,
               let directIdx = details.completedCycles.firstIndex(where: {
                   $0.periodKey == eventPeriodKey && ($0.lifecycleAtClose == .inProgress || $0.lifecycleAtClose == .awaitingPayout)
               }) {
                details.completedCycles[directIdx].lifecycleAtClose = hasImmediateVoucher ? .completed : .awaitingPayout
                if target > 0 {
                    details.completedCycles[directIdx].finalValue = max(details.completedCycles[directIdx].finalValue, target)
                }
                if !details.linkedRewardDealIDs.contains(incoming.id) {
                    details.linkedRewardDealIDs.append(incoming.id)
                }
                deals[idx].campaign = details
                deals[idx].updatedAt = now
                return deals[idx]
            }

            if (details.currentValue <= 0 || eventPeriodKey != details.periodKey),
               CampaignCalendar.isWithinFirstDaysOfPeriod(effectiveEventTime, recurrence: details.recurrence, days: 7, timeZoneID: details.timezoneID),
               let prevKey = CampaignCalendar.previousPeriodKey(for: details.recurrence, relativeTo: effectiveEventTime, timeZoneID: details.timezoneID),
               let prevIdx = details.completedCycles.firstIndex(where: {
                   $0.periodKey == prevKey && ($0.lifecycleAtClose == .inProgress || $0.lifecycleAtClose == .awaitingPayout)
               }) {
                details.completedCycles[prevIdx].lifecycleAtClose = hasImmediateVoucher ? .completed : .awaitingPayout
                if target > 0 {
                    details.completedCycles[prevIdx].finalValue = max(details.completedCycles[prevIdx].finalValue, target)
                }
                if !details.linkedRewardDealIDs.contains(incoming.id) {
                    details.linkedRewardDealIDs.append(incoming.id)
                }
                deals[idx].campaign = details
                deals[idx].updatedAt = now
                return deals[idx]
            }
        }

        let resolvedValue = target > 0 ? max(details.currentValue, target) : max(details.currentValue, 1)
        let hlc = HybridLogicalClock.tick(
            previous: deals[idx].hlcTimestamp.flatMap(HybridLogicalClock.parse),
            now: now,
            nodeID: "local"
        ).encodedString
        let checkpoint = CampaignProgressEvent.checkpoint(
            dealID: deals[idx].id,
            periodKey: details.periodKey,
            authoritativeValue: resolvedValue,
            asOf: effectiveEventTime,
            origin: .completionNoticeCheckpoint,
            note: "识别到达标消息「\(incoming.title)」，已自动标记达标",
            sourceLabel: "达标消息自动完成",
            createdAt: now,
            hlcTimestamp: hlc
        )
        details.progressEvents.insert(checkpoint, at: 0)
        details.recomputeDerivedProgress()
        if !details.linkedRewardDealIDs.contains(incoming.id) {
            details.linkedRewardDealIDs.append(incoming.id)
        }

        deals[idx].campaign = details
        deals[idx].lifecycle = .campaign(hasImmediateVoucher ? .completed : .awaitingPayout)
        deals[idx].lifecycleChangedAt = effectiveEventTime
        deals[idx].hlcTimestamp = hlc
        deals[idx].updatedAt = now
        return deals[idx]
    }
}
