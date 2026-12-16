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
        offerId: String, periodKey: String, subjectHoldingId: String? = nil,
        state: EnrollmentState = .enrolled, now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try upsertParticipation(offerId: offerId, periodKey: periodKey, subjectHoldingId: subjectHoldingId, now: now) { rec in
            var ts = rec.userFieldTimestamps
            guard rec.trackingEnabled || ts["tracking_enabled"] == nil else {
                throw WriteConflict.inactive
            }
            if state == .enrolled && !rec.trackingEnabled {
                rec.trackingEnabled = true
                ts["tracking_enabled"] = FieldClock.next(now, after: ts["tracking_enabled"])
            }
            rec.enrollmentState = state
            ts["enrollment_state"] = FieldClock.next(now, after: ts["enrollment_state"])
            rec.userFieldTimestamps = ts
        }
    }

    /// A personal receipt is evidence, never an explicit request to resume a stopped plan.
    @discardableResult
    public func recordOfficialEnrollment(
        offerId: String, periodKey: String, subjectHoldingId: String? = nil,
        sourceId: String, now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try db.write { db in
            try Self.applyEnrollment(offerId: offerId, periodKey: periodKey, subjectHoldingId: subjectHoldingId,
                                     sourceId: sourceId, slot: nil, now: now, in: db)
        }
    }

    @discardableResult
    static func applyEnrollment(
        offerId: String, periodKey: String, subjectHoldingId: String?, sourceId: String,
        slot: String?, now: String, in db: Database
    ) throws -> ParticipationRecord {
        try upsertParticipation(offerId: offerId, periodKey: periodKey, subjectHoldingId: subjectHoldingId,
                                now: now, in: db) { rec in
            rec.sourceIds = Array(Set(rec.sourceIds + [sourceId])).sorted()
            guard rec.enrollmentState != .skipped,
                  rec.enrollmentState == .enrolled || rec.userFieldTimestamps["enrollment_state"] == nil else { return }
            if let slot {
                let id = OccurrenceIdentity(participationID: rec.id, offerID: offerId, periodKey: periodKey,
                                            kind: .enrollmentWindow, slotKey: slot)
                guard rec.occurrenceState(for: id) == nil else { return }
                rec.setOccurrenceState(.enrolled, for: id, now: now)
            } else {
                rec.enrollmentState = .enrolled
                rec.aiUpdatedAt = FieldClock.latest(rec.aiUpdatedAt, now)
            }
            if rec.userFieldTimestamps["tracking_enabled"] == nil { rec.trackingEnabled = true }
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
                  !identity.slotKey.isEmpty else {
                throw WriteConflict.inactive
            }
            let periods = try ParticipationRecord.filter(Column("offer_id") == offer.id).fetchAll(db)
            let slotDay = CivilDate(isoString: String(identity.slotKey.prefix(10)))
            if (identity.kind == .timedDrop || identity.kind == .enrollmentWindow || identity.kind == .campaignDeadline),
               let quota = offer.planningRules?.periodQuota,
               status != .notEnrolled {
                guard !CalendarPlanner.isQuotaExhausted(
                    for: rec,
                    quota: quota,
                    on: slotDay,
                    participations: periods
                ) else {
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
            // Recheck the exact slot against the current terms in the offer's governing time zone.
            let govTZ = CalendarPlanner.governingTimeZone(for: offer)
            guard let day = slotDay,
                  let start = day.addingDays(-1).date(in: govTZ.identifier, hour: 0, minute: 0),
                  let dayEnd = day.addingDays(1).date(in: govTZ.identifier, hour: 0, minute: 0),
                  let end = day.addingDays(2).date(in: govTZ.identifier, hour: 0, minute: 0),
                  let instant = ISO8601Timestamp.date(from: now), instant < end else {
                throw WriteConflict.stale(identity.stateKey)
            }
            let slots = CalendarPlanner.expandTrackedOccurrences(
                offers: [offer], participations: periods, holdings: try HoldingRecord.filter(Column("active") == true).fetchAll(db),
                profile: try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) ?? UserProfileRecord(),
                from: max(start, instant), to: end, includeInactiveStates: true
            )
            guard let slot = slots.first(where: { $0.identity == identity }),
                  (slot.exactTime.map { $0 >= instant } ?? (dayEnd > instant)),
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
        try db.write { db in
            guard let offer = try OfferRecord.fetchOne(db, key: base.offerId), offer.deletedAt == nil else {
                throw WriteConflict.inactive
            }
            return try Self.upsertParticipation(
                offerId: base.offerId,
                periodKey: base.periodKey,
                subjectHoldingId: base.subjectHoldingId,
                now: now,
                in: db
            ) { rec in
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
                    if let cutoff = CalendarPlanner.offerValidityCutoff(for: offer, periodKey: rec.periodKey),
                       fire >= cutoff || date >= cutoff {
                        throw WriteConflict.stale("fire_at")
                    }
                }
                var updated = reminder
                updated.updatedAt = FieldClock.next(now, after: previous?.updatedAt)
                if updated.deletedAt != nil { updated.deletedAt = updated.updatedAt }
                rec.personalReminders = rec.personalReminders.filter { $0.id != updated.id } + [updated]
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
        occurredOn: CivilDate? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try db.write { db in
            guard let offer = try OfferRecord.fetchOne(db, key: offerId), !useActionId.isEmpty else { throw WriteConflict.inactive }
            let quota = offer.planningRules?.periodQuota?.period
            var day = occurredOn
            if day == nil && (quota == .daily || quota == .weekly) {
                day = ISO8601Timestamp.civilDate(from: now, timeZoneIdentifier: CalendarPlanner.governingTimeZone(for: offer).identifier)
                guard day != nil else { throw WriteConflict.invalidQuantity }
            }
            if let day, let bounds = CalendarPlanner.periodBounds(for: periodKey), day < bounds.start || day > bounds.end {
                throw WriteConflict.stale("quota_period")
            }
            let storedID = day.map { ParticipationRecord.datedQuotaUseID(useActionId, on: $0) } ?? useActionId
            return try Self.upsertParticipation(offerId: offerId, periodKey: periodKey, subjectHoldingId: subjectHoldingId,
                                                now: now, in: db) { rec in
                guard rec.trackingEnabled else { throw WriteConflict.inactive }
                guard !rec.quotaUseIds.contains(where: { $0 == useActionId || ($0.dropFirst(10) == "::" + useActionId) }) else { return }
                rec.quotaUseIds.append(storedID)
            }
        }
    }

    @discardableResult
    public func recordManualProgress(
        _ snapshot: ProgressSnapshot,
        basedOn base: ParticipationRecord,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        guard snapshot.origin.isUserConfirmed, snapshot.deletedAt == nil else {
            throw WriteConflict.invalidQuantity
        }
        return try upsertParticipation(
            offerId: base.offerId,
            periodKey: base.periodKey,
            subjectHoldingId: base.subjectHoldingId,
            now: now
        ) { rec in
            guard rec.trackingEnabled else { throw WriteConflict.inactive }
            guard base.id == rec.id, base.logs == rec.logs,
                  base.userFieldTimestamps["tracking_enabled"] == rec.userFieldTimestamps["tracking_enabled"] else {
                throw WriteConflict.stale("progress")
            }
            rec.logs = SyncMergeRules.mergeProgressLogs(rec.logs, [snapshot])
            if let sid = snapshot.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
        }
    }

    @discardableResult
    public func recordOfficialProgress(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil,
        snapshot: ProgressSnapshot,
        now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        guard snapshot.origin == .official, snapshot.deletedAt == nil else {
            throw WriteConflict.invalidQuantity
        }
        return try upsertParticipation(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId,
            now: now
        ) { rec in
            rec.logs = SyncMergeRules.mergeProgressLogs(rec.logs, [snapshot])
            if let sid = snapshot.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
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
        try db.write { db in
            try Self.upsertParticipation(offerId: offerId, periodKey: periodKey, subjectHoldingId: subjectHoldingId,
                                         now: now, explicitJoin: explicitJoin, in: db, mutate: mutate)
        }
    }

    @discardableResult
    static func upsertParticipation(
        offerId: String, periodKey: String, subjectHoldingId: String?, now: String, explicitJoin: Bool = false,
        in db: Database, mutate: (inout ParticipationRecord) throws -> Void
    ) throws -> ParticipationRecord {
        let detID = DeterministicUUID.participationID(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId
        )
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
        try db.write { db in try Self.grantEntitlements(records, in: db, now: now) }
    }

    static func grantEntitlements(
        _ records: [EntitlementRecord], in db: Database, now: String
    ) throws -> [EntitlementRecord] {
        var result: [EntitlementRecord] = []
        try LocalKVStore.queueAssets(records.flatMap(\.attachments), in: db, now: now)
        for raw in records {
            var rec = raw
            rec.canonicalIssuer = IssuerRegistry.canonicalName(for: rec.issuer)
            rec.credentialCode = nonEmpty(rec.credentialCode)
            rec.periodKey = nonEmpty(rec.periodKey)

            if let originKey = rec.originKey, !originKey.isEmpty {
                rec.id = DeterministicUUID.entitlementID(originKey: originKey)
                if var existing = try EntitlementRecord.fetchOne(db, key: rec.id)
                    ?? EntitlementRecord.filter(Column("origin_key") == originKey).fetchOne(db) {
                    try mergeGrantedEntitlement(&existing, from: rec, in: db, now: now)
                    result.append(existing)
                    continue
                }
            }

            if var existing = try findMatchingCredentialEntitlement(for: rec, in: db) {
                try mergeGrantedEntitlement(&existing, from: rec, in: db, now: now)
                result.append(existing)
                continue
            }

            rec.syncDirty = true
            rec.localRevision = max(1, rec.localRevision)
            try rec.insert(db)
            result.append(rec)
        }

        try reconcileRewardLifecycle(for: &result, in: db, now: now)
        return result
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func mergeGrantedEntitlement(
        _ existing: inout EntitlementRecord,
        from incoming: EntitlementRecord,
        in db: Database,
        now: String
    ) throws {
        existing.ledger = SyncMergeRules.mergeEntitlementLogs(existing.ledger, incoming.ledger)
        existing.reconcileVoucherState()
        existing.attachments = SyncMergeRules.mergeAttachments(existing.attachments, incoming.attachments)
        existing.sourceIds = Array(Set(existing.sourceIds + incoming.sourceIds)).sorted()
        if existing.userFieldTimestamps["expires_at"] == nil, existing.expiresAt == nil {
            existing.expiresAt = incoming.expiresAt
        }
        if existing.userFieldTimestamps["expected_payout_deadline"] == nil, existing.expectedPayoutDeadline == nil {
            existing.expectedPayoutDeadline = incoming.expectedPayoutDeadline
        }
        if existing.userFieldTimestamps["credential_code"] == nil, existing.credentialCode == nil {
            existing.credentialCode = incoming.credentialCode
        }
        if existing.linkedOfferId == nil { existing.linkedOfferId = incoming.linkedOfferId }
        if existing.linkedParticipationId == nil { existing.linkedParticipationId = incoming.linkedParticipationId }
        if existing.periodKey == nil { existing.periodKey = incoming.periodKey }
        if existing.family != .pointsMilesAccount {
            var meta = existing.rewardMetadata
            let incMeta = incoming.rewardMetadata
            if meta.rewardKind == nil { meta.rewardKind = incMeta.rewardKind }
            if meta.amountMinorUnits == nil { meta.amountMinorUnits = incMeta.amountMinorUnits }
            if meta.amountUnit == nil { meta.amountUnit = incMeta.amountUnit }
            if meta.estimatedPayoutDate == nil { meta.estimatedPayoutDate = incMeta.estimatedPayoutDate }
            if let incBy = incMeta.fulfilledByIds, !incBy.isEmpty {
                meta.fulfilledByIds = Array(Set((meta.fulfilledByIds ?? []) + incBy)).sorted()
            }
            if let incFor = incMeta.fulfillsIds, !incFor.isEmpty {
                meta.fulfillsIds = Array(Set((meta.fulfillsIds ?? []) + incFor)).sorted()
            }
            existing.rewardMetadata = meta
        }
        existing.systemUpdatedAt = now
        existing.syncDirty = true
        existing.localRevision += 1
        try existing.update(db)
    }

    private static func findMatchingCredentialEntitlement(
        for incoming: EntitlementRecord,
        in db: Database
    ) throws -> EntitlementRecord? {
        guard incoming.family == .voucherInstance,
              !incoming.isCashCredit,
              incoming.state == .available,
              let code = incoming.credentialCode,
              !code.isEmpty else {
            return nil
        }

        let candidates = try EntitlementRecord
            .filter(
                Column("canonical_issuer") == incoming.canonicalIssuer
                    && Column("family") == WalletFamily.voucherInstance.rawValue
                    && Column("credential_code") == code
            )
            .fetchAll(db)
            .filter { cand in
                !cand.isCashCredit
                    && scopeCompatible(cand.linkedOfferId, incoming.linkedOfferId)
                    && scopeCompatible(cand.periodKey, incoming.periodKey)
                    && scopeCompatible(cand.linkedParticipationId, incoming.linkedParticipationId)
            }
            .sorted {
                let l = FieldClock.key($0.createdAt), r = FieldClock.key($1.createdAt)
                if l != r { return l < r }
                return $0.id < $1.id
            }

        return candidates.first(where: { $0.deletedAt == nil }) ?? candidates.first
    }

    private static func scopeCompatible(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = nonEmpty(lhs), let rhs = nonEmpty(rhs) else { return true }
        return lhs == rhs
    }

    /// Closes prior `claimable` / `promised` reward stages when a subsequent stage for the exact same
    /// `(linkedOfferId, periodKey)` and compatible participation/reward arrives (and handles out-of-order
    /// arrival of an earlier stage after delivery). Ambiguous multi-candidate matches stay open conservatively.
    private static func reconcileRewardLifecycle(
        for persisted: inout [EntitlementRecord],
        in db: Database,
        now: String
    ) throws {
        var indexById: [String: Int] = [:]
        for idx in persisted.indices {
            indexById[persisted[idx].id] = idx
        }

        struct ScopeKey: Hashable {
            let offerId: String
            let periodKey: String
        }
        var grouped: [ScopeKey: [EntitlementRecord]] = [:]
        for rec in persisted where rec.deletedAt == nil {
            guard rec.family == .voucherInstance || rec.family == .recurringClaimRight,
                  let offerId = nonEmpty(rec.linkedOfferId),
                  let periodKey = nonEmpty(rec.periodKey) else {
                continue
            }
            grouped[ScopeKey(offerId: offerId, periodKey: periodKey), default: []].append(rec)
        }

        for (scope, scopeRecords) in grouped {
            var allScopeRows = try EntitlementRecord
                .filter(
                    Column("deleted_at") == nil
                        && Column("linked_offer_id") == scope.offerId
                        && Column("period_key") == scope.periodKey
                        && [WalletFamily.voucherInstance.rawValue, WalletFamily.recurringClaimRight.rawValue].contains(Column("family"))
                )
                .fetchAll(db)

            func saveUpdated(_ rec: EntitlementRecord) throws {
                try rec.update(db)
                if let rowIdx = allScopeRows.firstIndex(where: { $0.id == rec.id }) {
                    allScopeRows[rowIdx] = rec
                }
                if let resIdx = indexById[rec.id] {
                    persisted[resIdx] = rec
                }
            }

            func linkFulfillment(prior: inout EntitlementRecord, by fulfillingBatch: [EntitlementRecord]) throws {
                prior.state = .fulfilled
                var priorMeta = prior.rewardMetadata
                priorMeta.fulfilledByIds = Array(Set((priorMeta.fulfilledByIds ?? []) + fulfillingBatch.map(\.id))).sorted()
                prior.rewardMetadata = priorMeta
                prior.systemUpdatedAt = now
                prior.syncDirty = true
                prior.localRevision += 1
                try saveUpdated(prior)

                for item in fulfillingBatch {
                    guard var later = allScopeRows.first(where: { $0.id == item.id }) else { continue }
                    var laterMeta = later.rewardMetadata
                    laterMeta.fulfillsIds = Array(Set((laterMeta.fulfillsIds ?? []) + [prior.id])).sorted()
                    later.rewardMetadata = laterMeta
                    later.systemUpdatedAt = now
                    later.syncDirty = true
                    later.localRevision += 1
                    try saveUpdated(later)
                }
            }

            // 1. Forward closure: promised closes claimable; delivered (available/credited) closes promised & claimable.
            struct BatchGroupKey: Hashable {
                let stage: String
                let batchID: String
                let participationId: String?
                let rewardKind: RewardKind?
            }
            var forwardBatches: [BatchGroupKey: [EntitlementRecord]] = [:]
            for rec in scopeRecords where rec.state == .promised || rec.state == .available || rec.state == .credited {
                let key = BatchGroupKey(
                    stage: rec.state == .promised ? "promised" : "delivered",
                    batchID: nonEmpty(rec.issuanceBatchId) ?? rec.id,
                    participationId: nonEmpty(rec.linkedParticipationId),
                    rewardKind: inferredRewardKind(for: rec)
                )
                forwardBatches[key, default: []].append(rec)
            }

            for (batchKey, rawBatch) in forwardBatches {
                let batchIds = Set(rawBatch.map(\.id))
                let priorStates: [EntitlementState] = batchKey.stage == "promised" ? [.claimable] : [.promised, .claimable]
                for priorState in priorStates {
                    let candidates = filterLifecycleCandidates(
                        from: allScopeRows,
                        targetState: priorState,
                        excluding: batchIds,
                        participationId: batchKey.participationId,
                        rewardKind: batchKey.rewardKind
                    )
                    for var prior in selectUnambiguousStageMatches(candidates: candidates, for: rawBatch) {
                        try linkFulfillment(prior: &prior, by: rawBatch)
                    }
                }
            }

            // 2. Out-of-order reverse closure: an earlier claimable/promised arriving after a matching later stage.
            for rec in scopeRecords where rec.state == .claimable || rec.state == .promised {
                guard var current = allScopeRows.first(where: { $0.id == rec.id }),
                      current.state == .claimable || current.state == .promised,
                      current.userFieldTimestamps["state"] == nil else {
                    continue
                }
                let laterStates: Set<EntitlementState> = current.state == .claimable
                    ? [.promised, .available, .used, .credited]
                    : [.available, .used, .credited]
                let currentClock = FieldClock.key(current.createdAt)
                let currentPart = nonEmpty(current.linkedParticipationId)
                let currentKind = inferredRewardKind(for: current)

                let laterCandidates = allScopeRows.filter { cand in
                    cand.id != current.id
                        && cand.deletedAt == nil
                        && laterStates.contains(cand.state)
                        && FieldClock.key(cand.createdAt) >= currentClock
                        && (currentPart != nil ? (nonEmpty(cand.linkedParticipationId) == nil || nonEmpty(cand.linkedParticipationId) == currentPart) : nonEmpty(cand.linkedParticipationId) == nil)
                        && rewardKindCompatible(inferredRewardKind(for: cand), currentKind)
                }
                guard !laterCandidates.isEmpty else { continue }

                var groupedLater: [String: [EntitlementRecord]] = [:]
                for cand in laterCandidates {
                    let key = nonEmpty(cand.issuanceBatchId) ?? cand.id
                    groupedLater[key, default: []].append(cand)
                }
                let matchingBatches = groupedLater.values.filter { batch in
                    !selectUnambiguousStageMatches(candidates: [current], for: batch).isEmpty
                }
                guard matchingBatches.count == 1, let fulfillingBatch = matchingBatches.first else {
                    continue
                }
                try linkFulfillment(prior: &current, by: fulfillingBatch)
            }
        }
    }

    private static func filterLifecycleCandidates(
        from allScopeRows: [EntitlementRecord],
        targetState: EntitlementState,
        excluding excludedIds: Set<String>,
        participationId: String?,
        rewardKind: RewardKind?
    ) -> [EntitlementRecord] {
        let base = allScopeRows.filter { cand in
            cand.deletedAt == nil
                && cand.state == targetState
                && !excludedIds.contains(cand.id)
                && cand.userFieldTimestamps["state"] == nil
                && rewardKindCompatible(inferredRewardKind(for: cand), rewardKind)
        }
        guard !base.isEmpty else { return [] }

        if let participationId {
            let exact = base.filter { nonEmpty($0.linkedParticipationId) == participationId }
            return exact.isEmpty ? base.filter { nonEmpty($0.linkedParticipationId) == nil } : exact
        }
        return base.filter { nonEmpty($0.linkedParticipationId) == nil }
    }

    private static func rewardKindCompatible(_ lhs: RewardKind?, _ rhs: RewardKind?) -> Bool {
        guard let lhs, let rhs else { return true }
        return lhs == rhs
    }

    private static func inferredRewardKind(for record: EntitlementRecord) -> RewardKind? {
        if record.state == .credited || record.rewardMetadata.rewardKind == .cashCredit {
            return .cashCredit
        }
        if let explicit = record.rewardMetadata.rewardKind { return explicit }
        if record.family == .voucherInstance && record.credentialCode != nil { return .voucher }
        return nil
    }

    private static func inferredAmount(for record: EntitlementRecord) -> (minorUnits: Int64, unit: MeasureUnit)? {
        if let minor = record.rewardMetadata.amountMinorUnits, let unit = record.rewardMetadata.amountUnit {
            return (minor, unit)
        }
        let s = record.valueDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let parsers: [(prefix: String, suffix: String, unit: MeasureUnit)] = [
            ("HK$", "", .hkd), ("¥", "", .cny), ("$", "", .usd),
            ("", "次", .count), ("", "点", .points), ("", "里程", .miles), ("", "%", .percent),
        ]
        for p in parsers {
            let rawNum: String?
            if !p.prefix.isEmpty, s.hasPrefix(p.prefix) {
                rawNum = String(s.dropFirst(p.prefix.count))
            } else if !p.suffix.isEmpty, s.hasSuffix(p.suffix) {
                rawNum = String(s.dropLast(p.suffix.count))
            } else {
                rawNum = nil
            }
            if let num = rawNum?.replacingOccurrences(of: ",", with: ""),
               let dec = Decimal(string: num), dec >= 0 {
                return (ScaledQuantity(decimal: dec, unit: p.unit).minorUnits, p.unit)
            }
        }
        return nil
    }

    private static func selectUnambiguousStageMatches(
        candidates: [EntitlementRecord],
        for batch: [EntitlementRecord]
    ) -> [EntitlementRecord] {
        guard !candidates.isEmpty, !batch.isEmpty else { return [] }

        let batchAmounts = batch.compactMap { inferredAmount(for: $0) }
        let batchSingleAmount: (minorUnits: Int64, unit: MeasureUnit)?
        let batchTotalAmount: (minorUnits: Int64, unit: MeasureUnit)?
        if batchAmounts.count == batch.count,
           let firstUnit = batchAmounts.first?.unit,
           batchAmounts.allSatisfy({ $0.unit == firstUnit }) {
            let distinctMinors = Set(batchAmounts.map(\.minorUnits))
            batchSingleAmount = distinctMinors.count == 1 ? (batchAmounts[0].minorUnits, firstUnit) : nil
            batchTotalAmount = batch.count > 1 ? (batchAmounts.reduce(Int64(0)) { $0 + $1.minorUnits }, firstUnit) : nil
        } else {
            batchSingleAmount = nil
            batchTotalAmount = nil
        }

        let exactMatches = candidates.filter { cand in
            guard let candAmt = inferredAmount(for: cand) else { return false }
            if let single = batchSingleAmount, candAmt.unit == single.unit && candAmt.minorUnits == single.minorUnits {
                return true
            }
            if let total = batchTotalAmount, candAmt.unit == total.unit && candAmt.minorUnits == total.minorUnits {
                return true
            }
            return false
        }

        let matched: [EntitlementRecord]
        if !exactMatches.isEmpty {
            matched = exactMatches
        } else if candidates.count == 1 {
            let only = candidates[0]
            let onlyAmt = inferredAmount(for: only)
            matched = (onlyAmt == nil || (batchSingleAmount == nil && batchTotalAmount == nil)) ? [only] : []
        } else {
            matched = []
        }

        guard !matched.isEmpty else { return [] }
        if matched.count == 1 { return matched }

        // Multiple matches are only unambiguous when they are slots of the exact same issuance batch (e.g. quantity=2 promise).
        let batchIDs = Set(matched.compactMap { nonEmpty($0.issuanceBatchId) })
        if batchIDs.count == 1 && matched.allSatisfy({ nonEmpty($0.issuanceBatchId) != nil }) {
            let sorted = matched.sorted {
                let l = FieldClock.key($0.createdAt), r = FieldClock.key($1.createdAt)
                if l != r { return l < r }
                return $0.id < $1.id
            }
            return Array(sorted.prefix(batch.count))
        }
        return []
    }

    @discardableResult
    public func recordEntitlementUse(
        entitlementId: String,
        entry: EntitlementLogEntry,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard entry.origin == .manualMac || entry.origin == .manualIphone else { throw WriteConflict.invalidQuantity }
            if rec.ledger.contains(where: { $0.mergeKey == entry.mergeKey }) { return rec }
            guard rec.deletedAt == nil, rec.state == .available else { throw WriteConflict.inactive }
            guard entry.kind == .use, entry.deltaMinorUnits < 0, entry.deltaMinorUnits != .min, entry.deletedAt == nil else {
                throw WriteConflict.invalidQuantity
            }
            if rec.family == .voucherInstance, entry.unit != .count || entry.deltaMinorUnits != -100 {
                throw WriteConflict.invalidQuantity
            }
            if rec.family == .allowancePool {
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
                rec.userFieldTimestamps["state"] = FieldClock.next(now, after: rec.userFieldTimestamps["state"])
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
        basedOn base: EntitlementRecord,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            guard checkpoint.kind == .calibration,
                  checkpoint.origin == .manualMac || checkpoint.origin == .manualIphone,
                  checkpoint.deltaMinorUnits >= 0, checkpoint.deletedAt == nil else { throw WriteConflict.invalidQuantity }
            if rec.ledger.contains(where: { $0.mergeKey == checkpoint.mergeKey }) { return rec }
            guard base.id == rec.id, base.logs == rec.logs, base.buckets == rec.buckets else {
                throw WriteConflict.stale("balance")
            }
            if let balance = BalanceCalculator.remainingBalance(from: rec.logs), balance.unit != checkpoint.unit {
                throw WriteConflict.invalidQuantity
            }
            rec.logs = SyncMergeRules.mergeEntitlementLogs(rec.logs, [checkpoint])
            if let sid = checkpoint.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if rec.family == .pointsMilesAccount {
                let prior = FieldClock.latest(rec.airlineMetadata.calibratedAt, rec.airlineMetadata.redeemableVerifiedAt)
                rec.airlineMetadata.calibratedAt = FieldClock.next(now, after: prior)
                rec.airlineMetadata.redeemableBatchesPendingVerification = true
            }
            // Manual balance calibration only appends a ledger entry (and updates the airline calibration clock);
            // never advance `systemUpdatedAt`, or stale system-owned fields would overwrite newer peer updates.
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
            let deletedKind = logs[idx].kind
            logs[idx].deletedAt = now
            rec.ledger = logs
            let previous = rec.state
            rec.reconcileVoucherState()
            if rec.state != previous {
                rec.userFieldTimestamps["state"] = FieldClock.next(now, after: rec.userFieldTimestamps["state"])
            }
            if deletedKind == .calibration {
                Self.reconcileAirlineCalibrationMetadata(&rec)
            }
            rec.syncDirty = true
            rec.localRevision += 1
            try rec.update(db)
            return rec
        }
    }

    /// Reconciles `airlineMetadata.calibratedAt` and `redeemableBatchesPendingVerification` from the
    /// entitlement's tombstone-preserving `.calibration` ledger entries without altering official
    /// observation timestamps, `sessionNeedsReauth`, or buckets.
    static func reconcileAirlineCalibrationMetadata(_ entitlement: inout EntitlementRecord) {
        guard entitlement.family == .pointsMilesAccount else { return }
        let calibrations = entitlement.ledger.filter { $0.kind == .calibration }
        guard calibrations.contains(where: { $0.deletedAt != nil }) else { return }

        var metadata = entitlement.airlineMetadata
        let activeCalibrations = calibrations.filter { $0.deletedAt == nil }
        if let latestActive = activeCalibrations.max(by: EntitlementLogEntry.chronological) {
            metadata.calibratedAt = latestActive.effectiveAt
            metadata.redeemableBatchesPendingVerification =
                FieldClock.key(latestActive.effectiveAt) >= FieldClock.key(metadata.redeemableVerifiedAt)
        } else {
            metadata.calibratedAt = nil
            metadata.redeemableBatchesPendingVerification = false
        }
        entitlement.airlineMetadata = metadata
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
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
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
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            let merged = SyncMergeRules.mergeAttachments(rec.attachments, [attachment])
            guard merged != rec.attachments else { return rec }
            rec.attachments = merged
            rec.syncDirty = true
            rec.localRevision += 1
            try rec.update(db)

            try LocalKVStore.queueAssets([attachment], in: db, now: now)
            return rec
        }
    }
}
