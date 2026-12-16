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

    struct NotificationSnapshot: Sendable {
        let offers: [OfferRecord]
        let participations: [ParticipationRecord]
        let entitlements: [EntitlementRecord]
        let holdings: [HoldingRecord]
        let profile: UserProfileRecord
    }

    /// Reads all 5 tables inside a single consistent SQLite snapshot for notification reconciliation.
    func fetchNotificationSnapshot() throws -> NotificationSnapshot {
        try db.read { db in
            let offers = try OfferRecord
                .filter(Column("deleted_at") == nil)
                .order(Column("published_at").desc)
                .fetchAll(db)
            let participations = try ParticipationRecord
                .order(Column("period_key").desc, Column("created_at").desc)
                .fetchAll(db)
            let rawEntitlements = try EntitlementRecord
                .filter(Column("deleted_at") == nil)
                .order(Column("expires_at").ascNullsLast, Column("created_at").desc)
                .fetchAll(db)
            let entitlements = Self.sortProjectedEntitlements(Self.projectVoucherGroups(rawEntitlements))
            let holdings = try HoldingRecord
                .filter(Column("active") == true)
                .order(Column("canonical_institution"), Column("name"))
                .fetchAll(db)
            let profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) ?? UserProfileRecord()
            return NotificationSnapshot(
                offers: offers,
                participations: participations,
                entitlements: entitlements,
                holdings: holdings,
                profile: profile
            )
        }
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
        quietStartHour: Int? = nil,
        quietEndHour: Int? = nil,
        daytimeReminderHour: Int? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> UserProfileRecord {
        try db.write { db in
            var profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID)
                ?? UserProfileRecord(updatedAt: now)

            if let v = catalogInitialized {
                profile.catalogInitialized = v
            }
            if let v = quietStartHour {
                profile.quietStartHour = max(0, min(23, v))
            }
            if let v = quietEndHour {
                profile.quietEndHour = max(0, min(23, v))
            }
            if let daytimeReminderHour {
                profile.daytimeReminderHour = max(0, min(23, daytimeReminderHour))
            }
            profile.updatedAt = now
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
                try current.update(db)
                return current
            }
            guard base == nil else { throw WriteConflict.inactive }
            var rec = draft
            rec.canonicalInstitution = IssuerRegistry.canonicalName(for: rec.institution)
            rec.updatedAt = now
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
        }
    }

    /// Remove relationships, never the owned balance or the immutable participation scope.
    static func unlinkDeletedHolding(
        _ id: String,
        in db: Database,
        now: String
    ) throws {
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
        _ item: inout EntitlementRecord,
        holdingId: String,
        linked: Bool,
        in db: Database,
        now: String
    ) throws {
        var members = Set(item.linkedHoldingIds)
        guard linked || members.contains(holdingId) else { return }
        if linked { members.insert(holdingId) } else { members.remove(holdingId) }
        let key = "link:" + holdingId
        item.linkedHoldingIds = members.sorted()
        item.userFieldTimestamps[key] = FieldClock.next(now, after: item.userFieldTimestamps[key])
        if item.family == .allowancePool {
            item.allowancePoolEligibility = .limitedToLinkedHoldings
            if linked {
                item.userFieldTimestamps["allowance_eligibility"] = FieldClock.next(
                    now,
                    after: FieldClock.latest(
                        item.userFieldTimestamps["allowance_eligibility"],
                        item.userFieldTimestamps[key]
                    )
                )
            }
        }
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
            guard !rec.trackingEnabled || rec.userFieldTimestamps["explicit_join"] == nil else { return }
            rec.trackingEnabled = true
            rec.reminderLevel = reminderLevel
            var ts = rec.userFieldTimestamps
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
            let plans = try ParticipationRecord.filter(Column("offer_id") == offer.id).fetchAll(db)
            let latestOfferClock = FieldClock.latest(
                FieldClock.latest(offer.effectiveTrackingStoppedAt, offer.effectiveTrackingJoinedAt),
                offer.userFieldTimestamps["tracked_at"]
            )
            let latestPlanClock = plans.compactMap(\.latestPlanClock).reduce(nil as String?, FieldClock.latest)
            let stopTS = FieldClock.next(now, after: FieldClock.latest(latestOfferClock, latestPlanClock))
            offer.applyCanonicalTrackingState(
                joinedAt: offer.effectiveTrackingJoinedAt,
                stoppedAt: stopTS,
                autoTrackedAt: offer.effectiveAutoTrackedAt,
                autoTrackClearedAt: offer.autoTrackClearedAt
            )
            try offer.update(db)
            try Self.reconcileCampaignTracking(offer, in: db)
        }
    }

    static func participationSurvivesStop(
        _ rec: ParticipationRecord,
        stoppedAt: String,
        resumedAt: String?
    ) -> Bool {
        if let childExplicitJoin = rec.userFieldTimestamps["explicit_join"],
           FieldClock.key(childExplicitJoin) > FieldClock.key(stoppedAt) {
            return true
        }
        guard rec.trackingEnabled else { return false }
        let childAutoTrack = rec.userFieldTimestamps["auto_tracked_at"]
        let childManualTrack = rec.userFieldTimestamps["tracking_enabled"]
        if let postStopTrack = FieldClock.latest(childAutoTrack, childManualTrack),
           FieldClock.key(postStopTrack) > FieldClock.key(stoppedAt) {
            if let campaignJoin = rec.userFieldTimestamps["campaign_join_at"],
               FieldClock.key(campaignJoin) > FieldClock.key(stoppedAt),
               FieldClock.key(postStopTrack) >= FieldClock.key(campaignJoin) {
                return true
            }
            if let resumedAt,
               FieldClock.key(postStopTrack) > FieldClock.key(resumedAt) {
                return true
            }
        }
        return false
    }

    /// Reconciles campaign-level and period-level tracking so parent and children stay consistent.
    /// A strictly later explicit join resumes the campaign and only its chosen period; ties resolve to stop.
    static func reconcileCampaignTracking(
        _ initialOffer: OfferRecord,
        in db: Database
    ) throws {
        var offer = initialOffer
        let plans = try ParticipationRecord.filter(Column("offer_id") == offer.id).fetchAll(db)

        let currentStoppedAt = offer.effectiveTrackingStoppedAt
        let earliestPostStopChildJoin = FieldClock.earliest(
            plans.compactMap { rec -> String? in
                let join: String?
                if let explicit = rec.userFieldTimestamps["explicit_join"] {
                    join = explicit
                } else if rec.trackingEnabled, let campaignJoin = rec.userFieldTimestamps["campaign_join_at"] {
                    join = campaignJoin
                } else {
                    join = nil
                }
                guard let join else { return nil }
                return (currentStoppedAt == nil || FieldClock.key(join) > FieldClock.key(currentStoppedAt)) ? join : nil
            }
        )
        if offer.campaignTrackingState.explicitJoin == nil, let promoteJoin = earliestPostStopChildJoin {
            let offerBefore = offer
            offer.applyCanonicalTrackingState(
                joinedAt: promoteJoin,
                stoppedAt: currentStoppedAt,
                autoTrackedAt: offer.effectiveAutoTrackedAt,
                autoTrackClearedAt: offer.autoTrackClearedAt
            )
            if offer != offerBefore {
                try offer.update(db)
            }
        }

        guard let stoppedAt = offer.effectiveTrackingStoppedAt else { return }
        let campaignResumedAt: String?
        if case .explicitlyTracked(let since) = offer.campaignTrackingState {
            campaignResumedAt = earliestPostStopChildJoin.map { FieldClock.earliest(since, $0) } ?? since
        } else {
            campaignResumedAt = nil
        }

        for var rec in plans {
            if Self.participationSurvivesStop(rec, stoppedAt: stoppedAt, resumedAt: campaignResumedAt) {
                continue
            }
            let old = rec
            rec.trackingEnabled = false
            rec.reminderLevel = .off
            if let date = ISO8601Timestamp.date(from: stoppedAt) {
                rec.clearUnexecutedPersonalReminders(after: date, now: stoppedAt)
            }
            var ts = rec.userFieldTimestamps
            for key in ["tracking_enabled", "reminder_level"] {
                if ts[key] == nil || FieldClock.key(ts[key]) < FieldClock.key(stoppedAt) {
                    ts[key] = stoppedAt
                }
            }
            rec.userFieldTimestamps = ts
            guard old != rec else { continue }
            try rec.update(db)
        }
    }

    /// Reverts automatic tracking added by a single enrollment confirmation back to untracked
    /// without marking either the participation or campaign as explicitly stopped.
    static func revertAutomaticTracking(
        for row: inout ParticipationRecord,
        confirmed: ParticipationRecord,
        previous: ParticipationRecord?,
        offer: inout OfferRecord,
        previousOfferTrackedAt: String?,
        now: String,
        in db: Database
    ) throws {
        guard row.trackingEnabled && previous?.trackingEnabled != true else { return }
        guard row.reminderLevel == confirmed.reminderLevel,
              row.personalReminders == confirmed.personalReminders,
              row.logs == confirmed.logs,
              row.userFieldTimestamps["tracking_enabled"] == nil,
              row.userFieldTimestamps["explicit_join"] == nil,
              row.userFieldTimestamps["tracking_enabled"] == confirmed.userFieldTimestamps["tracking_enabled"],
              row.userFieldTimestamps["explicit_join"] == confirmed.userFieldTimestamps["explicit_join"],
              row.userFieldTimestamps["auto_tracked_at"] == confirmed.userFieldTimestamps["auto_tracked_at"]
        else { throw WriteConflict.stale("tracking") }

        row.trackingEnabled = false
        var rowTS = row.userFieldTimestamps
        rowTS["auto_track_cleared_at"] = FieldClock.next(
            now,
            after: FieldClock.latest(rowTS["auto_tracked_at"], rowTS["auto_track_cleared_at"])
        )
        row.userFieldTimestamps = rowTS

        let others = try ParticipationRecord
            .filter(Column("offer_id") == offer.id && Column("id") != row.id && Column("tracking_enabled") == true)
            .fetchCount(db)
        if others == 0 && previousOfferTrackedAt == nil,
           case .automaticallyTracked = offer.campaignTrackingState {
            offer.clearAutomaticTracking(now: now)
            try offer.update(db)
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
            rec.setEnrollmentSource(sourceId, present: true, now: now)
            guard rec.enrollmentState != .skipped,
                  rec.enrollmentState == .enrolled || rec.userFieldTimestamps["enrollment_state"] == nil else { return }
            if let slot {
                let id = OccurrenceIdentity(participationID: rec.id, offerID: offerId, periodKey: periodKey,
                                            kind: .enrollmentWindow, slotKey: slot)
                guard rec.occurrenceState(for: id) == nil else { return }
                rec.setOccurrenceState(.enrolled, for: id, now: now)
            } else {
                rec.enrollmentState = .enrolled
                rec.userFieldTimestamps["enrollment_evidence"] = FieldClock.next(now, after: rec.userFieldTimestamps["enrollment_evidence"])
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
            if identity.kind == .personalReminder {
                guard let pr = rec.personalReminders.first(where: { $0.id == identity.slotKey }),
                      pr == base.personalReminders.first(where: { $0.id == identity.slotKey }),
                      pr.isActive,
                      !CalendarPlanner.isCampaignExplicitlyStopped(offer),
                      rec.enrollmentState != .skipped,
                      let instant = ISO8601Timestamp.date(from: now),
                      let rawFire = ISO8601Timestamp.date(from: pr.fireAt),
                      let prTZ = TimeZone(identifier: pr.timeZone) else {
                    throw WriteConflict.stale(identity.stateKey)
                }
                let holdings = try HoldingRecord.filter(Column("active") == true).fetchAll(db)
                let profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) ?? UserProfileRecord()
                guard CalendarPlanner.evaluateEffectiveFit(offer: offer, holdings: holdings, profile: profile) != .ineligible else {
                    throw WriteConflict.stale(identity.stateKey)
                }
                let cutoff = CalendarPlanner.offerValidityCutoff(for: offer, periodKey: rec.periodKey)
                if let cutoff, instant >= cutoff {
                    throw WriteConflict.stale(identity.stateKey)
                }
                let effectiveCurrent = current?.status ?? .notEnrolled
                let validTransition = effectiveCurrent == .notEnrolled || (status == .notEnrolled && current != nil)
                guard validTransition, pr.isBoundToOccurrence || status != .enrolled else {
                    throw WriteConflict.stale(identity.stateKey)
                }
                if pr.isBoundToOccurrence {
                    guard let finalFire = CalendarPlanner.adjustOrdinaryReminderForQuietHours(
                        fireDate: rawFire,
                        deadline: cutoff,
                        profile: profile,
                        localTimeZone: prTZ
                    ) else {
                        throw WriteConflict.stale(identity.stateKey)
                    }
                    let periodOccurrences = CalendarPlanner.expandParticipationOccurrences(
                        offer: offer,
                        participation: rec,
                        holdings: holdings,
                        profile: profile,
                        anchorDates: [instant, rawFire],
                        localTimeZone: prTZ,
                        quotaIndex: quotaIndex
                    )
                    let isTargetOpen = CalendarPlanner.isPersonalReminderTargetOpen(
                        pr,
                        offer: offer,
                        participation: rec,
                        rawFire: rawFire,
                        finalFire: finalFire,
                        at: instant,
                        periodOccurrences: periodOccurrences,
                        profile: profile,
                        localTimeZone: prTZ,
                        quotaIndex: quotaIndex
                    )
                    guard isTargetOpen else { throw WriteConflict.stale(identity.stateKey) }
                }
                rec.setOccurrenceState(status, for: identity, now: FieldClock.next(now, after: current?.updatedAt))
                try rec.update(db)
                return rec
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
            let holdings: [HoldingRecord]
            let profile: UserProfileRecord
            let quotaIndex: CalendarPlanner.QuotaIndex
            if reminder.isActive {
                holdings = try HoldingRecord.filter(Column("active") == true).fetchAll(db)
                profile = try UserProfileRecord.fetchOne(db, key: UserProfileRecord.defaultID) ?? UserProfileRecord()
                if let quota = offer.planningRules?.periodQuota {
                    let scopePeriods = try ParticipationRecord
                        .filter(Column("offer_id") == offer.id && Column("subject_holding_id") == base.subjectHoldingId)
                        .fetchAll(db)
                    quotaIndex = CalendarPlanner.QuotaIndex(
                        participations: scopePeriods,
                        periodsByOfferID: [offer.id: quota.period]
                    )
                } else {
                    quotaIndex = CalendarPlanner.QuotaIndex(participations: [], periodsByOfferID: [:])
                }
            } else {
                holdings = []
                profile = UserProfileRecord()
                quotaIndex = CalendarPlanner.QuotaIndex(participations: [], periodsByOfferID: [:])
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
                var updated = reminder
                if updated.target == nil {
                    updated.target = previous?.target
                }
                if reminder.isActive {
                    guard !CalendarPlanner.isCampaignExplicitlyStopped(offer),
                          rec.enrollmentState != .skipped else {
                        throw WriteConflict.inactive
                    }
                    guard let fire = ISO8601Timestamp.date(from: reminder.fireAt), let date = ISO8601Timestamp.date(from: now),
                          PersonalReminderTime.isValidFutureInstant(fireDate: fire, now: date, timeZoneIdentifier: reminder.timeZone),
                          let reminderTZ = TimeZone(identifier: reminder.timeZone) else {
                        throw WriteConflict.stale("fire_at")
                    }
                    if let cutoff = CalendarPlanner.offerValidityCutoff(for: offer, periodKey: rec.periodKey),
                       fire >= cutoff || date >= cutoff {
                        throw WriteConflict.stale("fire_at")
                    }
                    let periodOccurrences = CalendarPlanner.expandParticipationOccurrences(
                        offer: offer,
                        participation: rec,
                        holdings: holdings,
                        profile: profile,
                        anchorDates: [date, fire],
                        localTimeZone: reminderTZ,
                        quotaIndex: quotaIndex
                    )
                    if updated.target == nil {
                        updated.target = CalendarPlanner.resolvePersonalReminderTarget(
                            fireDate: fire,
                            offer: offer,
                            participation: rec,
                            periodOccurrences: periodOccurrences,
                            holdings: holdings,
                            profile: profile,
                            localTimeZone: reminderTZ
                        )
                    }
                    if case .occurrence(let stateKey) = updated.target {
                        let trimmedKey = stateKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedKey.isEmpty,
                              let targetOcc = periodOccurrences.first(where: { $0.identity.stateKey == trimmedKey }),
                              targetOcc.effectiveState == .notEnrolled else {
                            throw WriteConflict.stale("personal_reminder")
                        }
                        if let deadline = CalendarPlanner.occurrenceDeadline(for: targetOcc, offer: offer),
                           fire >= deadline {
                            throw WriteConflict.stale("fire_at")
                        }
                        updated.target = .occurrence(stateKey: trimmedKey)
                    }
                }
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
            guard let offer = try OfferRecord.fetchOne(db, key: offerId), offer.deletedAt == nil, !trimmedAction.isEmpty else {
                throw WriteConflict.inactive
            }
            let parsedInput = ParticipationRecord.parseQuotaUse(trimmedAction)
            let quota = offer.planningRules?.periodQuota?.period
            var day = occurredOn ?? parsedInput.occurredOn
            if day == nil,
               let quota,
               CalendarPlanner.requiresExplicitQuotaDate(forPeriodKey: periodKey, period: quota) {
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
            guard let idx = logs.firstIndex(where: { $0.id == snapshotId && $0.deletedAt == nil }) else {
                return rec
            }
            logs[idx].deletedAt = now
            rec.logs = logs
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
            createdAt: now
        )
        let campaignStopped = CalendarPlanner.isCampaignExplicitlyStopped(offer)
        if !explicitJoin, campaignStopped, let stoppedAt = offer.effectiveTrackingStoppedAt {
            guard FieldClock.key(rec.userFieldTimestamps["explicit_join"]) <= FieldClock.key(stoppedAt) else {
                throw WriteConflict.stale("tracking")
            }
            rec.trackingEnabled = false
            rec.reminderLevel = .off
        }
        try mutate(&rec)
        if explicitJoin {
            if rec.trackingEnabled,
               existing?.trackingEnabled != true
                || existing?.userFieldTimestamps["explicit_join"] == nil
                || campaignStopped {
                let prevOfferClock = FieldClock.latest(
                    FieldClock.latest(offer.effectiveTrackingStoppedAt, offer.effectiveTrackingJoinedAt),
                    offer.userFieldTimestamps["tracked_at"]
                )
                let prevRecClock = FieldClock.latest(
                    existing?.userFieldTimestamps["tracking_enabled"],
                    existing?.userFieldTimestamps["explicit_join"]
                )
                let joinTS = FieldClock.next(now, after: FieldClock.latest(prevOfferClock, prevRecClock))
                var recTS = rec.userFieldTimestamps
                recTS["tracking_enabled"] = joinTS
                recTS["explicit_join"] = joinTS
                rec.userFieldTimestamps = recTS
                if offer.campaignTrackingState.explicitJoin == nil {
                    offer.applyCanonicalTrackingState(
                        joinedAt: joinTS,
                        stoppedAt: offer.effectiveTrackingStoppedAt,
                        autoTrackedAt: offer.effectiveAutoTrackedAt,
                        autoTrackClearedAt: offer.autoTrackClearedAt
                    )
                    try offer.update(db)
                }
            }
        } else if rec.trackingEnabled {
            if campaignStopped {
                // A receipt for another period is history, not permission to restart planning.
                rec.trackingEnabled = false
                rec.reminderLevel = .off
            } else {
                let newlyTracked = existing?.trackingEnabled != true
                if newlyTracked && rec.userFieldTimestamps["tracking_enabled"] == nil {
                    let prevRecAuto = FieldClock.latest(
                        FieldClock.latest(
                            existing?.userFieldTimestamps["auto_tracked_at"],
                            existing?.userFieldTimestamps["auto_track_cleared_at"]
                        ),
                        offer.effectiveTrackingJoinedAt
                    )
                    var recTS = rec.userFieldTimestamps
                    recTS["auto_tracked_at"] = FieldClock.next(now, after: prevRecAuto)
                    if let campaignJoin = offer.campaignTrackingState.explicitJoin {
                        recTS["campaign_join_at"] = FieldClock.latest(recTS["campaign_join_at"], campaignJoin)
                    }
                    rec.userFieldTimestamps = recTS
                } else if newlyTracked {
                    var recTS = rec.userFieldTimestamps
                    if let resumedAt = offer.effectiveTrackingJoinedAt,
                       let currentTrackTS = recTS["tracking_enabled"],
                       FieldClock.key(currentTrackTS) <= FieldClock.key(resumedAt) {
                        recTS["tracking_enabled"] = FieldClock.next(now, after: resumedAt)
                    }
                    if let campaignJoin = offer.campaignTrackingState.explicitJoin {
                        recTS["campaign_join_at"] = FieldClock.latest(recTS["campaign_join_at"], campaignJoin)
                    }
                    rec.userFieldTimestamps = recTS
                }
                if offer.effectiveTrackingJoinedAt == nil && (newlyTracked || offer.trackedAt == nil) {
                    let autoTS = FieldClock.next(
                        now,
                        after: FieldClock.latest(offer.effectiveAutoTrackedAt, offer.autoTrackClearedAt)
                    )
                    offer.applyCanonicalTrackingState(
                        joinedAt: nil,
                        stoppedAt: offer.effectiveTrackingStoppedAt,
                        autoTrackedAt: autoTS,
                        autoTrackClearedAt: offer.autoTrackClearedAt
                    )
                    try offer.update(db)
                }
            }
        }
        if rec != existing {
            try rec.save(db)
        }
        return rec
    }

    // MARK: - Entitlements (Deterministic UUIDv5 for AI origin_key)

    public func fetchEntitlement(id: String) throws -> EntitlementRecord? {
        try db.read { db in
            guard let row = try EntitlementRecord.fetchOne(db, key: id) else { return nil }
            return try Self.resolved(row, in: db)
        }
    }

    static func resolved(_ row: EntitlementRecord, in db: Database) throws -> EntitlementRecord {
        guard row.family == .voucherInstance, row.storedCode == nil, row.deletedAt == nil,
              let batch = row.issuanceBatchId else { return row }
        return try resolvedBatches([batch], in: db)[row.id] ?? row
    }

    private static func resolvedBatches(_ batches: Set<String>, in db: Database) throws -> [String: EntitlementRecord] {
        let rows = try EntitlementRecord.filter(batches.contains(Column("issuance_batch_id")) && Column("deleted_at") == nil).fetchAll(db)
        return Dictionary(uniqueKeysWithValues: projectVoucherGroups(rows).map { ($0.id, $0) })
    }

    public func fetchActiveEntitlements() throws -> [EntitlementRecord] {
        try db.read { db in
            let rows = try EntitlementRecord.filter(Column("deleted_at") == nil)
                .order(Column("expires_at").ascNullsLast, Column("created_at").desc).fetchAll(db)
            return Self.sortProjectedEntitlements(Self.projectVoucherGroups(rows))
        }
    }

    private static func sortProjectedEntitlements(_ projected: [EntitlementRecord]) -> [EntitlementRecord] {
        guard projected.contains(where: { $0.voucherView?.expiry != nil }) else { return projected }
        return projected.map { (row: $0, date: $0.expiresAt) }.sorted { a, b in
            if a.date == b.date { return a.row.createdAt > b.row.createdAt }
            guard let lhs = a.date else { return false }
            guard let rhs = b.date else { return true }
            return lhs < rhs
        }.map(\.row)
    }

    /// Projects single-Mac atomic voucher groups replicated across all surviving members.
    /// Does not mutate persisted `storedCode`/`storedExpiry`, usage logs, or wallet counts.
    static func projectVoucherGroups(_ rows: [EntitlementRecord]) -> [EntitlementRecord] {
        let grouped = rows.filter { $0.family == .voucherInstance && $0.deletedAt == nil && $0.metadataJSON.contains("\"voucherGroup\"") }
        guard !grouped.isEmpty else { return rows }
        let positions = Dictionary(uniqueKeysWithValues: rows.indices.map { (rows[$0].id, $0) })
        var bestByMembers: [[String]: (batch: String?, group: RewardMetadata.VoucherGroup)] = [:]
        for row in grouped {
            guard let group = row.rewardMetadata.voucherGroup, !group.members.isEmpty,
                  group.members.contains(row.id) else { continue }
            if let existing = bestByMembers[group.members] {
                if group.revision > existing.group.revision {
                    bestByMembers[group.members] = (row.issuanceBatchId, group)
                }
            } else {
                bestByMembers[group.members] = (row.issuanceBatchId, group)
            }
        }
        var result = rows
        for (members, entry) in bestByMembers {
            let group = entry.group
            let indices = members.compactMap { positions[$0] }
            guard indices.count == members.count, indices.allSatisfy({
                rows[$0].issuanceBatchId == entry.batch && rows[$0].storedCode == nil && rows[$0].deletedAt == nil
            }) else { continue }
            let remaining = group.remaining
            for index in indices {
                let code = group.assignments[rows[index].id]
                let dates = code.flatMap { group.expiriesByCode?[$0] } ?? []
                result[index].voucherView = .init(
                    revision: group.revision,
                    members: group.members,
                    decidedAt: group.decidedAt,
                    code: code,
                    expiry: dates.count == 1 ? dates.first : nil,
                    pairing: code == nil ? remaining : nil
                )
            }
        }
        return result
    }

    enum CredentialMatch: Equatable, Sendable {
        case none
        case unique(EntitlementRecord)
        case ambiguous([EntitlementRecord])

        var candidates: [EntitlementRecord] {
            switch self {
            case .none: []
            case .unique(let row): [row]
            case .ambiguous(let rows): rows
            }
        }
    }

    enum GrantOutcome: Equatable, Sendable {
        case applied(EntitlementRecord)
        case ambiguous([EntitlementRecord])
    }

    private struct CredentialEvidence: OptionSet {
        let rawValue: Int
        static let holding = Self(rawValue: 1 << 0)
        static let participation = Self(rawValue: 1 << 1)
        static let offer = Self(rawValue: 1 << 2)
        static let period = Self(rawValue: 1 << 3)
        static let amount = Self(rawValue: 1 << 4)
    }

    /// Idempotent entitlement grant: AI grants share deterministic `origin_key` and UUIDv5 `id`
    /// so re-running analysis or late attachments never creates duplicate vouchers.
    @discardableResult
    public func grantEntitlements(
        _ records: [EntitlementRecord],
        now: String = ISO8601Timestamp.string()
    ) throws -> [EntitlementRecord] {
        try db.write { db in
            let saved = try Self.grantEntitlements(records, in: db, now: now)
            let batches = Set(saved.compactMap { $0.family == .voucherInstance && $0.storedCode == nil ? $0.issuanceBatchId : nil })
            guard !batches.isEmpty else { return saved }
            let byID = try Self.resolvedBatches(batches, in: db)
            return saved.map { byID[$0.id] ?? $0 }
        }
    }

    static func grantEntitlements(
        _ records: [EntitlementRecord], in db: Database, now: String
    ) throws -> [EntitlementRecord] {
        try grantEntitlementsResolvingAmbiguity(records, in: db, now: now).map { outcome in
            guard case .applied(let row) = outcome else { throw WriteConflict.stale("credential") }
            return row
        }
    }

    /// Grants entitlements one-by-one without rolling back the batch when a record hits an
    /// ambiguous credential match; returns `.ambiguous(candidates)` for that slot while
    /// persisting and reconciling all unambiguous grants.
    static func grantEntitlementsResolvingAmbiguity(
        _ records: [EntitlementRecord],
        in db: Database,
        now: String
    ) throws -> [GrantOutcome] {
        var outcomes: [GrantOutcome] = []
        var appliedRows: [EntitlementRecord] = []
        var appliedIndices: [Int] = []
        outcomes.reserveCapacity(records.count)

        for raw in records {
            var rec = raw
            rec.canonicalIssuer = IssuerRegistry.canonicalName(for: rec.issuer)
            rec.voucherView = nil
            rec.storedCode = nonEmpty(rec.storedCode)
            rec.periodKey = nonEmpty(rec.periodKey)
            if let originKey = rec.originKey, !originKey.isEmpty {
                rec.id = DeterministicUUID.entitlementID(originKey: originKey)
            }
            let outcome = try applySingleGrant(rec, in: db, now: now)
            if case .applied(let saved) = outcome {
                appliedIndices.append(outcomes.count)
                appliedRows.append(saved)
            }
            outcomes.append(outcome)
        }

        if !appliedRows.isEmpty {
            try reconcileRewardLifecycle(for: &appliedRows, in: db, now: now)
            for (idx, row) in zip(appliedIndices, appliedRows) {
                outcomes[idx] = .applied(row)
            }
        }
        return outcomes
    }

    /// Checks whether assigning a late `credentialCode` from `incoming` onto `existing`
    /// conflicts with another compatible voucher under the exact same scope rules as grant matching.
    /// Returns `.none` when legal (e.g., different card or different amount sharing the same code).
    static func lateCredentialMatch(
        applying incoming: EntitlementRecord,
        to existing: EntitlementRecord,
        in db: Database
    ) throws -> CredentialMatch {
        guard existing.userFieldTimestamps["credential_code"] == nil,
              nonEmpty(existing.credentialCode) == nil,
              let code = nonEmpty(incoming.credentialCode) else {
            return .none
        }
        var proposed = existing
        proposed.canonicalIssuer = IssuerRegistry.canonicalName(for: existing.issuer)
        proposed.credentialCode = code
        fillMissingScopeFields(&proposed, from: incoming)
        return try matchCredentialEntitlement(for: proposed, excludingId: existing.id, in: db)
    }

    private static func fillMissingScopeFields(_ target: inout EntitlementRecord, from incoming: EntitlementRecord) {
        if target.linkedOfferId == nil { target.linkedOfferId = nonEmpty(incoming.linkedOfferId) }
        if target.linkedParticipationId == nil { target.linkedParticipationId = nonEmpty(incoming.linkedParticipationId) }
        if target.periodKey == nil { target.periodKey = nonEmpty(incoming.periodKey) }
        if target.linkedHoldingIds.isEmpty, !incoming.linkedHoldingIds.isEmpty {
            let hasHistoricalLinks = target.userFieldTimestamps.keys.contains { $0.hasPrefix("link:") }
            let poolScopeLocked = target.family == .allowancePool
                && (target.userFieldTimestamps["allowance_eligibility"] != nil
                    || target.rewardMetadata.allowanceEligibility != nil)
            if !hasHistoricalLinks && !poolScopeLocked {
                let unblocked = incoming.linkedHoldingIds.compactMap(nonEmpty)
                if !unblocked.isEmpty {
                    target.linkedHoldingIds = Array(Set(unblocked)).sorted()
                }
            }
        }
        if target.family != .pointsMilesAccount {
            var meta = target.rewardMetadata
            let incMeta = incoming.rewardMetadata
            if meta.rewardKind == nil { meta.rewardKind = incMeta.rewardKind }
            if meta.amountMinorUnits == nil && meta.amountUnit == nil,
               let minor = incMeta.amountMinorUnits, let unit = incMeta.amountUnit {
                meta.amountMinorUnits = minor
                meta.amountUnit = unit
                if target.userFieldTimestamps["value_display"] == nil {
                    target.valueDisplay = ScaledQuantity(minorUnits: minor, unit: unit).formattedString
                }
            }
            target.rewardMetadata = meta
        }
    }

    private static func applySingleGrant(
        _ rec: EntitlementRecord,
        in db: Database,
        now: String
    ) throws -> GrantOutcome {
        if let originKey = rec.originKey, !originKey.isEmpty {
            if var existing = try EntitlementRecord.fetchOne(db, key: rec.id)
                ?? EntitlementRecord.filter(Column("origin_key") == originKey).fetchOne(db) {
                if rec.storedCode != nil { existing = try resolved(existing, in: db) }
                switch try lateCredentialMatch(applying: rec, to: existing, in: db) {
                case .none:
                    try mergeGrantedEntitlement(&existing, from: rec, in: db, now: now)
                    return .applied(existing)
                case .unique(let conflict):
                    return .ambiguous([existing, conflict].sorted { $0.id < $1.id })
                case .ambiguous(let conflicts):
                    return .ambiguous(([existing] + conflicts).sorted { $0.id < $1.id })
                }
            }
        }

        switch try matchCredentialEntitlement(for: rec, excludingId: nil, in: db) {
        case .unique(var existing):
            try mergeGrantedEntitlement(&existing, from: rec, in: db, now: now)
            return .applied(existing)
        case .ambiguous(let candidates):
            return .ambiguous(candidates)
        case .none:
            if let retiredMatch = try retiredVoucherGroupHost(for: rec, in: db) {
                return .applied(retiredMatch)
            }
            let inserted = rec
            try inserted.insert(db)
            return .applied(inserted)
        }
    }

    /// Blocks duplicate-SMS resurrection of an explicitly known deleted credential while any
    /// surviving member of the same issuance/campaign group still exists.
    private static func retiredVoucherGroupHost(for rec: EntitlementRecord, in db: Database) throws -> EntitlementRecord? {
        guard rec.family == .voucherInstance, let code = nonEmpty(rec.credentialCode) else { return nil }
        let rows = try EntitlementRecord.fetchAll(db, sql: """
            SELECT * FROM entitlements
            WHERE deleted_at IS NULL AND family = ? AND canonical_issuer = ?
              AND EXISTS (
                  SELECT 1 FROM json_each(metadata_json, '$.voucherGroup.retiredCodes') WHERE value = ?
              )
            """, arguments: [WalletFamily.voucherInstance.rawValue, rec.canonicalIssuer, code])
        return rows.first { row in
            if let b1 = nonEmpty(rec.issuanceBatchId), let b2 = nonEmpty(row.issuanceBatchId), b1 == b2 {
                return true
            }
            if let o1 = nonEmpty(rec.linkedOfferId), let o2 = nonEmpty(row.linkedOfferId) {
                return o1 == o2
            }
            return row.linkedOfferId == nil && rec.linkedOfferId == nil
                && row.title == rec.title && row.valueDisplay == rec.valueDisplay
        }
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// Writes the authoritative voucher group snapshot atomically onto every surviving active member.
    private static func persistVoucherGroup(_ group: RewardMetadata.VoucherGroup, to rows: [EntitlementRecord], in db: Database) throws {
        for var row in rows {
            row.rewardMetadata.voucherGroup = group
            try row.update(db)
        }
    }

    /// Supplements candidate codes and code-specific expiry evidence across all surviving members
    /// without advancing `decidedAt` or resurrecting explicitly retired codes.
    static func supplementVoucherGroup(_ evidence: RewardMetadata.VoucherGroup, in db: Database, now: String) throws {
        guard !evidence.members.isEmpty else { return }
        let rows = try EntitlementRecord.fetchAll(db, keys: evidence.members)
            .filter { $0.deletedAt == nil && $0.family == .voucherInstance && $0.storedCode == nil }
            .sorted { $0.id < $1.id }
        guard rows.count == evidence.members.count else { return }
        let existingGroups = rows.compactMap { $0.rewardMetadata.voucherGroup }
        var current = existingGroups.max(by: { $0.revision < $1.revision }) ?? .init(members: evidence.members.sorted())
        guard current.members == evidence.members.sorted() else { return }
        let before = current
        for code in evidence.codes {
            current.observe(code, expiry: nil)
            for date in evidence.expiriesByCode?[code] ?? [] {
                current.observe(code, expiry: date)
            }
        }
        for (code, dates) in evidence.expiriesByCode ?? [:] {
            for date in dates {
                current.observe(code, expiry: date)
            }
        }
        let allSynced = rows.allSatisfy { $0.rewardMetadata.voucherGroup == current }
        guard current != before || !allSynced else { return }
        if current != before {
            current.revision += 1
        }
        try persistVoucherGroup(current, to: rows, in: db)
    }

    static func mergeGrantedEntitlement(
        _ existing: inout EntitlementRecord,
        from incoming: EntitlementRecord,
        in db: Database,
        now: String
    ) throws {
        let previousParticipationId = nonEmpty(existing.linkedParticipationId)
        existing.ledger = LocalMerge.mergeEntitlementLogs(existing.ledger, incoming.ledger)
        existing.reconcileVoucherState()
        if existing.family == .pointsMilesAccount {
            Self.reconcileAirlineCalibrationMetadata(&existing)
        }
        existing.attachments = LocalMerge.mergeAttachments(existing.attachments, incoming.attachments)
        existing.sourceIds = Array(Set(existing.sourceIds + incoming.sourceIds)).sorted()
        var pendingGroupEvidence: RewardMetadata.VoucherGroup?
        if let view = existing.voucherView, let code = incoming.storedCode {
            guard view.code == code else { throw WriteConflict.stale("credential") }
            if let expiry = incoming.storedExpiry {
                pendingGroupEvidence = RewardMetadata.VoucherGroup(
                    members: view.members,
                    codes: [code],
                    expiriesByCode: [code: [expiry]]
                )
            }
        } else if existing.userFieldTimestamps["expires_at"] == nil, existing.storedExpiry == nil {
            existing.storedExpiry = incoming.storedExpiry
        }
        if existing.userFieldTimestamps["expected_payout_deadline"] == nil, existing.expectedPayoutDeadline == nil {
            existing.expectedPayoutDeadline = incoming.expectedPayoutDeadline
        }
        if existing.voucherView == nil, existing.userFieldTimestamps["credential_code"] == nil, existing.storedCode == nil {
            existing.storedCode = incoming.storedCode
        }
        fillMissingScopeFields(&existing, from: incoming)
        if existing.family != .pointsMilesAccount {
            var meta = existing.rewardMetadata
            let incMeta = incoming.rewardMetadata
            if meta.estimatedPayoutDate == nil { meta.estimatedPayoutDate = incMeta.estimatedPayoutDate }
            if let incBy = incMeta.fulfilledByIds, !incBy.isEmpty {
                meta.fulfilledByIds = Array(Set((meta.fulfilledByIds ?? []) + incBy)).sorted()
            }
            if let incFor = incMeta.fulfillsIds, !incFor.isEmpty {
                meta.fulfillsIds = Array(Set((meta.fulfillsIds ?? []) + incFor)).sorted()
            }
            existing.rewardMetadata = meta
        }
        try existing.update(db)
        if let pendingGroupEvidence {
            try supplementVoucherGroup(pendingGroupEvidence, in: db, now: now)
            if let refreshed = try EntitlementRecord.fetchOne(db, key: existing.id) {
                existing = try Self.resolved(refreshed, in: db)
            }
        }
        if previousParticipationId != nonEmpty(existing.linkedParticipationId) {
            try ReceiptFact.refreshParticipation(for: existing, in: db)
        }
    }

    /// Resolves compatible credential-code voucher candidates using the unique strict evidence-superset rule.
    /// Incomparable candidates (e.g., one matches only holding or offer while another matches only period)
    /// return `.ambiguous` for review instead of ranking by field order.
    static func matchCredentialEntitlement(
        for raw: EntitlementRecord,
        excludingId: String? = nil,
        in db: Database
    ) throws -> CredentialMatch {
        var incoming = raw
        incoming.canonicalIssuer = IssuerRegistry.canonicalName(for: incoming.issuer)
        incoming.credentialCode = nonEmpty(incoming.credentialCode)
        incoming.periodKey = nonEmpty(incoming.periodKey)

        let allowedState = excludingId == nil
            ? incoming.state == .available
            : (incoming.state == .available || incoming.state == .used)
        guard incoming.family == .voucherInstance,
              !incoming.isCashCredit,
              allowedState,
              let code = incoming.credentialCode else {
            return .none
        }

        let incomingHoldings = try effectiveHoldings(for: incoming, in: db)
        let incomingMeta = incoming.rewardMetadata
        let incomingAmount = structuredAmount(incomingMeta)
        let incomingOffer = nonEmpty(incoming.linkedOfferId)
        let incomingPeriod = nonEmpty(incoming.periodKey)
        let incomingPart = nonEmpty(incoming.linkedParticipationId)

        // A manually paired credential belongs to its assigned unit, not necessarily the owner.
        let matches = try EntitlementRecord.fetchAll(db, sql: """
            SELECT * FROM entitlements WHERE canonical_issuer = ? AND family = ? AND
            (credential_code = ? OR id IN (
                SELECT a.key FROM entitlements AS owner, json_each(owner.metadata_json, '$.voucherGroup.assignments') AS a
                WHERE owner.deleted_at IS NULL AND owner.canonical_issuer = ?
                  AND instr(owner.metadata_json, '"voucherGroup"') > 0 AND a.value = ?
            ))
            """, arguments: [incoming.canonicalIssuer, WalletFamily.voucherInstance.rawValue, code, incoming.canonicalIssuer, code])
        let candidates: [(record: EntitlementRecord, evidence: CredentialEvidence)] = try matches
            .compactMap { cand in
                if let excludingId, cand.id == excludingId { return nil }
                guard !cand.isCashCredit,
                      scopeCompatible(cand.linkedOfferId, incomingOffer),
                      scopeCompatible(cand.periodKey, incomingPeriod),
                      scopeCompatible(cand.linkedParticipationId, incomingPart) else {
                    return nil
                }
                let candHoldings = try effectiveHoldings(for: cand, in: db)
                guard holdingsCompatible(candHoldings, incomingHoldings) else { return nil }
                // Never swallow a card-scoped available voucher into an unscoped non-available (e.g. used) voucher.
                if (cand.state != .available && candHoldings.isEmpty && !incomingHoldings.isEmpty)
                    || (incoming.state != .available && incomingHoldings.isEmpty && !candHoldings.isEmpty) {
                    return nil
                }
                let candMeta = cand.rewardMetadata
                if let lhsKind = candMeta.rewardKind, let rhsKind = incomingMeta.rewardKind, lhsKind != rhsKind {
                    return nil
                }
                let candAmount = structuredAmount(candMeta)
                if let lhsAmount = candAmount, let rhsAmount = incomingAmount, lhsAmount != rhsAmount {
                    return nil
                }
                var evidence: CredentialEvidence = []
                if !incomingHoldings.isEmpty && !candHoldings.isEmpty { evidence.insert(.holding) }
                if incomingPart != nil && nonEmpty(cand.linkedParticipationId) != nil { evidence.insert(.participation) }
                if incomingOffer != nil && nonEmpty(cand.linkedOfferId) != nil { evidence.insert(.offer) }
                if incomingPeriod != nil && nonEmpty(cand.periodKey) != nil { evidence.insert(.period) }
                if incomingAmount != nil && candAmount != nil { evidence.insert(.amount) }
                let candidate = try resolved(cand, in: db)
                guard candidate.credentialCode == code else { return nil }
                return (candidate, evidence)
            }

        let active = candidates.filter { $0.record.deletedAt == nil }
        let pool = active.isEmpty ? candidates : active
        guard !pool.isEmpty else { return .none }
        if pool.count == 1 { return .unique(pool[0].record) }

        // Select a candidate only when its matched evidence is a strict superset of every other candidate's.
        let maximal = pool.filter { cand in
            !pool.contains { other in other.evidence.isStrictSuperset(of: cand.evidence) }
        }
        if maximal.count == 1 {
            return .unique(maximal[0].record)
        }
        return .ambiguous(maximal.map(\.record).sorted { $0.id < $1.id })
    }

    private static func scopeCompatible(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs = nonEmpty(lhs), let rhs = nonEmpty(rhs) else { return true }
        return lhs == rhs
    }

    private static func effectiveHoldings(for record: EntitlementRecord, in db: Database) throws -> Set<String> {
        let direct = Set(record.linkedHoldingIds.compactMap(nonEmpty))
        if !direct.isEmpty { return direct }
        if let pid = nonEmpty(record.linkedParticipationId),
           let subject = try ParticipationRecord.fetchOne(db, key: pid)?.subjectHoldingId,
           let normalized = nonEmpty(subject) {
            return [normalized]
        }
        // Preserve historical issuance holding scope after a holding is unlinked or deleted.
        return Set(record.userFieldTimestamps.keys.compactMap { key -> String? in
            guard key.hasPrefix("link:") else { return nil }
            return nonEmpty(String(key.dropFirst("link:".count)))
        })
    }

    private static func holdingsCompatible(_ lhs: Set<String>, _ rhs: Set<String>) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return true }
        return !lhs.isDisjoint(with: rhs)
    }

    private static func structuredAmount(_ meta: RewardMetadata) -> ScaledQuantity? {
        guard let minor = meta.amountMinorUnits, minor >= 0, let unit = meta.amountUnit else { return nil }
        return ScaledQuantity(minorUnits: minor, unit: unit)
    }

    /// Rebind earlier unlinked grants in `(offerId, periodKey)` when a unique compatible
    /// participation exists, then re-evaluate reward lifecycle closure for that scope.
    internal static func reconcileRewards(
        offerId: String, periodKey: String, now: String, in db: Database
    ) throws {
        _ = try reconcileRewardScope(offerId: offerId, periodKey: periodKey, now: now, in: db)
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
            let updated = try reconcileRewardScope(offerId: scope.offer, periodKey: scope.period, now: now, in: db)
            for (id, row) in updated { changed[id] = row }
        }
        for i in persisted.indices {
            if let row = changed[persisted[i].id] { persisted[i] = row }
        }
    }

    private static func reconcileRewardScope(
        offerId: String, periodKey: String, now: String, in db: Database
    ) throws -> [String: EntitlementRecord] {
        guard let offer = nonEmpty(offerId), let period = nonEmpty(periodKey) else { return [:] }
        var rows = try EntitlementRecord.filter(
            Column("deleted_at") == nil && Column("linked_offer_id") == offer
                && Column("period_key") == period
                && [WalletFamily.voucherInstance.rawValue, WalletFamily.recurringClaimRight.rawValue].contains(Column("family"))
        ).fetchAll(db)
        guard !rows.isEmpty else { return [:] }

        let participations = try ParticipationRecord
            .filter(Column("offer_id") == offer && Column("period_key") == period)
            .fetchAll(db)
        var reboundIds = Set<String>()
        if !participations.isEmpty {
            let existingParticipationIds = Set(rows.compactMap { nonEmpty($0.linkedParticipationId) })
            let existingRowHoldings = Set(rows.flatMap { $0.linkedHoldingIds.compactMap(nonEmpty) })
            for i in rows.indices where nonEmpty(rows[i].linkedParticipationId) == nil {
                let rowHoldings = Set(rows[i].linkedHoldingIds.compactMap(nonEmpty))
                let target: ParticipationRecord?
                if !rowHoldings.isEmpty {
                    guard rowHoldings.count == 1, let card = rowHoldings.first else { continue }
                    let matches = participations.filter { nonEmpty($0.subjectHoldingId) == card }
                    target = matches.count == 1 ? matches[0] : nil
                } else if participations.count == 1, let sole = participations.first {
                    guard existingParticipationIds.allSatisfy({ $0 == sole.id }) else { continue }
                    if let subject = nonEmpty(sole.subjectHoldingId) {
                        guard existingRowHoldings.allSatisfy({ $0 == subject }),
                              rows[i].userFieldTimestamps["link:" + subject] == nil else {
                            continue
                        }
                    }
                    target = sole
                } else {
                    target = nil
                }
                guard let target else { continue }
                rows[i].linkedParticipationId = target.id
                if rowHoldings.isEmpty, let subject = nonEmpty(target.subjectHoldingId),
                   rows[i].userFieldTimestamps["link:" + subject] == nil {
                    rows[i].linkedHoldingIds = [subject]
                }
                reboundIds.insert(rows[i].id)
            }
        }

        var metadata: [String: RewardMetadata] = [:]
        let evidence = rows.map { row in
            let meta = row.rewardMetadata
            metadata[row.id] = meta
            return Reward(row, metadata: meta)
        }.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
        let adjustable = Set(evidence.filter { item in
            item.canClose && (metadata[item.id]?.fulfilledByIds ?? []).allSatisfy { metadata[$0] != nil }
        }.map(\.id))

        var closedBy: [String: [String]] = [:]
        var fulfills: [String: [String]] = [:]
        if !adjustable.isEmpty {
            let distinctParticipations = Set(evidence.compactMap(\.batch.participation) + participations.map(\.id))
            let distinctHoldings = Set(
                evidence.flatMap(\.batch.holdings) + participations.compactMap { nonEmpty($0.subjectHoldingId) }
            )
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
                            if right.batch.holdings.isEmpty {
                                guard distinctParticipations.count <= 1 else { return false }
                                if !first.batch.holdings.isEmpty,
                                   !distinctHoldings.isSubset(of: first.batch.holdings) {
                                    return false
                                }
                            }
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
        }

        var changed: [String: EntitlementRecord] = [:]
        for var row in rows {
            let rebound = reboundIds.contains(row.id)
            var stateOrMetaChanged = false
            if !adjustable.isEmpty, var meta = metadata[row.id] {
                let oldState = row.state
                if adjustable.contains(row.id) {
                    let original = meta.fulfilledFrom ?? row.state
                    meta.fulfilledByIds = closedBy[row.id]
                    meta.fulfilledFrom = closedBy[row.id] == nil ? nil : original
                    row.state = meta.fulfilledFrom == nil ? original : .fulfilled
                }
                meta.fulfillsIds = fulfills[row.id]
                if row.state != oldState || meta != metadata[row.id] {
                    row.rewardMetadata = meta
                    stateOrMetaChanged = true
                }
            }
            guard rebound || stateOrMetaChanged else { continue }
            try row.update(db)
            if rebound {
                try ReceiptFact.refreshParticipation(for: row, in: db)
            }
            changed[row.id] = row
        }
        return changed
    }

    /// Small, decoded view of the evidence needed to match rewards without parsing display amounts.
    private struct Reward {
        struct Batch: Hashable {
            let id: String
            let participation: String?
            let holdings: Set<String>
            let kind: RewardKind?
        }
        struct Tier: Equatable {
            let batch: Batch
            let amount: ScaledQuantity?
            let title: String
            let valueDisplay: String
            let expiresAt: String?
            let expectedPayoutDeadline: String?
        }
        let id: String
        let time: String
        let batch: Batch
        let tier: Tier
        let stage: EntitlementState
        let amount: ScaledQuantity?
        let canClose: Bool

        init(_ row: EntitlementRecord, metadata: RewardMetadata) {
            id = row.id
            time = FieldClock.key(row.createdAt)
            let kind = row.state == .credited ? .cashCredit : metadata.rewardKind ?? (row.credentialCode == nil ? nil : .voucher)
            let batch = Batch(id: nonEmpty(row.issuanceBatchId) ?? row.id, participation: nonEmpty(row.linkedParticipationId),
                              holdings: Set(row.linkedHoldingIds), kind: kind)
            self.batch = batch
            switch row.state {
            case .used, .credited: stage = .available // Delivered, not necessarily redeemable.
            case .fulfilled: stage = metadata.fulfilledFrom ?? .fulfilled
            default: stage = row.state
            }
            canClose = (stage == .promised || stage == .claimable) && row.userFieldTimestamps["state"] == nil
            let amount = WalletRepository.structuredAmount(metadata)
            self.amount = amount
            self.tier = Tier(
                batch: batch,
                amount: amount,
                title: nonEmpty(row.title) ?? "",
                valueDisplay: nonEmpty(row.valueDisplay) ?? "",
                expiresAt: nonEmpty(row.expiresAt),
                expectedPayoutDeadline: nonEmpty(row.expectedPayoutDeadline)
            )
        }

        func canFulfill(_ right: Reward) -> Bool {
            time >= right.time && (batch.kind == nil || right.batch.kind == nil || batch.kind == right.batch.kind)
                && (right.batch.holdings.isEmpty || !batch.holdings.isDisjoint(with: right.batch.holdings))
        }

        static func match(_ items: [Reward], to rights: [Reward]) -> [(Reward, [Reward])] {
            guard !rights.isEmpty else { return [] }
            // Only interchangeable slots of the same issuance and tier may be allocated arbitrarily.
            func unique(_ candidates: [Reward]) -> Reward? {
                guard let first = candidates.first, candidates.allSatisfy({ $0.tier == first.tier }) else { return nil }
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

    /// Save a complete decision on the same owner for every step, including the final pair.
    public func pairVoucherCode(_ code: String, basedOn base: EntitlementRecord,
                                now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            guard let view = base.voucherView,
                  let remaining = view.pairing, remaining.codes.contains(code), remaining.entitlementIDs.contains(base.id)
            else { throw WriteConflict.stale("credential") }
            let rows = try EntitlementRecord.fetchAll(db, keys: view.members)
                .sorted { $0.id < $1.id }
            guard rows.count == view.members.count, rows.allSatisfy({
                $0.deletedAt == nil && $0.family == .voucherInstance && $0.storedCode == nil && $0.issuanceBatchId == base.issuanceBatchId
            }), rows.first(where: { $0.id == base.id })?.state == base.state,
                  var group = rows.compactMap({ $0.rewardMetadata.voucherGroup }).max(by: { $0.revision < $1.revision }),
                  group.revision == view.revision,
                  group.members == view.members,
                  group.decidedAt == view.decidedAt,
                  group.remaining == remaining
            else { throw WriteConflict.stale("credential") }
            group.assignments[base.id] = code
            // Only auto-deduce the final 1-to-1 pair during explicit pairing when no unassigned member was deleted (1A).
            if group.hadUnassignedDeletion != true,
               let last = group.remaining, last.entitlementIDs.count == 1, last.codes.count == 1 {
                group.assignments[last.entitlementIDs[0]] = last.codes[0]
            }
            group.revision += 1
            group.decidedAt = FieldClock.next(now, after: group.decidedAt)
            try Self.persistVoucherGroup(group, to: rows, in: db)
        }
    }

    /// Moves an entitlement to 30-day trash. For a grouped voucher, atomically updates all
    /// surviving siblings under 1A rules (retiring an explicitly known assigned code, preserving
    /// unassigned candidates without auto-pairing).
    @discardableResult
    public func softDeleteEntitlement(id: String, now: String = ISO8601Timestamp.string()) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: id) else {
                throw WalletRepositoryError.entitlementNotFound(id)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            if rec.family == .voucherInstance, let group = rec.rewardMetadata.voucherGroup {
                try Self.shrinkVoucherGroup(removing: rec.id, from: group, in: db)
            }
            rec.deletedAt = now
            rec.userFieldTimestamps["deleted_at"] = FieldClock.next(now, after: rec.userFieldTimestamps["deleted_at"])
            try rec.update(db)
            return rec
        }
    }

    /// Restores a soft-deleted entitlement from 30-day trash, rejoining any surviving voucher group.
    @discardableResult
    public func restoreEntitlement(id: String, now: String = ISO8601Timestamp.string()) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: id) else {
                throw WalletRepositoryError.entitlementNotFound(id)
            }
            guard rec.deletedAt != nil else { throw WriteConflict.inactive }
            rec.deletedAt = nil
            rec.userFieldTimestamps["deleted_at"] = FieldClock.next(now, after: rec.userFieldTimestamps["deleted_at"])
            if rec.family == .voucherInstance, let savedGroup = rec.rewardMetadata.voucherGroup,
               let batch = rec.issuanceBatchId {
                let activeSiblings = try EntitlementRecord
                    .filter(Column("issuance_batch_id") == batch && Column("deleted_at") == nil && Column("id") != rec.id)
                    .fetchAll(db)
                    .filter { $0.family == .voucherInstance && $0.storedCode == nil && $0.rewardMetadata.voucherGroup != nil }
                if var liveGroup = activeSiblings.compactMap({ $0.rewardMetadata.voucherGroup }).max(by: { $0.revision < $1.revision }) {
                    liveGroup.members = Set(liveGroup.members + [rec.id]).sorted()
                    if let priorCode = savedGroup.assignments[rec.id],
                       liveGroup.retiredCodeSet.contains(priorCode),
                       !liveGroup.assignments.values.contains(priorCode) {
                        liveGroup.unretireCode(priorCode)
                        liveGroup.observe(priorCode, expiry: nil)
                        for date in savedGroup.expiriesByCode?[priorCode] ?? [] {
                            liveGroup.observe(priorCode, expiry: date)
                        }
                        liveGroup.assignments[rec.id] = priorCode
                    }
                    liveGroup.revision += 1
                    rec.rewardMetadata.voucherGroup = liveGroup
                    try rec.update(db)
                    try Self.persistVoucherGroup(liveGroup, to: activeSiblings, in: db)
                    return try Self.resolved(rec, in: db)
                } else {
                    var solo = savedGroup
                    solo.members = [rec.id]
                    solo.assignments = solo.assignments.filter { $0.key == rec.id }
                    solo.revision += 1
                    rec.rewardMetadata.voucherGroup = solo
                }
            }
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
    }

    /// Permanently hard-deletes an entitlement (Q3). Atomically shrinks any surviving voucher group
    /// under 1A rules; deleting the last member removes the group relation completely.
    public func purgeEntitlement(id: String, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            guard try EntitlementRecord.fetchOne(db, key: id) != nil else {
                throw WalletRepositoryError.entitlementNotFound(id)
            }
            try Self.purgeEntitlement(id: id, in: db, now: now)
        }
    }

    static func purgeEntitlement(id: String, in db: Database, now: String) throws {
        guard let rec = try EntitlementRecord.fetchOne(db, key: id) else { return }
        if rec.deletedAt == nil, rec.family == .voucherInstance, let group = rec.rewardMetadata.voucherGroup {
            try shrinkVoucherGroup(removing: rec.id, from: group, in: db)
        }
        try ReceiptFact.retire(entitlementID: rec.id, in: db)
        try rec.delete(db)
    }

    private static func shrinkVoucherGroup(
        removing removedID: String,
        from group: RewardMetadata.VoucherGroup,
        in db: Database
    ) throws {
        let survivorIDs = group.members.filter { $0 != removedID }.sorted()
        guard !survivorIDs.isEmpty else { return }
        let survivors = try EntitlementRecord.fetchAll(db, keys: survivorIDs)
            .filter { $0.deletedAt == nil && $0.family == .voucherInstance && $0.storedCode == nil }
            .sorted { $0.id < $1.id }
        guard !survivors.isEmpty else { return }
        var next = survivors.compactMap { $0.rewardMetadata.voucherGroup }.max(by: { $0.revision < $1.revision }) ?? group
        next.members = survivors.map(\.id)
        if let assignedCode = next.assignments.removeValue(forKey: removedID) ?? group.assignments[removedID] {
            next.retireCode(assignedCode)
        } else {
            // Strict 1A: unassigned candidates remain with the surviving group, never auto-paired.
            next.hadUnassignedDeletion = true
        }
        next.revision += 1
        try persistVoucherGroup(next, to: survivors, in: db)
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
            guard entry.origin == .manualMac else { throw WriteConflict.invalidQuantity }
            if rec.ledger.contains(where: { $0.mergeKey == entry.mergeKey }) { return try Self.resolved(rec, in: db) }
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
            rec.ledger = LocalMerge.mergeEntitlementLogs(rec.ledger, [entry])
            if let sid = entry.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if rec.family == .voucherInstance {
                rec.state = .used
                rec.userFieldTimestamps["state"] = FieldClock.next(now, after: rec.userFieldTimestamps["state"])
            } else if rec.family == .pointsMilesAccount {
                Self.reconcileAirlineCalibrationMetadata(&rec)
            }
            try rec.update(db)
            return try Self.resolved(rec, in: db)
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
            let latestPrior = [
                rec.airlineMetadata.observationAt,
                rec.airlineMetadata.lastRefreshedAt,
                rec.airlineMetadata.redeemableVerifiedAt,
                rec.airlineMetadata.calibratedAt,
                rec.airlineMetadata.redeemableInvalidatedAt,
                rec.ledger
                    .filter { $0.deletedAt == nil && $0.unit == .miles }
                    .map(\.effectiveAt)
                    .max { FieldClock.key($0) < FieldClock.key($1) },
            ].compactMap { $0 }.reduce(nil as String?) { FieldClock.latest($0, $1) }
            let observation = FieldClock.next(now, after: latestPrior)
            if var metadata = verifiedMetadata {
                metadata.observationAt = observation
                metadata.calibratedAt = rec.airlineMetadata.calibratedAt
                metadata.redeemableVerifiedAt = rec.airlineMetadata.redeemableVerifiedAt
                metadata.redeemableInvalidatedAt = rec.airlineMetadata.redeemableInvalidatedAt
                metadata.redeemableBatchesPendingVerification = rec.airlineMetadata.redeemableBatchesPendingVerification
                metadata.sessionNeedsReauth = false
                metadata.lastRefreshedAt = observation
                if let redeemableBatches {
                    rec.buckets = rec.buckets.filter { $0.kind != .redeemableExpiry } + redeemableBatches
                    metadata.redeemableVerifiedAt = observation
                }
                if let quantity = availableMiles {
                    guard quantity.unit == .miles, quantity.minorUnits >= 0 else { throw WriteConflict.invalidQuantity }
                    let entry = EntitlementLogEntry(
                        originKey: "airline:\(rec.id):\(observation)", kind: .balanceCheckpoint,
                        deltaMinorUnits: quantity.minorUnits, unit: .miles,
                        effectiveAt: observation, origin: .airlineAPI, createdAt: observation
                    )
                    rec.ledger = LocalMerge.mergeEntitlementLogs(rec.ledger, [entry])
                }
                rec.airlineMetadata = metadata
                if rec.hasDisprovedRedeemableExpiryBatches {
                    metadata.redeemableInvalidatedAt = FieldClock.latest(metadata.redeemableInvalidatedAt, observation)
                    rec.airlineMetadata = metadata
                }
                Self.reconcileAirlineCalibrationMetadata(&rec)
            } else {
                if rec.airlineMetadata.sessionNeedsReauth { return rec }
                rec.airlineMetadata.sessionNeedsReauth = true
                rec.airlineMetadata.observationAt = observation
            }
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
                  checkpoint.origin == .manualMac,
                  checkpoint.deltaMinorUnits >= 0, checkpoint.deletedAt == nil else { throw WriteConflict.invalidQuantity }
            if rec.ledger.contains(where: { $0.mergeKey == checkpoint.mergeKey }) { return rec }
            guard base.id == rec.id, base.logs == rec.logs, base.buckets == rec.buckets else {
                throw WriteConflict.stale("balance")
            }
            if let balance = BalanceCalculator.remainingBalance(from: rec.logs), balance.unit != checkpoint.unit {
                throw WriteConflict.invalidQuantity
            }
            rec.logs = LocalMerge.mergeEntitlementLogs(rec.logs, [checkpoint])
            if let sid = checkpoint.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if rec.family == .pointsMilesAccount {
                let prior = FieldClock.latest(rec.airlineMetadata.calibratedAt, rec.airlineMetadata.redeemableVerifiedAt)
                rec.airlineMetadata.calibratedAt = FieldClock.next(now, after: prior)
                rec.airlineMetadata.redeemableBatchesPendingVerification = true
            }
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
            guard let idx = logs.firstIndex(where: { $0.id == logId && $0.deletedAt == nil }) else { return try Self.resolved(rec, in: db) }
            logs[idx].deletedAt = now
            rec.ledger = logs
            let previous = rec.state
            rec.reconcileVoucherState()
            if rec.state != previous {
                rec.userFieldTimestamps["state"] = FieldClock.next(now, after: rec.userFieldTimestamps["state"])
            }
            if rec.family == .pointsMilesAccount {
                Self.reconcileAirlineCalibrationMetadata(&rec)
            }
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
    }

    /// Reconciles `airlineMetadata.calibratedAt`, `redeemableInvalidatedAt`, and
    /// `redeemableBatchesPendingVerification` from the tombstone-preserving ledger relative to
    /// `redeemableVerifiedAt` without altering official observation timestamps, `sessionNeedsReauth`,
    /// qualifying figures, or buckets.
    static func reconcileAirlineCalibrationMetadata(_ entitlement: inout EntitlementRecord) {
        guard entitlement.family == .pointsMilesAccount else { return }
        let calibrations = entitlement.ledger.filter { $0.kind == .calibration }
        let hasTombstonedCalibration = calibrations.contains { $0.deletedAt != nil }
        let hasTombstonedUse = entitlement.ledger.contains { $0.kind == .use && $0.deletedAt != nil }
        var metadata = entitlement.airlineMetadata
        var changed = false

        if hasTombstonedCalibration {
            let activeCalibrations = calibrations.filter { $0.deletedAt == nil }
            let reconciledCalibratedAt = activeCalibrations.max(by: EntitlementLogEntry.chronological)?.effectiveAt
            if metadata.calibratedAt != reconciledCalibratedAt {
                metadata.calibratedAt = reconciledCalibratedAt
                changed = true
            }
        }

        let drops = entitlement.redeemableDrops
        if let officialDropAt = drops.official {
            let nextInvalidated = FieldClock.latest(metadata.redeemableInvalidatedAt, officialDropAt)
            if metadata.redeemableInvalidatedAt != nextInvalidated {
                metadata.redeemableInvalidatedAt = nextInvalidated
                changed = true
            }
        }

        let latestInvalidation = FieldClock.latest(
            FieldClock.latest(metadata.calibratedAt, metadata.redeemableInvalidatedAt),
            drops.use
        )
        let expectedPending: Bool
        if entitlement.hasDisprovedRedeemableExpiryBatches {
            expectedPending = true
        } else if let latestInvalidation {
            expectedPending = FieldClock.key(latestInvalidation) >= FieldClock.key(metadata.redeemableVerifiedAt)
        } else if metadata.redeemableVerifiedAt != nil || hasTombstonedCalibration || hasTombstonedUse {
            expectedPending = false
        } else {
            expectedPending = metadata.redeemableBatchesPendingVerification
        }

        if metadata.redeemableBatchesPendingVerification != expectedPending {
            metadata.redeemableBatchesPendingVerification = expectedPending
            changed = true
        }
        if changed {
            entitlement.airlineMetadata = metadata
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
            return try Self.resolved(rec, in: db)
        }
    }

    /// Explicitly changes an `.allowancePool`'s holding-eligibility scope.
    /// Switching to `.unrestricted` unlinks any currently linked holdings and marks the pool as client-wide.
    @discardableResult
    public func setAllowancePoolEligibility(
        entitlementId: String,
        eligibility: AllowancePoolEligibility,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId),
                  rec.deletedAt == nil,
                  rec.family == .allowancePool else {
                throw WriteConflict.inactive
            }
            var latestStamp = rec.userFieldTimestamps["allowance_eligibility"]
            if eligibility == .unrestricted {
                for holdingId in rec.linkedHoldingIds {
                    let linkKey = "link:" + holdingId
                    let stamp = FieldClock.next(now, after: rec.userFieldTimestamps[linkKey])
                    rec.userFieldTimestamps[linkKey] = stamp
                    latestStamp = FieldClock.latest(latestStamp, stamp)
                }
                rec.linkedHoldingIds = []
            }
            rec.allowancePoolEligibility = eligibility
            rec.userFieldTimestamps["allowance_eligibility"] = FieldClock.next(now, after: latestStamp)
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
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            rec.muted = muted
            var ts = rec.userFieldTimestamps
            ts["muted"] = FieldClock.next(now, after: ts["muted"])
            rec.userFieldTimestamps = ts
            try rec.update(db)
            return try Self.resolved(rec, in: db)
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
            let merged = LocalMerge.mergeAttachments(rec.attachments, [attachment])
            guard merged != rec.attachments else { return try Self.resolved(rec, in: db) }
            rec.attachments = merged
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
    }
}
