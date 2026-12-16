import Foundation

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
    let issuer: String
    let title: String
    let periodKey: String?
    let kind: Kind
    let deadline: ParsedDeadline
    let localDate: CivilDate
    let exactTime: Date?
    let isMuted: Bool

    var entitlementID: String { identity.targetRecordID }
    var displayTitle: String { "\(issuer) · \(title)" }
}

/// Scheduled-only notification, calendar, and airline validity planner (Mac local):
/// 1. Automatic wallet expiry & verified airline validity (Q1, C5, Decision D): 7d + 1d before.
/// 2. Opt-in tracked campaign enrollment/deadline (C3): 1d + 1h for timed; designated daytime hour for date-only (never 18:00 or 1h).
/// 3. Opt-in timed drops (C4): 10m before opening; `must_grab` runs on schedule during quiet hours; quiet-hour pre-alert for ordinary drops (C7).
/// 4. Bounded overdue payout checks (C6): at most D+1 and D+8 for `state == .promised` with an explicit official `expectedPayoutDeadline`.
/// 5. Personal reminder times (C3) with deduplication against rule-based schedules.
public enum CalendarPlanner {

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
            guard occ.effectiveState != .skipped else { continue }
            events.append(
                CalendarEvent(
                    identity: .trackedOccurrence(occ.identity),
                    localDate: occ.localDate,
                    exactTime: occ.exactTime,
                    governingTimeZoneID: occ.governingTimeZoneID,
                    title: "\(occ.issuer) · \(occ.offerTitle)",
                    subtitle: occ.effectiveState == .enrolled ? "已报名" : occ.label,
                    periodKey: occ.periodKey,
                    occurrenceState: occ.effectiveState,
                    airlineEvent: nil,
                    isMuted: false,
                    remindersEnabled: occ.effectiveState == .notEnrolled && occ.remindersEnabled && !occ.requiresEnrollmentVerification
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

    // MARK: - Internal Helpers (Shared with PendingActionPlanner & WalletRepository)

    static func isAirlineValidityAccount(_ entitlement: EntitlementRecord) -> Bool {
        entitlement.family == .pointsMilesAccount
    }

    static func isActiveExpirableEntitlement(_ entitlement: EntitlementRecord) -> Bool {
        entitlement.deletedAt == nil && (entitlement.state == .available || entitlement.state == .claimable)
    }

    /// Returns `true` when the user explicitly stopped tracking the campaign without a strictly
    /// later explicit rejoin (ties resolve in favor of stop). Automatic tracking and undoing
    /// automatic tracking never set an explicit stop timestamp.
    public static func isCampaignExplicitlyStopped(_ offer: OfferRecord) -> Bool {
        offer.campaignTrackingState.isExplicitlyStopped
    }

    public static func isLongTermDeadline(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lowered = trimmed.lowercased()
        return trimmed == "长期"
            || trimmed == "长期有效"
            || lowered == "long-term"
            || lowered == "ongoing"
    }

    static func parseDeadline(_ raw: String) -> ParsedDeadline? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isLongTermDeadline(trimmed) else { return nil }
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

    static func governingTimeZone(for offer: OfferRecord) -> TimeZone {
        governingTimeZone(for: offer.planningRules)
    }

    static func governingTimeZone(for planning: OfferPlanningRules?) -> TimeZone {
        planning?.dropSchedule.flatMap { TimeZone(identifier: $0.timezone) }
            ?? ISO8601Timestamp.shanghaiTimeZone
    }

    /// Exclusive upper-bound instant (`fireDate < cutoff`) for a parsed deadline in its governing time zone.
    static func validityCutoffInstant(for parsed: ParsedDeadline, in governingTimeZone: TimeZone) -> Date? {
        switch parsed {
        case .timed(let instant):
            return instant
        case .dateOnly(let civil):
            return civil.addingDays(1).date(in: governingTimeZone.identifier, hour: 0, minute: 0)
        }
    }

    /// Earliest applicable exclusive expiry instant from `offer.deadline` and optional `periodKey` bounds,
    /// evaluated in the offer's governing time zone.
    static func offerValidityCutoff(for offer: OfferRecord, periodKey: String? = nil) -> Date? {
        let govTZ = governingTimeZone(for: offer)
        var cutoffs: [Date] = []
        if let deadline = offer.deadline.flatMap(parseDeadline),
           let cutoff = validityCutoffInstant(for: deadline, in: govTZ) {
            cutoffs.append(cutoff)
        }
        if let periodKey,
           let bounds = periodBounds(for: periodKey),
           let periodEnd = bounds.end.addingDays(1).date(in: govTZ.identifier, hour: 0, minute: 0) {
            cutoffs.append(periodEnd)
        }
        return cutoffs.min()
    }

    static func civilDate(of date: Date, in timeZone: TimeZone) -> CivilDate {
        let cal = ISO8601Timestamp.gregorianCalendar(for: timeZone)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return CivilDate(year: comps.year ?? 1970, month: comps.month ?? 1, day: comps.day ?? 1)
    }

    static func periodBounds(for periodKey: String) -> (start: CivilDate, end: CivilDate)? {
        let key = periodKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = key.split(separator: "-")
        // "YYYY-MM-DD" (explicit daily period)
        if parts.count == 3,
           parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
           let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
           let monthRange = monthBounds(year: year, month: month),
           (1...monthRange.end.day).contains(day) {
            let civil = CivilDate(year: year, month: month, day: day)
            return (civil, civil)
        }
        if parts.count == 2, parts[0].count == 4, let year = Int(parts[0]), (1900...2200).contains(year) {
            // "YYYY-MM"
            if parts[1].count == 2, let month = Int(parts[1]), (1...12).contains(month) {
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
            // "YYYY-W[01-53]" (ISO 8601 week, Monday through Sunday)
            if parts[1].count == 3, (parts[1].hasPrefix("W") || parts[1].hasPrefix("w")),
               let week = Int(parts[1].dropFirst()), (1...53).contains(week) {
                return isoWeekBounds(year: year, week: week)
            }
        }
        // "YYYY"
        if key.count == 4, let year = Int(key), (1900...2200).contains(year) {
            return (CivilDate(year: year, month: 1, day: 1), CivilDate(year: year, month: 12, day: 31))
        }
        return nil
    }

    static func isoWeekBounds(year: Int, week: Int) -> (start: CivilDate, end: CivilDate)? {
        guard (1900...2200).contains(year), (1...53).contains(week) else { return nil }
        let cal = ISO8601Timestamp.utcISO8601Calendar
        let comps = DateComponents(hour: 12, weekday: 2, weekOfYear: week, yearForWeekOfYear: year)
        guard let monday = cal.date(from: comps) else { return nil }
        let check = cal.dateComponents([.yearForWeekOfYear, .weekOfYear, .year, .month, .day], from: monday)
        guard check.yearForWeekOfYear == year, check.weekOfYear == week,
              let y = check.year, let m = check.month, let d = check.day else {
            return nil
        }
        let start = CivilDate(year: y, month: m, day: d)
        return (start, start.addingDays(6))
    }

    static func monthBounds(year: Int, month: Int) -> (start: CivilDate, end: CivilDate)? {
        guard (1900...2200).contains(year), (1...12).contains(month) else { return nil }
        let cal = ISO8601Timestamp.utcGregorianCalendar
        guard let first = cal.date(from: DateComponents(year: year, month: month, day: 1, hour: 12)),
              let range = cal.range(of: .day, in: .month, for: first) else {
            return nil
        }
        return (
            CivilDate(year: year, month: month, day: 1),
            CivilDate(year: year, month: month, day: range.count)
        )
    }
}
