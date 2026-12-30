import Foundation
import GRDB

// MARK: - Short-Lived In-Memory Toast Undo

public struct OfferDeletionUndo: Hashable, Sendable {
    public let offerID: String
    public let expiresAt: Date
    fileprivate let deletionStamp: String
    fileprivate let scope: UUID
}

extension OfferRepository {
    // MARK: - Trash, Restore, Purge & In-Memory Toast Undo

    @discardableResult
    public func softDeleteOffer(
        offerId: String,
        now: String = ISO8601Timestamp.string(),
        undoTTLSeconds: TimeInterval = 8
    ) throws -> OfferDeletionUndo {
        try db.write { db in
            var offer = try Self.activeOffer(offerId, in: db)
            offer.deletedAt = now
            try offer.update(db)
            return OfferDeletionUndo(offerID: offerId, expiresAt: Date().addingTimeInterval(undoTTLSeconds),
                                     deletionStamp: now, scope: undoScope)
        }
    }

    public func performUndo(_ token: OfferDeletionUndo) throws {
        guard token.scope == undoScope, token.expiresAt > Date() else { throw OfferRepositoryError.undoExpiredOrUnknown }
        _ = try restoreOffer(offerId: token.offerID, expectedDeletion: token.deletionStamp, now: ISO8601Timestamp.string())
    }

    @discardableResult
    public func restoreOffer(offerId: String, now: String = ISO8601Timestamp.string()) throws -> OfferRecord {
        try restoreOffer(offerId: offerId, expectedDeletion: nil, now: now)
    }

    private func restoreOffer(offerId: String, expectedDeletion: String?, now: String) throws -> OfferRecord {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            if let expectedDeletion, expectedDeletion != offer.deletedAt {
                throw WriteConflict.stale("deleted_at")
            }
            guard offer.deletedAt != nil else { throw WriteConflict.inactive }
            offer.deletedAt = nil
            try offer.update(db)
            return offer
        }
    }

    /// Atomically restores all soft-deleted offers in `offerIds` inside a single write transaction.
    @discardableResult
    public func restoreOffers(
        offerIds: [String],
        now: String = ISO8601Timestamp.string()
    ) throws -> [OfferRecord] {
        var seen = Set<String>()
        let orderedIDs = offerIds.filter { seen.insert($0).inserted }
        guard !orderedIDs.isEmpty else { return [] }
        return try db.write { db in
            let trashed = try OfferRecord
                .filter(orderedIDs.contains(Column("id")) && Column("deleted_at") != nil)
                .fetchAll(db)
            var byID = Dictionary(uniqueKeysWithValues: trashed.map { ($0.id, $0) })
            var restored: [OfferRecord] = []
            for id in orderedIDs {
                guard var offer = byID.removeValue(forKey: id) else { continue }
                offer.deletedAt = nil
                try offer.update(db)
                restored.append(offer)
            }
            return restored
        }
    }

    /// Collects all attachment SHA-256 hashes still referenced anywhere in SQLite (`sources`, `offers`, `entitlements`).
    public static func collectReferencedAttachmentHashes(in db: Database) throws -> Set<String> {
        try DatabaseContainer.collectReferencedAttachmentHashes(in: db)
    }

    /// Permanently hard-deletes a single offer, cascading linked `participations` and retiring
    /// `receipt_facts` while strictly preserving independent owned `entitlements`.
    /// When `attachmentStore` is provided, reclaims orphaned attachment files on disk after commit.
    public func purgeOffer(offerId: String, attachmentStore: AttachmentStore? = nil) throws {
        let referencedHashes: Set<String>? = try db.write { db in
            guard let offer = try OfferRecord.fetchOne(db, key: offerId) else {
                throw OfferRepositoryError.offerNotFound(offerId)
            }
            try Self.hardDeleteOffer(offer, in: db)
            guard attachmentStore != nil else { return nil }
            return try Self.collectReferencedAttachmentHashes(in: db)
        }
        if let attachmentStore, let referencedHashes {
            try attachmentStore.reclaimUnreferencedAttachments(referencedHashes: referencedHashes)
        }
    }

    /// Atomically purges all soft-deleted offers and all soft-deleted entitlements from 30-day trash,
    /// preserving all active independent entitlements.
    /// When `attachmentStore` is provided, reclaims orphaned attachment files on disk after commit.
    @discardableResult
    public func emptyTrash(
        now: String = ISO8601Timestamp.string(),
        attachmentStore: AttachmentStore? = nil
    ) throws -> (offersPurged: Int, entitlementsPurged: Int) {
        let (counts, referencedHashes): ((Int, Int), Set<String>?) = try db.write { db in
            let trashedOffers = try OfferRecord
                .filter(Column("deleted_at") != nil)
                .fetchAll(db)
            try Self.hardDeleteOffersBatch(trashedOffers, in: db)

            let trashedEntitlements = try EntitlementRecord
                .filter(Column("deleted_at") != nil)
                .fetchAll(db)
            try Self.purgeEntitlementsBatch(trashedEntitlements, in: db, now: now)

            let total = trashedOffers.count + trashedEntitlements.count
            let refs = (attachmentStore != nil && total > 0)
                ? try Self.collectReferencedAttachmentHashes(in: db)
                : nil
            return ((trashedOffers.count, trashedEntitlements.count), refs)
        }
        if let attachmentStore, let referencedHashes {
            try attachmentStore.reclaimUnreferencedAttachments(referencedHashes: referencedHashes)
        }
        return (offersPurged: counts.0, entitlementsPurged: counts.1)
    }

    /// Hard-deletes trash offers and independently trashed entitlements at or before the supplied retention cutoff,
    /// cascading offer purge to linked `participations` while strictly preserving active independent owned `entitlements` (Q1/B6/Q3).
    /// When `attachmentStore` is provided, reclaims orphaned attachment files on disk after commit.
    @discardableResult
    public func purgeExpiredTrash(
        olderThan cutoffDate: Date,
        now: String = ISO8601Timestamp.string(),
        attachmentStore: AttachmentStore? = nil
    ) throws -> Int {
        let cutoffISO = ISO8601Timestamp.string(from: cutoffDate)
        let (purgedCount, referencedHashes): (Int, Set<String>?) = try db.write { db in
            let expiredOffers = try OfferRecord
                .filter(sql: "deleted_at IS NOT NULL AND julianday(deleted_at) <= julianday(?)", arguments: [cutoffISO])
                .fetchAll(db)
            try Self.hardDeleteOffersBatch(expiredOffers, in: db)

            let expiredEntitlements = try EntitlementRecord
                .filter(sql: "deleted_at IS NOT NULL AND julianday(deleted_at) <= julianday(?)", arguments: [cutoffISO])
                .fetchAll(db)
            try Self.purgeEntitlementsBatch(expiredEntitlements, in: db, now: now)

            let total = expiredOffers.count + expiredEntitlements.count
            let refs = (attachmentStore != nil && total > 0)
                ? try Self.collectReferencedAttachmentHashes(in: db)
                : nil
            return (total, refs)
        }
        if let attachmentStore, let referencedHashes {
            try attachmentStore.reclaimUnreferencedAttachments(referencedHashes: referencedHashes)
        }
        return purgedCount
    }

    private static func hardDeleteOffersBatch(_ offers: [OfferRecord], in db: Database) throws {
        guard !offers.isEmpty else { return }
        let ids = offers.map(\.id)
        try ParticipationRecord
            .filter(ids.contains(Column("offer_id")))
            .deleteAll(db)
        try ReceiptFact.retire(offerIDs: Set(ids), in: db)
        try OfferRecord
            .filter(keys: ids)
            .deleteAll(db)
    }

    private static func purgeEntitlementsBatch(_ entitlements: [EntitlementRecord], in db: Database, now: String) throws {
        guard !entitlements.isEmpty else { return }
        let ids = entitlements.map(\.id)
        let scopes = try WalletRepository.detachRewardLinks(for: entitlements, in: db)
        try ReceiptFact.retire(entitlementIDs: Set(ids), in: db)
        try WalletRepository.pruneTravelProgramEntitlementLinks(ids, in: db, now: now)
        try EntitlementRecord
            .filter(keys: ids)
            .deleteAll(db)
        for scope in scopes.sorted(by: { ($0.offerId, $0.periodKey) < ($1.offerId, $1.periodKey) }) {
            try WalletRepository.reconcileRewards(offerId: scope.offerId, periodKey: scope.periodKey, now: now, in: db)
        }
    }

    private static func hardDeleteOffer(_ offer: OfferRecord, in db: Database) throws {
        try ParticipationRecord
            .filter(Column("offer_id") == offer.id)
            .deleteAll(db)
        try ReceiptFact.retire(offerID: offer.id, in: db)
        // Independent owned entitlements are NEVER cascade-deleted (only leave linked_offer_id tolerant / intact).
        try offer.delete(db)
    }
}
