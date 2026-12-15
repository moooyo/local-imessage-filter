import Foundation
import GRDB

public enum WalletRepositoryError: Error, Equatable, Sendable {
    case holdingNotFound(String)
    case participationNotFound(String)
    case entitlementNotFound(String)
}

/// Manages `holdings`, `participations` (deterministic UUIDv5 scope ID), `entitlements`
/// (deterministic UUIDv5 AI ID via `origin_key`), and singleton `user_profile`.
public final class WalletRepository: Sendable {
    private let db: any DatabaseWriter

    public init(container: DatabaseContainer) {
        self.db = container.writer
    }

    // MARK: - UserProfile

    public func fetchUserProfile() throws -> UserProfileRecord {
        try db.read { db in
            if let existing = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) {
                return existing
            }
            return UserProfileRecord()
        }
    }

    @discardableResult
    public func updateUserProfile(
        catalogInitialized: Bool? = nil,
        interestRules: [InterestRule]? = nil,
        primaryReminderDevice: PrimaryReminderDevice? = nil,
        quietStartHour: Int? = nil,
        quietEndHour: Int? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> UserProfileRecord {
        try db.write { db in
            var profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID)
                ?? UserProfileRecord(syncDirty: true, localRevision: 0, updatedAt: now)
            var ts = profile.userFieldTimestamps

            if let v = catalogInitialized {
                profile.catalogInitialized = v
                ts["catalog_initialized"] = now
            }
            if let v = interestRules {
                profile.interestRules = v
                ts["interest_rules_json"] = now
            }
            if let v = primaryReminderDevice {
                profile.primaryReminderDevice = v
                ts["primary_reminder_device"] = now
            }
            if let v = quietStartHour {
                profile.quietStartHour = max(0, min(23, v))
                ts["quiet_start_hour"] = now
            }
            if let v = quietEndHour {
                profile.quietEndHour = max(0, min(23, v))
                ts["quiet_end_hour"] = now
            }

            profile.userFieldTimestamps = ts
            profile.updatedAt = now
            profile.syncDirty = true
            profile.localRevision += 1
            try profile.save(db)
            return profile
        }
    }

    // MARK: - Holdings

    @discardableResult
    public func saveHolding(_ holding: HoldingRecord, now: String = ISO8601Timestamp.string()) throws -> HoldingRecord {
        try db.write { db in
            var rec = holding
            rec.canonicalInstitution = IssuerRegistry.canonicalName(for: rec.institution)
            rec.updatedAt = now
            rec.syncDirty = true
            if let existing = try HoldingRecord.fetchOne(db, key: rec.id) {
                rec.localRevision = existing.localRevision + 1
                try rec.update(db)
            } else {
                rec.localRevision = max(1, rec.localRevision)
                try rec.insert(db)
            }
            return rec
        }
    }

    public func fetchHoldings(activeOnly: Bool = true) throws -> [HoldingRecord] {
        try db.read { db in
            var req = HoldingRecord.order(Column("canonical_institution"), Column("name"))
            if activeOnly {
                req = req.filter(Column("active") == true)
            }
            return try req.fetchAll(db)
        }
    }

    public func deleteHolding(id: String, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            guard let existing = try HoldingRecord.fetchOne(db, key: id) else {
                throw WalletRepositoryError.holdingNotFound(id)
            }
            try existing.delete(db)
            try LocalKVStore.appendPendingCKDeletes(
                [PendingCKDelete(recordType: "Holding", recordID: id)],
                in: db,
                now: now
            )
        }
    }

    // MARK: - Participations (Deterministic UUIDv5 Scope ID)

    public func fetchParticipation(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil
    ) throws -> ParticipationRecord? {
        let id = DeterministicUUID.participationID(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId
        )
        return try db.read { db in
            try ParticipationRecord.fetchOne(db, key: id)
        }
    }

    public func fetchParticipations(offerId: String? = nil) throws -> [ParticipationRecord] {
        try db.read { db in
            if let offerId {
                return try ParticipationRecord
                    .filter(Column("offer_id") == offerId)
                    .order(Column("period_key").desc)
                    .fetchAll(db)
            }
            return try ParticipationRecord.order(Column("period_key").desc).fetchAll(db)
        }
    }

    @discardableResult
    public func enableTrackingAndReminders(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil,
        reminderLevel: ReminderLevel = .normal,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try upsertParticipation(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId,
            now: now
        ) { rec in
            rec.trackingEnabled = true
            rec.reminderLevel = reminderLevel
            var ts = rec.userFieldTimestamps
            ts["tracking_enabled"] = now
            ts["reminder_level"] = now
            rec.userFieldTimestamps = ts
        }
    }

    @discardableResult
    public func confirmEnrollment(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil,
        state: EnrollmentState = .enrolled,
        isUserAction: Bool = true,
        sourceId: String? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try upsertParticipation(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId,
            now: now
        ) { rec in
            if let sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sourceId])).sorted()
            }
            if isUserAction {
                rec.enrollmentState = state
                var ts = rec.userFieldTimestamps
                ts["enrollment_state"] = now
                rec.userFieldTimestamps = ts
            } else {
                // AI official receipt never overrides an explicitly stopped/skipped user state
                if rec.enrollmentState != .stopped && rec.enrollmentState != .skipped {
                    rec.enrollmentState = state
                }
                rec.aiUpdatedAt = now
            }
        }
    }

    @discardableResult
    public func setReminderLevel(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil,
        level: ReminderLevel,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try upsertParticipation(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId,
            now: now
        ) { rec in
            rec.reminderLevel = level
            if level != .off { rec.trackingEnabled = true }
            var ts = rec.userFieldTimestamps
            ts["reminder_level"] = now
            if level != .off { ts["tracking_enabled"] = now }
            rec.userFieldTimestamps = ts
        }
    }

    @discardableResult
    public func recordPeriodQuotaUse(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil,
        useActionId: String = UUID().uuidString,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try upsertParticipation(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId,
            now: now
        ) { rec in
            rec.quotaUseIds = Array(Set(rec.quotaUseIds + [useActionId])).sorted()
        }
    }

    @discardableResult
    public func recordProgressSnapshot(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil,
        snapshot: ProgressSnapshot,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try upsertParticipation(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId,
            now: now
        ) { rec in
            rec.logs = SyncMergeRules.mergeProgressLogs(rec.logs, [snapshot])
            if let sid = snapshot.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if !snapshot.isManualOverride {
                rec.aiUpdatedAt = now
            }
        }
    }

    @discardableResult
    public func softDeleteProgressSnapshot(
        participationId: String,
        snapshotId: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try db.write { db in
            guard var rec = try ParticipationRecord.fetchOne(db, key: participationId) else {
                throw WalletRepositoryError.participationNotFound(participationId)
            }
            var logs = rec.logs
            if let idx = logs.firstIndex(where: { $0.id == snapshotId }) {
                logs[idx].deletedAt = now
            }
            rec.logs = logs
            rec.syncDirty = true
            rec.localRevision += 1
            try rec.update(db)
            return rec
        }
    }

    private func upsertParticipation(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String?,
        now: String,
        mutate: (inout ParticipationRecord) -> Void
    ) throws -> ParticipationRecord {
        let detID = DeterministicUUID.participationID(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId
        )
        return try db.write { db in
            if var existing = try ParticipationRecord.fetchOne(db, key: detID) {
                mutate(&existing)
                existing.syncDirty = true
                existing.localRevision += 1
                try existing.update(db)
                return existing
            }
            var created = ParticipationRecord(
                id: detID,
                offerId: offerId,
                periodKey: periodKey,
                subjectHoldingId: subjectHoldingId,
                syncDirty: true,
                localRevision: 1,
                createdAt: now,
                aiUpdatedAt: now
            )
            mutate(&created)
            try created.insert(db)
            return created
        }
    }

    // MARK: - Entitlements (Deterministic UUIDv5 for AI origin_key)

    public func fetchEntitlement(id: String) throws -> EntitlementRecord? {
        try db.read { db in
            try EntitlementRecord.fetchOne(db, key: id)
        }
    }

    public func fetchActiveEntitlements() throws -> [EntitlementRecord] {
        try db.read { db in
            try EntitlementRecord
                .filter(Column("deleted_at") == nil)
                .order(Column("expires_at").ascNullsLast, Column("created_at").desc)
                .fetchAll(db)
        }
    }

    /// Idempotent entitlement grant: AI grants share deterministic `origin_key` and UUIDv5 `id`
    /// so re-running analysis or late attachments never creates duplicate vouchers.
    @discardableResult
    public func grantEntitlements(
        _ records: [EntitlementRecord],
        now: String = ISO8601Timestamp.string()
    ) throws -> [EntitlementRecord] {
        try db.write { db in
            var result: [EntitlementRecord] = []
            for raw in records {
                var rec = raw
                rec.canonicalIssuer = IssuerRegistry.canonicalName(for: rec.issuer)
                if let originKey = rec.originKey, !originKey.isEmpty {
                    rec.id = DeterministicUUID.entitlementID(originKey: originKey)
                    if var existing = try EntitlementRecord.fetchOne(db, key: rec.id)
                        ?? EntitlementRecord.filter(Column("origin_key") == originKey).fetchOne(db) {
                        // Idempotent merge: never overwrite user-edited state/mute/code
                        existing.logs = SyncMergeRules.mergeEntitlementLogs(existing.logs, rec.logs)
                        existing.attachments = SyncMergeRules.mergeAttachments(existing.attachments, rec.attachments)
                        existing.sourceIds = Array(Set(existing.sourceIds + rec.sourceIds)).sorted()
                        if existing.userFieldTimestamps["expires_at"] == nil, existing.expiresAt == nil {
                            existing.expiresAt = rec.expiresAt
                        }
                        if existing.userFieldTimestamps["credential_code"] == nil, existing.credentialCode == nil {
                            existing.credentialCode = rec.credentialCode
                        }
                        existing.systemUpdatedAt = now
                        existing.syncDirty = true
                        existing.localRevision += 1
                        try existing.update(db)
                        result.append(existing)
                        continue
                    }
                }
                rec.syncDirty = true
                rec.localRevision = max(1, rec.localRevision)
                try rec.insert(db)
                result.append(rec)
            }
            return result
        }
    }

    @discardableResult
    public func recordEntitlementUse(
        entitlementId: String,
        entry: EntitlementLogEntry,
        markVoucherUsedIfExhausted: Bool = true,
        isUserAction: Bool = true,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            rec.logs = SyncMergeRules.mergeEntitlementLogs(rec.logs, [entry])
            if let sid = entry.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if markVoucherUsedIfExhausted && rec.family == .voucherInstance {
                rec.state = .used
                if isUserAction {
                    var ts = rec.userFieldTimestamps
                    ts["state"] = now
                    rec.userFieldTimestamps = ts
                }
            } else if let bal = BalanceCalculator.remainingBalance(from: rec.logs), bal.minorUnits <= 0,
                      rec.family == .voucherInstance {
                rec.state = .used
                if isUserAction {
                    var ts = rec.userFieldTimestamps
                    ts["state"] = now
                    rec.userFieldTimestamps = ts
                }
            }
            if !isUserAction {
                rec.systemUpdatedAt = now
            }
            rec.syncDirty = true
            rec.localRevision += 1
            try rec.update(db)
            return rec
        }
    }

    @discardableResult
    public func recordBalanceCheckpoint(
        entitlementId: String,
        checkpoint: EntitlementLogEntry,
        buckets: [EntitlementBucket]? = nil,
        airlineMetadata: AirlineMetadata? = nil,
        isUserCalibration: Bool = false,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            rec.logs = SyncMergeRules.mergeEntitlementLogs(rec.logs, [checkpoint])
            if let sid = checkpoint.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if let buckets {
                rec.buckets = buckets
            }
            if let airlineMetadata {
                rec.airlineMetadata = airlineMetadata
            }
            if !isUserCalibration {
                rec.systemUpdatedAt = now
            }
            rec.syncDirty = true
            rec.localRevision += 1
            try rec.update(db)
            return rec
        }
    }

    @discardableResult
    public func softDeleteEntitlementLog(
        entitlementId: String,
        logId: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            var logs = rec.logs
            if let idx = logs.firstIndex(where: { $0.id == logId }) {
                logs[idx].deletedAt = now
            }
            rec.logs = logs
            rec.syncDirty = true
            rec.localRevision += 1
            try rec.update(db)
            return rec
        }
    }

    @discardableResult
    public func setEntitlementMuted(
        entitlementId: String,
        muted: Bool,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            rec.muted = muted
            var ts = rec.userFieldTimestamps
            ts["muted"] = now
            rec.userFieldTimestamps = ts
            rec.syncDirty = true
            rec.localRevision += 1
            try rec.update(db)
            return rec
        }
    }

    @discardableResult
    public func attachEntitlementMedia(
        entitlementId: String,
        attachment: AttachmentRef,
        queueRemoteUpload: Bool = false,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            rec.attachments = SyncMergeRules.mergeAttachments(rec.attachments, [attachment])
            rec.syncDirty = true
            rec.localRevision += 1
            try rec.update(db)

            if queueRemoteUpload {
                var pending = try LocalKVStore.readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
                if !pending.contains(attachment.filename) {
                    pending.append(attachment.filename)
                    try LocalKVStore.writeCodable(pending, key: LocalKVKey.pendingAssetUploads, in: db, now: now)
                }
            }
            return rec
        }
    }
}
