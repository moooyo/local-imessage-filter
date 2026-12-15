import Foundation
import GRDB

// MARK: - Pure Field-Level LWW + Set-Union Conflict Merge Rules

/// Deterministic, commutative, associative, idempotent CloudKit conflict merger.
public enum SyncMergeRules {
    /// Merges two `OfferRecord` copies (local vs. remote) using per-field `user_field_ts_json` LWW,
    /// deterministic set union on embedded arrays, and `ai_updated_at` on AI-owned fields.
    public static func mergeOffer(local: OfferRecord, remote: OfferRecord) -> OfferRecord {
        let localTS = local.userFieldTimestamps
        let remoteTS = remote.userFieldTimestamps
        let mergedTS = mergeTimestamps(localTS, remoteTS)
        let remoteAINewer = remote.aiUpdatedAt > local.aiUpdatedAt

        func pickUserOrAI<T>(_ key: String, _ lv: T, _ rv: T) -> T {
            let lts = localTS[key]
            let rts = remoteTS[key]
            switch (lts, rts) {
            case let (l?, r?):
                return r > l ? rv : lv
            case (nil, _?):
                return rv
            case (_?, nil):
                return lv
            case (nil, nil):
                return remoteAINewer ? rv : lv
            }
        }

        func pickUserOnly<T>(_ key: String, _ lv: T, _ rv: T) -> T {
            let lts = localTS[key]
            let rts = remoteTS[key]
            switch (lts, rts) {
            case let (l?, r?):
                return r > l ? rv : lv
            case (nil, _?):
                return rv
            case (_?, nil):
                return lv
            case (nil, nil):
                return lv
            }
        }

        var merged = local
        merged.issuer = pickUserOrAI("issuer", local.issuer, remote.issuer)
        merged.canonicalIssuer = IssuerRegistry.canonicalName(for: merged.issuer)
        merged.title = pickUserOrAI("title", local.title, remote.title)
        merged.benefit = pickUserOrAI("benefit", local.benefit, remote.benefit)
        merged.category = pickUserOrAI("category", local.category, remote.category)
        merged.audience = pickUserOrAI("audience", local.audience, remote.audience)
        merged.cadence = pickUserOrAI("cadence", local.cadence, remote.cadence)
        merged.deadline = pickUserOrAI("deadline", local.deadline, remote.deadline)
        merged.path = pickUserOrAI("path", local.path, remote.path)

        // Split AI fit_json vs. user-owned fit_override & planning_json
        merged.fitJSON = remoteAINewer ? (remote.fitJSON ?? local.fitJSON) : (local.fitJSON ?? remote.fitJSON)
        merged.fitOverride = pickUserOnly("fit_override", local.fitOverride, remote.fitOverride)
        merged.planningJSON = pickUserOnly("planning_json", local.planningJSON, remote.planningJSON)

        // Pure user-owned metadata fields
        merged.userNotes = pickUserOnly("user_notes", local.userNotes, remote.userNotes)
        merged.followOverride = pickUserOnly("follow_override", local.followOverride, remote.followOverride)
        merged.isFavorite = pickUserOnly("is_favorite", local.isFavorite, remote.isFavorite)
        merged.deletedAt = pickUserOnly("deleted_at", local.deletedAt, remote.deletedAt)

        // Pure AI-owned summary
        merged.aiSummaryMarkdown = remoteAINewer
            ? (remote.aiSummaryMarkdown ?? local.aiSummaryMarkdown)
            : (local.aiSummaryMarkdown ?? remote.aiSummaryMarkdown)

        // Append / embedded array set unions
        merged.entityKeys = Array(Set(local.entityKeys + remote.entityKeys)).sorted()
        merged.entries = EntryNormalizer.mergeAndSort(local.entries + remote.entries)
        merged.attachments = mergeAttachments(local.attachments, remote.attachments)
        merged.evidence = mergeEvidence(local.evidence, remote.evidence)
        merged.splitFromIds = Array(Set(local.splitFromIds + remote.splitFromIds)).sorted()
        merged.splitFromSourceIds = Array(Set(local.splitFromSourceIds + remote.splitFromSourceIds)).sorted()
        merged.sourceIds = Array(Set(local.sourceIds + remote.sourceIds)).sorted()

        merged.publishedAt = min(local.publishedAt, remote.publishedAt)
        merged.createdAt = min(local.createdAt, remote.createdAt)
        merged.aiUpdatedAt = max(local.aiUpdatedAt, remote.aiUpdatedAt)
        merged.userFieldTimestamps = mergedTS
        merged.ckSystemFields = remote.ckSystemFields ?? local.ckSystemFields
        return merged
    }

    public static func mergeParticipation(local: ParticipationRecord, remote: ParticipationRecord) -> ParticipationRecord {
        let localTS = local.userFieldTimestamps
        let remoteTS = remote.userFieldTimestamps
        let mergedTS = mergeTimestamps(localTS, remoteTS)
        let remoteAINewer = remote.aiUpdatedAt > local.aiUpdatedAt

        func pickUserOrAI<T>(_ key: String, _ lv: T, _ rv: T) -> T {
            switch (localTS[key], remoteTS[key]) {
            case let (l?, r?): return r > l ? rv : lv
            case (nil, _?): return rv
            case (_?, nil): return lv
            case (nil, nil): return remoteAINewer ? rv : lv
            }
        }

        var merged = local
        merged.enrollmentState = pickUserOrAI("enrollment_state", local.enrollmentState, remote.enrollmentState)
        merged.trackingEnabled = pickUserOrAI("tracking_enabled", local.trackingEnabled, remote.trackingEnabled)
        merged.reminderLevel = pickUserOrAI("reminder_level", local.reminderLevel, remote.reminderLevel)
        merged.quotaUseIds = Array(Set(local.quotaUseIds + remote.quotaUseIds)).sorted()
        merged.logs = mergeProgressLogs(local.logs, remote.logs)
        merged.sourceIds = Array(Set(local.sourceIds + remote.sourceIds)).sorted()
        merged.createdAt = min(local.createdAt, remote.createdAt)
        merged.aiUpdatedAt = max(local.aiUpdatedAt, remote.aiUpdatedAt)
        merged.userFieldTimestamps = mergedTS
        merged.ckSystemFields = remote.ckSystemFields ?? local.ckSystemFields
        return merged
    }

    public static func mergeEntitlement(local: EntitlementRecord, remote: EntitlementRecord) -> EntitlementRecord {
        let localTS = local.userFieldTimestamps
        let remoteTS = remote.userFieldTimestamps
        let mergedTS = mergeTimestamps(localTS, remoteTS)
        let remoteSysNewer = remote.systemUpdatedAt > local.systemUpdatedAt

        func pickUserOrSys<T>(_ key: String, _ lv: T, _ rv: T) -> T {
            switch (localTS[key], remoteTS[key]) {
            case let (l?, r?): return r > l ? rv : lv
            case (nil, _?): return rv
            case (_?, nil): return lv
            case (nil, nil): return remoteSysNewer ? rv : lv
            }
        }

        var merged = local
        merged.originKey = local.originKey ?? remote.originKey
        merged.issuer = pickUserOrSys("issuer", local.issuer, remote.issuer)
        merged.canonicalIssuer = IssuerRegistry.canonicalName(for: merged.issuer)
        merged.title = pickUserOrSys("title", local.title, remote.title)
        merged.valueDisplay = pickUserOrSys("value_display", local.valueDisplay, remote.valueDisplay)
        merged.credentialCode = pickUserOrSys("credential_code", local.credentialCode, remote.credentialCode)
        merged.entryURL = pickUserOrSys("entry_url", local.entryURL, remote.entryURL)
        merged.expiresAt = pickUserOrSys("expires_at", local.expiresAt, remote.expiresAt)
        merged.state = pickUserOrSys("state", local.state, remote.state)
        merged.muted = pickUserOrSys("muted", local.muted, remote.muted)
        merged.deletedAt = pickUserOrSys("deleted_at", local.deletedAt, remote.deletedAt)

        // Airline API system-owned fields
        merged.bucketsJSON = remoteSysNewer ? remote.bucketsJSON : local.bucketsJSON
        merged.metadataJSON = remoteSysNewer ? remote.metadataJSON : local.metadataJSON

        // Set unions
        merged.attachments = mergeAttachments(local.attachments, remote.attachments)
        merged.linkedHoldingIds = Array(Set(local.linkedHoldingIds + remote.linkedHoldingIds)).sorted()
        merged.logs = mergeEntitlementLogs(local.logs, remote.logs)
        merged.sourceIds = Array(Set(local.sourceIds + remote.sourceIds)).sorted()

        merged.linkedOfferId = local.linkedOfferId ?? remote.linkedOfferId
        merged.linkedParticipationId = local.linkedParticipationId ?? remote.linkedParticipationId
        merged.periodKey = local.periodKey ?? remote.periodKey
        merged.issuanceBatchId = local.issuanceBatchId ?? remote.issuanceBatchId
        merged.createdAt = min(local.createdAt, remote.createdAt)
        merged.systemUpdatedAt = max(local.systemUpdatedAt, remote.systemUpdatedAt)
        merged.userFieldTimestamps = mergedTS
        merged.ckSystemFields = remote.ckSystemFields ?? local.ckSystemFields
        return merged
    }

    public static func mergeHolding(local: HoldingRecord, remote: HoldingRecord) -> HoldingRecord {
        remote.updatedAt > local.updatedAt ? remote : local
    }

    public static func mergeUserProfile(local: UserProfileRecord, remote: UserProfileRecord) -> UserProfileRecord {
        let localTS = local.userFieldTimestamps
        let remoteTS = remote.userFieldTimestamps
        let mergedTS = mergeTimestamps(localTS, remoteTS)
        let remoteNewer = remote.updatedAt > local.updatedAt

        func pick<T>(_ key: String, _ lv: T, _ rv: T) -> T {
            switch (localTS[key], remoteTS[key]) {
            case let (l?, r?): return r > l ? rv : lv
            case (nil, _?): return rv
            case (_?, nil): return lv
            case (nil, nil): return remoteNewer ? rv : lv
            }
        }

        var merged = local
        merged.catalogInitialized = pick("catalog_initialized", local.catalogInitialized, remote.catalogInitialized)
        merged.interestRulesJSON = pick("interest_rules_json", local.interestRulesJSON, remote.interestRulesJSON)
        merged.primaryReminderDevice = pick("primary_reminder_device", local.primaryReminderDevice, remote.primaryReminderDevice)
        merged.quietStartHour = pick("quiet_start_hour", local.quietStartHour, remote.quietStartHour)
        merged.quietEndHour = pick("quiet_end_hour", local.quietEndHour, remote.quietEndHour)
        merged.userFieldTimestamps = mergedTS
        merged.updatedAt = max(local.updatedAt, remote.updatedAt)
        merged.ckSystemFields = remote.ckSystemFields ?? local.ckSystemFields
        return merged
    }

    // MARK: - Embedded Array Set Unions (Tombstone-Preserving)

    public static func mergeProgressLogs(_ a: [ProgressSnapshot], _ b: [ProgressSnapshot]) -> [ProgressSnapshot] {
        var byKey: [String: ProgressSnapshot] = [:]
        for item in a + b {
            let key = item.mergeKey
            if var existing = byKey[key] {
                // Soft-delete tombstone dominance: non-nil deletedAt ALWAYS wins over an active copy.
                if let incomingDel = item.deletedAt {
                    if existing.deletedAt == nil || incomingDel > existing.deletedAt! {
                        existing.deletedAt = incomingDel
                    }
                    byKey[key] = existing
                } else if existing.deletedAt != nil {
                    // Preserve tombstone; never resurrect!
                    byKey[key] = existing
                } else if item.createdAt > existing.createdAt {
                    byKey[key] = item
                }
            } else {
                byKey[key] = item
            }
        }
        return byKey.values.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
    }

    public static func mergeEntitlementLogs(_ a: [EntitlementLogEntry], _ b: [EntitlementLogEntry]) -> [EntitlementLogEntry] {
        var byKey: [String: EntitlementLogEntry] = [:]
        for item in a + b {
            let key = item.mergeKey
            if var existing = byKey[key] {
                // Soft-delete tombstone dominance: non-nil deletedAt ALWAYS wins over an active copy.
                if let incomingDel = item.deletedAt {
                    if existing.deletedAt == nil || incomingDel > existing.deletedAt! {
                        existing.deletedAt = incomingDel
                    }
                    byKey[key] = existing
                } else if existing.deletedAt != nil {
                    byKey[key] = existing
                } else if item.createdAt > existing.createdAt {
                    byKey[key] = item
                }
            } else {
                byKey[key] = item
            }
        }
        return byKey.values.sorted {
            if $0.effectiveAt != $1.effectiveAt { return $0.effectiveAt < $1.effectiveAt }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
    }

    public static func mergeAttachments(_ a: [AttachmentRef], _ b: [AttachmentRef]) -> [AttachmentRef] {
        var byHash: [String: AttachmentRef] = [:]
        var order: [String] = []
        for item in a + b {
            if byHash[item.sha256] == nil {
                order.append(item.sha256)
                byHash[item.sha256] = item
            } else if let cur = byHash[item.sha256], cur.caption == nil, item.caption != nil {
                byHash[item.sha256] = item
            }
        }
        return order.compactMap { byHash[$0] }
    }

    public static func mergeEvidence(_ a: [OfferEvidence], _ b: [OfferEvidence]) -> [OfferEvidence] {
        var byKey: [String: OfferEvidence] = [:]
        for item in a + b {
            byKey[item.dedupKey] = item
        }
        return byKey.values.sorted {
            if $0.observedAt != $1.observedAt { return $0.observedAt < $1.observedAt }
            return $0.dedupKey < $1.dedupKey
        }
    }

    private static func mergeTimestamps(_ a: [String: String], _ b: [String: String]) -> [String: String] {
        var out = a
        for (k, v) in b {
            if let cur = out[k] {
                out[k] = max(cur, v)
            } else {
                out[k] = v
            }
        }
        return out
    }
}

// MARK: - CloudKit Batch Models & SyncApplier

public struct CloudKitInboundBatch: Sendable {
    public var userProfiles: [UserProfileRecord]
    public var holdings: [HoldingRecord]
    public var offers: [OfferRecord]
    public var participations: [ParticipationRecord]
    public var entitlements: [EntitlementRecord]
    public var deletedRecordIDs: [PendingCKDelete]

    public init(
        userProfiles: [UserProfileRecord] = [],
        holdings: [HoldingRecord] = [],
        offers: [OfferRecord] = [],
        participations: [ParticipationRecord] = [],
        entitlements: [EntitlementRecord] = [],
        deletedRecordIDs: [PendingCKDelete] = []
    ) {
        self.userProfiles = userProfiles
        self.holdings = holdings
        self.offers = offers
        self.participations = participations
        self.entitlements = entitlements
        self.deletedRecordIDs = deletedRecordIDs
    }
}

public struct DirtyRecordsSnapshot: Sendable {
    public let userProfiles: [UserProfileRecord]
    public let holdings: [HoldingRecord]
    public let offers: [OfferRecord]
    public let participations: [ParticipationRecord]
    public let entitlements: [EntitlementRecord]
    public let pendingDeletes: [PendingCKDelete]
}

public struct SyncedRecordAck: Equatable, Hashable, Sendable {
    public let tableName: String
    public let id: String
    public let sentLocalRevision: Int64
    public let ckSystemFields: Data?

    public init(tableName: String, id: String, sentLocalRevision: Int64, ckSystemFields: Data? = nil) {
        self.tableName = tableName
        self.id = id
        self.sentLocalRevision = sentLocalRevision
        self.ckSystemFields = ckSystemFields
    }
}

/// Topological CloudKit inbound importer and race-free `local_revision`-guarded `sync_dirty` outbox.
public final class SyncApplier: Sendable {
    private let db: any DatabaseWriter

    public init(container: DatabaseContainer) {
        self.db = container.writer
    }

    /// Imports an inbound CloudKit batch in topological order (`user_profile` -> `holdings` -> `offers` ->
    /// `participations` -> `entitlements`) inside one atomic GRDB transaction.
    /// Clean remote updates keep `sync_dirty = 0`; merged dirty local rows stay `sync_dirty = 1` so the
    /// converged result is pushed back to CloudKit.
    public func applyCloudKitBatch(_ batch: CloudKitInboundBatch, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            var orphanDeletes: [PendingCKDelete] = []

            // 1. user_profile
            for remote in batch.userProfiles {
                if let local = try UserProfileRecord.fetchOne(db, key: remote.id) {
                    var merged = SyncMergeRules.mergeUserProfile(local: local, remote: remote)
                    merged.localRevision = local.localRevision
                    merged.syncDirty = local.syncDirty
                    try merged.update(db)
                } else {
                    var clean = remote
                    clean.syncDirty = false
                    clean.localRevision = 0
                    try clean.insert(db)
                }
            }

            // 2. holdings
            for remote in batch.holdings {
                if let local = try HoldingRecord.fetchOne(db, key: remote.id) {
                    var merged = SyncMergeRules.mergeHolding(local: local, remote: remote)
                    merged.localRevision = local.localRevision
                    merged.syncDirty = local.syncDirty
                    try merged.update(db)
                } else {
                    var clean = remote
                    clean.syncDirty = false
                    clean.localRevision = 0
                    try clean.insert(db)
                }
            }

            // 3. offers
            for remote in batch.offers {
                if let local = try OfferRecord.fetchOne(db, key: remote.id) {
                    var merged = SyncMergeRules.mergeOffer(local: local, remote: remote)
                    merged.localRevision = local.localRevision
                    merged.syncDirty = local.syncDirty
                    try merged.update(db)
                } else {
                    var clean = remote
                    clean.syncDirty = false
                    clean.localRevision = 0
                    try clean.insert(db)
                }
            }

            // 4. participations (with logical-scope upsert safety net for mismatched legacy/merged IDs)
            for remote in batch.participations {
                if let local = try ParticipationRecord.fetchOne(db, key: remote.id) {
                    var merged = SyncMergeRules.mergeParticipation(local: local, remote: remote)
                    merged.localRevision = local.localRevision
                    merged.syncDirty = local.syncDirty
                    try merged.update(db)
                } else if let scopeMatch = try ParticipationRecord.fetchOne(
                    db,
                    sql: """
                        SELECT * FROM participations
                        WHERE offer_id = ? AND period_key = ? AND COALESCE(subject_holding_id, '') = ?
                    """,
                    arguments: [remote.offerId, remote.periodKey, remote.subjectHoldingId ?? ""]
                ) {
                    var merged = SyncMergeRules.mergeParticipation(local: scopeMatch, remote: remote)
                    merged.id = scopeMatch.id
                    merged.syncDirty = true
                    merged.localRevision = scopeMatch.localRevision + 1
                    try merged.update(db)
                    if remote.id != scopeMatch.id {
                        orphanDeletes.append(PendingCKDelete(recordType: "Participation", recordID: remote.id))
                    }
                } else {
                    var clean = remote
                    clean.syncDirty = false
                    clean.localRevision = 0
                    try clean.insert(db)
                }
            }

            // 5. entitlements (with origin_key upsert safety net)
            for remote in batch.entitlements {
                if let local = try EntitlementRecord.fetchOne(db, key: remote.id) {
                    var merged = SyncMergeRules.mergeEntitlement(local: local, remote: remote)
                    merged.localRevision = local.localRevision
                    merged.syncDirty = local.syncDirty
                    try merged.update(db)
                } else if let ok = remote.originKey, !ok.isEmpty,
                          let originMatch = try EntitlementRecord.filter(Column("origin_key") == ok).fetchOne(db) {
                    var merged = SyncMergeRules.mergeEntitlement(local: originMatch, remote: remote)
                    merged.id = originMatch.id
                    merged.syncDirty = true
                    merged.localRevision = originMatch.localRevision + 1
                    try merged.update(db)
                    if remote.id != originMatch.id {
                        orphanDeletes.append(PendingCKDelete(recordType: "Entitlement", recordID: remote.id))
                    }
                } else {
                    var clean = remote
                    clean.syncDirty = false
                    clean.localRevision = 0
                    try clean.insert(db)
                }
            }

            // 6. Remote deletions
            for del in batch.deletedRecordIDs {
                switch del.recordType {
                case "Offer":
                    try db.execute(sql: "DELETE FROM offers WHERE id = ?", arguments: [del.recordID])
                case "Holding":
                    try db.execute(sql: "DELETE FROM holdings WHERE id = ?", arguments: [del.recordID])
                case "Participation":
                    try db.execute(sql: "DELETE FROM participations WHERE id = ?", arguments: [del.recordID])
                case "Entitlement":
                    try db.execute(sql: "DELETE FROM entitlements WHERE id = ?", arguments: [del.recordID])
                default:
                    break
                }
            }

            if !orphanDeletes.isEmpty {
                try LocalKVStore.appendPendingCKDeletes(orphanDeletes, in: db, now: now)
            }
        }
    }

    public func fetchDirtyRecords() throws -> DirtyRecordsSnapshot {
        try db.read { db in
            DirtyRecordsSnapshot(
                userProfiles: try UserProfileRecord.filter(Column("sync_dirty") == true).fetchAll(db),
                holdings: try HoldingRecord.filter(Column("sync_dirty") == true).fetchAll(db),
                offers: try OfferRecord.filter(Column("sync_dirty") == true).fetchAll(db),
                participations: try ParticipationRecord.filter(Column("sync_dirty") == true).fetchAll(db),
                entitlements: try EntitlementRecord.filter(Column("sync_dirty") == true).fetchAll(db),
                pendingDeletes: try LocalKVStore.readCodable([PendingCKDelete].self, key: LocalKVKey.pendingCKDeletes, in: db) ?? []
            )
        }
    }

    /// Race-free CloudKit send acknowledgment: clears `sync_dirty = 0` ONLY when `local_revision`
    /// still matches `sentLocalRevision`, guaranteeing edits made while a batch was in flight are never lost.
    public func markSyncedIfRevisionMatches(
        acks: [SyncedRecordAck],
        acknowledgedDeletes: [PendingCKDelete] = [],
        now: String = ISO8601Timestamp.string()
    ) throws {
        let allowedTables: Set<String> = ["offers", "holdings", "participations", "entitlements", "user_profile"]
        try db.write { db in
            for ack in acks where allowedTables.contains(ack.tableName) {
                if let sysFields = ack.ckSystemFields {
                    try db.execute(
                        sql: """
                            UPDATE \(ack.tableName)
                            SET ck_system_fields = ?,
                                sync_dirty = CASE WHEN local_revision = ? THEN 0 ELSE sync_dirty END
                            WHERE id = ?
                        """,
                        arguments: [sysFields, ack.sentLocalRevision, ack.id]
                    )
                } else {
                    try db.execute(
                        sql: """
                            UPDATE \(ack.tableName)
                            SET sync_dirty = 0
                            WHERE id = ? AND local_revision = ?
                        """,
                        arguments: [ack.id, ack.sentLocalRevision]
                    )
                }
            }

            if !acknowledgedDeletes.isEmpty {
                let existing = try LocalKVStore.readCodable([PendingCKDelete].self, key: LocalKVKey.pendingCKDeletes, in: db) ?? []
                let ackSet = Set(acknowledgedDeletes)
                let remaining = existing.filter { !ackSet.contains($0) }
                try LocalKVStore.writeCodable(remaining, key: LocalKVKey.pendingCKDeletes, in: db, now: now)
            }
        }
    }
}
