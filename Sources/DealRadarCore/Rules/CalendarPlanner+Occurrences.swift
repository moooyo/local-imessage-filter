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
    public let requiresEnrollmentVerification: Bool
    public var requiresVerification: Bool { requiresFitVerification || requiresEnrollmentVerification }
    public let label: String

    public var offerID: String { identity.offerID }
    public var participationID: String { identity.participationID }
    public var periodKey: String { identity.periodKey }

    public init(
        identity: OccurrenceIdentity,
        issuer: String,
        offerTitle: String,
        localDate: CivilDate,
        exactTime: Date?,
        governingTimeZoneID: String,
        effectiveState: EnrollmentState,
        reminderLevel: ReminderLevel,
        requiresFitVerification: Bool,
        requiresEnrollmentVerification: Bool = false,
        label: String
    ) {
        self.identity = identity
        self.issuer = issuer
        self.offerTitle = offerTitle
        self.localDate = localDate
        self.exactTime = exactTime
        self.governingTimeZoneID = governingTimeZoneID
        self.effectiveState = effectiveState
        self.reminderLevel = reminderLevel
        self.requiresFitVerification = requiresFitVerification
        self.requiresEnrollmentVerification = requiresEnrollmentVerification
        self.label = label
    }
}

/// Deduplicated, period- and validity-bounded enrollment deadline slot resolved in the offer's governing time zone.
struct ResolvedEnrollmentSlot: Equatable, Hashable, Sendable {
    let localDate: CivilDate
    let exactTime: Date?
    let slotKey: String
    let governingTimeZoneID: String
}

extension CalendarPlanner {
    // MARK: - Enrollment Deadline Slot Resolution (Reusable by Receipt Matching & Planning)

    /// Enumerates deduplicated, period- and validity-bounded enrollment deadline slots for `offer` in `periodKey`,
    /// resolved strictly in the offer's governing time zone (never the viewer's device time zone).
    static func resolvedEnrollmentSlots(
        for offer: OfferRecord,
        periodKey: String
    ) -> [ResolvedEnrollmentSlot] {
        let planning = offer.planningRules
        return resolvedEnrollmentSlots(
            for: offer,
            planning: planning,
            governingTimeZone: governingTimeZone(for: offer, planning: planning),
            periodBounds: periodBounds(for: periodKey),
            offerValidity: offer.deadline.flatMap(parseDeadline)
        )
    }

    private static func resolvedEnrollmentSlots(
        for offer: OfferRecord,
        planning: OfferPlanningRules?,
        governingTimeZone govTZ: TimeZone,
        periodBounds pBounds: (start: CivilDate, end: CivilDate)?,
        offerValidity: ParsedDeadline?
    ) -> [ResolvedEnrollmentSlot] {
        let effectiveMode = planning?.enrollmentMode ?? .unknown
        if effectiveMode == .auto || effectiveMode == EnrollmentMode.none {
            return []
        }

        var rawDeadlines: [String] = []
        if let first = planning?.enrollmentDeadline { rawDeadlines.append(first) }
        if let extra = planning?.additionalEnrollmentDeadlines { rawDeadlines.append(contentsOf: extra) }
        if rawDeadlines.isEmpty, let deadline = offer.deadline { rawDeadlines.append(deadline) }
        guard !rawDeadlines.isEmpty else { return [] }

        var seenSlotKeys: Set<String> = []
        var validSlots: [ResolvedEnrollmentSlot] = []
        for deadlineStr in rawDeadlines {
            guard let parsed = parseDeadline(deadlineStr) else { continue }
            let slot: ResolvedEnrollmentSlot
            switch parsed {
            case .dateOnly(let civil):
                slot = ResolvedEnrollmentSlot(
                    localDate: civil,
                    exactTime: nil,
                    slotKey: OccurrenceIdentity.dateSlotKey(civil),
                    governingTimeZoneID: govTZ.identifier
                )
            case .timed(let instant):
                // A timed slot keeps a stable key in the offer's governing time zone even when the viewer travels.
                let parts = dateComponents(of: instant, in: govTZ)
                slot = ResolvedEnrollmentSlot(
                    localDate: parts.civil,
                    exactTime: instant,
                    slotKey: OccurrenceIdentity.timedSlotKey(parts.civil, hour: parts.hour, minute: parts.minute),
                    governingTimeZoneID: govTZ.identifier
                )
            }

            if let pBounds, slot.localDate < pBounds.start || slot.localDate > pBounds.end { continue }
            if let offerValidity {
                switch offerValidity {
                case .dateOnly(let last):
                    if slot.localDate > last { continue }
                case .timed(let last):
                    if let exact = slot.exactTime {
                        if exact > last { continue }
                    } else {
                        guard let startOfDay = slot.localDate.date(in: govTZ.identifier, hour: 0, minute: 0),
                              startOfDay < last else {
                            continue
                        }
                    }
                }
            }
            guard seenSlotKeys.insert(slot.slotKey).inserted else { continue }
            validSlots.append(slot)
        }

        return validSlots.sorted { lhs, rhs in
            if lhs.localDate != rhs.localDate { return lhs.localDate < rhs.localDate }
            if let lt = lhs.exactTime, let rt = rhs.exactTime, lt != rt { return lt < rt }
            return lhs.slotKey < rhs.slotKey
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
        let quotaIndex = makeQuotaIndex(offers: offers, participations: participations)
        return expandTrackedOccurrences(
            offers: offers,
            participations: participations,
            holdings: holdings,
            profile: profile,
            from: startDate,
            to: endDate,
            localTimeZone: localTimeZone,
            includeInactiveStates: includeInactiveStates,
            quotaIndex: quotaIndex,
            includeDistinctCampaignDeadlines: false
        )
    }

    /// Projects even closed or ineligible slots for detail display. Never use these rows to schedule or confirm an action.
    public static func trackingDetailOccurrences(
        offer: OfferRecord,
        participation: ParticipationRecord,
        participations: [ParticipationRecord],
        holdings: [HoldingRecord],
        profile: UserProfileRecord,
        from startDate: Date,
        to endDate: Date
    ) -> [TrackedOccurrence] {
        expandTrackedOccurrences(
            offers: [offer], participations: [participation], holdings: holdings, profile: profile,
            from: startDate, to: endDate, includeInactiveStates: true,
            quotaIndex: makeQuotaIndex(offers: [offer], participations: participations),
            forDetailDisplay: true,
            includeDistinctCampaignDeadlines: false
        )
    }

    static func expandTrackedOccurrences(
        offers: [OfferRecord],
        participations: [ParticipationRecord],
        holdings: [HoldingRecord] = [],
        profile: UserProfileRecord = UserProfileRecord(),
        from startDate: Date,
        to endDate: Date,
        localTimeZone: TimeZone = .current,
        includeInactiveStates: Bool = false,
        quotaIndex: QuotaIndex,
        forDetailDisplay: Bool = false,
        includeDistinctCampaignDeadlines: Bool = true
    ) -> [TrackedOccurrence] {
        let offerByID = Dictionary(
            uniqueKeysWithValues: offers.filter { $0.deletedAt == nil }.map { ($0.id, $0) }
        )
        var results: [TrackedOccurrence] = []

        let utcStartCivil = civilDate(of: startDate, in: .gmt).addingDays(-1)
        let utcEndCivil = civilDate(of: endDate, in: .gmt).addingDays(1)

        for part in participations {
            guard let offer = offerByID[part.offerId] else { continue }
            if !forDetailDisplay {
                guard part.trackingEnabled, part.enrollmentState != .skipped,
                      !isCampaignExplicitlyStopped(offer),
                      isSubjectHoldingActive(part.subjectHoldingId, in: holdings) else { continue }
            }

            // Early-exit historical participations whose period bounds cannot overlap [startDate, endDate]
            // (with ±1 day timezone margin) before decoding `fit_json`, `planning_json`, or `occurrence_states_json`.
            let pBounds = periodBounds(for: part.periodKey)
            if !forDetailDisplay, let pBounds,
               (pBounds.end < utcStartCivil || pBounds.start > utcEndCivil) {
                continue
            }

            let planning = offer.planningRules
            let govTZ = governingTimeZone(for: offer, planning: planning)
            let govStartCivil = civilDate(of: startDate, in: govTZ)
            let govEndCivil = civilDate(of: endDate, in: govTZ)
            if !forDetailDisplay, let pBounds,
               (pBounds.end < govStartCivil || pBounds.start > govEndCivil) {
                continue
            }

            let fitStatus = evaluateEffectiveFit(offer: offer, holdings: holdings, profile: profile)
            let effectiveEnrollmentMode = planning?.enrollmentMode ?? .unknown
            let offerValidity = offer.deadline.flatMap(parseDeadline)
            let occurrenceStates = part.occurrenceStates

            // 1. Enrollment windows (independent from timed drops; never created for .auto or .none;
            // evaluated in the offer's governing time zone and bounded by confirmed period quota).
            let validSlots = resolvedEnrollmentSlots(
                for: offer,
                planning: planning,
                governingTimeZone: govTZ,
                periodBounds: pBounds,
                offerValidity: offerValidity
            )
            let enrollmentDates = Set(validSlots.map(\.localDate))
            let enrollmentFallback: EnrollmentState = validSlots.count > 1 ? .notEnrolled : part.enrollmentState

            for slot in validSlots {
                if let exact = slot.exactTime {
                    guard exact >= startDate && exact <= endDate else { continue }
                } else {
                    if case .timed(let last) = offerValidity, last <= startDate { continue }
                    guard slot.localDate >= govStartCivil && slot.localDate <= govEndCivil else { continue }
                }
                let identity = OccurrenceIdentity(
                    participationID: part.id,
                    offerID: offer.id,
                    periodKey: part.periodKey,
                    kind: .enrollmentWindow,
                    slotKey: slot.slotKey
                )
                let recordedState = occurrenceStates[identity.stateKey]?.status ?? enrollmentFallback
                // Ineligible offers never project unconfirmed opportunities, while preserving confirmed personal records.
                if !forDetailDisplay && fitStatus == .ineligible && recordedState != .enrolled {
                    continue
                }
                let slotQuotaExhausted = quotaIndex.isExhausted(
                    for: part,
                    quota: planning?.periodQuota,
                    on: slot.localDate
                )
                let occState: EnrollmentState
                if recordedState != .notEnrolled {
                    occState = recordedState
                } else if slotQuotaExhausted {
                    occState = .skipped
                } else {
                    occState = .notEnrolled
                }

                let requiresFitVerification = (fitStatus == .pending && occState != .enrolled)
                let requiresEnrollmentVerification = (effectiveEnrollmentMode == .unknown && occState != .enrolled)
                let label: String
                if requiresEnrollmentVerification && requiresFitVerification {
                    label = "核对资格与报名方式"
                } else if requiresEnrollmentVerification {
                    label = "核对报名方式"
                } else if requiresFitVerification {
                    label = "核对报名截止"
                } else {
                    label = "报名截止"
                }

                if includeInactiveStates || (occState != .skipped && occState != .enrolled) {
                    results.append(
                        TrackedOccurrence(
                            identity: identity,
                            issuer: offer.issuer,
                            offerTitle: offer.title,
                            localDate: slot.localDate,
                            exactTime: slot.exactTime,
                            governingTimeZoneID: slot.governingTimeZoneID,
                            effectiveState: occState,
                            reminderLevel: part.reminderLevel,
                            requiresFitVerification: requiresFitVerification,
                            requiresEnrollmentVerification: requiresEnrollmentVerification,
                            label: label
                        )
                    )
                }
            }

            // 2. Timed drops (strictly bounded by period, offer validity, per-slot confirmed quota, and per-occurrence state)
            if let drop = planning?.dropSchedule {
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
                    let recordedState = occurrenceStates[identity.stateKey]?.status
                    // Ineligible offers never project unconfirmed drops, while preserving confirmed personal records.
                    if !forDetailDisplay && fitStatus == .ineligible && recordedState != .enrolled {
                        continue
                    }
                    let openingQuotaExhausted = quotaIndex.isExhausted(
                        for: part,
                        quota: planning?.periodQuota,
                        on: opening.civil
                    )
                    let occState: EnrollmentState
                    if let recordedState, recordedState != .notEnrolled {
                        occState = recordedState
                    } else if openingQuotaExhausted {
                        occState = .skipped
                    } else {
                        occState = recordedState ?? .notEnrolled
                    }
                    let requiresFitVerification = (fitStatus == .pending && occState != .enrolled)
                    if includeInactiveStates || (occState != .skipped && occState != .enrolled) {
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
                                requiresEnrollmentVerification: false,
                                label: "定时开抢"
                            )
                        )
                    }
                }
            }

            // 3. Campaign deadline (primary occurrence when no enrollment window / drop schedule exists,
            // or distinct deadline on a date not already covered by an enrollment window when requested).
            let isPrimaryCampaignDeadline = (effectiveEnrollmentMode == .auto || effectiveEnrollmentMode == .none)
                && planning?.dropSchedule == nil
            if (isPrimaryCampaignDeadline || includeDistinctCampaignDeadlines),
               let offerValidity {
                let deadlineLocalDate: CivilDate
                let deadlineExactTime: Date?
                let deadlineSlotKey: String
                switch offerValidity {
                case .dateOnly(let civil):
                    deadlineLocalDate = civil
                    deadlineExactTime = nil
                    deadlineSlotKey = OccurrenceIdentity.dateSlotKey(civil)
                case .timed(let instant):
                    let parts = dateComponents(of: instant, in: govTZ)
                    deadlineLocalDate = parts.civil
                    deadlineExactTime = instant
                    deadlineSlotKey = OccurrenceIdentity.timedSlotKey(parts.civil, hour: parts.hour, minute: parts.minute)
                }

                let withinPeriod = pBounds.map { deadlineLocalDate >= $0.start && deadlineLocalDate <= $0.end } ?? true
                let withinWindow: Bool
                if let exact = deadlineExactTime {
                    withinWindow = exact >= startDate && exact <= endDate
                } else {
                    withinWindow = deadlineLocalDate >= govStartCivil && deadlineLocalDate <= govEndCivil
                }

                if withinPeriod && !enrollmentDates.contains(deadlineLocalDate) && withinWindow {
                    let identity = OccurrenceIdentity(
                        participationID: part.id,
                        offerID: offer.id,
                        periodKey: part.periodKey,
                        kind: .campaignDeadline,
                        slotKey: deadlineSlotKey
                    )
                    let recordedState = occurrenceStates[identity.stateKey]?.status ?? .notEnrolled
                    if forDetailDisplay || fitStatus != .ineligible || recordedState == .enrolled {
                        let deadlineQuotaExhausted = quotaIndex.isExhausted(
                            for: part,
                            quota: planning?.periodQuota,
                            on: deadlineLocalDate
                        )
                        let occState: EnrollmentState
                        if recordedState != .notEnrolled {
                            occState = recordedState
                        } else if deadlineQuotaExhausted {
                            occState = .skipped
                        } else {
                            occState = .notEnrolled
                        }
                        let requiresFitVerification = (fitStatus == .pending && occState != .enrolled)
                        if includeInactiveStates || (occState != .skipped && occState != .enrolled) {
                            results.append(
                                TrackedOccurrence(
                                    identity: identity,
                                    issuer: offer.issuer,
                                    offerTitle: offer.title,
                                    localDate: deadlineLocalDate,
                                    exactTime: deadlineExactTime,
                                    governingTimeZoneID: govTZ.identifier,
                                    effectiveState: occState,
                                    reminderLevel: isPrimaryCampaignDeadline ? part.reminderLevel : .off,
                                    requiresFitVerification: requiresFitVerification,
                                    requiresEnrollmentVerification: false,
                                    label: requiresFitVerification ? "核对活动截止" : "活动截止"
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

    /// Returns `false` when a card-scoped participation references a deactivated or deleted holding.
    /// When `holdings` is empty (e.g. planner unit tests using default `holdings: []`), returns `true`.
    static func isSubjectHoldingActive(_ subjectHoldingId: String?, in holdings: [HoldingRecord]) -> Bool {
        guard let holdingID = subjectHoldingId, !holdingID.isEmpty else { return true }
        if holdings.isEmpty { return true }
        return holdings.contains { $0.id == holdingID && $0.active }
    }

    // MARK: - Quota Scoping (Shared with WalletRepository & Reminders)

    private enum QuotaBucket: Hashable {
        case total
        case yearly(Int)
        case quarterly(Int, Int)
        case monthly(Int, Int)
        case weekly(weekStart: CivilDate)
        case daily(CivilDate)
    }

    /// Decode each participation once per expansion. Opaque IDs count only if the participation
    /// fits entirely within a single quota bucket; a month alone cannot identify a particular week
    /// or a mid-month reset cycle.
    struct QuotaIndex: Sendable {
        private struct Key: Hashable {
            let offer: String
            let holding: String?
            let bucket: QuotaBucket

            init(_ part: ParticipationRecord, _ bucket: QuotaBucket) {
                offer = part.offerId
                holding = part.subjectHoldingId
                self.bucket = bucket
            }
        }

        private let counts: [Key: Int]

        init(participations: [ParticipationRecord], quotasByOfferID: [String: PeriodQuota]) {
            var actions: [Key: Set<String>] = [:]
            if !quotasByOfferID.isEmpty {
                for part in participations where part.quotaUseIdsJSON != "[]" {
                    guard let quota = quotasByOfferID[part.offerId] else { continue }
                    lazy var fallback = quotaBucket(forPeriodKey: part.periodKey, quota: quota)
                    for use in ParticipationRecord.resolvedQuotaUses(from: part.quotaUseIds) {
                        let bucket = use.occurredOn.map { quotaBucket(for: $0, quota: quota) } ?? fallback
                        if let bucket { actions[Key(part, bucket), default: []].insert(use.actionId) }
                    }
                }
            }
            counts = actions.mapValues(\.count)
        }

        func count(for part: ParticipationRecord, quota: PeriodQuota, on day: CivilDate? = nil) -> Int {
            let bucket = day.map { quotaBucket(for: $0, quota: quota) }
                ?? quotaBucket(forPeriodKey: part.periodKey, quota: quota)
            guard let bucket else { return 0 }
            return counts[Key(part, bucket), default: 0]
        }

        func isExhausted(for part: ParticipationRecord, quota: PeriodQuota?, on day: CivilDate? = nil) -> Bool {
            guard let quota else { return false }
            return count(for: part, quota: quota, on: day) >= max(0, quota.count)
        }
    }

    static func makeQuotaIndex(
        offers: [OfferRecord],
        participations: [ParticipationRecord]
    ) -> QuotaIndex {
        // Only participations with recorded quota uses can ever populate QuotaIndex;
        // skip decoding `planning_json` across all library offers when no quota uses exist.
        var quotaOfferIDs = Set<String>()
        for part in participations where part.quotaUseIdsJSON != "[]" {
            quotaOfferIDs.insert(part.offerId)
        }
        guard !quotaOfferIDs.isEmpty else {
            return QuotaIndex(participations: [], quotasByOfferID: [:])
        }
        var quotasByOfferID: [String: PeriodQuota] = [:]
        quotasByOfferID.reserveCapacity(quotaOfferIDs.count)
        for offer in offers where offer.deletedAt == nil && quotaOfferIDs.contains(offer.id) {
            if let quota = offer.planningRules?.periodQuota {
                quotasByOfferID[offer.id] = quota
            }
        }
        return QuotaIndex(participations: participations, quotasByOfferID: quotasByOfferID)
    }

    private static func clampedDay(year: Int, month: Int, day: Int) -> Int {
        max(1, min(day, CivilDate.daysInMonth(year: year, month: month)))
    }

    private static func quotaBucket(for date: CivilDate, quota: PeriodQuota) -> QuotaBucket {
        switch quota.period {
        case .total:
            return .total
        case .yearly:
            let resetDay = quota.resetDay.map { max(1, min(31, $0)) } ?? 1
            if resetDay > 1 && date.month == 1 && date.day < clampedDay(year: date.year, month: 1, day: resetDay) {
                return .yearly(date.year - 1)
            }
            return .yearly(date.year)
        case .quarterly:
            let quarter = (date.month - 1) / 3 + 1
            let resetDay = quota.resetDay.map { max(1, min(31, $0)) } ?? 1
            let startMonth = (quarter - 1) * 3 + 1
            if resetDay > 1 && date.month == startMonth && date.day < clampedDay(year: date.year, month: startMonth, day: resetDay) {
                return quarter == 1 ? .quarterly(date.year - 1, 4) : .quarterly(date.year, quarter - 1)
            }
            return .quarterly(date.year, quarter)
        case .monthly:
            let resetDay = quota.resetDay.map { max(1, min(31, $0)) } ?? 1
            if resetDay > 1 && date.day < clampedDay(year: date.year, month: date.month, day: resetDay) {
                return date.month == 1 ? .monthly(date.year - 1, 12) : .monthly(date.year, date.month - 1)
            }
            return .monthly(date.year, date.month)
        case .weekly:
            let startWeekday = quota.resetDay.flatMap { (1...7).contains($0) ? $0 : nil } ?? 1
            let weekday = isoWeekday(of: date)
            let delta = (weekday - startWeekday + 7) % 7
            return .weekly(weekStart: date.addingDays(-delta))
        case .daily:
            return .daily(date)
        }
    }

    /// Returns `true` when `periodKey` does not fit within a single quota bucket for `quota`
    /// (for example, monthly caps under a quarterly key, or a mid-month `resetDay` splitting a calendar month),
    /// meaning quota uses require an explicit calendar date to be counted.
    static func requiresExplicitQuotaDate(forPeriodKey periodKey: String, quota: PeriodQuota) -> Bool {
        quotaBucket(forPeriodKey: periodKey, quota: quota) == nil
    }

    private static func quotaBucket(forPeriodKey periodKey: String, quota: PeriodQuota) -> QuotaBucket? {
        if quota.period == .total { return .total }
        guard let bounds = periodBounds(for: periodKey) else { return nil }
        let startBucket = quotaBucket(for: bounds.start, quota: quota)
        let endBucket = quotaBucket(for: bounds.end, quota: quota)
        return startBucket == endBucket ? startBucket : nil
    }

    private static func isoWeekday(of date: CivilDate) -> Int {
        let cal = ISO8601Timestamp.utcGregorianCalendar
        guard let dt = cal.date(from: DateComponents(year: date.year, month: date.month, day: date.day, hour: 12)) else {
            return 1
        }
        let raw = cal.component(.weekday, from: dt)
        return raw == 1 ? 7 : raw - 1
    }

    private static func dateComponents(of date: Date, in timeZone: TimeZone) -> (civil: CivilDate, hour: Int, minute: Int) {
        let cal = ISO8601Timestamp.gregorianCalendar(for: timeZone)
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
        let tz = TimeZone(identifier: drop.timezone) ?? ISO8601Timestamp.shanghaiTimeZone
        let cal = ISO8601Timestamp.gregorianCalendar(for: tz)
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
                    guard instant < maxInstant else { return false }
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
            // Strict no-fabrication & explicit period-bound guards (Participation.md / ARCHITECTURE.md):
            // Never expand recurring drops without explicit period bounds, never expand nil/empty weekly
            // weekdays into daily, and never fabricate day 1 for nil monthly dayOfMonth.
            guard let pBounds = periodBounds else { return [] }
            if drop.cadence == .weekly {
                guard let weekdays = drop.weekdays, !weekdays.isEmpty else { return [] }
            }
            if drop.cadence == .monthly {
                guard let day = drop.dayOfMonth, (1...31).contains(day) else { return [] }
            }

            // Clamp iteration strictly to the intersection of [start, end], periodBounds, and offerValidity.
            let startCivil = max(civilDate(of: start, in: tz), pBounds.start)
            var endCivil = min(civilDate(of: end, in: tz), pBounds.end)
            if case .dateOnly(let maxCivil) = offerValidity {
                endCivil = min(endCivil, maxCivil)
            } else if case .timed(let maxInstant) = offerValidity {
                endCivil = min(endCivil, civilDate(of: maxInstant, in: tz))
            }
            guard startCivil <= endCivil else { return [] }

            if drop.cadence == .monthly, let targetDay = drop.dayOfMonth {
                var y = startCivil.year
                var m = startCivil.month
                while y < endCivil.year || (y == endCivil.year && m <= endCivil.month) {
                    let maxDay: Int = switch m {
                    case 1, 3, 5, 7, 8, 10, 12: 31
                    case 4, 6, 9, 11: 30
                    default: ((y % 4 == 0 && y % 100 != 0) || y % 400 == 0) ? 29 : 28
                    }
                    if targetDay <= maxDay {
                        let civil = CivilDate(year: y, month: m, day: targetDay)
                        if civil >= startCivil && civil <= endCivil {
                            var fireComps = DateComponents()
                            fireComps.year = civil.year
                            fireComps.month = civil.month
                            fireComps.day = civil.day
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
                    }
                    m += 1
                    if m > 12 { m = 1; y += 1 }
                }
                return results
            }

            // Compute initial ISO weekday once via Calendar, then step using zero-ICU CivilDate.addingDays(1).
            guard let startAnchor = startCivil.date(in: tz.identifier, hour: 12) else { return [] }
            let rawWeekday = cal.component(.weekday, from: startAnchor)
            var isoWeekday = rawWeekday == 1 ? 7 : (rawWeekday - 1)
            let weekdaySet = drop.weekdays.map(Set.init) ?? []
            var civil = startCivil
            while civil <= endCivil {
                let matches = (drop.cadence == .daily) || weekdaySet.contains(isoWeekday)
                if matches {
                    var fireComps = DateComponents()
                    fireComps.year = civil.year
                    fireComps.month = civil.month
                    fireComps.day = civil.day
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
                civil = civil.addingDays(1)
                isoWeekday = (isoWeekday == 7) ? 1 : (isoWeekday + 1)
            }
        }

        return results
    }
}
