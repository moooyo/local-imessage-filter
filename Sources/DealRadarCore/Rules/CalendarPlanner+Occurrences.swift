import Foundation

/// Concrete expanded occurrence for a tracked campaign participation, shared across
/// Tracking, Calendar, Pending Actions, and Notifications.
public struct TrackedOccurrence: Equatable, Hashable, Sendable {
    public let identity: OccurrenceIdentity
    public let issuer: String
    public let offerTitle: String
    public let localDate: CivilDate
    public let exactTime: Date?
    public let governingTimeZoneID: String
    public let effectiveState: EnrollmentState
    public var remindersEnabled: Bool { reminderLevel != .off }
    public let reminderLevel: ReminderLevel
    public let requiresFitVerification: Bool
    public let label: String

    public var offerID: String { identity.offerID }
    public var participationID: String { identity.participationID }
    public var periodKey: String { identity.periodKey }
}

extension CalendarPlanner {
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
                            issuer: offer.issuer,
                            offerTitle: offer.title,
                            localDate: slot.civil,
                            exactTime: slot.exact,
                            governingTimeZoneID: slot.tzID,
                            effectiveState: occState,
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
                                    issuer: offer.issuer,
                                    offerTitle: offer.title,
                                    localDate: opening.civil,
                                    exactTime: opening.instant,
                                    governingTimeZoneID: opening.timeZoneID,
                                    effectiveState: occState,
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

    // MARK: - Quota Scoping (Shared with WalletRepository)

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

    private static func dateComponents(of date: Date, in timeZone: TimeZone) -> (civil: CivilDate, hour: Int, minute: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let civil = CivilDate(year: comps.year ?? 1970, month: comps.month ?? 1, day: comps.day ?? 1)
        return (civil, comps.hour ?? 0, comps.minute ?? 0)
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
