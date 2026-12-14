import Foundation

/// Pure, deterministic state-folding reducer for the `deal` aggregate (zero GRDB / I/O).
///
/// Guarantees:
/// 1. **Commutativity:** Events are totally ordered by `(HLC, event_id)` regardless of arrival order.
/// 2. **Idempotency:** Duplicate `event_id`s are deduplicated before folding.
/// 3. **Authority layering:** Explicit `.userAuthoritative` field overrides lock those fields so
///    replaying historical messages with a newer AI model (`modelEpoch + 1`) upgrades unlocked
///    fields without ever clobbering user edits, redemptions, or manual progress.
/// 4. **Snapshot equivalence:** Folding `[snapshot] + tail` produces the exact same `ReducedDealState`
///    as folding the full history from genesis.
public enum DealEventReducer {
    public struct ReducedDealState: Equatable, Sendable {
        public var deal: DealItem
        public var lockedUserFields: Set<String>
        public var lastAppliedHLC: String
        public var appliedEventCount: Int

        public init(
            deal: DealItem,
            lockedUserFields: Set<String> = [],
            lastAppliedHLC: String,
            appliedEventCount: Int
        ) {
            self.deal = deal
            self.lockedUserFields = lockedUserFields
            self.lastAppliedHLC = lastAppliedHLC
            self.appliedEventCount = appliedEventCount
        }
    }

    /// Deterministically folds an arbitrary (possibly unsorted or duplicated) list of `DomainEventRecord`s
    /// for a single `DealItem` aggregate into its current materialized projection.
    public static func reduce(_ events: [DomainEventRecord]) -> ReducedDealState? {
        let dealEvents = events.filter { $0.aggregateType == .deal }
        guard !dealEvents.isEmpty else { return nil }

        // Deduplicate by event ID and establish a strict total order by (HLC, event_id).
        var uniqueByID: [UUID: DomainEventRecord] = [:]
        uniqueByID.reserveCapacity(dealEvents.count)
        for ev in dealEvents where uniqueByID[ev.id] == nil {
            uniqueByID[ev.id] = ev
        }
        let sorted = uniqueByID.values.sorted { lhs, rhs in
            let cmp = HybridLogicalClock.compare(lhs.hlc, rhs.hlc)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        }

        // If one or more compacted snapshots exist, seed from the latest snapshot and replay only
        // events strictly newer than `compactedThroughHLC`.
        var currentDeal: DealItem?
        var lockedFields = Set<String>()
        var lastHLC = ""
        var startIndex = 0
        var appliedCount = 0

        for (idx, ev) in sorted.enumerated().reversed() {
            if let payload = try? ev.decodeDealPayload(),
               case .snapshotCompacted(let snapDeal, let snapLocked, let throughHLC) = payload {
                currentDeal = snapDeal
                lockedFields = snapLocked
                lastHLC = throughHLC
                startIndex = idx + 1
                appliedCount = 1
                break
            }
        }

        for ev in sorted[startIndex...] {
            guard let payload = try? ev.decodeDealPayload() else { continue }
            if !lastHLC.isEmpty,
               case .snapshotCompacted = payload {
                continue
            }
            if !lastHLC.isEmpty && HybridLogicalClock.compare(ev.hlc, lastHLC) == .orderedAscending {
                continue
            }

            apply(
                payload: payload,
                event: ev,
                deal: &currentDeal,
                lockedFields: &lockedFields
            )
            if HybridLogicalClock.compare(ev.hlc, lastHLC) != .orderedAscending {
                lastHLC = ev.hlc
            }
            appliedCount += 1
        }

        guard var finalDeal = currentDeal else { return nil }
        finalDeal.hlcTimestamp = lastHLC
        if var camp = finalDeal.campaign, !camp.progressEvents.isEmpty {
            camp.recomputeDerivedProgress()
            finalDeal.campaign = camp
        }
        return ReducedDealState(
            deal: finalDeal,
            lockedUserFields: lockedFields,
            lastAppliedHLC: lastHLC,
            appliedEventCount: appliedCount
        )
    }

    /// Computes the minimal sparse `DealFieldPatch` capturing fields that changed from `before` to `after`.
    public static func diffFieldPatch(before: DealItem, after: DealItem) -> DealFieldPatch? {
        var patch = DealFieldPatch()
        if before.offerKind != after.offerKind { patch.offerKind = after.offerKind }
        if before.issuerName != after.issuerName { patch.issuerName = after.issuerName }
        if before.domain != after.domain { patch.domain = after.domain }
        if before.title != after.title { patch.title = after.title }
        if before.benefitSummary != after.benefitSummary { patch.benefitSummary = after.benefitSummary }
        if before.regionScope != after.regionScope { patch.regionScope = after.regionScope }
        if before.conditions != after.conditions { patch.conditions = after.conditions }
        if before.startTime != after.startTime {
            if let st = after.startTime {
                patch.startTime = st
            } else {
                patch.clearStartTime = true
            }
        }
        if before.expireTime != after.expireTime {
            if let exp = after.expireTime {
                patch.expireTime = exp
            } else {
                patch.clearExpireTime = true
            }
        }
        if before.rawTimeText != after.rawTimeText { patch.rawTimeText = after.rawTimeText }
        if before.actionEntries != after.actionEntries { patch.actionEntries = after.actionEntries }
        if before.associatedSources != after.associatedSources { patch.associatedSources = after.associatedSources }
        if before.ruleSpec != after.ruleSpec { patch.ruleSpec = after.ruleSpec }
        if before.enrollmentCompleted != after.enrollmentCompleted { patch.enrollmentCompleted = after.enrollmentCompleted }

        if let afterCamp = after.campaign {
            let beforeCamp = before.campaign
            if beforeCamp?.targetValue != afterCamp.targetValue {
                patch.campaignTargetValue = afterCamp.targetValue
            }
            if beforeCamp?.progressUnit != afterCamp.progressUnit {
                patch.campaignProgressUnit = afterCamp.progressUnit
            }
            if beforeCamp?.recurrence != afterCamp.recurrence {
                patch.campaignRecurrence = afterCamp.recurrence
            }
            if beforeCamp?.rewardDescription != afterCamp.rewardDescription {
                patch.campaignRewardDescription = afterCamp.rewardDescription
            }
            if beforeCamp?.payoutTiming != afterCamp.payoutTiming {
                patch.campaignPayoutTiming = afterCamp.payoutTiming
            }
            if beforeCamp?.tiers != afterCamp.tiers {
                patch.campaignTiers = afterCamp.tiers
            }
            if beforeCamp?.linkedRewardDealIDs != afterCamp.linkedRewardDealIDs {
                patch.campaignLinkedRewardIDs = afterCamp.linkedRewardDealIDs
            }
        }

        return patch.isEmpty ? nil : patch
    }

    /// Produces a compacted snapshot event folding the prefix of `events`, retaining the latest
    /// `retainTailCount` events untouched for recent auditability and undo.
    public static func compact(
        events: [DomainEventRecord],
        retainTailCount: Int = 20
    ) throws -> (snapshot: DomainEventRecord, retainedTail: [DomainEventRecord])? {
        let sorted = events
            .filter { $0.aggregateType == .deal }
            .sorted { lhs, rhs in
                let cmp = HybridLogicalClock.compare(lhs.hlc, rhs.hlc)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        let safeTail = max(0, retainTailCount)
        guard sorted.count > safeTail + 1 else { return nil }

        let splitIndex = sorted.count - safeTail
        let prefix = Array(sorted[..<splitIndex])
        let tail = Array(sorted[splitIndex...])
        guard let reducedPrefix = reduce(prefix), let lastPrefix = prefix.last else { return nil }

        let snapshotRecord = try DomainEventRecord.makeDealEvent(
            dealID: reducedPrefix.deal.id,
            hlc: reducedPrefix.lastAppliedHLC,
            authority: .systemMaintenance,
            payload: .snapshotCompacted(
                deal: reducedPrefix.deal,
                lockedUserFields: reducedPrefix.lockedUserFields,
                compactedThroughHLC: reducedPrefix.lastAppliedHLC
            ),
            attachmentSHAs: lastPrefix.attachmentSHAs,
            createdAt: lastPrefix.createdAt
        )
        return (snapshotRecord, tail)
    }

    // MARK: - Private Event Application

    private static func apply(
        payload: DealEventPayload,
        event: DomainEventRecord,
        deal: inout DealItem?,
        lockedFields: inout Set<String>
    ) {
        switch payload {
        case .ingested(let incoming, _):
            if var existing = deal {
                // Model replay / re-ingestion: upgrade ONLY fields that the user has NOT locked.
                if !lockedFields.contains("offerKind") {
                    existing.offerKind = incoming.offerKind
                    if incoming.offerKind == .campaign && existing.campaign == nil {
                        existing.campaign = incoming.campaign
                    } else if incoming.offerKind == .reward {
                        existing.campaign = nil
                    }
                }
                if !lockedFields.contains("issuerName") && !incoming.issuerName.isEmpty {
                    existing.issuerName = incoming.issuerName
                }
                if !lockedFields.contains("domain") {
                    existing.domain = incoming.domain
                }
                if !lockedFields.contains("title") && !incoming.title.isEmpty {
                    existing.title = incoming.title
                }
                if !lockedFields.contains("benefitSummary") && !incoming.benefitSummary.isEmpty {
                    existing.benefitSummary = incoming.benefitSummary
                }
                if !lockedFields.contains("regionScope") {
                    existing.regionScope = incoming.regionScope
                }
                if !lockedFields.contains("conditions") {
                    existing.conditions = incoming.conditions
                }
                if !lockedFields.contains("startTime") {
                    existing.startTime = incoming.startTime
                }
                if !lockedFields.contains("expireTime") {
                    existing.expireTime = incoming.expireTime
                }
                if !lockedFields.contains("rawTimeText") {
                    existing.rawTimeText = incoming.rawTimeText
                }
                if !lockedFields.contains("actionEntries") {
                    existing.actionEntries = incoming.actionEntries
                }
                if !lockedFields.contains("associatedSources") && !incoming.associatedSources.isEmpty {
                    existing.associatedSources = incoming.associatedSources
                }
                if !lockedFields.contains("ruleSpec"), let incomingRuleSpec = incoming.ruleSpec {
                    existing.ruleSpec = incomingRuleSpec
                }
                if !lockedFields.contains("enrollmentCompleted") && incoming.enrollmentCompleted {
                    existing.enrollmentCompleted = true
                }
                if let incomingCamp = incoming.campaign, var existingCamp = existing.campaign {
                    if !lockedFields.contains("campaign.targetValue") { existingCamp.targetValue = incomingCamp.targetValue }
                    if !lockedFields.contains("campaign.progressUnit") { existingCamp.progressUnit = incomingCamp.progressUnit }
                    if !lockedFields.contains("campaign.recurrence") { existingCamp.recurrence = incomingCamp.recurrence }
                    if !lockedFields.contains("campaign.rewardDescription") { existingCamp.rewardDescription = incomingCamp.rewardDescription }
                    if !lockedFields.contains("campaign.payoutTiming") { existingCamp.payoutTiming = incomingCamp.payoutTiming }
                    if !lockedFields.contains("campaign.tiers") { existingCamp.tiers = incomingCamp.tiers }
                    if !lockedFields.contains("campaign.linkedRewardDealIDs") {
                        for id in incomingCamp.linkedRewardDealIDs where !existingCamp.linkedRewardDealIDs.contains(id) {
                            existingCamp.linkedRewardDealIDs.append(id)
                        }
                    }
                    existing.campaign = existingCamp
                }
                existing.confidence = incoming.confidence
                existing.needsReview = incoming.needsReview
                existing.aiReason = incoming.aiReason
                if !incoming.ocrText.isEmpty { existing.ocrText = incoming.ocrText }
                existing.updatedAt = max(existing.updatedAt, event.createdAt)
                deal = existing
            } else {
                var seeded = incoming
                seeded.hlcTimestamp = event.hlc
                deal = seeded
            }

        case .fieldOverridden(let patch):
            guard var existing = deal else { return }
            if let offerKind = patch.offerKind { existing.offerKind = offerKind }
            if let issuerName = patch.issuerName { existing.issuerName = issuerName }
            if let domain = patch.domain { existing.domain = domain }
            if let title = patch.title { existing.title = title }
            if let benefitSummary = patch.benefitSummary { existing.benefitSummary = benefitSummary }
            if let regionScope = patch.regionScope { existing.regionScope = regionScope }
            if let conditions = patch.conditions { existing.conditions = conditions }
            if patch.clearStartTime {
                existing.startTime = nil
            } else if let st = patch.startTime {
                existing.startTime = st
            }
            if patch.clearExpireTime {
                existing.expireTime = nil
            } else if let exp = patch.expireTime {
                existing.expireTime = exp
            }
            if let rawTime = patch.rawTimeText { existing.rawTimeText = rawTime }
            if let actions = patch.actionEntries { existing.actionEntries = actions }
            if let sources = patch.associatedSources { existing.associatedSources = sources }
            if let ruleSpec = patch.ruleSpec { existing.ruleSpec = ruleSpec }
            if let enrollmentCompleted = patch.enrollmentCompleted { existing.enrollmentCompleted = enrollmentCompleted }

            let hasCampaignPatch = patch.campaignTargetValue != nil
                || patch.campaignProgressUnit != nil
                || patch.campaignRecurrence != nil
                || patch.campaignRewardDescription != nil
                || patch.campaignPayoutTiming != nil
                || patch.campaignTiers != nil
                || patch.campaignLinkedRewardIDs != nil
            if hasCampaignPatch {
                var camp = existing.campaign ?? CampaignDetails(rewardDescription: existing.benefitSummary)
                if let v = patch.campaignTargetValue { camp.targetValue = v }
                if let u = patch.campaignProgressUnit { camp.progressUnit = u }
                if let r = patch.campaignRecurrence { camp.recurrence = r }
                if let d = patch.campaignRewardDescription { camp.rewardDescription = d }
                if let p = patch.campaignPayoutTiming { camp.payoutTiming = p }
                if let t = patch.campaignTiers { camp.tiers = t }
                if let l = patch.campaignLinkedRewardIDs { camp.linkedRewardDealIDs = l }
                existing.campaign = camp
            }
            if event.authority == .userAuthoritative {
                existing.userEdited = true
                lockedFields.formUnion(patch.lockedFieldNames)
            }
            existing.updatedAt = max(existing.updatedAt, event.createdAt)
            deal = existing

        case .offerKindConverted(let kind, let lifecycle, let changedAt):
            guard var existing = deal else { return }
            existing.offerKind = kind
            existing.lifecycle = lifecycle
            existing.lifecycleChangedAt = changedAt
            if kind == .campaign {
                if existing.campaign == nil {
                    existing.campaign = CampaignDetails(rewardDescription: existing.benefitSummary)
                }
            } else {
                existing.campaign = nil
            }
            if event.authority == .userAuthoritative {
                existing.userEdited = true
                lockedFields.insert("offerKind")
            }
            existing.updatedAt = max(existing.updatedAt, changedAt)
            deal = existing

        case .lifecycleTransitioned(let lifecycle, let explicitRestore, let changedAt, let clearedExpiredDate, let autoCheckpoint):
            guard var existing = deal else { return }
            let wasDone = existing.isDone
            existing.lifecycle = lifecycle
            existing.lifecycleChangedAt = changedAt
            if explicitRestore || (wasDone && !lifecycle.isTerminalDone) {
                existing.restoreEpoch += 1
            }
            if clearedExpiredDate {
                existing.expireTime = nil
                lockedFields.insert("expireTime")
            }
            if let cp = autoCheckpoint, var camp = existing.campaign {
                if !camp.progressEvents.contains(where: { $0.id == cp.id }) {
                    camp.progressEvents.insert(cp, at: 0)
                    camp.recomputeDerivedProgress()
                    existing.campaign = camp
                }
            }
            existing.isRead = true
            if event.authority == .userAuthoritative {
                existing.userEdited = true
                lockedFields.insert("lifecycle")
            }
            existing.updatedAt = max(existing.updatedAt, changedAt)
            deal = existing

        case .progressEventAppended(let progressEvent, let targetOverride, let resultingLifecycle):
            guard var existing = deal else { return }
            var camp = existing.campaign ?? CampaignDetails(rewardDescription: existing.benefitSummary)
            if let targetOverride, targetOverride > 0 {
                camp.targetValue = targetOverride
                if camp.progressUnit == .checklist {
                    camp.progressUnit = .cny
                }
                if event.authority == .userAuthoritative {
                    lockedFields.insert("campaign.targetValue")
                }
            }
            if !camp.progressEvents.contains(where: { $0.id == progressEvent.id }) {
                camp.progressEvents.insert(progressEvent, at: 0)
            }
            camp.recomputeDerivedProgress()
            existing.campaign = camp
            existing.lifecycle = resultingLifecycle
            if event.authority == .userAuthoritative {
                existing.userEdited = true
            }
            existing.updatedAt = max(existing.updatedAt, event.createdAt)
            deal = existing

        case .progressEventExclusionSet(let eventID, let isExcluded, let resultingLifecycle):
            guard var existing = deal, var camp = existing.campaign else { return }
            if let idx = camp.progressEvents.firstIndex(where: { $0.id == eventID }) {
                camp.progressEvents[idx].isExcluded = isExcluded
                camp.progressEvents[idx].hlcTimestamp = event.hlc
                camp.recomputeDerivedProgress()
                existing.campaign = camp
            }
            existing.lifecycle = resultingLifecycle
            existing.updatedAt = max(existing.updatedAt, event.createdAt)
            deal = existing

        case .markedRead(let isRead):
            guard var existing = deal else { return }
            existing.isRead = isRead
            deal = existing

        case .softDeleted(let deletedAt, let mergedIntoID):
            guard var existing = deal else { return }
            existing.isDeleted = true
            existing.deletedAt = deletedAt
            if let mergedIntoID {
                existing.mergedIntoID = mergedIntoID
            }
            existing.updatedAt = max(existing.updatedAt, deletedAt)
            deal = existing

        case .snapshotCompacted(let snapDeal, let snapLocked, _):
            deal = snapDeal
            lockedFields = snapLocked
        }
    }
}
