import Foundation
import GRDB

extension DealRepository {
    // MARK: - Canonical Deal Write Chokepoints

    /// Upserts a local deal while protecting existing campaign progress ledgers from stale snapshots.
    /// Progress mutations must use `appendProgressDelta`, `appendProgressCheckpoint`,
    /// `setProgressEventExcluded`, or `replaceCheckpointCutoff`.
    @discardableResult
    public func upsertLocalDeal(
        _ deal: DealItem,
        origin: ChangeOrigin = .localUser,
        preserveExistingLedger: Bool = true
    ) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            let existingBefore = try DealRelationalMapper.hydrateDeal(id: deal.id, in: db, attachments: attachments)
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            var updated = deal
            updated.updatedAt = max(updated.updatedAt, now)
            updated.hlcTimestamp = hlc.encodedString
            try DealRelationalMapper.writeDealNormalized(
                updated,
                preserveExistingLedger: preserveExistingLedger,
                hlc: hlc.encodedString,
                markSyncDirty: true,
                in: db
            )
            let hydrated = try DealRelationalMapper.hydrateDeal(id: updated.id, in: db, attachments: attachments) ?? updated
            try Self.recordDealUpsertDualWrite(
                existing: existingBefore,
                updated: hydrated,
                origin: origin,
                hlc: hlc.encodedString,
                now: now,
                in: db
            )
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [result.0.id], origin: origin))
        return result
    }

    /// Persists a batch of deals inside one transaction and emits a single `.dealsUpserted` change event.
    @discardableResult
    public func upsertLocalDealsBatch(
        _ deals: [DealItem],
        origin: ChangeOrigin = .localIngestion
    ) async throws -> [DealItem] {
        guard !deals.isEmpty else { return [] }
        let nodeID = self.nodeID
        let attachments = self.attachments
        let persisted: [DealItem] = try await dbPool.write { db in
            let now = Date()
            var out: [DealItem] = []
            for deal in deals {
                let existingBefore = try DealRelationalMapper.hydrateDeal(id: deal.id, in: db, attachments: attachments)
                let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
                var updated = deal
                updated.updatedAt = max(updated.updatedAt, now)
                updated.hlcTimestamp = hlc.encodedString
                try DealRelationalMapper.writeDealNormalized(
                    updated,
                    preserveExistingLedger: true,
                    hlc: hlc.encodedString,
                    markSyncDirty: true,
                    in: db
                )
                if let hydrated = try DealRelationalMapper.hydrateDeal(id: updated.id, in: db, attachments: attachments) {
                    try Self.recordDealUpsertDualWrite(
                        existing: existingBefore,
                        updated: hydrated,
                        origin: origin,
                        hlc: hlc.encodedString,
                        now: now,
                        in: db
                    )
                    out.append(hydrated)
                }
            }
            return out
        }
        broadcast(.dealsUpserted(ids: persisted.map(\.id), origin: origin))
        return persisted
    }

    @discardableResult
    public func transitionLifecycle(
        dealID: UUID,
        to lifecycle: DealLifecycle,
        explicitRestore: Bool = false
    ) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) else {
                throw DealRepositoryError.dealNotFound(dealID)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            let wasDone = deal.isDone
            deal.lifecycle = lifecycle
            deal.lifecycleChangedAt = now
            if explicitRestore || (wasDone && !lifecycle.isTerminalDone) {
                deal.restoreEpoch += 1
            }
            // Derived expiration checks `expire_time < now` for actionable lifecycles; clear a past
            // `expireTime` on explicit restore (preserving `rawTimeText`) so the deal exits Expired.
            var clearedExpiredDate = false
            if explicitRestore && lifecycle.isActionable, let expire = deal.expireTime, expire < now {
                deal.expireTime = nil
                clearedExpiredDate = true
            }
            deal.isRead = true
            deal.userEdited = true
            deal.updatedAt = now
            deal.hlcTimestamp = hlc.encodedString

            var autoCheckpointEvent: CampaignProgressEvent?
            // When manually moving a campaign to awaitingPayout/completed below target, record a checkpoint.
            if case .campaign(let cStage) = lifecycle,
               (cStage == .awaitingPayout || cStage == .completed),
               var details = deal.campaign,
               details.effectiveTarget > 0,
               details.currentValue < details.effectiveTarget {
                let cp = CampaignProgressEvent.checkpoint(
                    dealID: dealID,
                    periodKey: details.periodKey,
                    authoritativeValue: details.effectiveTarget,
                    asOf: now,
                    origin: .manualCheckpoint,
                    note: "手动切换至「\(cStage.displayName)」",
                    sourceLabel: "阶段切换",
                    createdAt: now,
                    hlcTimestamp: hlc.encodedString
                )
                autoCheckpointEvent = cp
                details.progressEvents.insert(cp, at: 0)
                details.recomputeDerivedProgress()
                deal.campaign = details
                try DealRelationalMapper.writeDealNormalized(
                    deal,
                    preserveExistingLedger: false,
                    hlc: hlc.encodedString,
                    markSyncDirty: true,
                    in: db
                )
            } else {
                try DealRelationalMapper.writeDealNormalized(
                    deal,
                    preserveExistingLedger: true,
                    hlc: hlc.encodedString,
                    markSyncDirty: true,
                    in: db
                )
            }

            try Self.appendDealEvent(
                dealID: dealID,
                hlc: hlc.encodedString,
                authority: .userAuthoritative,
                payload: .lifecycleTransitioned(
                    lifecycle: lifecycle,
                    explicitRestore: explicitRestore,
                    changedAt: now,
                    clearedExpiredDate: clearedExpiredDate,
                    autoCheckpointEvent: autoCheckpointEvent
                ),
                createdAt: now,
                in: db
            )

            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [dealID], origin: .localUser))
        return result
    }

    @discardableResult
    public func convertOfferKind(
        dealID: UUID,
        to kind: OfferKind
    ) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) else {
                throw DealRepositoryError.dealNotFound(dealID)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            if deal.offerKind != kind {
                let wasDone = deal.isDone
                let wasIgnored = deal.isIgnored
                deal.offerKind = kind
                deal.userEdited = true
                if kind == .campaign {
                    if deal.campaign == nil {
                        deal.campaign = CampaignDetails(rewardDescription: deal.benefitSummary)
                    }
                    deal.lifecycle = .campaign(wasDone ? .completed : (wasIgnored ? .ignored : .inProgress))
                } else {
                    deal.campaign = nil
                    deal.lifecycle = .reward(wasDone ? .redeemed : (wasIgnored ? .ignored : .available))
                }
                deal.lifecycleChangedAt = now
                deal.updatedAt = now
                deal.hlcTimestamp = hlc.encodedString
                try DealRelationalMapper.writeDealNormalized(
                    deal,
                    preserveExistingLedger: true,
                    hlc: hlc.encodedString,
                    markSyncDirty: true,
                    in: db
                )
                try Self.appendDealEvent(
                    dealID: dealID,
                    hlc: hlc.encodedString,
                    authority: .userAuthoritative,
                    payload: .offerKindConverted(to: kind, lifecycle: deal.lifecycle, changedAt: now),
                    createdAt: now,
                    in: db
                )
            }
            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [dealID], origin: .localUser))
        return result
    }

    public func markRead(dealID: UUID) async throws {
        let nodeID = self.nodeID
        let changed = try await dbPool.write { db -> Bool in
            try db.execute(
                sql: "UPDATE deals SET is_read = 1 WHERE id = ? AND is_read = 0",
                arguments: [dealID.uuidString]
            )
            let didChange = db.changesCount > 0
            if didChange {
                let now = Date()
                let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
                try Self.appendDealEvent(
                    dealID: dealID,
                    hlc: hlc.encodedString,
                    authority: .userAuthoritative,
                    payload: .markedRead(isRead: true),
                    createdAt: now,
                    in: db
                )
            }
            return didChange
        }
        if changed {
            broadcast(.dealsUpserted(ids: [dealID], origin: .localUser))
        }
    }

    /// Batch-marks the specified deals as read in a single transaction.
    @discardableResult
    public func markAllRead(ids: [UUID]) async throws -> Int {
        guard !ids.isEmpty else { return 0 }
        let nodeID = self.nodeID
        let updatedIDs = try await dbPool.write { db -> [UUID] in
            let now = Date()
            var changed: [UUID] = []
            for id in ids {
                try db.execute(
                    sql: "UPDATE deals SET is_read = 1 WHERE id = ? AND is_read = 0",
                    arguments: [id.uuidString]
                )
                if db.changesCount > 0 {
                    let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
                    try Self.appendDealEvent(
                        dealID: id,
                        hlc: hlc.encodedString,
                        authority: .userAuthoritative,
                        payload: .markedRead(isRead: true),
                        createdAt: now,
                        in: db
                    )
                    changed.append(id)
                }
            }
            return changed
        }
        if !updatedIDs.isEmpty {
            broadcast(.dealsUpserted(ids: updatedIDs, origin: .localUser))
        }
        return updatedIDs.count
    }

    @discardableResult
    public func softDeleteDeals(
        ids: [UUID],
        deletedAt: Date = Date(),
        markSyncDirty: Bool = true,
        origin: ChangeOrigin = .localUser
    ) async throws -> HybridLogicalClock {
        let nodeID = self.nodeID
        let hlc = try await dbPool.write { db -> HybridLogicalClock in
            let next = try Self.tickHLC(in: db, nodeID: nodeID, now: deletedAt)
            for id in ids {
                try db.execute(
                    sql: """
                    UPDATE deals
                    SET is_deleted = 1, deleted_at = ?, updated_at = ?, hlc_timestamp = ?
                    WHERE id = ?
                    """,
                    arguments: [deletedAt.timeIntervalSince1970, deletedAt.timeIntervalSince1970, next.encodedString, id.uuidString]
                )
                try db.execute(
                    sql: """
                    INSERT INTO deal_sync_state (deal_id, sync_dirty) VALUES (?, ?)
                    ON CONFLICT(deal_id) DO UPDATE SET sync_dirty = ?
                    """,
                    arguments: [id.uuidString, markSyncDirty ? 1 : 0, markSyncDirty ? 1 : 0]
                )
                try Self.appendDealEvent(
                    dealID: id,
                    hlc: next.encodedString,
                    authority: Self.eventAuthority(for: origin),
                    payload: .softDeleted(deletedAt: deletedAt, mergedIntoID: nil),
                    createdAt: deletedAt,
                    in: db
                )
            }
            return next
        }
        if !ids.isEmpty {
            broadcast(.dealsSoftDeleted(ids: ids, origin: origin))
        }
        return hlc
    }

    @discardableResult
    public func restoreSoftDeletedDeal(id: UUID) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            guard try DealRow.filter(DealRow.CodingKeys.id == id.uuidString).fetchOne(db) != nil else {
                throw DealRepositoryError.dealNotFound(id)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            try db.execute(
                sql: """
                UPDATE deals
                SET is_deleted = 0, deleted_at = NULL, merged_into_id = NULL,
                    updated_at = ?, hlc_timestamp = ?
                WHERE id = ?
                """,
                arguments: [now.timeIntervalSince1970, hlc.encodedString, id.uuidString]
            )
            try db.execute(
                sql: """
                INSERT INTO deal_sync_state (deal_id, sync_dirty) VALUES (?, 1)
                ON CONFLICT(deal_id) DO UPDATE SET sync_dirty = 1
                """,
                arguments: [id.uuidString]
            )
            guard let hydrated = try DealRelationalMapper.hydrateDeal(id: id, in: db, attachments: attachments) else {
                throw DealRepositoryError.dealNotFound(id)
            }
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [id], origin: .localUser))
        return result
    }
}
