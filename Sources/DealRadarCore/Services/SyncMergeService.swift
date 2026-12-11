import Foundation

/// Deterministic HLC-aware field-level conflict resolver for Mac <-> iPhone CloudKit sync.
/// Guarantees commutativity, associativity, and idempotency across offline mutations:
/// user redemptions (`.used`), campaign progress histories, archived cycle ledgers,
/// and cross-device redirect tombstones (`mergedIntoID`) never vanish.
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
        merged.imageFilePaths = unionOrderedPaths(merged.imageFilePaths, other.imageFilePaths)

        // 3. Monotonic redemption rule: `.used` wins over `.unused` unless `.unused` was explicitly
        // restored by the user strictly later (`userEdited == true` and strictly newer version).
        if local.status == .used && remote.status == .unused {
            let remoteExplicitRestore = remote.userEdited && remoteIsNewer
            if !remoteExplicitRestore {
                merged.status = .used
            }
        } else if remote.status == .used && local.status == .unused {
            let localExplicitRestore = local.userEdited && (cmp == .orderedDescending)
            if !localExplicitRestore {
                merged.status = .used
            }
        }

        // 4. Union append-only collections so cross-device sources & action entries never vanish.
        merged.associatedSources = unionAssociatedSources(merged.associatedSources, other.associatedSources)
        merged.actionEntries = unionActionEntries(merged.actionEntries, other.actionEntries)

        // 5. Merge campaign progress history, cycle ledger, and stage.
        if merged.offerKind == .campaign {
            merged.campaign = mergeCampaign(
                primary: merged.campaign,
                secondary: other.campaign,
                dealStatus: merged.status
            )
        }

        return merged
    }

    private static func mergeCampaign(
        primary: CampaignDetails?,
        secondary: CampaignDetails?,
        dealStatus: DealStatus
    ) -> CampaignDetails? {
        guard let p = primary else { return secondary }
        guard let s = secondary else { return p }

        var out = p
        out.progressHistory = unionProgressHistory(p.progressHistory, s.progressHistory)
        out.completedCycles = unionCycles(p.completedCycles, s.completedCycles)
        out.linkedRewardDealIDs = unionUUIDs(p.linkedRewardDealIDs, s.linkedRewardDealIDs)

        if p.periodKey == s.periodKey {
            out.currentValue = max(p.currentValue, s.currentValue)
            out.stage = maxStage(p.stage, s.stage)
        } else if isPeriodKeyNewer(s.periodKey, than: p.periodKey) {
            // Structured ISO period keys ("2026-12" > "2026-11") always outrank legacy/one-time `"once"`,
            // avoiding the ASCII pitfall where `"once" > "2026-12"`.
            out.periodKey = s.periodKey
            out.currentValue = s.currentValue
            out.stage = s.stage
        }

        if dealStatus == .used {
            out.stage = .completed
        }
        return out
    }

    private static func isPeriodKeyNewer(_ candidate: String, than existing: String) -> Bool {
        let candIsISO = candidate.first?.isNumber == true
        let existIsISO = existing.first?.isNumber == true
        if candIsISO != existIsISO {
            return candIsISO
        }
        return candidate > existing
    }

    private static func unionOrderedPaths(_ a: [String], _ b: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for path in (a + b).sorted() where !path.isEmpty && seen.insert(path).inserted {
            result.append(path)
        }
        return result
    }

    private static func maxStage(_ a: CampaignStage, _ b: CampaignStage) -> CampaignStage {
        func rank(_ s: CampaignStage) -> Int {
            switch s {
            case .pendingEnrollment: 0
            case .inProgress: 1
            case .awaitingPayout: 2
            case .completed: 3
            }
        }
        return rank(a) >= rank(b) ? a : b
    }

    private static func unionProgressHistory(_ a: [ProgressEntry], _ b: [ProgressEntry]) -> [ProgressEntry] {
        var byID: [UUID: ProgressEntry] = [:]
        for item in a + b {
            if let existing = byID[item.id] {
                var combined = existing
                combined.isExcluded = existing.isExcluded || item.isExcluded
                byID[item.id] = combined
            } else {
                byID[item.id] = item
            }
        }
        return byID.values.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp > $1.timestamp }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    private static func unionCycles(_ a: [CampaignCycleRecord], _ b: [CampaignCycleRecord]) -> [CampaignCycleRecord] {
        var byID: [UUID: CampaignCycleRecord] = [:]
        for item in a + b {
            if let existing = byID[item.id] {
                if existing.earnedValueCNY == nil && item.earnedValueCNY != nil {
                    byID[item.id] = item
                }
            } else {
                byID[item.id] = item
            }
        }
        return byID.values.sorted {
            if $0.completedAt != $1.completedAt { return $0.completedAt > $1.completedAt }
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
