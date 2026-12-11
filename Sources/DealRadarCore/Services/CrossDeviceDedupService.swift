import Foundation

/// Deterministic post-sync cross-device deduplication engine.
/// Resolves the case where Mac ingests a bank SMS and iPhone shares the same offer offline with different UUIDs,
/// converging both devices onto a single canonical UUID via a redirect tombstone (`mergedIntoID`).
///
/// Convergence invariant: `canonicalWinner` depends strictly on immutable identity (`id.uuidString`),
/// forming a strict total order across all replicas so concurrent offline edits on Mac and iPhone can NEVER
/// select opposite winners or create a mutual tombstone cycle (`A -> B` and `B -> A`). All user edits,
/// redemptions, progress history, and sources from the loser are losslessly CRDT-merged into the winner.
public enum CrossDeviceDedupService {
    public struct MergeDirective: Sendable, Equatable {
        public let winner: DealItem
        public let loserTombstone: DealItem

        public init(winner: DealItem, loserTombstone: DealItem) {
            self.winner = winner
            self.loserTombstone = loserTombstone
        }
    }

    /// Strict immutable total ordering selecting the canonical surviving UUID when two distinct deals
    /// represent the same real-world offer. Independent of mutable fields (`userEdited`, `status`, `updatedAt`),
    /// guaranteeing cycle-free convergence even under simultaneous offline edits on both devices.
    public static func canonicalWinner(_ a: DealItem, _ b: DealItem) -> (winner: DealItem, loser: DealItem) {
        return a.id.uuidString <= b.id.uuidString ? (a, b) : (b, a)
    }

    /// Scans active deals in deterministic UUID order for cross-device duplicates and produces
    /// cycle-free merge directives without requiring device-to-device coordination.
    /// Multi-way duplicates (`{A, B, C}`) accumulate into the updated canonical winner in place
    /// so earlier merges are never overwritten by a stale snapshot.
    public static func findMergeDirectives(
        in deals: [DealItem],
        now: Date = Date(),
        nodeID: String = "local"
    ) -> [MergeDirective] {
        // Sort deterministically by immutable UUID so all devices inspect pairs in identical order.
        var active = deals
            .filter { !$0.isDeleted && $0.mergedIntoID == nil }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        var consumedLosers = Set<UUID>()
        var updatedWinners: [UUID: DealItem] = [:]
        var loserTombstones: [UUID: DealItem] = [:]

        for i in 0..<active.count {
            if consumedLosers.contains(active[i].id) { continue }

            var j = i + 1
            while j < active.count {
                if consumedLosers.contains(active[j].id) {
                    j += 1
                    continue
                }
                let candidate = active[i]
                let peer = active[j]
                let match = DeduplicationService.findDuplicate(for: peer, in: [candidate], now: now)
                let isDuplicate: Bool
                switch match {
                case .unique:
                    isDuplicate = false
                case .exactMessage, .similarDeal:
                    isDuplicate = true
                }
                guard isDuplicate else {
                    j += 1
                    continue
                }

                // Because `active` is sorted ascending by UUID, `canonicalWinner(candidate, peer)` always picks `candidate`.
                let (winnerBase, loserBase) = canonicalWinner(candidate, peer)
                let dedupMerged = DeduplicationService.merge(incoming: loserBase, into: winnerBase)

                // Combine lifecycle, user edits, images, and event-sourced campaign ledgers via SyncMergeService.
                // Re-parent all loser progress events onto the canonical winner's UUID before CRDT merging.
                var loserAligned = loserBase
                loserAligned.id = winnerBase.id
                if var loserCampaign = loserAligned.campaign {
                    loserCampaign.progressEvents = loserCampaign.progressEvents.map {
                        $0.reparented(to: winnerBase.id)
                    }
                    loserAligned.campaign = loserCampaign
                }
                var mergedWinner = SyncMergeService.merge(local: dedupMerged, remote: loserAligned)
                mergedWinner.isDeleted = false
                mergedWinner.deletedAt = nil
                mergedWinner.mergedIntoID = nil

                let nextHLC = HybridLogicalClock.tick(
                    previous: mergedWinner.hlcTimestamp.flatMap(HybridLogicalClock.parse),
                    now: now,
                    nodeID: nodeID
                )
                mergedWinner.hlcTimestamp = nextHLC.encodedString
                mergedWinner.updatedAt = max(mergedWinner.updatedAt, now)

                var loserTomb = loserBase
                loserTomb.isDeleted = true
                loserTomb.deletedAt = now
                loserTomb.mergedIntoID = mergedWinner.id
                loserTomb.hlcTimestamp = nextHLC.encodedString
                loserTomb.updatedAt = max(loserBase.updatedAt, now)
                // Strip child collections from the redirect tombstone so persisting or syncing it
                // never steals reparented progress events, action entries, or sources back from winner.
                loserTomb.actionEntries = []
                loserTomb.associatedSources = []
                loserTomb.imageFilePaths = []
                if var tombCampaign = loserTomb.campaign {
                    tombCampaign.progressEvents = []
                    tombCampaign.tiers = []
                    tombCampaign.linkedRewardDealIDs = []
                    tombCampaign.completedCycles = []
                    loserTomb.campaign = tombCampaign
                }

                // Update `active[i]` in place so any 3rd duplicate merges against the accumulated winner!
                active[i] = mergedWinner
                updatedWinners[mergedWinner.id] = mergedWinner
                consumedLosers.insert(loserBase.id)
                loserTombstones[loserBase.id] = loserTomb
                j += 1
            }
        }

        return loserTombstones.values
            .sorted { $0.id.uuidString < $1.id.uuidString }
            .compactMap { tomb in
                guard let targetID = tomb.mergedIntoID, let winner = updatedWinners[targetID] else { return nil }
                return MergeDirective(winner: winner, loserTombstone: tomb)
            }
    }

    /// Follows redirect tombstones (`mergedIntoID`) with cycle protection to resolve the canonical UUID.
    public static func resolveCanonicalID(
        for id: UUID,
        lookup: (UUID) -> UUID?
    ) -> UUID {
        var current = id
        var visited: Set<UUID> = [id]
        while let target = lookup(current), visited.insert(target).inserted {
            current = target
        }
        return current
    }
}
