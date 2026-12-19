import DealRadarAI
import DealRadarCore
import Foundation
import GRDB

public struct LibraryCleanupReport: Equatable, Sendable {
    public let initialActiveOffers: Int
    public let softDeletedNoiseOffers: Int
    public let normalizedCategories: Int
    public let normalizedDeadlines: Int
    public let normalizedIssuers: Int
    public let mergedDuplicateOffers: Int
    public let softDeletedFalseClaimEntitlements: Int
    public let finalActiveOffers: Int

    public init(
        initialActiveOffers: Int,
        softDeletedNoiseOffers: Int,
        normalizedCategories: Int,
        normalizedDeadlines: Int,
        normalizedIssuers: Int,
        mergedDuplicateOffers: Int,
        softDeletedFalseClaimEntitlements: Int,
        finalActiveOffers: Int
    ) {
        self.initialActiveOffers = initialActiveOffers
        self.softDeletedNoiseOffers = softDeletedNoiseOffers
        self.normalizedCategories = normalizedCategories
        self.normalizedDeadlines = normalizedDeadlines
        self.normalizedIssuers = normalizedIssuers
        self.mergedDuplicateOffers = mergedDuplicateOffers
        self.softDeletedFalseClaimEntitlements = softDeletedFalseClaimEntitlements
        self.finalActiveOffers = finalActiveOffers
    }
}

/// Lossless offline maintenance pass over an existing local library:
/// 1. Re-applies `DiscoverCodec.normalizeAndFilterCard` to non-manual, untouched offers:
///    - Soft-deletes noise offers into the 30-day trash (reversible).
///    - Normalizes unlocked `category`, `deadline`, `canonicalIssuer`, `entityKeys`, and `providerKeys`
///      without recording artificial user-edit locks.
/// 2. Deterministically merges duplicate active offers using `HardCandidateFilter.selectCandidates`
///    + `HardCandidateFilter.deterministicOfferMatch` via `OfferRepository.mergeOffers`.
/// 3. Soft-deletes obvious non-reward `claimable` entitlements (card upgrade marketing / e-commerce gift card binds).
public enum LibraryMaintenanceService {
    @discardableResult
    public static func cleanupExistingLibrary(
        container: DatabaseContainer,
        now: String = ISO8601Timestamp.string()
    ) throws -> LibraryCleanupReport {
        let offerRepo = OfferRepository(container: container)
        let initialOffers = try offerRepo.fetchActiveOffers()
        let initialCount = initialOffers.count

        var softDeletedNoise = 0
        var normalizedCategories = 0
        var normalizedDeadlines = 0
        var normalizedIssuers = 0

        // Phase 1: Post-filter noise and normalize unlocked category / deadline / issuer keys in one write transaction.
        var toSoftDelete: [String] = []
        var toUpdate: [OfferRecord] = []
        for offer in initialOffers {
            guard !offer.isManual else { continue }
            let draft = DiscoverCard(
                issuer: offer.issuer,
                title: offer.title,
                benefit: offer.benefit,
                category: offer.category,
                audience: offer.audience,
                cadence: offer.cadence,
                deadline: offer.deadline,
                path: offer.path
            )
            let isUserTouched = offer.isFavorite
                || offer.trackingState.isTracked
                || !offer.userFieldTimestamps.isEmpty

            guard let normalized = DiscoverCodec.normalizeAndFilterCard(draft, receivedAt: offer.publishedAt) else {
                if !isUserTouched {
                    toSoftDelete.append(offer.id)
                    softDeletedNoise += 1
                }
                continue
            }

            var updated = offer
            var changed = false

            if !offer.isFieldProtected("issuer"), updated.issuer != normalized.issuer {
                updated.issuer = normalized.issuer
                changed = true
            }
            if !offer.isFieldProtected("category"), updated.category != normalized.category {
                updated.category = normalized.category
                normalizedCategories += 1
                changed = true
            }
            if !offer.isFieldProtected("deadline"), updated.deadline != normalized.deadline {
                updated.deadline = normalized.deadline
                normalizedDeadlines += 1
                changed = true
            }

            let newCanonical = IssuerRegistry.canonicalName(for: updated.issuer)
            let newEntityKeys = Array(Set(
                updated.entityKeys + IssuerRegistry.extractEntityKeys(
                    issuer: updated.issuer,
                    title: updated.title,
                    text: "\(updated.benefit) \(updated.path ?? "")"
                )
            )).sorted()
            let newProviderKeys = Array(OfferVisibility.providerKeys(for: updated)).sorted()

            if updated.canonicalIssuer != newCanonical {
                updated.canonicalIssuer = newCanonical
                normalizedIssuers += 1
                changed = true
            }
            if updated.entityKeys != newEntityKeys {
                updated.entityKeys = newEntityKeys
                changed = true
            }
            if updated.providerKeys != newProviderKeys {
                updated.providerKeys = newProviderKeys
                changed = true
            }

            if changed {
                toUpdate.append(updated)
            }
        }

        if !toSoftDelete.isEmpty || !toUpdate.isEmpty {
            let deleteIDs = toSoftDelete
            let updates = toUpdate
            try container.writer.write { db in
                if !deleteIDs.isEmpty {
                    let placeholders = Array(repeating: "?", count: deleteIDs.count).joined(separator: ",")
                    var args: [any DatabaseValueConvertible] = [now]
                    args.append(contentsOf: deleteIDs)
                    try db.execute(
                        sql: "UPDATE offers SET deleted_at = ? WHERE id IN (\(placeholders)) AND deleted_at IS NULL",
                        arguments: StatementArguments(args)
                    )
                }
                for rec in updates {
                    try rec.update(db)
                }
            }
        }

        // Phase 2: Deterministic duplicate consolidation reusing Phase 1 survivors + PreparedCandidate buckets
        // (avoids second full-table SQLite reload and O(B^2) repeated JSONDecoder/extractEntityKeys per bucket).
        let deletedIDSet = Set(toSoftDelete)
        let updatedByID = Dictionary(uniqueKeysWithValues: toUpdate.map { ($0.id, $0) })
        let remainingOffers = initialOffers
            .compactMap { offer -> OfferRecord? in
                guard !deletedIDSet.contains(offer.id) else { return nil }
                return updatedByID[offer.id] ?? offer
            }
            .sorted { lhs, rhs in
                if lhs.publishedAt != rhs.publishedAt { return lhs.publishedAt > rhs.publishedAt }
                if lhs.benefit.count != rhs.benefit.count { return lhs.benefit.count > rhs.benefit.count }
                return lhs.id < rhs.id
            }

        var survivorsByIssuerKey: [String: [HardCandidateFilter.PreparedCandidate]] = [:]
        var survivorIndexByID: [String: (issuerKey: String, idx: Int)] = [:]
        var survivorCount = 0
        var mergedCount = 0

        for candidate in remainingOffers {
            let preparedCandidate = HardCandidateFilter.PreparedCandidate(candidate)
            let issuerKey = preparedCandidate.canonicalIssuerKey
            let bucket = survivorsByIssuerKey[issuerKey] ?? []
            if !bucket.isEmpty {
                let target = CandidateTarget(
                    issuer: candidate.issuer,
                    title: candidate.title,
                    text: "\(candidate.benefit) \(candidate.path ?? "")",
                    category: candidate.category,
                    deadline: candidate.deadline,
                    urls: candidate.entries.filter { $0.kind == .url }.map(\.value),
                    receivedAt: candidate.publishedAt,
                    sourceId: candidate.sourceIds.first,
                    excludeOfferIds: [candidate.id]
                )
                let pool = HardCandidateFilter.selectCandidates(
                    for: target,
                    fromPrepared: bucket,
                    mode: .offerDedup
                )
                if let master = HardCandidateFilter.deterministicOfferMatch(
                    for: target,
                    benefit: candidate.benefit,
                    from: pool
                ) {
                    do {
                        let mergedMaster = try offerRepo.mergeOffers(
                            sourceOfferId: candidate.id,
                            into: master.id,
                            now: now
                        )
                        if let loc = survivorIndexByID[mergedMaster.id] {
                            survivorsByIssuerKey[loc.issuerKey]?[loc.idx] = HardCandidateFilter.PreparedCandidate(mergedMaster)
                        }
                        mergedCount += 1
                        continue
                    } catch {
                        // Preserve offer untouched on personal-field conflict or explicit split boundary.
                    }
                }
            }
            let nextIdx = survivorsByIssuerKey[issuerKey, default: []].count
            survivorsByIssuerKey[issuerKey, default: []].append(preparedCandidate)
            survivorIndexByID[candidate.id] = (issuerKey, nextIdx)
            survivorCount += 1
        }

        // Phase 3: Soft-delete obvious non-reward claimable entitlements (card upgrade marketing / gift card binds).
        var softDeletedEntitlements = 0
        try container.writer.write { db in
            let claimables = try EntitlementRecord
                .filter(Column("deleted_at") == nil && Column("state") == EntitlementState.claimable.rawValue)
                .fetchAll(db)
            for var ent in claimables {
                guard ent.lockedFields.isEmpty else { continue }
                let text = "\(ent.title) \(ent.valueDisplay)"
                let isUpgradeSpam = (text.contains("白金卡升级资格") || text.contains("升级白金卡") || text.contains("卡升级资格"))
                    && (text.contains("可提额度") || text.contains("查看额度") || text.contains("畅享高端权益"))
                let isGiftCardBind = text.contains("成功绑定") && text.contains("礼品卡")
                if isUpgradeSpam || isGiftCardBind {
                    ent.deletedAt = now
                    try ent.update(db)
                    softDeletedEntitlements += 1
                }
            }
        }

        let finalCount = survivorCount
        return LibraryCleanupReport(
            initialActiveOffers: initialCount,
            softDeletedNoiseOffers: softDeletedNoise,
            normalizedCategories: normalizedCategories,
            normalizedDeadlines: normalizedDeadlines,
            normalizedIssuers: normalizedIssuers,
            mergedDuplicateOffers: mergedCount,
            softDeletedFalseClaimEntitlements: softDeletedEntitlements,
            finalActiveOffers: finalCount
        )
    }
}
