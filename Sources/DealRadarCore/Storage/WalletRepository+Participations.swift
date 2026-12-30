import Foundation
import GRDB

extension WalletRepository {
    // MARK: - Participations (Deterministic UUIDv5 Scope ID)

    static func fetchParticipationByScope(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String?,
        in db: Database
    ) throws -> ParticipationRecord? {
        let detID = DeterministicUUID.participationID(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId
        )
        if let byID = try ParticipationRecord.fetchOne(db, key: detID) {
            return byID
        }
        var query = ParticipationRecord
            .filter(Column("offer_id") == offerId && Column("period_key") == periodKey)
        if let subjectHoldingId {
            query = query.filter(Column("subject_holding_id") == subjectHoldingId)
        } else {
            query = query.filter(Column("subject_holding_id") == nil)
        }
        return try query.fetchOne(db)
    }

    public func fetchParticipation(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil
    ) throws -> ParticipationRecord? {
        try db.read { db in
            try Self.fetchParticipationByScope(
                offerId: offerId,
                periodKey: periodKey,
                subjectHoldingId: subjectHoldingId,
                in: db
            )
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
            guard !rec.trackingEnabled || rec.trackingSource != .explicit else { return }
            rec.trackingEnabled = true
            rec.trackingSource = .explicit
            rec.reminderLevel = reminderLevel
        }
    }

    /// Stop future plans without rewriting enrollment, progress or owned benefits.
    public func stopTracking(offerId: String, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            guard var offer = try OfferRecord.fetchOne(db, key: offerId), offer.deletedAt == nil else {
                throw WriteConflict.inactive
            }
            offer.trackingState = .explicitStopped
            offer.trackedAt = nil
            try offer.update(db)
            try Self.stopAllParticipations(for: offer.id, now: now, in: db)
        }
    }

    /// Disables tracking, clears reminders, and soft-deletes unexecuted future personal reminders
    /// across all participations of a stopped campaign in one transaction.
    static func stopAllParticipations(for offerID: String, now: String, in db: Database) throws {
        let plans = try ParticipationRecord.filter(Column("offer_id") == offerID).fetchAll(db)
        let stopDate = ISO8601Timestamp.date(from: now)
        for var rec in plans {
            let old = rec
            rec.trackingEnabled = false
            rec.trackingSource = .stopped
            rec.reminderLevel = .off
            if let stopDate {
                rec.clearUnexecutedPersonalReminders(after: stopDate, now: now)
            }
            if old.trackingEnabled != rec.trackingEnabled || old.trackingSource != rec.trackingSource {
                rec.trackingGeneration += 1
            }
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
              row.trackingSource == .auto,
              confirmed.trackingSource == .auto
        else { throw WriteConflict.stale("tracking") }

        row.trackingEnabled = false
        row.trackingSource = .none
        row.trackingGeneration += 1

        let others = try ParticipationRecord
            .filter(Column("offer_id") == offer.id && Column("id") != row.id && Column("tracking_enabled") == true)
            .fetchCount(db)
        if others == 0 && previousOfferTrackedAt == nil && offer.trackingState == .autoTracked {
            offer.clearAutomaticTracking()
            try offer.update(db)
        }
    }

    @discardableResult
    public func confirmEnrollment(
        offerId: String, periodKey: String, subjectHoldingId: String? = nil,
        state: EnrollmentState = .enrolled, now: String = ISO8601Timestamp.string()
    ) throws -> ParticipationRecord {
        try upsertParticipation(offerId: offerId, periodKey: periodKey, subjectHoldingId: subjectHoldingId, now: now) { rec in
            guard rec.trackingEnabled || rec.trackingSource != .stopped else {
                throw WriteConflict.inactive
            }
            if state == .enrolled && !rec.trackingEnabled {
                rec.trackingEnabled = true
                rec.trackingSource = .explicit
            }
            rec.enrollmentState = state
            rec.enrollmentLocked = true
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
                  rec.enrollmentState == .enrolled || !rec.enrollmentLocked else { return }
            if let slot {
                let id = OccurrenceIdentity(participationID: rec.id, offerID: offerId, periodKey: periodKey,
                                            kind: .enrollmentWindow, slotKey: slot)
                guard rec.occurrenceState(for: id) == nil else { return }
                rec.setOccurrenceState(.enrolled, for: id, now: now)
            } else {
                rec.enrollmentState = .enrolled
            }
            if rec.trackingSource == .none {
                rec.trackingEnabled = true
                rec.trackingSource = .auto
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
                  base.trackingEnabled == rec.trackingEnabled,
                  base.trackingSource == rec.trackingSource,
                  base.trackingGeneration == rec.trackingGeneration else {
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
        return try db.write { db in
            if base.subjectHoldingId != nil, CalendarPlanner.periodBounds(for: base.periodKey) != nil {
                guard let offer = try OfferRecord.fetchOne(db, key: base.offerId),
                      let day = snapshot.cutoffDate ?? ISO8601Timestamp.civilDate(from: now),
                      base.acceptsSpend(on: day, offer: offer) else { throw WriteConflict.stale("period_key") }
            }
            return try Self.upsertParticipation(offerId: base.offerId, periodKey: base.periodKey,
                                                subjectHoldingId: base.subjectHoldingId, now: now, in: db) { rec in
                guard rec.trackingEnabled, rec.enrollmentState != .skipped else { throw WriteConflict.inactive }
                guard base.id == rec.id, base.logs == rec.logs,
                      base.trackingEnabled == rec.trackingEnabled,
                      base.trackingSource == rec.trackingSource,
                      base.trackingGeneration == rec.trackingGeneration else {
                    throw WriteConflict.stale("progress")
                }
                rec.appendProgress(snapshot)
            }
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

    /// Consistent read snapshot of active holdings and card-scoped tracked spend participations
    /// eligible for deterministic spend-notice progress syncing.
    public struct CardScopedSpendTargets: Sendable {
        public let holdings: [HoldingRecord]
        public let participations: [ParticipationRecord]
        public let offersById: [String: OfferRecord]
    }

    func fetchActiveCardScopedSpendTargets(asOf referenceDate: CivilDate, now: String) throws -> CardScopedSpendTargets {
        let instant = ISO8601Timestamp.date(from: now) ?? Date()
        let effective = ISO8601Timestamp.civilDate(from: instant) == referenceDate ? instant : referenceDate.date() ?? instant
        try prepareMonthlyCardPeriods(at: effective)
        return try fetchActiveCardScopedSpendTargets()
    }

    public func fetchActiveCardScopedSpendTargets() throws -> CardScopedSpendTargets {
        try db.read { db in
            let holdings = try HoldingRecord
                .filter(Column("active") == true)
                .fetchAll(db)
            let participations = try ParticipationRecord
                .filter(Column("tracking_enabled") == true)
                .filter(Column("subject_holding_id") != nil)
                .fetchAll(db)
            let offerIds = Array(Set(participations.map(\.offerId)))
            let offers: [OfferRecord] = offerIds.isEmpty
                ? []
                : try OfferRecord
                    .filter(offerIds.contains(Column("id")))
                    .filter(Column("deleted_at") == nil)
                    .fetchAll(db)
            return CardScopedSpendTargets(
                holdings: holdings,
                participations: participations,
                offersById: Dictionary(uniqueKeysWithValues: offers.map { ($0.id, $0) })
            )
        }
    }

    public struct AutoSpendProposal: Sendable {
        public let participationId: String
        public let snapshot: ProgressSnapshot
        public let sourceKind: SourceKind
        public let hasExactTimeOfDay: Bool
        /// Optional stream identifier (e.g. `wxdb:gh_7288643f1fe1` vs `wxdb:gh_3dfda90e39d6`) so duplicate notices
        /// for the same swipe arriving across a bank official account and WeChat Pay are suppressed without
        /// collapsing back-to-back same-amount transactions from the same official account.
        public let sourceStreamKey: String?

        public init(
            participationId: String,
            snapshot: ProgressSnapshot,
            sourceKind: SourceKind,
            hasExactTimeOfDay: Bool,
            sourceStreamKey: String? = nil
        ) {
            self.participationId = participationId
            self.snapshot = snapshot
            self.sourceKind = sourceKind
            self.hasExactTimeOfDay = hasExactTimeOfDay
            self.sourceStreamKey = sourceStreamKey
        }
    }

    public struct AutoSpendCommitItem: Equatable, Sendable {
        public let participationId: String
        public let offerId: String
        public let holdingId: String
        public let periodKey: String
        public let appliedSnapshots: [ProgressSnapshot]
        public let updatedRollingEntitlementIds: [String]
    }

    /// Atomically appends deterministic bank spend/refund `.delta` snapshots to matching active participations,
    /// enforcing per-source idempotency, cross-channel (`messages` <-> `wx_official`) duplicate suppression,
    /// and automatic rolling-pool points sync (`3A`) in the same SQLite write transaction.
    @discardableResult
    public func applyAutoSpendProgressProposals(
        _ proposals: [AutoSpendProposal],
        asOf referenceDay: CivilDate = ISO8601Timestamp.civilDate(from: Date()),
        now: String = ISO8601Timestamp.string()
    ) throws -> [AutoSpendCommitItem] {
        guard !proposals.isEmpty else { return [] }
        let grouped = Dictionary(grouping: proposals, by: \.participationId)
        return try db.write { db in
            var outcomes: [AutoSpendCommitItem] = []
            for (participationId, batch) in grouped.sorted(by: { $0.key < $1.key }) {
                guard var rec = try ParticipationRecord.fetchOne(db, key: participationId),
                      rec.trackingEnabled, rec.enrollmentState != .skipped,
                      let holdingId = rec.subjectHoldingId,
                      let offer = try OfferRecord.fetchOne(db, key: rec.offerId),
                      offer.deletedAt == nil,
                      !offer.trackingState.isExplicitlyStopped,
                      offer.planningRules?.isAutoSpendProgressEnabled == true else {
                    continue
                }

                var logs = rec.logs
                var existingKeys = Set(logs.map(\.mergeKey))
                var applied: [ProgressSnapshot] = []
                var newSourceIds = Set(rec.sourceIds)

                // Resolve stream keys for existing `wx_official` auto-spend snapshots so duplicate swipes
                // reported by both a bank official account and WeChat Pay (`微信支付`) are suppressed while
                // preserving genuine back-to-back same-amount swipes from the same official account.
                var streamKeyBySourceId: [String: String] = [:]
                let existingOfficialSourceIds = Array(Set(
                    logs.compactMap { log -> String? in
                        guard log.deletedAt == nil,
                              log.isAutoSpendDelta,
                              Self.autoSpendChannel(fromOriginKey: log.originKey) == .wxOfficial,
                              let sid = log.sourceId,
                              !sid.isEmpty else {
                            return nil
                        }
                        return sid
                    }
                ))
                if !existingOfficialSourceIds.isEmpty {
                    let placeholders = Array(repeating: "?", count: existingOfficialSourceIds.count).joined(separator: ",")
                    let rows = try Row.fetchAll(
                        db,
                        sql: "SELECT id, stream_key FROM sources WHERE id IN (\(placeholders))",
                        arguments: StatementArguments(existingOfficialSourceIds)
                    )
                    for row in rows {
                        if let sid: String = row["id"], let sk: String = row["stream_key"], !sk.isEmpty {
                            streamKeyBySourceId[sid] = sk
                        }
                    }
                }

                for item in batch {
                    let snap = item.snapshot
                    guard snap.isAutoSpendDelta, snap.deletedAt == nil,
                          let day = snap.cutoffDate, rec.acceptsSpend(on: day, offer: offer) else { continue }
                    guard !existingKeys.contains(snap.mergeKey) else { continue }
                    if Self.isCrossChannelDuplicateAutoSpend(
                        candidate: snap,
                        candidateKind: item.sourceKind,
                        candidateStreamKey: item.sourceStreamKey,
                        candidateHasExactTime: item.hasExactTimeOfDay,
                        existingLogs: logs,
                        streamKeyBySourceId: streamKeyBySourceId
                    ) {
                        continue
                    }
                    logs.append(snap)
                    existingKeys.insert(snap.mergeKey)
                    if let sid = snap.sourceId, !sid.isEmpty {
                        newSourceIds.insert(sid)
                        if let sk = item.sourceStreamKey, !sk.isEmpty {
                            streamKeyBySourceId[sid] = sk
                        }
                    }
                    applied.append(snap)
                }

                guard !applied.isEmpty else { continue }
                rec.logs = logs
                rec.sourceIds = Array(newSourceIds).sorted()
                try rec.update(db)

                let updatedPools = try Self.syncLinkedRollingPoolsInTransaction(
                    for: offer,
                    participation: rec,
                    fallbackCutoff: referenceDay,
                    asOf: referenceDay,
                    origin: .official,
                    now: now,
                    in: db
                )
                outcomes.append(
                    AutoSpendCommitItem(
                        participationId: rec.id,
                        offerId: rec.offerId,
                        holdingId: holdingId,
                        periodKey: rec.periodKey,
                        appliedSnapshots: applied,
                        updatedRollingEntitlementIds: updatedPools.map(\.record.id)
                    )
                )
            }
            return outcomes
        }
    }

    /// Removes all automatic spend-notice `.delta` snapshots from `participationId` (preserving manual
    /// and campaign-official snapshots) and re-synchronizes linked rolling-expiry pools.
    @discardableResult
    public func clearAutoSpendProgressSnapshots(
        participationId: String,
        asOf referenceDay: CivilDate = ISO8601Timestamp.civilDate(from: Date()),
        now: String = ISO8601Timestamp.string()
    ) throws -> (participation: ParticipationRecord, updatedEntitlements: [EntitlementRecord]) {
        try db.write { db in
            guard var rec = try ParticipationRecord.fetchOne(db, key: participationId) else {
                throw WalletRepositoryError.participationNotFound(participationId)
            }
            let remaining = rec.logs.filter { !$0.isAutoSpendDelta }
            var updatedPools: [EntitlementRecord] = []
            if remaining.count != rec.logs.count {
                rec.logs = remaining
                try rec.update(db)
                if let offer = try OfferRecord.fetchOne(db, key: rec.offerId), offer.deletedAt == nil {
                    updatedPools = try Self.syncLinkedRollingPoolsInTransaction(
                        for: offer,
                        participation: rec,
                        fallbackCutoff: referenceDay,
                        asOf: referenceDay,
                        origin: .official,
                        now: now,
                        in: db
                    ).map(\.record)
                }
            }
            return (rec, updatedPools)
        }
    }

    /// Detects the same bank transaction arriving across distinct channels (`messages` <-> `wx_official`)
    /// or distinct official-account streams (e.g. a bank official account <-> `微信支付`) without collapsing
    /// genuinely separate same-stream back-to-back transactions.
    static func isCrossChannelDuplicateAutoSpend(
        candidate: ProgressSnapshot,
        candidateKind: SourceKind,
        candidateStreamKey: String? = nil,
        candidateHasExactTime: Bool,
        existingLogs: [ProgressSnapshot],
        streamKeyBySourceId: [String: String] = [:]
    ) -> Bool {
        guard let candidateValue = candidate.value,
              let candidateDay = candidate.cutoffDate else {
            return false
        }
        let candidateDate = ISO8601Timestamp.date(from: candidate.createdAt)
        let normCandidateStream = candidateStreamKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        for existing in existingLogs where existing.deletedAt == nil && existing.isAutoSpendDelta {
            guard existing.value == candidateValue,
                  existing.cutoffDate == candidateDay,
                  let existingKind = Self.autoSpendChannel(fromOriginKey: existing.originKey) else {
                continue
            }
            let isDistinctSourceChannel: Bool = {
                if existingKind != candidateKind { return true }
                guard candidateKind == .wxOfficial,
                      let cStream = normCandidateStream, !cStream.isEmpty,
                      let existingSourceId = existing.sourceId,
                      let eStream = streamKeyBySourceId[existingSourceId], !eStream.isEmpty else {
                    return false
                }
                return eStream != cStream
            }()
            guard isDistinctSourceChannel else { continue }
            let existingHasExactTime = !(existing.sourceBlock?.hasPrefix("[date-only]") ?? false)
            if !candidateHasExactTime || !existingHasExactTime {
                // One channel omits time-of-day (e.g. CCB refund SMS "12月10日" vs delayed official notice):
                // same card, signed amount, currency, and transaction civil date across distinct channels.
                return true
            }
            if let t1 = candidateDate, let t2 = ISO8601Timestamp.date(from: existing.createdAt),
               abs(t1.timeIntervalSince(t2)) <= 300 {
                return true
            }
        }
        return false
    }

    private static func autoSpendChannel(fromOriginKey key: String?) -> SourceKind? {
        guard let key, key.hasPrefix(ProgressSnapshot.autoSpendOriginKeyPrefix) else { return nil }
        let rest = key.dropFirst(ProgressSnapshot.autoSpendOriginKeyPrefix.count)
        guard let sep = rest.firstIndex(of: ":") else { return nil }
        return SourceKind(rawValue: String(rest[..<sep]))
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
        let existing = try Self.fetchParticipationByScope(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId,
            in: db
        )
        var rec = existing ?? ParticipationRecord(
            id: detID, offerId: offerId, periodKey: periodKey, subjectHoldingId: subjectHoldingId,
            createdAt: now
        )
        let campaignStopped = offer.trackingState.isExplicitlyStopped
        if !explicitJoin && campaignStopped {
            rec.trackingEnabled = false
            rec.reminderLevel = .off
        }
        try mutate(&rec)
        if explicitJoin {
            if rec.trackingEnabled {
                rec.trackingSource = .explicit
                if offer.trackingState != .explicitTracked {
                    offer.trackingState = .explicitTracked
                    if offer.trackedAt == nil {
                        offer.trackedAt = now
                    }
                    try offer.update(db)
                }
            }
        } else if rec.trackingEnabled {
            if campaignStopped {
                // A receipt for another period is history, not permission to restart planning.
                rec.trackingEnabled = false
                rec.trackingSource = .stopped
                rec.reminderLevel = .off
            } else {
                if rec.trackingSource == .none {
                    rec.trackingSource = .auto
                }
                if offer.trackingState == .untracked || offer.trackedAt == nil {
                    if offer.trackingState == .untracked {
                        offer.trackingState = .autoTracked
                    }
                    if offer.trackedAt == nil {
                        offer.trackedAt = now
                    }
                    try offer.update(db)
                }
            }
        }
        if rec != existing {
            if let existing,
               existing.trackingEnabled != rec.trackingEnabled || existing.trackingSource != rec.trackingSource {
                rec.trackingGeneration += 1
            } else if existing == nil && (rec.trackingEnabled || rec.trackingSource != .none) {
                rec.trackingGeneration += 1
            }
            try rec.save(db)
        }
        return rec
    }
}
