import Foundation

public enum ReminderDeviceRole: String, Sendable {
    case mac
    case iphone
}

public enum ReminderTriggerKind: String, Codable, Hashable, Sendable {
    case walletExpiry = "wallet_expiry"
    case airlineValidity = "airline_validity"
    case trackedDeadline = "tracked_deadline"
    case timedDrop = "timed_drop"
    case overduePayoutCheck = "overdue_payout_check"
    case personalReminder = "personal_reminder"
}

public struct ScheduledReminder: Equatable, Hashable, Sendable {
    public let stableID: String          // "\(eventIdentity.stableID):\(offsetLabel)"
    public let kind: ReminderTriggerKind
    public let targetRecordID: String
    public let title: String
    public let body: String
    public let fireDate: Date
    public let isMustGrab: Bool
    public let eventIdentity: ActionEventIdentity?
    public let periodKey: String?
    public let occurrenceStateKey: String?
    public let airlineLocalDate: CivilDate?
    public let airlineEventKind: AirlineEventKind?
    public let governingTimeZoneID: String?

    public init(
        stableID: String,
        kind: ReminderTriggerKind,
        targetRecordID: String,
        title: String,
        body: String,
        fireDate: Date,
        isMustGrab: Bool = false,
        eventIdentity: ActionEventIdentity? = nil,
        periodKey: String? = nil,
        occurrenceStateKey: String? = nil,
        airlineLocalDate: CivilDate? = nil,
        airlineEventKind: AirlineEventKind? = nil,
        governingTimeZoneID: String? = nil
    ) {
        self.stableID = stableID
        self.kind = kind
        self.targetRecordID = targetRecordID
        self.title = title
        self.body = body
        self.fireDate = fireDate
        self.isMustGrab = isMustGrab
        self.eventIdentity = eventIdentity
        self.periodKey = periodKey
        self.occurrenceStateKey = occurrenceStateKey
        self.airlineLocalDate = airlineLocalDate
        self.airlineEventKind = airlineEventKind
        self.governingTimeZoneID = governingTimeZoneID
    }

    /// Typed routing metadata embedded into `UNNotificationContent.userInfo` for direct tap-to-open (C9, R22).
    public var routingUserInfo: [String: String] {
        var info: [String: String] = [
            "kind": kind.rawValue,
            "targetRecordID": targetRecordID,
        ]
        if let eventIdentity {
            info["eventStableID"] = eventIdentity.stableID
        }
        if let periodKey {
            info["periodKey"] = periodKey
        }
        if let occurrenceStateKey {
            info["occurrenceStateKey"] = occurrenceStateKey
        }
        if let airlineLocalDate {
            info["airlineLocalDate"] = airlineLocalDate.isoString
        }
        if let airlineEventKind {
            info["airlineEventKind"] = airlineEventKind.rawValue
        }
        if let governingTimeZoneID {
            info["governingTimeZoneID"] = governingTimeZoneID
        }
        return info
    }
}

/// Concrete expanded occurrence for a tracked campaign participation, shared across
/// Tracking, Calendar, Pending Actions, and Notifications.
public struct TrackedOccurrence: Equatable, Hashable, Sendable {
    public let identity: OccurrenceIdentity
    public let offerID: String
    public let participationID: String
    public let periodKey: String
    public let issuer: String
    public let offerTitle: String
    public let localDate: CivilDate
    public let exactTime: Date?
    public let governingTimeZoneID: String
    public let effectiveState: EnrollmentState
    public let isMustGrabEligible: Bool
    public let remindersEnabled: Bool
    public let reminderLevel: ReminderLevel
    public let requiresFitVerification: Bool
    public let label: String

    public init(
        identity: OccurrenceIdentity,
        offerID: String,
        participationID: String,
        periodKey: String,
        issuer: String,
        offerTitle: String,
        localDate: CivilDate,
        exactTime: Date?,
        governingTimeZoneID: String,
        effectiveState: EnrollmentState,
        isMustGrabEligible: Bool,
        remindersEnabled: Bool,
        reminderLevel: ReminderLevel,
        requiresFitVerification: Bool,
        label: String
    ) {
        self.identity = identity
        self.offerID = offerID
        self.participationID = participationID
        self.periodKey = periodKey
        self.issuer = issuer
        self.offerTitle = offerTitle
        self.localDate = localDate
        self.exactTime = exactTime
        self.governingTimeZoneID = governingTimeZoneID
        self.effectiveState = effectiveState
        self.isMustGrabEligible = isMustGrabEligible
        self.remindersEnabled = remindersEnabled
        self.reminderLevel = reminderLevel
        self.requiresFitVerification = requiresFitVerification
        self.label = label
    }
}

enum ParsedDeadline: Equatable {
    case timed(Date)
    case dateOnly(CivilDate)
}

struct ProjectedWalletEvent: Equatable {
    enum Kind: Equatable {
        case expiry(isClaimable: Bool)
        case promisedPayoutDeadline
    }

    let identity: ActionEventIdentity
    let entitlementID: String
    let issuer: String
    let title: String
    let periodKey: String?
    let kind: Kind
    let deadline: ParsedDeadline
    let localDate: CivilDate
    let exactTime: Date?
    let isMuted: Bool

    var displayTitle: String { "\(issuer) · \(title)" }
}

/// Scheduled-only notification, calendar, and airline validity planner:
/// 1. Automatic wallet expiry & verified airline validity (Q1, C5, Decision D): 7d + 1d before.
/// 2. Opt-in tracked campaign enrollment/deadline (C3): 1d + 1h for timed; designated daytime hour for date-only (never 18:00 or 1h).
/// 3. Opt-in timed drops (C4, Q2): 10m before opening; `must_grab` dual-schedules on Mac + iPhone; quiet-hour pre-alert for ordinary drops (C7).
/// 4. Bounded overdue payout checks (C6): at most D+1 and D+8 for `state == .promised` with an explicit official `expectedPayoutDeadline`.
/// 5. Offline iPhone personal reminder times (C3) with deduplication against rule-based schedules.
public enum CalendarPlanner {
    public static let iosRequestCap = 60

    // MARK: - Airline Validity Projection (Decision D Single Source of Truth)

    /// Projects verified airline validity events under Decision D:
    /// - Keeps redeemable mile expiry strictly separate from qualification events, even on the same local date.
    /// - Merges same-account, same-local-calendar-date qualifying miles roll-offs, qualifying segments roll-offs,
    ///   and explicit unified qualification evaluation cutoffs into ONE `.qualification` event.
    /// - Suppresses all events on stale expired-login snapshots (`sessionNeedsReauth == true`).
    /// - Suppresses redeemable expiry events on manually calibrated balances (`redeemableBatchesPendingVerification == true`).
    /// - Never invents dates from missing validity fields or conflates `tierExpiresAt` with a qualification cutoff.
    public static func planAirlineValidityEvents(
        entitlements: [EntitlementRecord],
        localTimeZone: TimeZone = .current
    ) -> [AirlineValidityEvent] {
        var seenEntitlementIDs = Set<String>()
        var events: [AirlineValidityEvent] = []

        for ent in entitlements {
            guard seenEntitlementIDs.insert(ent.id).inserted else { continue }
            guard isActiveExpirableEntitlement(ent), isAirlineValidityAccount(ent) else { continue }

            let meta = ent.airlineMetadata
            guard !meta.sessionNeedsReauth else { continue }

            let tzID: String
            if let configured = meta.accountTimeZone, TimeZone(identifier: configured) != nil {
                tzID = configured
            } else {
                tzID = localTimeZone.identifier
            }

            // 1) Redeemable expiry batches (strictly separate from qualifying; optional batchID separates same-day batches)
            if !meta.redeemableBatchesPendingVerification {
                var redeemGroups: [AirlineEventIdentity: (miles: Int64, buckets: [EntitlementBucket])] = [:]
                for bucket in ent.buckets where bucket.kind == .redeemableExpiry {
                    guard bucket.quantity.minorUnits > 0, let expDate = bucket.expiresAt else { continue }
                    let identity = AirlineEventIdentity(
                        entitlementID: ent.id,
                        localDate: expDate,
                        kind: .redeemableExpiry,
                        batchID: bucket.batchID
                    )
                    var cur = redeemGroups[identity] ?? (0, [])
                    cur.miles += bucket.quantity.minorUnits
                    cur.buckets.append(bucket)
                    redeemGroups[identity] = cur
                }

                for (identity, group) in redeemGroups {
                    events.append(
                        AirlineValidityEvent(
                            identity: identity,
                            entitlementID: ent.id,
                            issuer: ent.issuer,
                            accountTitle: ent.title,
                            programName: meta.programName,
                            localDate: identity.localDate,
                            timeZoneIdentifier: tzID,
                            kind: .redeemableExpiry,
                            isMuted: ent.muted,
                            redeemableMiles: ScaledQuantity(minorUnits: group.miles, unit: .miles),
                            sourceBuckets: group.buckets
                        )
                    )
                }
            }

            // 2) Qualifying rolling roll-offs & explicit unified evaluation cutoff (Decision D: merge by same account + local date)
            struct QualAccumulator {
                var milesMinorUnits: Int64 = 0
                var hasMiles: Bool = false
                var segmentsMinorUnits: Int64 = 0
                var hasSegments: Bool = false
                var hasEvaluationCutoff: Bool = false
                var buckets: [EntitlementBucket] = []
            }
            var qualByDate: [CivilDate: QualAccumulator] = [:]

            for bucket in ent.buckets {
                guard let expDate = bucket.expiresAt else { continue }
                switch bucket.kind {
                case .redeemableExpiry:
                    continue
                case .qualifyingMilesRolloff:
                    guard bucket.quantity.minorUnits > 0 else { continue }
                    var acc = qualByDate[expDate] ?? QualAccumulator()
                    acc.milesMinorUnits += bucket.quantity.minorUnits
                    acc.hasMiles = true
                    acc.buckets.append(bucket)
                    qualByDate[expDate] = acc
                case .qualifyingSegmentsRolloff:
                    guard bucket.quantity.minorUnits > 0 else { continue }
                    var acc = qualByDate[expDate] ?? QualAccumulator()
                    acc.segmentsMinorUnits += bucket.quantity.minorUnits
                    acc.hasSegments = true
                    acc.buckets.append(bucket)
                    qualByDate[expDate] = acc
                case .qualifyingEvaluationCutoff:
                    var acc = qualByDate[expDate] ?? QualAccumulator()
                    acc.hasEvaluationCutoff = true
                    acc.buckets.append(bucket)
                    qualByDate[expDate] = acc
                }
            }

            if let cutoffDate = meta.qualifyingEvaluationCutoff {
                var acc = qualByDate[cutoffDate] ?? QualAccumulator()
                acc.hasEvaluationCutoff = true
                qualByDate[cutoffDate] = acc
            }

            for (date, acc) in qualByDate {
                guard acc.hasMiles || acc.hasSegments || acc.hasEvaluationCutoff else { continue }
                let identity = AirlineEventIdentity(
                    entitlementID: ent.id,
                    localDate: date,
                    kind: .qualification,
                    batchID: nil
                )
                events.append(
                    AirlineValidityEvent(
                        identity: identity,
                        entitlementID: ent.id,
                        issuer: ent.issuer,
                        accountTitle: ent.title,
                        programName: meta.programName,
                        localDate: date,
                        timeZoneIdentifier: tzID,
                        kind: .qualification,
                        isMuted: ent.muted,
                        redeemableMiles: nil,
                        qualifyingMilesRolloff: acc.hasMiles ? ScaledQuantity(minorUnits: acc.milesMinorUnits, unit: .miles) : nil,
                        qualifyingSegmentsRolloff: acc.hasSegments ? ScaledQuantity(minorUnits: acc.segmentsMinorUnits, unit: .count) : nil,
                        hasEvaluationCutoff: acc.hasEvaluationCutoff,
                        sourceBuckets: acc.buckets
                    )
                )
            }
        }

        return events.sorted { lhs, rhs in
            if lhs.localDate != rhs.localDate { return lhs.localDate < rhs.localDate }
            if lhs.kind != rhs.kind { return lhs.kind == .redeemableExpiry }
            return lhs.identity.stableID < rhs.identity.stableID
        }
    }

    // MARK: - Tracked Campaign Occurrence Expansion

    /// Expands tracked campaign occurrences (enrollment windows & timed drops) using stable `OccurrenceIdentity`
    /// values, bounded strictly by `periodKey`, `offer.deadline`, `periodQuota`, fit eligibility, and independent
    /// per-occurrence state.
    public static func expandTrackedOccurrences(
        offers: [OfferRecord],
        participations: [ParticipationRecord],
        holdings: [HoldingRecord] = [],
        profile: UserProfileRecord = UserProfileRecord(),
        from startDate: Date,
        to endDate: Date,
        localTimeZone: TimeZone = .current,
        includeInactiveStates: Bool = false
    ) -> [TrackedOccurrence] {
        let offerByID = Dictionary(
            uniqueKeysWithValues: offers.filter { $0.deletedAt == nil }.map { ($0.id, $0) }
        )
        let startCivil = civilDate(of: startDate, in: localTimeZone)
        let endCivil = civilDate(of: endDate, in: localTimeZone)
        var results: [TrackedOccurrence] = []

        for part in participations {
            guard part.trackingEnabled else { continue }
            guard part.enrollmentState != .stopped && part.enrollmentState != .skipped else { continue }
            guard let offer = offerByID[part.offerId] else { continue }
            guard !isCampaignExplicitlyStopped(offer) else { continue }

            let fitStatus = evaluateEffectiveFit(offer: offer, holdings: holdings, profile: profile)
            if fitStatus == .ineligible && part.enrollmentState != .enrolled {
                continue
            }
            let requiresFitVerification = (fitStatus == .pending && part.enrollmentState != .enrolled)
            let planning = offer.planningRules
            let pBounds = periodBounds(for: part.periodKey)
            let offerValidity = offer.deadline.flatMap(parseDeadline)
            let remindersEnabled = (part.reminderLevel != .off)
            let govTZ = planning?.dropSchedule.flatMap { TimeZone(identifier: $0.timezone) }
                ?? TimeZone(identifier: "Asia/Shanghai")!

            // 1. Enrollment window (independent from timed drops; never created for .auto or .none)
            var rawDeadlines = planning?.additionalEnrollmentDeadlines ?? []
            if let first = planning?.enrollmentDeadline { rawDeadlines.append(first) }
            if rawDeadlines.isEmpty, let deadline = offer.deadline { rawDeadlines.append(deadline) }
            if planning?.enrollmentMode == .auto || planning?.enrollmentMode == EnrollmentMode.none {
                rawDeadlines.removeAll()
            }

            // Filter by period bounds & offer validity and deduplicate before determining whether
            // this period has multiple independent enrollment windows.
            var seenSlotKeys: Set<String> = []
            var validSlots: [(civil: CivilDate, exact: Date?, slotKey: String, tzID: String)] = []
            for deadlineStr in rawDeadlines {
                guard let parsed = parseDeadline(deadlineStr) else { continue }
                let slot: (civil: CivilDate, exact: Date?, slotKey: String, tzID: String)
                switch parsed {
                case .dateOnly(let civil):
                    slot = (civil, nil, OccurrenceIdentity.dateSlotKey(civil), localTimeZone.identifier)
                case .timed(let instant):
                    // A timed slot has the same key on both devices, even when the viewer travels.
                    let parts = dateComponents(of: instant, in: govTZ)
                    slot = (
                        parts.civil,
                        instant,
                        OccurrenceIdentity.timedSlotKey(parts.civil, hour: parts.hour, minute: parts.minute),
                        govTZ.identifier
                    )
                }

                if let pBounds, slot.civil < pBounds.start || slot.civil > pBounds.end { continue }
                if let offerValidity {
                    switch offerValidity {
                    case .dateOnly(let last):
                        if slot.civil > last { continue }
                    case .timed(let last):
                        if let exact = slot.exact {
                            if exact > last { continue }
                        } else if slot.civil > civilDate(of: last, in: govTZ) {
                            continue
                        }
                    }
                }
                guard seenSlotKeys.insert(slot.slotKey).inserted else { continue }
                validSlots.append(slot)
            }

            let enrollmentFallback: EnrollmentState = validSlots.count > 1 ? .notEnrolled : part.enrollmentState
            for slot in validSlots {
                if let exact = slot.exact {
                    guard exact >= startDate && exact <= endDate else { continue }
                } else {
                    if case .timed(let last) = offerValidity, last < startDate { continue }
                    guard slot.civil >= startCivil && slot.civil <= endCivil else { continue }
                }
                let identity = OccurrenceIdentity(
                    participationID: part.id,
                    offerID: offer.id,
                    periodKey: part.periodKey,
                    kind: .enrollmentWindow,
                    slotKey: slot.slotKey
                )
                let occState = part.occurrenceState(for: identity)?.status ?? enrollmentFallback
                if includeInactiveStates || (occState != .skipped && occState != .enrolled && occState != .stopped) {
                    results.append(
                        TrackedOccurrence(
                            identity: identity,
                            offerID: offer.id,
                            participationID: part.id,
                            periodKey: part.periodKey,
                            issuer: offer.issuer,
                            offerTitle: offer.title,
                            localDate: slot.civil,
                            exactTime: slot.exact,
                            governingTimeZoneID: slot.tzID,
                            effectiveState: occState,
                            isMustGrabEligible: false,
                            remindersEnabled: remindersEnabled,
                            reminderLevel: part.reminderLevel,
                            requiresFitVerification: requiresFitVerification,
                            label: requiresFitVerification ? "核对报名截止" : "报名截止"
                        )
                    )
                }
            }

            // 2. Timed drops (strictly bounded by period, offer validity, confirmed quota, and per-occurrence state)
            if let drop = planning?.dropSchedule {
                let quotaExhausted = isQuotaExhausted(
                    for: part,
                    quota: planning?.periodQuota,
                    participations: participations
                )
                if !quotaExhausted || includeInactiveStates {
                    let openings = expandDropOpenings(
                        drop,
                        from: startDate,
                        to: endDate,
                        periodBounds: pBounds,
                        offerValidity: offerValidity
                    )
                    for opening in openings {
                        let identity = OccurrenceIdentity(
                            participationID: part.id,
                            offerID: offer.id,
                            periodKey: part.periodKey,
                            kind: .timedDrop,
                            slotKey: OccurrenceIdentity.timedSlotKey(opening.civil, hour: opening.hour, minute: opening.minute)
                        )
                        let recordedState = part.occurrenceState(for: identity)?.status
                        let occState: EnrollmentState
                        if let recordedState, recordedState != .notEnrolled {
                            occState = recordedState
                        } else if quotaExhausted {
                            occState = .skipped
                        } else {
                            occState = recordedState ?? .notEnrolled
                        }
                        if includeInactiveStates || (occState != .skipped && occState != .enrolled && occState != .stopped) {
                            results.append(
                                TrackedOccurrence(
                                    identity: identity,
                                    offerID: offer.id,
                                    participationID: part.id,
                                    periodKey: part.periodKey,
                                    issuer: offer.issuer,
                                    offerTitle: offer.title,
                                    localDate: opening.civil,
                                    exactTime: opening.instant,
                                    governingTimeZoneID: opening.timeZoneID,
                                    effectiveState: occState,
                                    isMustGrabEligible: true,
                                    remindersEnabled: remindersEnabled,
                                    reminderLevel: part.reminderLevel,
                                    requiresFitVerification: requiresFitVerification,
                                    label: "定时开抢"
                                )
                            )
                        }
                    }
                }
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.localDate != rhs.localDate { return lhs.localDate < rhs.localDate }
            if let lt = lhs.exactTime, let rt = rhs.exactTime, lt != rt { return lt < rt }
            return lhs.identity.stableID < rhs.identity.stableID
        }
    }

    // MARK: - Shared Non-Airline Wallet & Promised Payout Projection

    /// Single source of truth for non-airline dated wallet expiries and official promised payout deadlines,
    /// shared across Calendar, Pending Actions, and Notifications (deduplicated once per entitlement ID).
    static func projectWalletEvents(
        entitlements: [EntitlementRecord],
        localTimeZone: TimeZone = .current
    ) -> [ProjectedWalletEvent] {
        var seenIDs = Set<String>()
        var events: [ProjectedWalletEvent] = []

        for ent in entitlements {
            guard seenIDs.insert(ent.id).inserted, ent.deletedAt == nil else { continue }

            // Airline / points-miles accounts project validity exclusively through `planAirlineValidityEvents`
            // from verified expiry batches and qualification cutoffs, never from account-level `expiresAt`.
            if isActiveExpirableEntitlement(ent),
               !isAirlineValidityAccount(ent),
               let expStr = ent.expiresAt,
               let parsed = parseDeadline(expStr) {
                if let bal = BalanceCalculator.remainingBalance(from: ent.logs), bal.minorUnits <= 0 {
                    continue
                }
                let (civil, exact) = resolveDeadline(parsed, in: localTimeZone)
                events.append(
                    ProjectedWalletEvent(
                        identity: .walletExpiry(entitlementID: ent.id),
                        entitlementID: ent.id,
                        issuer: ent.issuer,
                        title: ent.title,
                        periodKey: ent.periodKey,
                        kind: .expiry(isClaimable: ent.state == .claimable),
                        deadline: parsed,
                        localDate: civil,
                        exactTime: exact,
                        isMuted: ent.muted
                    )
                )
            }

            if ent.state == .promised,
               let payoutStr = ent.expectedPayoutDeadline,
               let parsed = parseDeadline(payoutStr) {
                let (civil, exact) = resolveDeadline(parsed, in: localTimeZone)
                events.append(
                    ProjectedWalletEvent(
                        identity: .overduePayoutCheck(entitlementID: ent.id),
                        entitlementID: ent.id,
                        issuer: ent.issuer,
                        title: ent.title,
                        periodKey: ent.periodKey,
                        kind: .promisedPayoutDeadline,
                        deadline: parsed,
                        localDate: civil,
                        exactTime: exact,
                        isMuted: ent.muted
                    )
                )
            }
        }
        return events
    }

    private static func resolveDeadline(_ parsed: ParsedDeadline, in timeZone: TimeZone) -> (CivilDate, Date?) {
        switch parsed {
        case .dateOnly(let d): return (d, nil)
        case .timed(let dt): return (civilDate(of: dt, in: timeZone), dt)
        }
    }

    // MARK: - Calendar Month / Range Projection

    /// Projects all dated events (tracked occurrences, wallet expiries, verified airline validity events,
    /// and official payout deadlines) for a calendar month using the exact same typed identities.
    public static func planCalendarEvents(
        offers: [OfferRecord],
        participations: [ParticipationRecord],
        entitlements: [EntitlementRecord],
        holdings: [HoldingRecord] = [],
        profile: UserProfileRecord = UserProfileRecord(),
        year: Int,
        month: Int,
        localTimeZone: TimeZone = .current
    ) -> [CalendarEvent] {
        guard let range = monthBounds(year: year, month: month) else { return [] }
        return planCalendarEvents(
            offers: offers,
            participations: participations,
            entitlements: entitlements,
            holdings: holdings,
            profile: profile,
            from: range.start,
            to: range.end,
            localTimeZone: localTimeZone
        )
    }

    public static func planCalendarEvents(
        offers: [OfferRecord],
        participations: [ParticipationRecord],
        entitlements: [EntitlementRecord],
        holdings: [HoldingRecord] = [],
        profile: UserProfileRecord = UserProfileRecord(),
        from startCivil: CivilDate,
        to endCivil: CivilDate,
        localTimeZone: TimeZone = .current
    ) -> [CalendarEvent] {
        guard startCivil <= endCivil,
              let rawStart = startCivil.date(in: localTimeZone.identifier, hour: 0, minute: 0),
              let rawEnd = endCivil.addingDays(1).date(in: localTimeZone.identifier, hour: 0, minute: 0) else {
            return []
        }
        // Pad the UTC search window by 2 days on both sides so occurrences whose governing calendar date
        // lies in [startCivil, endCivil] are never clipped by cross-timezone offsets.
        let startInstant = rawStart.addingTimeInterval(-2 * 86_400)
        let endInstant = rawEnd.addingTimeInterval(2 * 86_400)

        var events: [CalendarEvent] = []

        // Tracked campaign occurrences
        let occurrences = expandTrackedOccurrences(
            offers: offers,
            participations: participations,
            holdings: holdings,
            profile: profile,
            from: startInstant,
            to: endInstant,
            localTimeZone: localTimeZone,
            includeInactiveStates: true
        )
        for occ in occurrences where occ.localDate >= startCivil && occ.localDate <= endCivil {
            guard occ.effectiveState != .skipped && occ.effectiveState != .stopped else { continue }
            events.append(
                CalendarEvent(
                    identity: .trackedOccurrence(occ.identity),
                    targetRecordID: occ.offerID,
                    localDate: occ.localDate,
                    exactTime: occ.exactTime,
                    governingTimeZoneID: occ.governingTimeZoneID,
                    title: "\(occ.issuer) · \(occ.offerTitle)",
                    subtitle: occ.effectiveState == .enrolled ? "已报名" : occ.label,
                    periodKey: occ.periodKey,
                    occurrenceState: occ.effectiveState,
                    airlineEvent: nil,
                    isMuted: false,
                    remindersEnabled: occ.remindersEnabled
                )
            )
        }

        // Non-airline wallet expiries & official promised payout deadlines (shared projection)
        for walletEvent in projectWalletEvents(entitlements: entitlements, localTimeZone: localTimeZone)
        where walletEvent.localDate >= startCivil && walletEvent.localDate <= endCivil {
            let subtitle: String
            switch walletEvent.kind {
            case .expiry(let isClaimable):
                subtitle = isClaimable ? "待领取截止" : "权益到期"
            case .promisedPayoutDeadline:
                subtitle = "最晚发放截止"
            }
            events.append(
                CalendarEvent(
                    identity: walletEvent.identity,
                    targetRecordID: walletEvent.entitlementID,
                    localDate: walletEvent.localDate,
                    exactTime: walletEvent.exactTime,
                    governingTimeZoneID: localTimeZone.identifier,
                    title: walletEvent.displayTitle,
                    subtitle: subtitle,
                    periodKey: walletEvent.periodKey,
                    occurrenceState: nil,
                    airlineEvent: nil,
                    isMuted: walletEvent.isMuted,
                    remindersEnabled: !walletEvent.isMuted
                )
            )
        }

        // Airline validity events (Decision D)
        let airlineEvents = planAirlineValidityEvents(entitlements: entitlements, localTimeZone: localTimeZone)
        for air in airlineEvents where air.localDate >= startCivil && air.localDate <= endCivil {
            events.append(
                CalendarEvent(
                    identity: .airlineValidity(air.identity),
                    targetRecordID: air.entitlementID,
                    localDate: air.localDate,
                    exactTime: nil,
                    governingTimeZoneID: air.timeZoneIdentifier,
                    title: air.title,
                    subtitle: air.detailSummary,
                    periodKey: nil,
                    occurrenceState: nil,
                    airlineEvent: air,
                    isMuted: air.isMuted,
                    remindersEnabled: !air.isMuted
                )
            )
        }

        return events.sorted { lhs, rhs in
            if lhs.localDate != rhs.localDate { return lhs.localDate < rhs.localDate }
            if let lt = lhs.exactTime, let rt = rhs.exactTime, lt != rt { return lt < rt }
            return lhs.identity.stableID < rhs.identity.stableID
        }
    }

    // MARK: - Scheduled-Only Notification Planning

    public static func planReminders(
        offers: [OfferRecord],
        participations: [ParticipationRecord],
        entitlements: [EntitlementRecord],
        holdings: [HoldingRecord] = [],
        profile: UserProfileRecord,
        device: ReminderDeviceRole,
        syncEnabled: Bool,
        now: Date = Date(),
        horizonDays: Int = 30,
        localTimeZone: TimeZone = .current
    ) -> [ScheduledReminder] {
        let horizonEnd = now.addingTimeInterval(TimeInterval(horizonDays) * 86_400)
        let daytimeHour = max(0, min(23, profile.daytimeReminderHour))
        var reminders: [ScheduledReminder] = []

        let isPrimary = shouldScheduleNormalOn(
            device: device,
            setting: profile.primaryReminderDevice,
            syncEnabled: syncEnabled
        )

        // MARK: Trigger 1A & Trigger 4 — Wallet Expiry (7d + 1d) & Bounded Overdue Payout Checks (D+1, D+8)
        if isPrimary {
            for walletEvent in projectWalletEvents(entitlements: entitlements, localTimeZone: localTimeZone)
            where !walletEvent.isMuted {
                switch walletEvent.kind {
                case .expiry(let isClaimable):
                    let bodyPrefix = isClaimable ? "待领取权益即将截止" : "卡包权益即将到期"
                    switch walletEvent.deadline {
                    case .dateOnly(let civil):
                        reminders.append(contentsOf: makeDateOnlyLeadReminders(
                            eventIdentity: walletEvent.identity,
                            kind: .walletExpiry,
                            targetRecordID: walletEvent.entitlementID,
                            title: walletEvent.displayTitle,
                            bodyPrefix: bodyPrefix,
                            localDate: civil,
                            dayLeads: [("7d", 7), ("1d", 1)],
                            daytimeHour: daytimeHour,
                            governingTimeZoneID: localTimeZone.identifier,
                            profile: profile,
                            now: now,
                            horizonEnd: horizonEnd,
                            localTimeZone: localTimeZone
                        ))
                    case .timed(let deadline):
                        reminders.append(contentsOf: makeTimedLeadReminders(
                            eventIdentity: walletEvent.identity,
                            kind: .walletExpiry,
                            targetRecordID: walletEvent.entitlementID,
                            title: walletEvent.displayTitle,
                            bodyPrefix: bodyPrefix,
                            deadline: deadline,
                            leads: [("7d", 7 * 86_400), ("1d", 86_400)],
                            isMustGrab: false,
                            governingTimeZoneID: localTimeZone.identifier,
                            profile: profile,
                            now: now,
                            horizonEnd: horizonEnd,
                            localTimeZone: localTimeZone
                        ))
                    }

                case .promisedPayoutDeadline:
                    for (label, daysAfter) in [("d+1", 1), ("d+8", 8)] {
                        let rawFire: Date?
                        switch walletEvent.deadline {
                        case .dateOnly(let civil):
                            rawFire = civil.addingDays(daysAfter).date(in: localTimeZone.identifier, hour: daytimeHour, minute: 0)
                        case .timed(let deadline):
                            rawFire = deadline.addingTimeInterval(TimeInterval(daysAfter) * 86_400)
                        }
                        guard let fire = rawFire else { continue }
                        guard let finalFire = adjustOrdinaryReminderForQuietHours(
                            fireDate: fire,
                            deadline: nil,
                            profile: profile,
                            localTimeZone: localTimeZone
                        ), finalFire > now, finalFire <= horizonEnd else {
                            continue
                        }
                        reminders.append(
                            ScheduledReminder(
                                stableID: "\(walletEvent.identity.stableID):\(label)",
                                kind: .overduePayoutCheck,
                                targetRecordID: walletEvent.entitlementID,
                                title: walletEvent.displayTitle,
                                body: "已过官方最晚发放日，请核对奖励到账情况（\(label.uppercased())）",
                                fireDate: finalFire,
                                isMustGrab: false,
                                eventIdentity: walletEvent.identity,
                                periodKey: walletEvent.periodKey,
                                governingTimeZoneID: localTimeZone.identifier
                            )
                        )
                    }
                }
            }

            // MARK: Trigger 1B — Verified Airline Validity Events (Decision D, 7d + 1d, Q1, C5)
            let airlineEvents = planAirlineValidityEvents(entitlements: entitlements, localTimeZone: localTimeZone)
            for air in airlineEvents where !air.isMuted {
                let eventID = ActionEventIdentity.airlineValidity(air.identity)
                reminders.append(contentsOf: makeDateOnlyLeadReminders(
                    eventIdentity: eventID,
                    kind: .airlineValidity,
                    targetRecordID: air.entitlementID,
                    title: air.title,
                    bodyPrefix: air.detailSummary,
                    localDate: air.localDate,
                    dayLeads: [("7d", 7), ("1d", 1)],
                    daytimeHour: daytimeHour,
                    governingTimeZoneID: air.timeZoneIdentifier,
                    airlineLocalDate: air.localDate,
                    airlineEventKind: air.kind,
                    profile: profile,
                    now: now,
                    horizonEnd: horizonEnd,
                    localTimeZone: localTimeZone
                ))
            }
        }

        // MARK: Triggers 2 & 3 — Opt-In Tracked Occurrences (Enrollment Deadlines & Timed Drops)
        // Expand slightly past horizonEnd (by 8 days) so 7d/1d leads or pre-quiet drops whose fireDate falls inside horizon are captured.
        let expansionEnd = horizonEnd.addingTimeInterval(8 * 86_400)
        let occurrences = expandTrackedOccurrences(
            offers: offers,
            participations: participations,
            holdings: holdings,
            profile: profile,
            from: now,
            to: expansionEnd,
            localTimeZone: localTimeZone,
            includeInactiveStates: false
        )

        var ruleFireDatesByParticipation: [String: [Date]] = [:]

        for occ in occurrences where occ.remindersEnabled {
            let eventID = ActionEventIdentity.trackedOccurrence(occ.identity)

            switch occ.identity.kind {
            case .enrollmentWindow, .campaignDeadline:
                // C4: Only timed drops support must_grab; enrollment/deadline reminders always follow primary device.
                guard isPrimary else { continue }
                let generated: [ScheduledReminder]
                if let deadline = occ.exactTime {
                    generated = makeTimedLeadReminders(
                        eventIdentity: eventID,
                        kind: .trackedDeadline,
                        targetRecordID: occ.offerID,
                        title: "\(occ.issuer) · \(occ.offerTitle)",
                        bodyPrefix: "活动报名/截止提醒",
                        deadline: deadline,
                        leads: [("1d", 86_400), ("1h", 3_600)],
                        isMustGrab: false,
                        periodKey: occ.periodKey,
                        occurrenceStateKey: occ.identity.stateKey,
                        governingTimeZoneID: occ.governingTimeZoneID,
                        profile: profile,
                        now: now,
                        horizonEnd: horizonEnd,
                        localTimeZone: localTimeZone
                    )
                } else {
                    // C3: Date-only deadlines use designated daytime reminder hour; NEVER fabricate 18:00 or 1h lead.
                    generated = makeDateOnlyLeadReminders(
                        eventIdentity: eventID,
                        kind: .trackedDeadline,
                        targetRecordID: occ.offerID,
                        title: "\(occ.issuer) · \(occ.offerTitle)",
                        bodyPrefix: "活动报名/截止提醒",
                        localDate: occ.localDate,
                        dayLeads: [("1d", 1)],
                        daytimeHour: daytimeHour,
                        periodKey: occ.periodKey,
                        occurrenceStateKey: occ.identity.stateKey,
                        governingTimeZoneID: occ.governingTimeZoneID,
                        profile: profile,
                        now: now,
                        horizonEnd: horizonEnd,
                        localTimeZone: localTimeZone
                    )
                }
                for r in generated {
                    ruleFireDatesByParticipation[occ.participationID, default: []].append(r.fireDate)
                }
                reminders.append(contentsOf: generated)

            case .timedDrop:
                guard let opening = occ.exactTime else { continue }
                let isMustGrab = (occ.reminderLevel == .mustGrab) && occ.isMustGrabEligible
                // Q2: must_grab schedules redundantly on BOTH devices; ordinary drops follow primary device (C8).
                guard isMustGrab || isPrimary else { continue }

                let rawFire = opening.addingTimeInterval(-600) // 10 minutes before opening
                guard let finalFire = adjustTimedDropForQuietHours(
                    rawFireDate: rawFire,
                    opening: opening,
                    isMustGrab: isMustGrab,
                    profile: profile,
                    now: now,
                    localTimeZone: localTimeZone
                ), finalFire > now, finalFire <= horizonEnd, finalFire < opening else {
                    continue
                }

                let isPreQuiet = !isMustGrab && finalFire < rawFire
                let reminder = ScheduledReminder(
                    stableID: "\(occ.identity.stableID):10m",
                    kind: .timedDrop,
                    targetRecordID: occ.offerID,
                    title: "\(occ.issuer) · \(occ.offerTitle)",
                    body: isPreQuiet ? "免打扰时段内开抢，已提前提醒" : "10 分钟后定时开抢",
                    fireDate: finalFire,
                    isMustGrab: isMustGrab,
                    eventIdentity: eventID,
                    periodKey: occ.periodKey,
                    occurrenceStateKey: occ.identity.stateKey,
                    governingTimeZoneID: occ.governingTimeZoneID
                )
                ruleFireDatesByParticipation[occ.participationID, default: []].append(finalFire)
                reminders.append(reminder)

            case .personalReminder:
                continue
            }
        }

        // MARK: Trigger 5 — Offline iPhone Personal Reminder Times (C3, deduplicated against Mac rule plans)
        if isPrimary {
            let offerByID = Dictionary(
                uniqueKeysWithValues: offers.filter { $0.deletedAt == nil }.map { ($0.id, $0) }
            )
            for part in participations {
                guard part.trackingEnabled else { continue }
                guard part.enrollmentState != .stopped && part.enrollmentState != .skipped else { continue }
                guard let offer = offerByID[part.offerId] else { continue }
                guard !isCampaignExplicitlyStopped(offer) else { continue }

                let fitStatus = evaluateEffectiveFit(offer: offer, holdings: holdings, profile: profile)
                if fitStatus == .ineligible && part.enrollmentState != .enrolled {
                    continue
                }

                let existingRuleFires = ruleFireDatesByParticipation[part.id] ?? []
                var emittedPersonalFires: [Date] = []
                let activePersonalReminders = part.personalReminders
                    .filter(\.isActive)
                    .sorted { lhs, rhs in
                        let left = FieldClock.key(lhs.fireAt), right = FieldClock.key(rhs.fireAt)
                        if left != right { return left < right }
                        return lhs.id < rhs.id
                    }
                for pr in activePersonalReminders {
                    guard let rawFire = ISO8601Timestamp.date(from: pr.fireAt),
                          TimeZone(identifier: pr.timeZone) != nil else {
                        continue
                    }
                    let occID = OccurrenceIdentity(
                        participationID: part.id,
                        offerID: offer.id,
                        periodKey: part.periodKey,
                        kind: .personalReminder,
                        slotKey: pr.id
                    )
                    if let st = part.occurrenceState(for: occID)?.status, st == .skipped || st == .enrolled {
                        continue
                    }
                    guard let finalFire = adjustOrdinaryReminderForQuietHours(
                        fireDate: rawFire,
                        deadline: nil,
                        profile: profile,
                        localTimeZone: localTimeZone
                    ),
                    PersonalReminderTime.isValidFutureInstant(fireDate: finalFire, now: now, timeZoneIdentifier: pr.timeZone),
                    finalFire <= horizonEnd else {
                        continue
                    }
                    // Deduplicate against final (post-quiet-hour) rule fire times within 10 minutes
                    // and against colliding deferred personal reminders on the same participation.
                    if existingRuleFires.contains(where: { abs($0.timeIntervalSince(finalFire)) <= 600 }) {
                        continue
                    }
                    if emittedPersonalFires.contains(where: { $0 == finalFire }) {
                        continue
                    }
                    emittedPersonalFires.append(finalFire)
                    reminders.append(
                        ScheduledReminder(
                            stableID: "\(occID.stableID):at",
                            kind: .personalReminder,
                            targetRecordID: offer.id,
                            title: "\(offer.issuer) · \(offer.title)",
                            body: pr.label ?? "个人活动提醒",
                            fireDate: finalFire,
                            isMustGrab: false,
                            eventIdentity: .trackedOccurrence(occID),
                            periodKey: part.periodKey,
                            occurrenceStateKey: occID.stateKey,
                            governingTimeZoneID: pr.timeZone
                        )
                    )
                }
            }
        }

        // Deduplicate by stableID and sort by urgency (fireDate, must_grab, stableID)
        var uniqueByID: [String: ScheduledReminder] = [:]
        for r in reminders {
            uniqueByID[r.stableID] = r
        }
        let sorted = uniqueByID.values.sorted { lhs, rhs in
            if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
            if lhs.isMustGrab != rhs.isMustGrab { return lhs.isMustGrab }
            return lhs.stableID < rhs.stableID
        }

        if device == .iphone && sorted.count > iosRequestCap {
            // Preserve must_grab items first, then earliest remaining within iOS 60-request window.
            let mustGrabs = sorted.filter(\.isMustGrab)
            let others = sorted.filter { !$0.isMustGrab }
            let combined = Array((mustGrabs + others).prefix(iosRequestCap))
            return combined.sorted { $0.fireDate < $1.fireDate }
        }
        return sorted
    }

    public static func shouldScheduleNormalOn(
        device: ReminderDeviceRole,
        setting: PrimaryReminderDevice,
        syncEnabled: Bool
    ) -> Bool {
        switch setting {
        case .both:
            return true
        case .iphone:
            return device == .iphone
        case .mac:
            return device == .mac
        case .auto:
            // Default iPhone when paired (syncEnabled), Mac when sync is Off.
            return syncEnabled ? (device == .iphone) : (device == .mac)
        }
    }

    // MARK: - Internal Helpers (Shared with PendingActionPlanner & WalletRepository)

    static func isAirlineValidityAccount(_ entitlement: EntitlementRecord) -> Bool {
        entitlement.family == .pointsMilesAccount
    }

    static func isActiveExpirableEntitlement(_ entitlement: EntitlementRecord) -> Bool {
        entitlement.deletedAt == nil && (entitlement.state == .available || entitlement.state == .claimable)
    }

    /// Counts distinct confirmed quota uses across all participations relevant to `quota.period`
    /// within the same `(offerId, subjectHoldingId)` scope as `participation`.
    static func quotaUseCount(
        for participation: ParticipationRecord,
        quota: PeriodQuota,
        participations: [ParticipationRecord]
    ) -> Int {
        var usedIDs = Set(participation.quotaUseIds)
        for other in participations where other.id != participation.id {
            guard other.offerId == participation.offerId,
                  other.subjectHoldingId == participation.subjectHoldingId,
                  isParticipation(other, inQuotaScopeOf: participation, period: quota.period) else {
                continue
            }
            usedIDs.formUnion(other.quotaUseIds)
        }
        return usedIDs.count
    }

    /// Returns `true` when `quota` is exhausted for `participation` across all relevant `participations`.
    static func isQuotaExhausted(
        for participation: ParticipationRecord,
        quota: PeriodQuota?,
        participations: [ParticipationRecord]
    ) -> Bool {
        guard let quota else { return false }
        return quotaUseCount(for: participation, quota: quota, participations: participations) >= max(0, quota.count)
    }

    private static func isParticipation(
        _ other: ParticipationRecord,
        inQuotaScopeOf target: ParticipationRecord,
        period: QuotaPeriod
    ) -> Bool {
        switch period {
        case .total:
            return true
        case .yearly:
            guard let targetBounds = periodBounds(for: target.periodKey),
                  let otherBounds = periodBounds(for: other.periodKey),
                  targetBounds.start.year == targetBounds.end.year,
                  otherBounds.start.year == otherBounds.end.year else {
                return other.periodKey == target.periodKey
            }
            return otherBounds.start.year == targetBounds.start.year
        case .quarterly:
            guard let targetBounds = periodBounds(for: target.periodKey),
                  let otherBounds = periodBounds(for: other.periodKey),
                  targetBounds.start.year == targetBounds.end.year,
                  otherBounds.start.year == otherBounds.end.year else {
                return other.periodKey == target.periodKey
            }
            let targetStartQ = (targetBounds.start.month - 1) / 3
            let targetEndQ = (targetBounds.end.month - 1) / 3
            let otherStartQ = (otherBounds.start.month - 1) / 3
            let otherEndQ = (otherBounds.end.month - 1) / 3
            guard targetStartQ == targetEndQ, otherStartQ == otherEndQ else {
                return other.periodKey == target.periodKey
            }
            return otherBounds.start.year == targetBounds.start.year && otherStartQ == targetStartQ
        case .monthly:
            guard let targetBounds = periodBounds(for: target.periodKey),
                  let otherBounds = periodBounds(for: other.periodKey),
                  targetBounds.start.year == targetBounds.end.year,
                  targetBounds.start.month == targetBounds.end.month,
                  otherBounds.start.year == otherBounds.end.year,
                  otherBounds.start.month == otherBounds.end.month else {
                return other.periodKey == target.periodKey
            }
            return otherBounds.start.year == targetBounds.start.year
                && otherBounds.start.month == targetBounds.start.month
        case .weekly, .daily:
            return other.periodKey == target.periodKey
        }
    }

    /// Returns `true` when the user explicitly stopped tracking the campaign (`trackedAt` cleared
    /// with a recorded `user_field_ts_json["tracked_at"]` timestamp). Direct test fixtures with an
    /// empty timestamp map and `trackingEnabled == true` remain active.
    public static func isCampaignExplicitlyStopped(_ offer: OfferRecord) -> Bool {
        offer.trackedAt == nil && offer.userFieldTimestamps["tracked_at"] != nil
    }

    static func parseDeadline(_ raw: String) -> ParsedDeadline? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "长期" else { return nil }
        if let instant = ISO8601Timestamp.date(from: trimmed) {
            return .timed(instant)
        }
        if let civil = CivilDate(isoString: trimmed) {
            return .dateOnly(civil)
        }
        return nil
    }

    static func evaluateEffectiveFit(
        offer: OfferRecord,
        holdings: [HoldingRecord],
        profile: UserProfileRecord
    ) -> FitStatus {
        if let override = offer.fitOverride {
            return override == .eligible ? .eligible : .ineligible
        }
        guard offer.fitPredicate != nil else { return .eligible }
        return FitEvaluator.evaluate(
            offer: offer,
            holdings: holdings,
            catalogInitialized: profile.catalogInitialized
        )
    }

    static func civilDate(of date: Date, in timeZone: TimeZone) -> CivilDate {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return CivilDate(year: comps.year ?? 1970, month: comps.month ?? 1, day: comps.day ?? 1)
    }

    private static func dateComponents(of date: Date, in timeZone: TimeZone) -> (civil: CivilDate, hour: Int, minute: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let civil = CivilDate(year: comps.year ?? 1970, month: comps.month ?? 1, day: comps.day ?? 1)
        return (civil, comps.hour ?? 0, comps.minute ?? 0)
    }

    static func periodBounds(for periodKey: String) -> (start: CivilDate, end: CivilDate)? {
        let key = periodKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // "YYYY-MM"
        let parts = key.split(separator: "-")
        if parts.count == 2, let year = Int(parts[0]) {
            if let month = Int(parts[1]), (1...12).contains(month) {
                return monthBounds(year: year, month: month)
            }
            // "YYYY-Q[1-4]"
            if parts[1].count == 2, parts[1].hasPrefix("Q"), let q = Int(parts[1].dropFirst()), (1...4).contains(q) {
                let startMonth = (q - 1) * 3 + 1
                let endMonth = startMonth + 2
                guard let first = monthBounds(year: year, month: startMonth)?.start,
                      let last = monthBounds(year: year, month: endMonth)?.end else {
                    return nil
                }
                return (first, last)
            }
        }
        // "YYYY"
        if key.count == 4, let year = Int(key), (1900...2200).contains(year) {
            return (CivilDate(year: year, month: 1, day: 1), CivilDate(year: year, month: 12, day: 31))
        }
        return nil
    }

    static func monthBounds(year: Int, month: Int) -> (start: CivilDate, end: CivilDate)? {
        guard (1900...2200).contains(year), (1...12).contains(month) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let first = cal.date(from: DateComponents(year: year, month: month, day: 1, hour: 12)),
              let range = cal.range(of: .day, in: .month, for: first) else {
            return nil
        }
        return (
            CivilDate(year: year, month: month, day: 1),
            CivilDate(year: year, month: month, day: range.count)
        )
    }

    // MARK: - Lead Reminder Builders

    private static func makeDateOnlyLeadReminders(
        eventIdentity: ActionEventIdentity,
        kind: ReminderTriggerKind,
        targetRecordID: String,
        title: String,
        bodyPrefix: String,
        localDate: CivilDate,
        dayLeads: [(String, Int)],
        daytimeHour: Int,
        periodKey: String? = nil,
        occurrenceStateKey: String? = nil,
        governingTimeZoneID: String,
        airlineLocalDate: CivilDate? = nil,
        airlineEventKind: AirlineEventKind? = nil,
        profile: UserProfileRecord,
        now: Date,
        horizonEnd: Date,
        localTimeZone: TimeZone
    ) -> [ScheduledReminder] {
        // Business validity ends at the end of `localDate` in the governing zone.
        let endOfValidityDay = localDate.addingDays(1).date(in: governingTimeZoneID, hour: 0, minute: 0)
        var out: [ScheduledReminder] = []

        for (label, daysBefore) in dayLeads {
            let reminderDate = localDate.addingDays(-daysBefore)
            guard let rawFire = reminderDate.date(in: localTimeZone.identifier, hour: daytimeHour, minute: 0) else {
                continue
            }
            guard let finalFire = adjustOrdinaryReminderForQuietHours(
                fireDate: rawFire,
                deadline: endOfValidityDay,
                profile: profile,
                localTimeZone: localTimeZone
            ), finalFire > now, finalFire <= horizonEnd else {
                continue
            }
            let leadText = daysBefore == 0 ? "今日截止" : "提前 \(label)"
            out.append(
                ScheduledReminder(
                    stableID: "\(eventIdentity.stableID):\(label)",
                    kind: kind,
                    targetRecordID: targetRecordID,
                    title: title,
                    body: "\(bodyPrefix)（\(leadText)）",
                    fireDate: finalFire,
                    isMustGrab: false,
                    eventIdentity: eventIdentity,
                    periodKey: periodKey,
                    occurrenceStateKey: occurrenceStateKey,
                    airlineLocalDate: airlineLocalDate,
                    airlineEventKind: airlineEventKind,
                    governingTimeZoneID: governingTimeZoneID
                )
            )
        }
        return out
    }

    private static func makeTimedLeadReminders(
        eventIdentity: ActionEventIdentity,
        kind: ReminderTriggerKind,
        targetRecordID: String,
        title: String,
        bodyPrefix: String,
        deadline: Date,
        leads: [(String, TimeInterval)],
        isMustGrab: Bool,
        periodKey: String? = nil,
        occurrenceStateKey: String? = nil,
        governingTimeZoneID: String,
        profile: UserProfileRecord,
        now: Date,
        horizonEnd: Date,
        localTimeZone: TimeZone
    ) -> [ScheduledReminder] {
        var out: [ScheduledReminder] = []
        for (label, offset) in leads {
            let rawFire = deadline.addingTimeInterval(-offset)
            let finalFire: Date?
            if isMustGrab {
                finalFire = rawFire
            } else {
                finalFire = adjustOrdinaryReminderForQuietHours(
                    fireDate: rawFire,
                    deadline: deadline,
                    profile: profile,
                    localTimeZone: localTimeZone
                )
            }
            guard let fire = finalFire, fire > now, fire < deadline, fire <= horizonEnd else {
                continue
            }
            out.append(
                ScheduledReminder(
                    stableID: "\(eventIdentity.stableID):\(label)",
                    kind: kind,
                    targetRecordID: targetRecordID,
                    title: title,
                    body: "\(bodyPrefix)（提前 \(label)）",
                    fireDate: fire,
                    isMustGrab: isMustGrab,
                    eventIdentity: eventIdentity,
                    periodKey: periodKey,
                    occurrenceStateKey: occurrenceStateKey,
                    governingTimeZoneID: governingTimeZoneID
                )
            )
        }
        return out
    }

    // MARK: - Quiet Hours Rules (C7)

    private static func isInQuietHours(_ date: Date, profile: UserProfileRecord, localTimeZone: TimeZone) -> Bool {
        let start = profile.quietStartHour
        let end = profile.quietEndHour
        guard start != end else { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = localTimeZone
        let hour = cal.component(.hour, from: date)
        if start > end {
            return hour >= start || hour < end
        } else {
            return hour >= start && hour < end
        }
    }

    private static func quietWindowBounds(containing date: Date, profile: UserProfileRecord, localTimeZone: TimeZone) -> (start: Date, end: Date)? {
        let startH = profile.quietStartHour
        let endH = profile.quietEndHour
        guard startH != endH else { return nil }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = localTimeZone
        let hour = cal.component(.hour, from: date)

        let startDay: Date
        let endDay: Date
        if startH > endH {
            if hour >= startH {
                startDay = date
                endDay = cal.date(byAdding: .day, value: 1, to: date) ?? date
            } else {
                startDay = cal.date(byAdding: .day, value: -1, to: date) ?? date
                endDay = date
            }
        } else {
            startDay = date
            endDay = date
        }

        var startComps = cal.dateComponents([.year, .month, .day], from: startDay)
        startComps.hour = startH
        startComps.minute = 0
        startComps.second = 0

        var endComps = cal.dateComponents([.year, .month, .day], from: endDay)
        endComps.hour = endH
        endComps.minute = 0
        endComps.second = 0

        guard let windowStart = cal.date(from: startComps),
              let windowEnd = cal.date(from: endComps) else {
            return nil
        }
        return (windowStart, windowEnd)
    }

    /// Defers ordinary reminders inside quiet hours to `quietEndHour:00` only if still before `deadline`.
    private static func adjustOrdinaryReminderForQuietHours(
        fireDate: Date,
        deadline: Date?,
        profile: UserProfileRecord,
        localTimeZone: TimeZone
    ) -> Date? {
        guard isInQuietHours(fireDate, profile: profile, localTimeZone: localTimeZone) else {
            return fireDate
        }
        guard let window = quietWindowBounds(containing: fireDate, profile: profile, localTimeZone: localTimeZone) else {
            return fireDate
        }
        if let deadline, window.end >= deadline {
            return nil
        }
        return window.end
    }

    /// Quiet-hour handling for timed drops (C7):
    /// - `must_grab` runs on schedule even during quiet hours.
    /// - Ordinary timed drops outside quiet hours run on schedule.
    /// - Ordinary timed drops inside quiet hours defer to `quietEnd` if still before `opening`;
    ///   otherwise schedule ONCE before quiet hours start (`quietStart - 10m`);
    ///   if that pre-quiet moment has already passed, skip silently.
    private static func adjustTimedDropForQuietHours(
        rawFireDate: Date,
        opening: Date,
        isMustGrab: Bool,
        profile: UserProfileRecord,
        now: Date,
        localTimeZone: TimeZone
    ) -> Date? {
        if isMustGrab {
            return rawFireDate > now ? rawFireDate : nil
        }
        guard isInQuietHours(rawFireDate, profile: profile, localTimeZone: localTimeZone) else {
            return rawFireDate > now ? rawFireDate : nil
        }
        guard let window = quietWindowBounds(containing: rawFireDate, profile: profile, localTimeZone: localTimeZone) else {
            return rawFireDate > now ? rawFireDate : nil
        }

        // 1) Defer to quietEnd only if still strictly before opening
        if window.end < opening && window.end > now {
            return window.end
        }

        // 2) Cannot defer in time: notify ONCE at the deterministic pre-quiet instant (`quietStart - 10m`)
        // when still in the future; skip silently once that pre-quiet moment has passed.
        let preQuietFire = window.start.addingTimeInterval(-600)
        return preQuietFire > now ? preQuietFire : nil
    }

    // MARK: - Drop Opening Expansion (Strict No-Fabrication & Period/Validity Bounding)

    private struct DropOpening {
        let instant: Date
        let civil: CivilDate
        let hour: Int
        let minute: Int
        let timeZoneID: String
    }

    private static func expandDropOpenings(
        _ drop: DropSchedule,
        from start: Date,
        to end: Date,
        periodBounds: (start: CivilDate, end: CivilDate)?,
        offerValidity: ParsedDeadline?
    ) -> [DropOpening] {
        guard let tz = TimeZone(identifier: drop.timezone) ?? TimeZone(identifier: "Asia/Shanghai") else {
            return []
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        var results: [DropOpening] = []

        func isWithinBounds(civil: CivilDate, instant: Date) -> Bool {
            guard instant >= start && instant <= end else { return false }
            if let pBounds = periodBounds {
                guard civil >= pBounds.start && civil <= pBounds.end else { return false }
            }
            if let validity = offerValidity {
                switch validity {
                case .dateOnly(let maxCivil):
                    guard civil <= maxCivil else { return false }
                case .timed(let maxInstant):
                    guard instant <= maxInstant else { return false }
                }
            }
            return true
        }

        switch drop.cadence {
        case .oneTime:
            guard let d = drop.oneTimeDate,
                  let dt = d.date(in: tz.identifier, hour: drop.hour, minute: drop.minute),
                  isWithinBounds(civil: d, instant: dt) else {
                return []
            }
            results.append(DropOpening(instant: dt, civil: d, hour: drop.hour, minute: drop.minute, timeZoneID: tz.identifier))

        case .daily, .weekly, .monthly:
            // Strict no-fabrication guards (Participation.md / ARCHITECTURE.md):
            // Never expand nil/empty weekly weekdays into daily, never fabricate day 1 for nil monthly dayOfMonth.
            if drop.cadence == .weekly {
                guard let weekdays = drop.weekdays, !weekdays.isEmpty else { return [] }
            }
            if drop.cadence == .monthly {
                guard let day = drop.dayOfMonth, (1...31).contains(day) else { return [] }
            }

            var cursor = cal.startOfDay(for: start)
            while cursor <= end {
                let comps = cal.dateComponents([.year, .month, .day, .weekday], from: cursor)
                guard let y = comps.year, let m = comps.month, let d = comps.day else { break }
                let civil = CivilDate(year: y, month: m, day: d)
                // Gregorian weekday: 1=Sun, 2=Mon...7=Sat -> ISO 1=Mon...7=Sun
                let isoWeekday = comps.weekday == 1 ? 7 : ((comps.weekday ?? 2) - 1)

                let matches: Bool
                switch drop.cadence {
                case .daily:
                    matches = true
                case .weekly:
                    matches = drop.weekdays?.contains(isoWeekday) ?? false
                case .monthly:
                    matches = (d == drop.dayOfMonth)
                case .oneTime:
                    matches = false
                }

                if matches {
                    var fireComps = DateComponents()
                    fireComps.year = y
                    fireComps.month = m
                    fireComps.day = d
                    fireComps.hour = drop.hour
                    fireComps.minute = drop.minute
                    if let dt = cal.date(from: fireComps), isWithinBounds(civil: civil, instant: dt) {
                        results.append(
                            DropOpening(
                                instant: dt,
                                civil: civil,
                                hour: drop.hour,
                                minute: drop.minute,
                                timeZoneID: tz.identifier
                            )
                        )
                    }
                }

                guard let next = cal.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
            }
        }

        return results
    }
}
