import Foundation
import GRDB

extension DealRepository {
    // MARK: - Remote Sync Merge & Cross-Device Dedup

    @discardableResult
    public func applyRemoteDeal(
        _ remote: DealItem,
        systemFields: Data? = nil,
        syncedManifest: Data? = nil
    ) async throws -> (merged: DealItem, needsPushBack: Bool) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let outcome: (merged: DealItem, needsPushBack: Bool) = try await dbPool.write { db in
            if let remoteHLC = remote.hlcTimestamp.flatMap(HybridLogicalClock.parse) {
                _ = try Self.tickHLC(in: db, nodeID: nodeID, remoteHint: remoteHLC)
            }
            let local = try DealRelationalMapper.hydrateDeal(id: remote.id, in: db, attachments: attachments)
            let merged: DealItem
            let needsPushBack: Bool
            if let local {
                merged = SyncMergeService.merge(local: local, remote: remote)
                needsPushBack = Self.differsForSync(merged, remote)
            } else {
                merged = remote
                needsPushBack = false
            }

            let hlcStr: String
            if let existing = merged.hlcTimestamp, !existing.isEmpty {
                hlcStr = existing
            } else {
                hlcStr = try Self.tickHLC(in: db, nodeID: nodeID).encodedString
            }

            try DealRelationalMapper.writeDealNormalized(
                merged,
                preserveExistingLedger: false,
                hlc: hlcStr,
                markSyncDirty: needsPushBack,
                in: db
            )
            // Explicitly set sync_dirty = 0 when clean remote apply (writeDealNormalized preserves existing dirty bit).
            if !needsPushBack {
                try db.execute(
                    sql: "UPDATE deal_sync_state SET sync_dirty = 0 WHERE deal_id = ?",
                    arguments: [merged.id.uuidString]
                )
            }
            if let systemFields {
                try db.execute(
                    sql: "UPDATE deal_sync_state SET ck_system_fields = ? WHERE deal_id = ?",
                    arguments: [systemFields, merged.id.uuidString]
                )
            }
            if let syncedManifest {
                let manifestStr = String(data: syncedManifest, encoding: .utf8)
                try db.execute(
                    sql: "UPDATE deal_sync_state SET last_synced_manifest = ? WHERE deal_id = ?",
                    arguments: [manifestStr, merged.id.uuidString]
                )
            }
            let hydrated = try DealRelationalMapper.hydrateDeal(id: merged.id, in: db, attachments: attachments) ?? merged
            return (hydrated, needsPushBack)
        }
        if outcome.merged.isDeleted {
            broadcast(.dealsSoftDeleted(ids: [outcome.merged.id], origin: .remoteSync))
        } else {
            broadcast(.dealsUpserted(ids: [outcome.merged.id], origin: .remoteSync))
        }
        return outcome
    }

    @discardableResult
    public func applyCrossDeviceDedup(now: Date = Date()) async throws -> [CrossDeviceDedupService.MergeDirective] {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let directives: [CrossDeviceDedupService.MergeDirective] = try await dbPool.write { db in
            let activeRows = try DealRow
                .filter(DealRow.CodingKeys.isDeleted == false)
                .order(DealRow.CodingKeys.id.asc)
                .fetchAll(db)
            let activeDeals = try DealRelationalMapper.hydrateDeals(rows: activeRows, in: db, attachments: attachments)
            let found = CrossDeviceDedupService.findMergeDirectives(in: activeDeals, now: now, nodeID: nodeID)
            for directive in found {
                let winHLC: String
                if let existingHLC = directive.winner.hlcTimestamp {
                    winHLC = existingHLC
                } else {
                    winHLC = try Self.tickHLC(in: db, nodeID: nodeID, now: now).encodedString
                }
                try DealRelationalMapper.writeDealNormalized(
                    directive.winner,
                    preserveExistingLedger: false,
                    hlc: winHLC,
                    markSyncDirty: true,
                    in: db
                )
                let loseHLC = directive.loserTombstone.hlcTimestamp ?? winHLC
                let loserIDStr = directive.loserTombstone.id.uuidString
                let deletedAtEpoch = (directive.loserTombstone.deletedAt ?? now).timeIntervalSince1970
                let updatedAtEpoch = directive.loserTombstone.updatedAt.timeIntervalSince1970
                // Update ONLY tombstone columns on the loser row and clean up any leftover un-reparented
                // child rows still attached to `loserIDStr` (rows already reparented onto `winner.id` are untouched).
                try db.execute(
                    sql: """
                    UPDATE deals
                    SET is_deleted = 1, deleted_at = ?, merged_into_id = ?, updated_at = ?, hlc_timestamp = ?
                    WHERE id = ?
                    """,
                    arguments: [
                        deletedAtEpoch,
                        directive.winner.id.uuidString,
                        updatedAtEpoch,
                        loseHLC,
                        loserIDStr
                    ]
                )
                try db.execute(
                    sql: "UPDATE deal_attachments SET is_deleted = 1 WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: "UPDATE action_entries SET is_deleted = 1, attachment_sha256 = NULL WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: "UPDATE campaign_tiers SET is_deleted = 1 WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: "UPDATE campaign_cycles SET is_deleted = 1 WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: "DELETE FROM campaign_rules WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: "DELETE FROM associated_sources WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                let winnerIDStr = directive.winner.id.uuidString
                // Reparent campaign<->reward links from loser onto winner (skipping self-links & existing pairs).
                try db.execute(
                    sql: """
                    INSERT OR IGNORE INTO deal_links (campaign_deal_id, reward_deal_id, created_at, hlc_timestamp)
                    SELECT ?, reward_deal_id, created_at, hlc_timestamp
                    FROM deal_links
                    WHERE campaign_deal_id = ? AND reward_deal_id != ?
                    """,
                    arguments: [winnerIDStr, loserIDStr, winnerIDStr]
                )
                try db.execute(
                    sql: """
                    INSERT OR IGNORE INTO deal_links (campaign_deal_id, reward_deal_id, created_at, hlc_timestamp)
                    SELECT campaign_deal_id, ?, created_at, hlc_timestamp
                    FROM deal_links
                    WHERE reward_deal_id = ? AND campaign_deal_id != ?
                    """,
                    arguments: [winnerIDStr, loserIDStr, winnerIDStr]
                )
                try db.execute(
                    sql: "DELETE FROM deal_links WHERE campaign_deal_id = ? OR reward_deal_id = ?",
                    arguments: [loserIDStr, loserIDStr]
                )
                // Reparent transaction_matches onto winner (skipping rows that collide on (transaction_id, deal_id, period_key)).
                try db.execute(
                    sql: "UPDATE OR IGNORE transaction_matches SET deal_id = ?, updated_at = ? WHERE deal_id = ?",
                    arguments: [winnerIDStr, now.timeIntervalSince1970, loserIDStr]
                )
                try db.execute(
                    sql: "DELETE FROM transaction_matches WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: """
                    INSERT INTO deal_sync_state (deal_id, sync_dirty) VALUES (?, 1)
                    ON CONFLICT(deal_id) DO UPDATE SET sync_dirty = 1
                    """,
                    arguments: [loserIDStr]
                )
            }
            return found
        }
        if !directives.isEmpty {
            broadcast(.dealsUpserted(ids: directives.map(\.winner.id), origin: .maintenance))
            broadcast(.dealsSoftDeleted(ids: directives.map(\.loserTombstone.id), origin: .maintenance))
        }
        return directives
    }

    public func resolveCanonicalDealID(for id: UUID) async -> UUID {
        (try? await dbPool.read { db in
            CrossDeviceDedupService.resolveCanonicalID(for: id) { current in
                guard let targetStr = try? String.fetchOne(
                    db,
                    sql: "SELECT merged_into_id FROM deals WHERE id = ? AND merged_into_id IS NOT NULL",
                    arguments: [current.uuidString]
                ) else {
                    return nil
                }
                return UUID(uuidString: targetStr)
            }
        }) ?? id
    }

    private static func differsForSync(_ a: DealItem, _ b: DealItem) -> Bool {
        func normalized(_ d: DealItem) -> DealItem {
            var copy = d
            copy.discoveredAt = CampaignProgressEvent.truncateToWholeSecond(d.discoveredAt)
            copy.updatedAt = CampaignProgressEvent.truncateToWholeSecond(d.updatedAt)
            copy.deletedAt = d.deletedAt.map(CampaignProgressEvent.truncateToWholeSecond)
            copy.lifecycleChangedAt = d.lifecycleChangedAt.map(CampaignProgressEvent.truncateToWholeSecond)
            copy.startTime = d.startTime.map(CampaignProgressEvent.truncateToWholeSecond)
            copy.expireTime = d.expireTime.map(CampaignProgressEvent.truncateToWholeSecond)
            copy.imageFilePaths = d.imageFilePaths.map(DealRelationalMapper.portableAttachmentKey(from:))
            return copy
        }
        return normalized(a) != normalized(b)
    }

    // MARK: - Sync State & Durable Outbox

    public func loadDirtyDealIDs() async throws -> [UUID] {
        try await dbPool.read { db in
            try String.fetchAll(db, sql: "SELECT deal_id FROM deal_sync_state WHERE sync_dirty = 1")
                .compactMap(UUID.init(uuidString:))
        }
    }

    public func loadDirtyDeals() async throws -> [DealItem] {
        let attachments = self.attachments
        return try await dbPool.read { db in
            let rows = try DealRow.fetchAll(
                db,
                sql: """
                SELECT d.*
                FROM deals d
                JOIN deal_sync_state s ON s.deal_id = d.id
                WHERE s.sync_dirty = 1
                ORDER BY d.updated_at ASC
                """
            )
            return try DealRelationalMapper.hydrateDeals(rows: rows, in: db, attachments: attachments)
        }
    }

    public func markDealsSynced(ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        try await dbPool.write { db in
            for id in ids {
                try db.execute(
                    sql: "UPDATE deal_sync_state SET sync_dirty = 0 WHERE deal_id = ?",
                    arguments: [id.uuidString]
                )
            }
        }
    }

    /// HLC-guarded compare-and-clear for `deal_sync_state.sync_dirty`.
    /// Only clears `sync_dirty` when the current `deals.hlc_timestamp` is less than or equal to
    /// the uploaded record's HLC, preventing concurrent local edits from losing their dirty bit
    /// while a CloudKit upload is in flight. Returns deal IDs that remained dirty.
    @discardableResult
    public func markDealsSynced(syncedHLCByID: [UUID: String]) async throws -> [UUID] {
        guard !syncedHLCByID.isEmpty else { return [] }
        return try await dbPool.write { db in
            var stillDirty: [UUID] = []
            for (id, uploadedHLC) in syncedHLCByID {
                let currentHLC = try String.fetchOne(
                    db,
                    sql: "SELECT hlc_timestamp FROM deals WHERE id = ?",
                    arguments: [id.uuidString]
                )
                if HybridLogicalClock.compare(currentHLC, uploadedHLC) != .orderedDescending {
                    try db.execute(
                        sql: "UPDATE deal_sync_state SET sync_dirty = 0 WHERE deal_id = ?",
                        arguments: [id.uuidString]
                    )
                } else {
                    stillDirty.append(id)
                }
            }
            return stillDirty
        }
    }

    @discardableResult
    public func purgeSyncedTombstones(olderThan cutoff: Date) async throws -> Int {
        try await dbPool.write { db in
            try db.execute(
                sql: """
                DELETE FROM deals
                WHERE is_deleted = 1
                  AND COALESCE(deleted_at, updated_at) < ?
                  AND id IN (SELECT deal_id FROM deal_sync_state WHERE sync_dirty = 0)
                """,
                arguments: [cutoff.timeIntervalSince1970]
            )
            return db.changesCount
        }
    }

    public func saveCloudKitSystemFields(_ data: Data, for dealID: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: """
                INSERT INTO deal_sync_state (deal_id, sync_dirty, ck_system_fields)
                VALUES (?, 0, ?)
                ON CONFLICT(deal_id) DO UPDATE SET ck_system_fields = excluded.ck_system_fields
                """,
                arguments: [dealID.uuidString, data]
            )
        }
    }

    public func loadCloudKitSystemFields(for dealID: UUID) async -> Data? {
        try? await dbPool.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT ck_system_fields FROM deal_sync_state WHERE deal_id = ?",
                arguments: [dealID.uuidString]
            )
        }
    }

    public func saveSyncedImageManifest(_ data: Data, for dealID: UUID) async throws {
        let str = String(data: data, encoding: .utf8) ?? ""
        try await dbPool.write { db in
            try db.execute(
                sql: """
                INSERT INTO deal_sync_state (deal_id, sync_dirty, last_synced_manifest)
                VALUES (?, 0, ?)
                ON CONFLICT(deal_id) DO UPDATE SET last_synced_manifest = excluded.last_synced_manifest
                """,
                arguments: [dealID.uuidString, str]
            )
        }
    }

    public func loadSyncedImageManifest(for dealID: UUID) async -> Data? {
        try? await dbPool.read { db in
            guard let str = try String.fetchOne(
                db,
                sql: "SELECT last_synced_manifest FROM deal_sync_state WHERE deal_id = ?",
                arguments: [dealID.uuidString]
            ) else {
                return nil
            }
            return Data(str.utf8)
        }
    }

    public func saveSyncEngineState(_ data: Data) async throws {
        try await saveKV(key: Self.syncEngineStateKey, value: data)
    }

    public func loadSyncEngineState() async -> Data? {
        await loadKV(key: Self.syncEngineStateKey)
    }

    // Durable Outbox (`outbox_tasks` + `outbox_task_attachments`)

    public func enqueueOutboxTask(_ task: OutboxTaskRecord) async throws {
        try await dbPool.write { db in
            let row = OutboxTaskRow(
                id: task.id,
                intent: task.intent,
                targetCampaignID: task.targetCampaignID,
                rawText: task.rawText,
                sourceNote: task.sourceNote,
                state: task.state.rawValue,
                retryCount: task.retryCount,
                lastError: task.lastError,
                createdAt: task.createdAt,
                updatedAt: task.updatedAt
            )
            try row.save(db)
            try db.execute(sql: "DELETE FROM outbox_task_attachments WHERE task_id = ?", arguments: [task.id.uuidString])
            for (idx, sha) in task.attachmentSHAs.enumerated() where DealRelationalMapper.isSHA256Hex(sha) {
                let exists = try AttachmentRow.filter(AttachmentRow.CodingKeys.sha256 == sha).fetchCount(db) > 0
                if exists {
                    try OutboxTaskAttachmentRow(taskID: task.id, attachmentSHA256: sha, sortOrder: idx).save(db)
                }
            }
        }
        broadcast(.outboxEnqueued(taskID: task.id))
    }

    public func loadOutboxTasks() async throws -> [OutboxTaskRecord] {
        try await dbPool.read { db in
            let rows = try OutboxTaskRow.order(OutboxTaskRow.CodingKeys.createdAt.asc).fetchAll(db)
            let attRows = try OutboxTaskAttachmentRow.order(OutboxTaskAttachmentRow.CodingKeys.sortOrder.asc).fetchAll(db)
            let attsByTask = Dictionary(grouping: attRows, by: \.taskID)
            return rows.map { row in
                OutboxTaskRecord(
                    id: row.id,
                    intent: row.intent,
                    targetCampaignID: row.targetCampaignID,
                    rawText: row.rawText,
                    sourceNote: row.sourceNote,
                    state: OutboxTaskState(rawValue: row.state) ?? .queued,
                    retryCount: row.retryCount,
                    lastError: row.lastError,
                    attachmentSHAs: (attsByTask[row.id] ?? []).map(\.attachmentSHA256),
                    createdAt: row.createdAt,
                    updatedAt: row.updatedAt
                )
            }
        }
    }

    public func loadOutboxTask(id: UUID) async -> OutboxTaskRecord? {
        try? await dbPool.read { db in
            guard let row = try OutboxTaskRow.filter(OutboxTaskRow.CodingKeys.id == id.uuidString).fetchOne(db) else {
                return nil
            }
            let shas = try OutboxTaskAttachmentRow
                .filter(OutboxTaskAttachmentRow.CodingKeys.taskID == id.uuidString)
                .order(OutboxTaskAttachmentRow.CodingKeys.sortOrder.asc)
                .fetchAll(db)
                .map(\.attachmentSHA256)
            return OutboxTaskRecord(
                id: row.id,
                intent: row.intent,
                targetCampaignID: row.targetCampaignID,
                rawText: row.rawText,
                sourceNote: row.sourceNote,
                state: OutboxTaskState(rawValue: row.state) ?? .queued,
                retryCount: row.retryCount,
                lastError: row.lastError,
                attachmentSHAs: shas,
                createdAt: row.createdAt,
                updatedAt: row.updatedAt
            )
        }
    }

    public func deleteOutboxTask(id: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(sql: "DELETE FROM outbox_tasks WHERE id = ?", arguments: [id.uuidString])
        }
        broadcast(.outboxUpdated(taskID: id, state: .uploaded))
    }

    /// Updates durable outbox task state (e.g., `queued -> uploading -> failed`), incrementing `retry_count` on failure.
    public func updateOutboxTaskState(
        id: UUID,
        state: OutboxTaskState,
        incrementRetry: Bool = false,
        lastError: String? = nil
    ) async throws {
        let now = Date().timeIntervalSince1970
        let updated: Bool = try await dbPool.write { db in
            if incrementRetry {
                try db.execute(
                    sql: """
                    UPDATE outbox_tasks
                    SET state = ?, retry_count = retry_count + 1, last_error = ?, updated_at = ?
                    WHERE id = ?
                    """,
                    arguments: [state.rawValue, lastError, now, id.uuidString]
                )
            } else {
                try db.execute(
                    sql: """
                    UPDATE outbox_tasks
                    SET state = ?, last_error = ?, updated_at = ?
                    WHERE id = ?
                    """,
                    arguments: [state.rawValue, lastError, now, id.uuidString]
                )
            }
            return db.changesCount > 0
        }
        if updated {
            broadcast(.outboxUpdated(taskID: id, state: state))
        }
    }

    /// Resets a single failed outbox task back to `queued` so CloudKit retries uploading it.
    @discardableResult
    public func retryOutboxTask(id: UUID) async throws -> Bool {
        let now = Date().timeIntervalSince1970
        let updated: Bool = try await dbPool.write { db in
            try db.execute(
                sql: """
                UPDATE outbox_tasks
                SET state = 'queued', last_error = NULL, updated_at = ?
                WHERE id = ? AND state = 'failed'
                """,
                arguments: [now, id.uuidString]
            )
            return db.changesCount > 0
        }
        if updated {
            broadcast(.outboxEnqueued(taskID: id))
        }
        return updated
    }

    /// Resets all failed outbox tasks back to `queued` and broadcasts wake-ups for `CloudKitSyncCoordinator`.
    @discardableResult
    public func retryFailedOutboxTasks() async throws -> [UUID] {
        let now = Date().timeIntervalSince1970
        let retriedIDs: [UUID] = try await dbPool.write { db in
            let ids = try String.fetchAll(
                db,
                sql: "SELECT id FROM outbox_tasks WHERE state = 'failed' ORDER BY created_at ASC"
            ).compactMap(UUID.init(uuidString:))
            guard !ids.isEmpty else { return [] }
            try db.execute(
                sql: """
                UPDATE outbox_tasks
                SET state = 'queued', last_error = NULL, updated_at = ?
                WHERE state = 'failed'
                """,
                arguments: [now]
            )
            return ids
        }
        for id in retriedIDs {
            broadcast(.outboxEnqueued(taskID: id))
        }
        return retriedIDs
    }
}
