import Foundation

/// Deterministic post-sync cross-device deduplication engine.
/// Resolves the case where Mac ingests a bank SMS and iPhone shares the same offer offline with different UUIDs,
/// converging both devices onto a single canonical UUID via a redirect tombstone (`mergedIntoID`).
public enum CrossDeviceDedupService {
    public struct MergeDirective: Sendable, Equatable {
        public let winner: DealItem
        public let loserTombstone: DealItem

        public init(winner: DealItem, loserTombstone: DealItem) {
            self.winner = winner
            self.loserTombstone = loserTombstone
        }
    }

    /// Total deterministic ordering selecting the canonical surviving deal when two distinct UUIDs
    /// represent the same real-world offer. Both devices independently pick the exact same winner.
    public static func canonicalWinner(_ a: DealItem, _ b: DealItem) -> (winner: DealItem, loser: DealItem) {
        // 1. Prefer deals with user edits or recorded campaign progress / cycle history.
        let scoreA = userInvestmentScore(a)
        let scoreB = userInvestmentScore(b)
        if scoreA != scoreB {
            return scoreA > scoreB ? (a, b) : (b, a)
        }
        // 2. Prefer the earlier discovered deal.
        if a.discoveredAt != b.discoveredAt {
            return a.discoveredAt < b.discoveredAt ? (a, b) : (b, a)
        }
        // 3. Deterministic tie-breaker: lexicographically smaller UUID string.
        return a.id.uuidString <= b.id.uuidString ? (a, b) : (b, a)
    }

    private static func userInvestmentScore(_ deal: DealItem) -> Int {
        var score = 0
        if deal.userEdited { score += 4 }
        if deal.status == .used { score += 2 }
        if let c = deal.campaign {
            if !c.completedCycles.isEmpty { score += 4 }
            if !c.progressHistory.isEmpty || c.currentValue > 0 { score += 2 }
        }
        return score
    }

    /// Scans active deals for cross-device duplicates (different UUIDs matching exact source/hash or semantic rules)
    /// and produces deterministic merge directives without requiring device-to-device coordination.
    public static func findMergeDirectives(
        in deals: [DealItem],
        now: Date = Date(),
        nodeID: String = "local"
    ) -> [MergeDirective] {
        let active = deals.filter { !$0.isDeleted && $0.mergedIntoID == nil }
        var consumedLosers = Set<UUID>()
        var directives: [MergeDirective] = []

        for i in 0..<active.count {
            let candidate = active[i]
            if consumedLosers.contains(candidate.id) { continue }

            let peers = active[(i + 1)...].filter { !consumedLosers.contains($0.id) }
            guard !peers.isEmpty else { continue }

            let match = DeduplicationService.findDuplicate(for: candidate, in: Array(peers))
            let matchedPeer: DealItem?
            switch match {
            case .unique:
                matchedPeer = nil
            case .exactMessage(let existing), .similarDeal(let existing):
                matchedPeer = existing
            }

            guard let peer = matchedPeer, peer.id != candidate.id else { continue }

            let (winnerBase, loserBase) = canonicalWinner(candidate, peer)
            var mergedWinner = DeduplicationService.merge(incoming: loserBase, into: winnerBase)
            // Combine monotonic redemption and append-only campaign histories via SyncMergeService semantics.
            var loserAligned = loserBase
            loserAligned.id = winnerBase.id
            let conflictMerged = SyncMergeService.merge(local: mergedWinner, remote: loserAligned)
            mergedWinner = conflictMerged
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

            consumedLosers.insert(loserBase.id)
            directives.append(MergeDirective(winner: mergedWinner, loserTombstone: loserTomb))
        }

        return directives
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
