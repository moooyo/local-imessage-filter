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

    /// Hard-deletes trash offers and independently trashed entitlements at or before the supplied retention cutoff,
    /// cascading offer purge to linked `participations` while strictly preserving active independent owned `entitlements` (Q1/B6/Q3).
    @discardableResult
    public func purgeExpiredTrash(olderThan cutoffDate: Date, now: String = ISO8601Timestamp.string()) throws -> Int {
        let cutoffISO = ISO8601Timestamp.string(from: cutoffDate)
        return try db.write { db in
            let expiredOffers = try OfferRecord
                .filter(sql: "deleted_at IS NOT NULL AND julianday(deleted_at) <= julianday(?)", arguments: [cutoffISO])
                .fetchAll(db)
            for offer in expiredOffers {
                try ParticipationRecord
                    .filter(Column("offer_id") == offer.id)
                    .deleteAll(db)
                try ReceiptFact.retire(offerID: offer.id, in: db)
                // Independent owned entitlements are NEVER cascade-deleted (only leave linked_offer_id tolerant / intact).
                try offer.delete(db)
            }

            let expiredEntitlements = try EntitlementRecord
                .filter(sql: "deleted_at IS NOT NULL AND julianday(deleted_at) <= julianday(?)", arguments: [cutoffISO])
                .fetchAll(db)
            for ent in expiredEntitlements {
                try WalletRepository.purgeEntitlement(id: ent.id, in: db, now: now)
            }

            return expiredOffers.count + expiredEntitlements.count
        }
    }
}
