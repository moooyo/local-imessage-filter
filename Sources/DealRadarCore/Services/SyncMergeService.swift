import Foundation

/// Deterministic HLC-aware field-level conflict resolver for Mac <-> iPhone CloudKit sync.
/// Guarantees commutativity, associativity, and idempotency across offline mutations:
/// unified `DealLifecycle` (with `restoreEpoch` + period-scoped campaign rank),
/// event-sourced `CampaignProgressEvent` CRDT ledger (never clobbering refunds/downward corrections),
/// archived cycle ledgers, and cross-device redirect tombstones (`mergedIntoID`).
public enum SyncMergeService {
    /// Compares causal ordering between `local` and `remote`:
    /// uses parsed `HybridLogicalClock` when both carry HLCs, falling back to `updatedAt`.
    private static func compareVersion(local: DealItem, remote: DealItem) -> ComparisonResult {
        if let lHLC = local.hlcTimestamp.flatMap(HybridLogicalClock.parse),
           let rHLC = remote.hlcTimestamp.flatMap(HybridLogicalClock.parse) {
            if rHLC > lHLC { return .orderedAscending }
            if lHLC > rHLC { return .orderedDescending }
            return .orderedSame
        }
        if remote.updatedAt > local.updatedAt { return .orderedAscending }
        if local.updatedAt > remote.updatedAt { return .orderedDescending }
        return .orderedSame
    }

    private static func maxHLC(_ a: String?, _ b: String?) -> String? {
        switch (a.flatMap(HybridLogicalClock.parse), b.flatMap(HybridLogicalClock.parse)) {
        case let (ha?, hb?):
            return ha >= hb ? ha.encodedString : hb.encodedString
        case let (ha?, nil):
            return ha.encodedString
        case let (nil, hb?):
            return hb.encodedString
        case (nil, nil):
            return a ?? b
        }
    }

    private static func maxOptionalDate(_ a: Date?, _ b: Date?) -> Date? {
        switch (a, b) {
        case let (da?, db?): max(da, db)
        case let (da?, nil): da
        case let (nil, db?): db
        case (nil, nil): nil
        }
    }

    /// Merges a local `DealItem` with a remote `DealItem` sharing the same `id`.
    public static func merge(local: DealItem, remote: DealItem) -> DealItem {
        let cmp = compareVersion(local: local, remote: remote)
        let remoteIsNewer = (cmp == .orderedAscending)
        let latestUpdatedAt = max(local.updatedAt, remote.updatedAt)
        let latestHLC = maxHLC(local.hlcTimestamp, remote.hlcTimestamp)

        // 0. Redirect tombstones (cross-device dedup) are terminal and always win over live edits
        // so both devices converge to the canonical winner UUID.
        if local.mergedIntoID != nil || remote.mergedIntoID != nil {
            let winnerTarget: UUID?
            if let lTarget = local.mergedIntoID, let rTarget = remote.mergedIntoID {
                winnerTarget = lTarget.uuidString <= rTarget.uuidString ? lTarget : rTarget
            } else {
                winnerTarget = local.mergedIntoID ?? remote.mergedIntoID
            }
            var redirect = remoteIsNewer ? remote : local
            redirect.isDeleted = true
            redirect.deletedAt = max(local.deletedAt ?? local.updatedAt, remote.deletedAt ?? remote.updatedAt)
            redirect.mergedIntoID = winnerTarget
            redirect.updatedAt = latestUpdatedAt
            redirect.hlcTimestamp = latestHLC
            // Strip child collections so merged redirect tombstones never re-introduce duplicate child PKs or pin attachments.
            redirect.actionEntries = []
            redirect.associatedSources = []
            redirect.imageFilePaths = []
            if var redirectCampaign = redirect.campaign {
                redirectCampaign.progressEvents = []
                redirectCampaign.tiers = []
                redirectCampaign.linkedRewardDealIDs = []
                redirectCampaign.completedCycles = []
                redirect.campaign = redirectCampaign
            }
            return redirect
        }

        // 1. Tombstone vs resurrection resolution.
        if local.isDeleted || remote.isDeleted {
            let localDeleteTime = local.deletedAt ?? local.updatedAt
            let remoteDeleteTime = remote.deletedAt ?? remote.updatedAt
            if local.isDeleted && remote.isDeleted {
                var winner = remoteIsNewer ? remote : local
                winner.isDeleted = true
                winner.deletedAt = max(localDeleteTime, remoteDeleteTime)
                winner.updatedAt = latestUpdatedAt
                winner.hlcTimestamp = latestHLC
                return winner
            }
            if remote.isDeleted {
                let remoteDeletesLocal = (cmp == .orderedAscending || cmp == .orderedSame) || remoteDeleteTime >= local.updatedAt
                if remoteDeletesLocal && !(cmp == .orderedDescending) {
                    var tomb = remote
                    tomb.isDeleted = true
                    tomb.deletedAt = remoteDeleteTime
                    tomb.updatedAt = latestUpdatedAt
                    tomb.hlcTimestamp = latestHLC
                    return tomb
                }
            }
            if local.isDeleted {
                let localDeletesRemote = (cmp == .orderedDescending || cmp == .orderedSame) || localDeleteTime >= remote.updatedAt
                if localDeletesRemote && !(cmp == .orderedAscending) {
                    var tomb = local
                    tomb.isDeleted = true
                    tomb.deletedAt = localDeleteTime
                    tomb.updatedAt = latestUpdatedAt
                    tomb.hlcTimestamp = latestHLC
                    return tomb
                }
            }
            // Non-deleted side was edited strictly after the tombstone -> resurrection wins.
        }

        // 2. Scalar fields follow HLC / LWW with a symmetric deterministic tie-breaker so
        // `merge(a, b) == merge(b, a)` holds even when versions and `userEdited` flags tie.
        let preferRemoteScalars: Bool
        if remoteIsNewer {
            preferRemoteScalars = true
        } else if cmp == .orderedDescending {
            preferRemoteScalars = false
        } else if remote.userEdited != local.userEdited {
            preferRemoteScalars = remote.userEdited
        } else {
            let localTieKey = "\(local.title)|\(local.benefitSummary)|\(local.contentHash)"
            let remoteTieKey = "\(remote.title)|\(remote.benefitSummary)|\(remote.contentHash)"
            preferRemoteScalars = remoteTieKey > localTieKey
        }
        var merged = preferRemoteScalars ? remote : local
        let other = preferRemoteScalars ? local : remote

        merged.isDeleted = false
        merged.deletedAt = nil
        merged.mergedIntoID = nil
        merged.updatedAt = latestUpdatedAt
        merged.hlcTimestamp = latestHLC
        merged.userEdited = local.userEdited || remote.userEdited
        merged.isRead = local.isRead || remote.isRead
        merged.discoveredAt = min(local.discoveredAt, remote.discoveredAt)
        merged.lifecycleChangedAt = maxOptionalDate(local.lifecycleChangedAt, remote.lifecycleChangedAt)
        merged.imageFilePaths = unionOrderedPaths(merged.imageFilePaths, other.imageFilePaths)

        // 3. Union append-only collections so cross-device sources & action entries never vanish.
        merged.associatedSources = unionAssociatedSources(merged.associatedSources, other.associatedSources)
        merged.actionEntries = unionActionEntries(merged.actionEntries, other.actionEntries)

        // 4. Unified DealLifecycle + Event-Sourced Campaign Ledger CRDT merge.
        // IMPORTANT: Evaluate restoreEpoch comparison BEFORE overwriting `merged.restoreEpoch`.
        let winningRestoreEpoch = max(local.restoreEpoch, remote.restoreEpoch)

        switch merged.offerKind {
        case .reward:
            merged.lifecycle = mergeRewardLifecycle(
                primary: merged,
                secondary: other
            )
            merged.campaign = nil

        case .campaign:
            let (mergedCampaign, mergedCampaignLifecycle) = mergeCampaignAndLifecycle(
                primary: merged,
                secondary: other
            )
            merged.campaign = mergedCampaign
            merged.lifecycle = .campaign(mergedCampaignLifecycle)
        }

        // Preserve an explicit restore's cleared `expireTime = nil` over a lower-restoreEpoch peer's
        // stale past `expireTime` so restored expired deals never snap back to Expired after sync.
        if local.restoreEpoch != remote.restoreEpoch, merged.lifecycle.isActionable {
            let higherRestoreSide = local.restoreEpoch > remote.restoreEpoch ? local : remote
            if higherRestoreSide.expireTime == nil {
                merged.expireTime = nil
            }
        }

        merged.restoreEpoch = winningRestoreEpoch
        return merged
    }

    private static func mergeRewardLifecycle(
        primary: DealItem,
        secondary: DealItem
    ) -> DealLifecycle {
        let pState = primary.rewardLifecycle ?? .available
        let sState = secondary.rewardLifecycle ?? .available

        if primary.restoreEpoch != secondary.restoreEpoch {
            return .reward(primary.restoreEpoch > secondary.restoreEpoch ? pState : sState)
        }
        if pState == sState {
            return .reward(pState)
        }
        // Within the same restoreEpoch, monotonic redemption wins over available.
        if (pState == .redeemed && sState == .available) || (sState == .redeemed && pState == .available) {
            return .reward(.redeemed)
        }
        return .reward(pState)
    }

    private static func mergeCampaignAndLifecycle(
        primary: DealItem,
        secondary: DealItem
    ) -> (CampaignDetails?, CampaignLifecycle) {
        let pLifecycle = primary.campaignLifecycle ?? .inProgress
        let sLifecycle = secondary.campaignLifecycle ?? .inProgress

        guard let p = primary.campaign else {
            return (secondary.campaign, sLifecycle)
        }
        guard let s = secondary.campaign else {
            return (p, pLifecycle)
        }

        var out = p
        out.progressEvents = CampaignProgressLedger.mergeEventSets(p.progressEvents, s.progressEvents)
        out.completedCycles = unionCycles(p.completedCycles, s.completedCycles)
        out.linkedRewardDealIDs = unionUUIDs(p.linkedRewardDealIDs, s.linkedRewardDealIDs)

        let chosenLifecycle: CampaignLifecycle
        if primary.restoreEpoch != secondary.restoreEpoch {
            // Explicit restore epoch always takes precedence.
            if secondary.restoreEpoch > primary.restoreEpoch {
                if CampaignCalendar.isPeriodKeyNewer(s.periodKey, than: p.periodKey) {
                    out.periodKey = s.periodKey
                }
                chosenLifecycle = sLifecycle
            } else {
                if CampaignCalendar.isPeriodKeyNewer(s.periodKey, than: p.periodKey) {
                    out.periodKey = s.periodKey
                }
                chosenLifecycle = pLifecycle
            }
        } else if p.periodKey == s.periodKey {
            if pLifecycle == .ignored || sLifecycle == .ignored {
                chosenLifecycle = pLifecycle
            } else {
                chosenLifecycle = pLifecycle.progressRank >= sLifecycle.progressRank ? pLifecycle : sLifecycle
            }
        } else if CampaignCalendar.isPeriodKeyNewer(s.periodKey, than: p.periodKey) {
            // Newer recurring ISO period wins without needing to bump restoreEpoch.
            out.periodKey = s.periodKey
            chosenLifecycle = sLifecycle
        } else {
            chosenLifecycle = pLifecycle
        }

        // Pure CRDT derivation over the merged event set for `out.periodKey`.
        // Refunds, exclusions, and downward checkpoints naturally reduce `currentValue` (never clobbered by `max()`).
        if !out.progressEvents.isEmpty {
            let derived = CampaignProgressLedger.derive(
                events: out.progressEvents,
                periodKey: out.periodKey,
                targetValue: out.targetValue,
                tiers: out.tiers,
                unit: out.progressUnit
            )
            out.applyDerived(derived)
            let reconciled = CampaignProgressLedger.reconcileCampaignLifecycle(
                current: chosenLifecycle,
                derived: derived
            )
            return (out, reconciled)
        } else {
            // When no progressEvents exist (e.g. checklist campaign or freshly constructed item without ledger rows),
            // align with the winning period's scalar value deterministically.
            if p.periodKey == s.periodKey {
                out.currentValue = max(p.currentValue, s.currentValue)
            } else if out.periodKey == s.periodKey {
                out.currentValue = s.currentValue
                out.verifiedValue = s.verifiedValue
                out.verifiedAsOf = s.verifiedAsOf
                out.estimatedDelta = s.estimatedDelta
            }
            return (out, chosenLifecycle)
        }
    }

    private static func unionOrderedPaths(_ a: [String], _ b: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for path in (a + b).sorted() where !path.isEmpty && seen.insert(path).inserted {
            result.append(path)
        }
        return result
    }

    private static func unionCycles(_ a: [CampaignCycleRecord], _ b: [CampaignCycleRecord]) -> [CampaignCycleRecord] {
        var byPeriod: [String: CampaignCycleRecord] = [:]
        for item in a + b {
            if let existing = byPeriod[item.periodKey] {
                var merged = existing
                merged.finalValue = max(existing.finalValue, item.finalValue)
                if item.lifecycleAtClose.progressRank > existing.lifecycleAtClose.progressRank {
                    merged.lifecycleAtClose = item.lifecycleAtClose
                }
                if existing.earnedValueCNY == nil, let earned = item.earnedValueCNY {
                    merged.earnedValueCNY = earned
                }
                if existing.earnedSummary.isEmpty && !item.earnedSummary.isEmpty {
                    merged.earnedSummary = item.earnedSummary
                }
                if item.id.uuidString < existing.id.uuidString {
                    merged.id = item.id
                }
                merged.completedAt = max(existing.completedAt, item.completedAt)
                byPeriod[item.periodKey] = merged
            } else {
                byPeriod[item.periodKey] = item
            }
        }
        return byPeriod.values.sorted {
            if $0.periodKey != $1.periodKey { return $0.periodKey > $1.periodKey }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private static func unionUUIDs(_ a: [UUID], _ b: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        for id in (a + b).sorted(by: { $0.uuidString < $1.uuidString }) where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }

    private static func unionAssociatedSources(_ a: [AssociatedSource], _ b: [AssociatedSource]) -> [AssociatedSource] {
        var result = a
        for src in b {
            let exists = result.contains {
                $0.id == src.id
                || ($0.sourceMessageID != nil && $0.sourceMessageID == src.sourceMessageID)
                || (!src.rawText.isEmpty && $0.rawText == src.rawText)
            }
            if !exists {
                result.append(src)
            }
        }
        return result.sorted {
            if $0.receivedAt != $1.receivedAt { return $0.receivedAt > $1.receivedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private static func unionActionEntries(_ a: [ActionEntry], _ b: [ActionEntry]) -> [ActionEntry] {
        var result: [ActionEntry] = []
        var seen = Set<String>()
        for entry in a + b {
            let key = "\(entry.kind.rawValue)::\(entry.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
            if seen.insert(key).inserted {
                result.append(entry)
            }
        }
        return result.sorted {
            let k0 = "\($0.kind.rawValue)::\($0.value.lowercased())"
            let k1 = "\($1.kind.rawValue)::\($1.value.lowercased())"
            return k0 < k1
        }
    }
}
