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
        daytimeReminderHour: Int? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> UserProfileRecord {
        try db.write { db in
            var profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID)
                ?? UserProfileRecord(syncDirty: true, localRevision: 0, updatedAt: now)
            var ts = profile.userFieldTimestamps

            if let v = catalogInitialized {
                profile.catalogInitialized = v
                ts["catalog_initialized"] = FieldClock.next(now, after: ts["catalog_initialized"])
            }
            if let v = interestRules {
                profile.interestRules = v
                ts["interest_rules_json"] = FieldClock.next(now, after: ts["interest_rules_json"])
            }
            if let v = primaryReminderDevice {
                profile.primaryReminderDevice = v
                ts["primary_reminder_device"] = FieldClock.next(now, after: ts["primary_reminder_device"])
            }
            if let v = quietStartHour {
                profile.quietStartHour = max(0, min(23, v))
                ts["quiet_start_hour"] = FieldClock.next(now, after: ts["quiet_start_hour"])
            }
            if let v = quietEndHour {
                profile.quietEndHour = max(0, min(23, v))
                ts["quiet_end_hour"] = FieldClock.next(now, after: ts["quiet_end_hour"])
            }

            if let daytimeReminderHour {
                profile.daytimeReminderHour = max(0, min(23, daytimeReminderHour))
                ts["daytime_reminder_hour"] = FieldClock.next(now, after: ts["daytime_reminder_hour"])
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
    public func saveHolding(
        _ draft: HoldingRecord, basedOn base: HoldingRecord? = nil, now: String = ISO8601Timestamp.string()
    ) throws -> HoldingRecord {
        try db.write { db in
            if var current = try HoldingRecord.fetchOne(db, key: draft.id) {
                guard let base else { throw WriteConflict.stale("holding") }
                try current.applyChanges(from: draft, basedOn: base, now: now)
                current.updatedAt = now
                current.syncDirty = true
                current.localRevision += 1
                try current.update(db)
                return current
            }
            guard base == nil else { throw WriteConflict.inactive }
            var rec = draft
            rec.canonicalInstitution = IssuerRegistry.canonicalName(for: rec.institution)
            rec.updatedAt = now
            rec.syncDirty = true
            rec.localRevision = 1
            try rec.insert(db)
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
            try Self.unlinkDeletedHolding(id, in: db, now: now)
            try existing.delete(db)
            try LocalKVStore.appendPendingCKDeletes(
                [PendingCKDelete(recordType: "Holding", recordID: id)],
                in: db,
                now: now
            )
        }
    }

    /// Remove relationships, never the owned balance or the immutable participation scope.
    static func unlinkDeletedHolding(_ id: String, in db: Database, now: String) throws {
        let affected = try EntitlementRecord.fetchAll(db, sql: """
            SELECT * FROM entitlements WHERE EXISTS (
                SELECT 1 FROM json_each(linked_holding_ids_json) WHERE value = ?
            )
            """, arguments: [id])
        for var item in affected {
            try persistMembership(&item, holdingId: id, linked: false, in: db, now: now)
        }
    }

    private static func persistMembership(
        _ item: inout EntitlementRecord, holdingId: String, linked: Bool, in db: Database, now: String
    ) throws {
        var members = Set(item.linkedHoldingIds)
        if linked { members.insert(holdingId) } else { members.remove(holdingId) }
        let key = "link:" + holdingId
        item.linkedHoldingIds = members.sorted()
        item.userFieldTimestamps[key] = FieldClock.next(now, after: item.userFieldTimestamps[key])
        item.syncDirty = true
        item.localRevision += 1
        try item.update(db)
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
        reminderLevel: ReminderLevel = .off,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try upsertParticipation(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId,
            now: now,
            explicitJoin: true
        ) { rec in
            guard !rec.trackingEnabled else { return }
            if rec.enrollmentState == .stopped {
                rec.enrollmentState = .notEnrolled
                rec.userFieldTimestamps["enrollment_state"] = FieldClock.next(now, after: rec.userFieldTimestamps["enrollment_state"])
            }
            rec.trackingEnabled = true
            rec.reminderLevel = reminderLevel
            var ts = rec.userFieldTimestamps
            ts["tracking_enabled"] = FieldClock.next(now, after: ts["tracking_enabled"])
            ts["reminder_level"] = FieldClock.next(now, after: ts["reminder_level"])
            rec.userFieldTimestamps = ts
        }
    }

    /// Stop future plans without rewriting enrollment, progress or owned benefits.
    public func stopTracking(offerId: String, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId), offer.deletedAt == nil else {
                throw WriteConflict.inactive
            }
            offer.trackedAt = nil
            offer.userFieldTimestamps["tracked_at"] = FieldClock.next(now, after: offer.userFieldTimestamps["tracked_at"])
            offer.syncDirty = true
            offer.localRevision += 1
            try offer.update(db)
            try Self.applyStopIfNeeded(offer, in: db)
        }
    }

    /// Parent intent wins across independently arriving campaign and period records.
    static func applyStopIfNeeded(_ offer: OfferRecord, in db: Database) throws {
        guard offer.trackedAt == nil, let stoppedAt = offer.userFieldTimestamps["tracked_at"] else { return }
        let plans = try ParticipationRecord.filter(Column("offer_id") == offer.id).fetchAll(db)
        for var rec in plans {
            // A newer explicit rejoin can arrive before its parent. Do not rewrite it
            // with a synthetic timestamp that would outlive the pending parent update.
            if FieldClock.key(rec.userFieldTimestamps["explicit_join"]) > FieldClock.key(stoppedAt) { continue }
            let old = rec
            rec.trackingEnabled = false
            rec.reminderLevel = .off
            if let date = ISO8601Timestamp.date(from: stoppedAt) {
                rec.clearUnexecutedPersonalReminders(after: date, now: stoppedAt)
            }
            guard old != rec else { continue }
            for key in ["tracking_enabled", "reminder_level"] {
                rec.userFieldTimestamps[key] = FieldClock.next(stoppedAt, after: rec.userFieldTimestamps[key])
            }
            rec.localRevision += 1
            rec.syncDirty = true
            try rec.update(db)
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
            let explicitlyStopped = !rec.trackingEnabled && rec.userFieldTimestamps["tracking_enabled"] != nil
            if explicitlyStopped && isUserAction { throw WriteConflict.inactive }
            if state == .enrolled && !rec.trackingEnabled && !explicitlyStopped && rec.enrollmentState != .stopped && rec.enrollmentState != .skipped {
                rec.trackingEnabled = true
                if isUserAction { rec.userFieldTimestamps["tracking_enabled"] = FieldClock.next(now, after: rec.userFieldTimestamps["tracking_enabled"]) }
            }
            if isUserAction {
                guard state != .stopped else { throw WriteConflict.inactive }
                rec.enrollmentState = state
                var ts = rec.userFieldTimestamps
                ts["enrollment_state"] = FieldClock.next(now, after: ts["enrollment_state"])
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
    public func changeOccurrence(
        _ identity: OccurrenceIdentity, to status: EnrollmentState, basedOn base: ParticipationRecord,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try db.write { db in
            guard let offer = try OfferRecord.fetchOne(db, key: identity.offerID), offer.deletedAt == nil,
                  var rec = try ParticipationRecord.fetchOne(db, key: identity.participationID),
                  rec.offerId == offer.id, rec.periodKey == identity.periodKey else { throw WriteConflict.inactive }
            guard rec.trackingEnabled, rec.id == identity.participationID, rec.id == base.id,
                  rec.enrollmentState != .stopped, status != .stopped, !identity.slotKey.isEmpty else {
                throw WriteConflict.inactive
            }
            if identity.kind == .timedDrop, let quota = offer.planningRules?.periodQuota, status != .notEnrolled {
                let periods = try ParticipationRecord.filter(Column("offer_id") == offer.id).fetchAll(db)
                guard !CalendarPlanner.isQuotaExhausted(for: rec, quota: quota, participations: periods) else {
                    throw WriteConflict.inactive
                }
            }
            let current = rec.occurrenceState(for: identity)
            guard base.occurrenceState(for: identity) == current,
                  base.userFieldTimestamps["tracking_enabled"] == rec.userFieldTimestamps["tracking_enabled"] else {
                throw WriteConflict.stale(identity.stateKey)
            }
            // A period-level receipt can close a single enrollment even when no slot key changed.
            if identity.kind == .enrollmentWindow && base.enrollmentState != rec.enrollmentState {
                throw WriteConflict.stale(identity.stateKey)
            }
            // Recheck the exact slot against the current terms, without enumerating years of history.
            guard let day = CivilDate(isoString: String(identity.slotKey.prefix(10))),
                  let start = day.addingDays(-1).date(), let end = day.addingDays(2).date(),
                  let instant = ISO8601Timestamp.date(from: now), instant < end else { throw WriteConflict.stale(identity.stateKey) }
            let slots = CalendarPlanner.expandTrackedOccurrences(
                offers: [offer], participations: [rec], holdings: try HoldingRecord.filter(Column("active") == true).fetchAll(db),
                profile: try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) ?? UserProfileRecord(),
                from: max(start, instant), to: end, includeInactiveStates: true
            )
            guard let slot = slots.first(where: { $0.identity == identity }),
                  (slot.exactTime ?? end) >= instant,
                  slot.effectiveState == .notEnrolled || (status == .notEnrolled && current != nil) else {
                throw WriteConflict.stale(identity.stateKey)
            }
            rec.setOccurrenceState(status, for: identity, now: FieldClock.next(now, after: current?.updatedAt))
            rec.localRevision += 1
            rec.syncDirty = true
            try rec.update(db)
            return rec
        }
    }

    @discardableResult
    public func savePersonalReminder(
        _ reminder: PersonalReminderTime, basedOn base: ParticipationRecord, now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try upsertParticipation(offerId: base.offerId, periodKey: base.periodKey,
                                subjectHoldingId: base.subjectHoldingId, now: now) { rec in
            guard rec.trackingEnabled, rec.id == base.id else { throw WriteConflict.inactive }
            let previous = rec.personalReminders.first { $0.id == reminder.id }
            guard previous == base.personalReminders.first(where: { $0.id == reminder.id }), previous?.deletedAt == nil else {
                throw WriteConflict.stale("personal_reminder")
            }
            if reminder.isActive {
                guard let fire = ISO8601Timestamp.date(from: reminder.fireAt), let date = ISO8601Timestamp.date(from: now),
                      PersonalReminderTime.isValidFutureInstant(fireDate: fire, now: date, timeZoneIdentifier: reminder.timeZone) else {
                    throw WriteConflict.stale("fire_at")
                }
            }
            var updated = reminder
            updated.updatedAt = FieldClock.next(now, after: previous?.updatedAt)
            if updated.deletedAt != nil { updated.deletedAt = updated.updatedAt }
            rec.personalReminders = rec.personalReminders.filter { $0.id != updated.id } + [updated]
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
            guard rec.trackingEnabled else { throw WriteConflict.inactive }
            rec.reminderLevel = level
            var ts = rec.userFieldTimestamps
            ts["reminder_level"] = FieldClock.next(now, after: ts["reminder_level"])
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
            guard rec.trackingEnabled else { throw WriteConflict.inactive }
            rec.quotaUseIds = Array(Set(rec.quotaUseIds + [useActionId])).sorted()
        }
    }

    @discardableResult
    public func recordProgressSnapshot(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil,
        snapshot: ProgressSnapshot,
        basedOn base: ParticipationRecord? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try upsertParticipation(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId,
            now: now
        ) { rec in
            if snapshot.isManualOverride || snapshot.origin == .manualMac || snapshot.origin == .manualIphone {
                guard rec.trackingEnabled, rec.enrollmentState != .stopped else { throw WriteConflict.inactive }
                guard let base, base.id == rec.id, base.logs == rec.logs,
                      base.userFieldTimestamps["tracking_enabled"] == rec.userFieldTimestamps["tracking_enabled"] else {
                    throw WriteConflict.stale("progress")
                }
            }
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
        explicitJoin: Bool = false,
        mutate: (inout ParticipationRecord) throws -> Void
    ) throws -> ParticipationRecord {
        let detID = DeterministicUUID.participationID(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId
        )
        return try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId), offer.deletedAt == nil else {
                throw WriteConflict.inactive
            }
            let existing = try ParticipationRecord.fetchOne(db, key: detID)
            var rec = existing ?? ParticipationRecord(
                id: detID, offerId: offerId, periodKey: periodKey, subjectHoldingId: subjectHoldingId,
                syncDirty: true, localRevision: 0, createdAt: now, aiUpdatedAt: now
            )
            if !explicitJoin, offer.trackedAt == nil, let stoppedAt = offer.userFieldTimestamps["tracked_at"] {
                guard FieldClock.key(rec.userFieldTimestamps["explicit_join"]) <= FieldClock.key(stoppedAt) else {
                    throw WriteConflict.stale("tracking")
                }
                rec.trackingEnabled = false
                rec.reminderLevel = .off
            }
            try mutate(&rec)
            if offer.trackedAt == nil && rec.trackingEnabled {
                if !explicitJoin && offer.userFieldTimestamps["tracked_at"] != nil {
                    // A receipt for another period is history, not permission to restart planning.
                    rec.trackingEnabled = false
                    rec.reminderLevel = .off
                } else {
                    offer.trackedAt = now
                    offer.userFieldTimestamps["tracked_at"] = FieldClock.next(now, after: offer.userFieldTimestamps["tracked_at"])
                    offer.syncDirty = true
                    offer.localRevision += 1
                    try offer.update(db)
                }
            }
            if explicitJoin, rec.trackingEnabled, existing?.trackingEnabled != true {
                let tracking = rec.userFieldTimestamps["tracking_enabled"]
                let campaign = offer.userFieldTimestamps["tracked_at"]
                rec.userFieldTimestamps["explicit_join"] = FieldClock.pick(tracking, campaign, at: tracking, campaign)
            }
            if rec != existing {
                rec.syncDirty = true
                rec.localRevision += 1
                try rec.save(db)
            }
            return rec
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
                        existing.ledger = SyncMergeRules.mergeEntitlementLogs(existing.ledger, rec.ledger)
                        existing.reconcileVoucherState()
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
        isUserAction: Bool = true,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            if rec.ledger.contains(where: { $0.mergeKey == entry.mergeKey }) { return rec }
            guard rec.deletedAt == nil, rec.state == .available else { throw WriteConflict.inactive }
            guard entry.kind == .use, entry.deltaMinorUnits < 0, entry.deltaMinorUnits != .min, entry.deletedAt == nil else {
                throw WriteConflict.invalidQuantity
            }
            if rec.family == .voucherInstance, entry.unit != .count || entry.deltaMinorUnits != -100 {
                throw WriteConflict.invalidQuantity
            }
            if isUserAction, rec.family == .allowancePool {
                guard let balance = BalanceCalculator.remainingBalance(from: rec.logs),
                      balance.unit == entry.unit, balance.minorUnits >= -entry.deltaMinorUnits else {
                    throw WriteConflict.invalidQuantity
                }
            }
            rec.ledger = SyncMergeRules.mergeEntitlementLogs(rec.ledger, [entry])
            if let sid = entry.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if rec.family == .voucherInstance {
                rec.state = .used
                if isUserAction {
                    var ts = rec.userFieldTimestamps
                    ts["state"] = FieldClock.next(now, after: ts["state"])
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

    /// A missing measurement is not a balance of zero or another observation of the old balance.
    /// Status-only updates preserve all last-known values, dates and batches.
    @discardableResult
    public func recordAirlineRefresh(
        basedOn base: EntitlementRecord, verifiedMetadata: AirlineMetadata?,
        redeemableBatches: [EntitlementBucket]? = nil, availableMiles: ScaledQuantity? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: base.id), rec.deletedAt == nil,
                  rec.family == .pointsMilesAccount else { throw WriteConflict.inactive }
            guard rec.metadataJSON == base.metadataJSON, rec.buckets == base.buckets,
                  rec.logs == base.logs else { throw WriteConflict.stale("airline") }
            let observation = FieldClock.next(now, after: rec.airlineMetadata.observationAt ?? rec.airlineMetadata.lastRefreshedAt)
            if var metadata = verifiedMetadata {
                metadata.observationAt = observation
                metadata.calibratedAt = rec.airlineMetadata.calibratedAt
                metadata.redeemableVerifiedAt = rec.airlineMetadata.redeemableVerifiedAt
                metadata.redeemableBatchesPendingVerification = rec.airlineMetadata.redeemableBatchesPendingVerification
                metadata.sessionNeedsReauth = false
                metadata.lastRefreshedAt = now
                if let redeemableBatches {
                    rec.buckets = rec.buckets.filter { $0.kind != .redeemableExpiry } + redeemableBatches
                    metadata.redeemableVerifiedAt = observation
                    metadata.redeemableBatchesPendingVerification = FieldClock.key(metadata.calibratedAt) >= FieldClock.key(observation)
                }
                rec.airlineMetadata = metadata
                if let quantity = availableMiles {
                    guard quantity.unit == .miles, quantity.minorUnits >= 0 else { throw WriteConflict.invalidQuantity }
                    let entry = EntitlementLogEntry(
                        originKey: "airline:\(rec.id):\(now)", kind: .balanceCheckpoint,
                        deltaMinorUnits: quantity.minorUnits, unit: .miles,
                        effectiveAt: now, origin: .airlineAPI, createdAt: now
                    )
                    rec.ledger = SyncMergeRules.mergeEntitlementLogs(rec.ledger, [entry])
                }
            } else {
                if rec.airlineMetadata.sessionNeedsReauth { return rec }
                rec.airlineMetadata.sessionNeedsReauth = true
                rec.airlineMetadata.observationAt = observation
            }
            rec.systemUpdatedAt = FieldClock.next(now, after: rec.systemUpdatedAt)
            rec.localRevision += 1
            rec.syncDirty = true
            try rec.update(db)
            return rec
        }
    }

    @discardableResult
    public func recordBalanceCheckpoint(
        entitlementId: String,
        checkpoint: EntitlementLogEntry,
        isUserCalibration: Bool = false,
        basedOn base: EntitlementRecord? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            guard checkpoint.kind == .calibration || checkpoint.kind == .balanceCheckpoint,
                  checkpoint.deltaMinorUnits >= 0, checkpoint.deletedAt == nil else { throw WriteConflict.invalidQuantity }
            if rec.logs.contains(where: { $0.mergeKey == checkpoint.mergeKey }) { return rec }
            if isUserCalibration || checkpoint.kind == .calibration || checkpoint.origin == .manualMac || checkpoint.origin == .manualIphone {
                guard let base, base.id == rec.id, base.logs == rec.logs, base.buckets == rec.buckets else {
                    throw WriteConflict.stale("balance")
                }
                guard BalanceCalculator.remainingBalance(from: rec.logs).map({ $0.unit == checkpoint.unit }) ?? true else {
                    throw WriteConflict.invalidQuantity
                }
            }
            rec.logs = SyncMergeRules.mergeEntitlementLogs(rec.logs, [checkpoint])
            if let sid = checkpoint.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if (isUserCalibration || checkpoint.kind == .calibration) && rec.family == .pointsMilesAccount {
                rec.airlineMetadata.calibratedAt = FieldClock.next(now, after: rec.airlineMetadata.calibratedAt)
                rec.airlineMetadata.redeemableBatchesPendingVerification = true
            }
            rec.systemUpdatedAt = FieldClock.next(now, after: rec.systemUpdatedAt)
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
            var logs = rec.ledger
            guard let idx = logs.firstIndex(where: { $0.id == logId && $0.deletedAt == nil }) else { return rec }
            logs[idx].deletedAt = now
            rec.ledger = logs
            let previous = rec.state
            rec.reconcileVoucherState()
            if rec.state != previous {
                rec.userFieldTimestamps["state"] = FieldClock.next(now, after: rec.userFieldTimestamps["state"])
            }
            rec.syncDirty = true
            rec.localRevision += 1
            try rec.update(db)
            return rec
        }
    }

    @discardableResult
    public func setHoldingLink(
        entitlementId: String, holdingId: String, linked: Bool, now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId), rec.deletedAt == nil else {
                throw WriteConflict.inactive
            }
            if linked {
                guard try HoldingRecord.fetchOne(db, key: holdingId)?.active == true else { throw WriteConflict.inactive }
            }
            try Self.persistMembership(&rec, holdingId: holdingId, linked: linked, in: db, now: now)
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
            ts["muted"] = FieldClock.next(now, after: ts["muted"])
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

            if queueRemoteUpload { try LocalKVStore.queueAssets([attachment], in: db, now: now) }
            return rec
        }
    }
}
