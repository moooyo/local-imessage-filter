import Foundation

/// Deterministic field-level conflict resolver for Mac <-> iPhone CloudKit sync.
/// Guarantees that user redemptions (`.used`), campaign progress histories, and archived cycle ledgers
/// are never lost when both devices mutate offline.
public enum SyncMergeService {
    /// Merges a local `DealItem` with a remote `DealItem` sharing the same `id`.
    public static func merge(local: DealItem, remote: DealItem) -> DealItem {
        let remoteIsNewer = remote.updatedAt > local.updatedAt
        let latestUpdatedAt = max(local.updatedAt, remote.updatedAt)

        // 1. Tombstone vs resurrection resolution.
        if local.isDeleted || remote.isDeleted {
            let localDeleteTime = local.deletedAt ?? local.updatedAt
            let remoteDeleteTime = remote.deletedAt ?? remote.updatedAt
            if local.isDeleted && remote.isDeleted {
                var winner = remoteIsNewer ? remote : local
                winner.isDeleted = true
                winner.deletedAt = max(localDeleteTime, remoteDeleteTime)
                winner.updatedAt = latestUpdatedAt
                return winner
            }
            if remote.isDeleted && remoteDeleteTime >= local.updatedAt {
                var tomb = remote
                tomb.isDeleted = true
                tomb.deletedAt = remoteDeleteTime
                tomb.updatedAt = latestUpdatedAt
                return tomb
            }
            if local.isDeleted && localDeleteTime >= remote.updatedAt {
                var tomb = local
                tomb.isDeleted = true
                tomb.deletedAt = localDeleteTime
                tomb.updatedAt = latestUpdatedAt
                return tomb
            }
            // Non-deleted side was edited strictly after the tombstone -> resurrection wins.
        }

        // 2. Scalar fields follow Last-Write-Wins (with preference for userEdited when timestamps tie).
        let preferRemoteScalars = remote.updatedAt > local.updatedAt
            || (remote.updatedAt == local.updatedAt && remote.userEdited && !local.userEdited)
        var merged = preferRemoteScalars ? remote : local
        let other = preferRemoteScalars ? local : remote

        merged.isDeleted = false
        merged.deletedAt = nil
        merged.updatedAt = latestUpdatedAt
        merged.userEdited = local.userEdited || remote.userEdited
        merged.isRead = local.isRead || remote.isRead
        merged.discoveredAt = max(local.discoveredAt, remote.discoveredAt)

        // 3. Monotonic redemption rule: `.used` wins over `.unused` unless `.unused` was explicitly
        // restored by the user strictly later (`userEdited == true` and newer `updatedAt`).
        if local.status == .used && remote.status == .unused {
            let remoteExplicitRestore = remote.userEdited && remote.updatedAt > local.updatedAt
            if !remoteExplicitRestore {
                merged.status = .used
            }
        } else if remote.status == .used && local.status == .unused {
            let localExplicitRestore = local.userEdited && local.updatedAt > remote.updatedAt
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
                primaryIsNewer: true,
                dealStatus: merged.status
            )
        }

        return merged
    }

    private static func mergeCampaign(
        primary: CampaignDetails?,
        secondary: CampaignDetails?,
        primaryIsNewer: Bool,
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
        } else if !primaryIsNewer {
            out.periodKey = s.periodKey
            out.currentValue = s.currentValue
            out.stage = s.stage
        }

        if dealStatus == .used {
            out.stage = .completed
        }
        return out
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
            byID[item.id] = item
        }
        return byID.values.sorted { $0.timestamp > $1.timestamp }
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
        return byID.values.sorted { $0.completedAt > $1.completedAt }
    }

    private static func unionUUIDs(_ a: [UUID], _ b: [UUID]) -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        for id in a + b where seen.insert(id).inserted {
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
        return result.sorted { $0.receivedAt > $1.receivedAt }
    }

    private static func unionActionEntries(_ a: [ActionEntry], _ b: [ActionEntry]) -> [ActionEntry] {
        var result = a
        var seen = Set(a.map { "\($0.kind.rawValue)::\($0.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())" })
        for entry in b {
            let key = "\(entry.kind.rawValue)::\(entry.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
            if seen.insert(key).inserted {
                result.append(entry)
            }
        }
        return result
    }
}
