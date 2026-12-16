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
            let quota = offer.planningRules?.periodQuota
            let quotaIndex: CalendarPlanner.QuotaIndex
            if let quota {
                let scopePeriods = try ParticipationRecord
                    .filter(Column("offer_id") == offer.id && Column("subject_holding_id") == rec.subjectHoldingId)
                    .fetchAll(db)
                quotaIndex = CalendarPlanner.QuotaIndex(
                    participations: scopePeriods,
                    periodsByOfferID: [offer.id: quota.period]
                )
            } else {
                quotaIndex = CalendarPlanner.QuotaIndex(participations: [], periodsByOfferID: [:])
            }
            let slotDay = CivilDate(isoString: String(identity.slotKey.prefix(10)))
            if (identity.kind == .timedDrop || identity.kind == .enrollmentWindow || identity.kind == .campaignDeadline),
               let quota,
               status != .notEnrolled {
                guard !quotaIndex.isExhausted(for: rec, quota: quota, on: slotDay) else {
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
                offers: [offer], participations: [rec], holdings: try HoldingRecord.filter(Column("active") == true).fetchAll(db),
                profile: try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) ?? UserProfileRecord(),
                from: max(start, instant), to: end, includeInactiveStates: true, quotaIndex: quotaIndex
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
            let trimmedAction = useActionId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let offer = try OfferRecord.fetchOne(db, key: offerId), !trimmedAction.isEmpty else {
                throw WriteConflict.inactive
            }
            let parsedInput = ParticipationRecord.parseQuotaUse(trimmedAction)
            let quota = offer.planningRules?.periodQuota?.period
            var day = occurredOn ?? parsedInput.occurredOn
            if day == nil && (quota == .daily || quota == .weekly) {
                day = ISO8601Timestamp.civilDate(from: now, timeZoneIdentifier: CalendarPlanner.governingTimeZone(for: offer).identifier)
                guard day != nil else { throw WriteConflict.invalidQuantity }
            }
            if let day {
                guard ParticipationRecord.isValidCalendarDate(day) else { throw WriteConflict.invalidQuantity }
                if let bounds = CalendarPlanner.periodBounds(for: periodKey), day < bounds.start || day > bounds.end {
                    throw WriteConflict.stale("quota_period")
                }
            }
            let storedID = ParticipationRecord.QuotaUse(actionId: parsedInput.actionId, occurredOn: day).encoded
            return try Self.upsertParticipation(offerId: offerId, periodKey: periodKey, subjectHoldingId: subjectHoldingId,
                                                now: now, in: db) { rec in
                guard rec.trackingEnabled else { throw WriteConflict.inactive }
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
            rec.appendProgress(snapshot)
        }
    }

    @discardableResult
    static func applyOfficialProgress(
        offerId: String, periodKey: String, subjectHoldingId: String? = nil,
        snapshot: ProgressSnapshot, now: String, in db: Database
    ) throws -> ParticipationRecord {
        guard snapshot.origin == .official, snapshot.deletedAt == nil else { throw WriteConflict.invalidQuantity }
        return try upsertParticipation(offerId: offerId, periodKey: periodKey, subjectHoldingId: subjectHoldingId,
                                       now: now, in: db) { $0.appendProgress(snapshot) }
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
            if meta.amountMinorUnits == nil && meta.amountUnit == nil,
               let minor = incMeta.amountMinorUnits, let unit = incMeta.amountUnit {
                meta.amountMinorUnits = minor
                meta.amountUnit = unit
            }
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

    /// Re-evaluate only the affected campaign periods. An automatic closure is reversible;
    /// personal decisions and links outside the scope are not. Never infer a stage from an ID.
    private static func reconcileRewardLifecycle(
        for persisted: inout [EntitlementRecord], in db: Database, now: String
    ) throws {
        struct Scope: Hashable { let offer: String; let period: String }
        let scopes = Set(persisted.compactMap { row -> Scope? in
            guard row.deletedAt == nil, row.family == .voucherInstance || row.family == .recurringClaimRight,
                  let offer = nonEmpty(row.linkedOfferId), let period = nonEmpty(row.periodKey) else { return nil }
            return Scope(offer: offer, period: period)
        })
        var changed: [String: EntitlementRecord] = [:]
        for scope in scopes {
            let rows = try EntitlementRecord.filter(
                Column("deleted_at") == nil && Column("linked_offer_id") == scope.offer
                    && Column("period_key") == scope.period
                    && [WalletFamily.voucherInstance.rawValue, WalletFamily.recurringClaimRight.rawValue].contains(Column("family"))
            ).fetchAll(db)
            var metadata: [String: RewardMetadata] = [:]
            let evidence = rows.map { row in
                let meta = row.rewardMetadata
                metadata[row.id] = meta
                return Reward(row, metadata: meta)
            }.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
            let adjustable = Set(evidence.filter { item in
                item.canClose && (metadata[item.id]?.fulfilledByIds ?? []).allSatisfy { metadata[$0] != nil }
            }.map(\.id))
            guard !adjustable.isEmpty else { continue }

            var closedBy: [String: [String]] = [:]
            var fulfills: [String: [String]] = [:]
            var reserved = Set<String>()
            for (id, meta) in metadata {
                if !adjustable.contains(id) { reserved.formUnion(meta.fulfilledByIds ?? []) }
                let fixed = (meta.fulfillsIds ?? []).filter { !adjustable.contains($0) }
                if !fixed.isEmpty { fulfills[id] = fixed }
            }

            // A promise may fulfill a claim and itself be fulfilled by a delivery. A delivery
            // consumed by a promise cannot also settle a second, unrelated claim.
            func allocate(from stage: EntitlementState, to prior: EntitlementState) {
                let rights = evidence.filter { $0.stage == prior && adjustable.contains($0.id) && closedBy[$0.id] == nil }
                guard !rights.isEmpty else { return }
                let available = evidence.filter { $0.stage == stage && fulfills[$0.id] == nil && !reserved.contains($0.id) }
                let batches = Dictionary(grouping: available, by: \.batch).values.sorted {
                    ($0[0].time, $0[0].id) < ($1[0].time, $1[0].id)
                }
                // Prefer exact participation before considering an earlier, unscoped receipt.
                for fallback in [false, true] {
                    for batch in batches {
                        let items = batch.filter { fulfills[$0.id] == nil }
                        guard let first = items.first, !fallback || first.batch.participation != nil else { continue }
                        let candidates = rights.filter { right in
                            guard closedBy[right.id] == nil, first.canFulfill(right) else { return false }
                            if !fallback { return first.batch.participation == right.batch.participation }
                            guard right.batch.participation == nil else { return false }
                            return !available.contains { other in
                                other.batch.participation != nil && other.batch.participation != first.batch.participation
                                    && fulfills[other.id] == nil && other.canFulfill(right)
                            }
                        }
                        for (right, deliveries) in Reward.match(items, to: candidates) {
                            closedBy[right.id] = deliveries.map(\.id).sorted()
                            for item in deliveries { fulfills[item.id] = [right.id] }
                        }
                    }
                }
            }
            allocate(from: .promised, to: .claimable)
            allocate(from: .available, to: .promised)
            allocate(from: .available, to: .claimable)

            for var row in rows {
                guard var meta = metadata[row.id] else { continue }
                let oldState = row.state
                if adjustable.contains(row.id) {
                    let original = meta.fulfilledFrom ?? row.state
                    meta.fulfilledByIds = closedBy[row.id]
                    meta.fulfilledFrom = closedBy[row.id] == nil ? nil : original
                    row.state = meta.fulfilledFrom == nil ? original : .fulfilled
                }
                meta.fulfillsIds = fulfills[row.id]
                guard row.state != oldState || meta != metadata[row.id] else { continue }
                row.rewardMetadata = meta
                row.systemUpdatedAt = FieldClock.latest(row.systemUpdatedAt, now)
                row.syncDirty = true
                row.localRevision += 1
                try row.update(db)
                changed[row.id] = row
            }
        }
        for i in persisted.indices {
            if let row = changed[persisted[i].id] { persisted[i] = row }
        }
    }

    /// Small, decoded view of the evidence needed to match rewards; no display strings.
    private struct Reward {
        struct Batch: Hashable {
            let id: String
            let participation: String?
            let holdings: Set<String>
            let kind: RewardKind?
        }
        let id: String
        let time: String
        let batch: Batch
        let stage: EntitlementState
        let amount: ScaledQuantity?
        let canClose: Bool

        init(_ row: EntitlementRecord, metadata: RewardMetadata) {
            id = row.id
            time = FieldClock.key(row.createdAt)
            let kind = row.state == .credited ? .cashCredit : metadata.rewardKind ?? (row.credentialCode == nil ? nil : .voucher)
            batch = Batch(id: nonEmpty(row.issuanceBatchId) ?? row.id, participation: nonEmpty(row.linkedParticipationId),
                          holdings: Set(row.linkedHoldingIds), kind: kind)
            switch row.state {
            case .used, .credited: stage = .available // Delivered, not necessarily redeemable.
            case .fulfilled: stage = metadata.fulfilledFrom ?? .fulfilled
            default: stage = row.state
            }
            canClose = (stage == .promised || stage == .claimable) && row.userFieldTimestamps["state"] == nil
            if let value = metadata.amountMinorUnits, value >= 0, let unit = metadata.amountUnit {
                amount = ScaledQuantity(minorUnits: value, unit: unit)
            } else { amount = nil }
        }

        func canFulfill(_ right: Reward) -> Bool {
            time >= right.time && (batch.kind == nil || right.batch.kind == nil || batch.kind == right.batch.kind)
                && (right.batch.holdings.isEmpty || !batch.holdings.isDisjoint(with: right.batch.holdings))
        }

        static func match(_ items: [Reward], to rights: [Reward]) -> [(Reward, [Reward])] {
            guard !rights.isEmpty else { return [] }
            // Slots from one issuance are interchangeable. Separate matching notices are ambiguous.
            func unique(_ candidates: [Reward]) -> Reward? {
                guard let first = candidates.first, candidates.allSatisfy({ $0.batch == first.batch }) else { return nil }
                return first
            }
            // A split award can settle ONE right, only when there is no competing per-item match.
            if items.count > 1, let unit = items.first?.amount?.unit {
                var total: Int64 = 0
                var comparable = true
                for item in items {
                    guard let value = item.amount, value.unit == unit,
                          value.minorUnits <= Int64.max - total else { comparable = false; break }
                    total += value.minorUnits
                }
                if comparable {
                    let split = rights.filter { $0.amount == ScaledQuantity(minorUnits: total, unit: unit) }
                    if !split.isEmpty {
                        guard let right = unique(split), !rights.contains(where: { candidate in
                            items.contains { $0.amount == candidate.amount }
                        }) else { return [] }
                        return [(right, items)]
                    }
                }
            }
            var remaining = rights
            var matches: [(Reward, [Reward])] = []
            for item in items.filter({ $0.amount != nil }) + items.filter({ $0.amount == nil }) {
                let exact = remaining.filter { $0.amount == item.amount }
                let pool = item.amount == nil || remaining.allSatisfy({ $0.amount == nil }) ? remaining : exact
                guard let right = unique(pool) else { continue }
                matches.append((right, [item]))
                remaining.removeAll { $0.id == right.id }
            }
            return matches
        }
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
