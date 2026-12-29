import Foundation

public enum ParsedDeadline: Equatable, Hashable, Sendable {
    case timed(Date)
    case dateOnly(CivilDate)
}

/// Event sources included in `CalendarPlanner.planCalendarEvents`.
public struct CalendarEventOptions: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let trackedOccurrences = Self(rawValue: 1 << 0)
    public static let walletExpiries = Self(rawValue: 1 << 1)
    public static let airlineValidity = Self(rawValue: 1 << 2)
    public static let personalReminders = Self(rawValue: 1 << 3)
    public static let campaignDeadlines = Self(rawValue: 1 << 4)
    public static let linkedClaimDeadlines = Self(rawValue: 1 << 5)
    public static let estimatedPayouts = Self(rawValue: 1 << 6)

    /// Default unified projection preserving historical behavior.
    public static let `default`: Self = [.trackedOccurrences, .walletExpiries, .airlineValidity]
    /// Tracking-space calendar: tracked occurrences, distinct campaign deadlines, active personal reminders,
    /// linked claimable deadlines, and informational estimated payout dates.
    public static let trackingWorkspace: Self = [
        .trackedOccurrences, .campaignDeadlines, .personalReminders, .linkedClaimDeadlines, .estimatedPayouts
    ]
    /// All calendar sources combined.
    public static let all: Self = [
        .trackedOccurrences, .walletExpiries, .airlineValidity, .personalReminders,
        .campaignDeadlines, .linkedClaimDeadlines, .estimatedPayouts
    ]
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
        localTimeZone: TimeZone = .current,
        asOf referenceDay: CivilDate? = nil
    ) -> [ProjectedWalletEvent] {
        var seenIDs = Set<String>()
        var events: [ProjectedWalletEvent] = []
        let verifiedAirlineKeys = verifiedOfficialAirlineIssuerKeys(from: entitlements)

        for ent in entitlements {
            guard seenIDs.insert(ent.id).inserted, ent.deletedAt == nil else { continue }
            if isSupersededSMSMileageExpiry(ent, verifiedAirlineKeys: verifiedAirlineKeys) {
                continue
            }

            // Airline / points-miles accounts project validity exclusively through `planAirlineValidityEvents`
            // from verified expiry batches and qualification cutoffs, never from account-level `expiresAt`.
            if isActiveExpirableEntitlement(ent), !isAirlineValidityAccount(ent) {
                if ent.usesRollingBatches {
                    let today = referenceDay ?? CivilDate(year: 1970, month: 1, day: 1)
                    let resolved = ent.resolvedRollingBatches(asOf: today, timeZoneIdentifier: localTimeZone.identifier)
                    var totalsByDate: [CivilDate: Int64] = [:]
                    for batch in resolved.active + resolved.pending {
                        guard batch.quantity.minorUnits > 0, let expDate = batch.expiresAt else { continue }
                        if let avail = batch.availableFrom, avail > expDate { continue }
                        if let referenceDay, expDate < referenceDay { continue }
                        totalsByDate[expDate, default: 0] += batch.quantity.minorUnits
                    }
                    for expDate in totalsByDate.keys.sorted() {
                        guard let minorUnits = totalsByDate[expDate], minorUnits > 0 else { continue }
                        let qty = ScaledQuantity(minorUnits: minorUnits, unit: resolved.unit)
                        events.append(
                            ProjectedWalletEvent(
                                identity: .rollingBatchExpiry(entitlementID: ent.id, expiresAt: expDate),
                                issuer: ent.issuer,
                                title: "\(ent.title)（\(qty.formattedString)到期）",
                                periodKey: ent.periodKey,
                                kind: .expiry(isClaimable: false),
                                deadline: .dateOnly(expDate),
                                localDate: expDate,
                                exactTime: nil,
                                isMuted: ent.muted
                            )
                        )
                    }
                } else if let expStr = ent.expiresAt, let parsed = parseDeadline(expStr) {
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
        localTimeZone: TimeZone = .current,
        options: CalendarEventOptions = .default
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
            localTimeZone: localTimeZone,
            options: options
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
        localTimeZone: TimeZone = .current,
        options: CalendarEventOptions = .default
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
        let activeOffersByID = Dictionary(
            uniqueKeysWithValues: offers.filter { $0.deletedAt == nil }.map { ($0.id, $0) }
        )
        var enrollmentDatesByParticipation: [String: Set<CivilDate>] = [:]

        // 1. Tracked campaign occurrences (enrollment windows & timed drops)
        if options.contains(.trackedOccurrences) || options.contains(.campaignDeadlines) {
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
            for occ in occurrences {
                if occ.identity.kind == .enrollmentWindow {
                    enrollmentDatesByParticipation[occ.participationID, default: []].insert(occ.localDate)
                }
                guard options.contains(.trackedOccurrences),
                      occ.localDate >= startCivil && occ.localDate <= endCivil,
                      occ.effectiveState != .skipped else { continue }
                // Do not place recurring timed drops on the calendar when the offer has no known end time
                // (neither an explicit deadline nor an explicit "长期" marker), while keeping explicit one-time
                // drops and explicit enrollment deadlines visible.
                if occ.identity.kind == .timedDrop,
                   let offer = activeOffersByID[occ.offerID] {
                    let hasKnownEndOrLongTerm = (offer.deadline.flatMap(parseDeadline) != nil)
                        || isLongTermDeadline(offer.deadline)
                    let isOneTimeDrop = offer.planningRules?.dropSchedule?.cadence == .oneTime
                    if !hasKnownEndOrLongTerm && !isOneTimeDrop {
                        continue
                    }
                }
                events.append(
                    CalendarEvent(
                        identity: .trackedOccurrence(occ.identity),
                        localDate: occ.localDate,
                        exactTime: occ.exactTime,
                        governingTimeZoneID: occ.governingTimeZoneID,
                        issuer: occ.issuer,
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
        }

        // 2. Distinct tracked campaign deadlines (e.g., spend/travel cutoff after enrollment or auto-enrolled offers)
        if options.contains(.campaignDeadlines) {
            for part in participations where part.trackingEnabled && part.enrollmentState != .skipped {
                guard let offer = activeOffersByID[part.offerId],
                      !isCampaignExplicitlyStopped(offer),
                      let rawDeadline = offer.deadline,
                      let parsed = parseDeadline(rawDeadline) else { continue }
                let pBounds = periodBounds(for: part.periodKey)
                let govTZ: TimeZone
                let localDate: CivilDate
                let exactTime: Date?
                let slotKey: String
                switch parsed {
                case .dateOnly(let civil):
                    if let pBounds, civil < pBounds.start || civil > pBounds.end { continue }
                    guard civil >= startCivil && civil <= endCivil else { continue }
                    localDate = civil
                    exactTime = nil
                    slotKey = OccurrenceIdentity.dateSlotKey(civil)
                    govTZ = governingTimeZone(for: offer)
                case .timed(let instant):
                    govTZ = governingTimeZone(for: offer)
                    let cal = ISO8601Timestamp.gregorianCalendar(for: govTZ)
                    let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: instant)
                    localDate = CivilDate(year: comps.year ?? 1970, month: comps.month ?? 1, day: comps.day ?? 1)
                    if let pBounds, localDate < pBounds.start || localDate > pBounds.end { continue }
                    guard localDate >= startCivil && localDate <= endCivil else { continue }
                    exactTime = instant
                    slotKey = OccurrenceIdentity.timedSlotKey(localDate, hour: comps.hour ?? 0, minute: comps.minute ?? 0)
                }
                if enrollmentDatesByParticipation[part.id]?.contains(localDate) == true { continue }
                let fitStatus = evaluateEffectiveFit(offer: offer, holdings: holdings, profile: profile)
                guard fitStatus != .ineligible || part.enrollmentState == .enrolled else { continue }

                let identity = OccurrenceIdentity(
                    participationID: part.id,
                    offerID: offer.id,
                    periodKey: part.periodKey,
                    kind: .campaignDeadline,
                    slotKey: slotKey
                )
                let occState = part.occurrenceState(for: identity)?.status ?? .notEnrolled
                guard occState != .skipped else { continue }
                events.append(
                    CalendarEvent(
                        identity: .trackedOccurrence(identity),
                        localDate: localDate,
                        exactTime: exactTime,
                        governingTimeZoneID: govTZ.identifier,
                        issuer: offer.issuer,
                        title: "\(offer.issuer) · \(offer.title)",
                        subtitle: occState == .enrolled ? "已完成" : "活动截止",
                        periodKey: part.periodKey,
                        occurrenceState: occState,
                        airlineEvent: nil,
                        isMuted: false,
                        remindersEnabled: occState == .notEnrolled && part.reminderLevel != .off
                    )
                )
            }
        }

        // 3. Active personal reminders on tracked participations
        if options.contains(.personalReminders) {
            for part in participations where part.trackingEnabled && part.enrollmentState != .skipped && part.personalRemindersJSON != "[]" {
                guard let offer = activeOffersByID[part.offerId],
                      !isCampaignExplicitlyStopped(offer) else { continue }
                let fitStatus = evaluateEffectiveFit(offer: offer, holdings: holdings, profile: profile)
                guard fitStatus != .ineligible else { continue }
                let validityCutoff = offerValidityCutoff(for: offer, periodKey: part.periodKey)
                let occStates = part.occurrenceStates
                for pr in part.personalReminders where pr.isActive {
                    guard let fireDate = ISO8601Timestamp.date(from: pr.fireAt),
                          let prTZ = TimeZone(identifier: pr.timeZone) else { continue }
                    if let validityCutoff, fireDate >= validityCutoff { continue }
                    let localDate = civilDate(of: fireDate, in: prTZ)
                    guard localDate >= startCivil && localDate <= endCivil else { continue }
                    let identity = OccurrenceIdentity(
                        participationID: part.id,
                        offerID: offer.id,
                        periodKey: part.periodKey,
                        kind: .personalReminder,
                        slotKey: pr.id
                    )
                    let occState = occStates[identity.stateKey]?.status ?? .notEnrolled
                    guard occState != .skipped else { continue }
                    let label = pr.label?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let subtitle = occState == .enrolled
                        ? "已完成"
                        : ((label?.isEmpty == false) ? label! : "个人提醒")
                    events.append(
                        CalendarEvent(
                            identity: .trackedOccurrence(identity),
                            localDate: localDate,
                            exactTime: fireDate,
                            governingTimeZoneID: prTZ.identifier,
                            issuer: offer.issuer,
                            title: "\(offer.issuer) · \(offer.title)",
                            subtitle: subtitle,
                            periodKey: part.periodKey,
                            occurrenceState: occState,
                            airlineEvent: nil,
                            isMuted: false,
                            remindersEnabled: occState == .notEnrolled
                        )
                    )
                }
            }
        }

        // 4. Non-airline wallet expiries & official promised payout deadlines (shared projection)
        let trackedOfferIDs = Set(
            offers.filter { $0.deletedAt == nil && $0.trackingState != .untracked }.map(\.id)
                + participations.map(\.offerId)
        )
        let trackedParticipationIDs = Set(participations.map(\.id))

        if options.contains(.walletExpiries) {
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
                        issuer: walletEvent.issuer,
                        title: walletEvent.displayTitle,
                        subtitle: subtitle,
                        periodKey: walletEvent.periodKey,
                        occurrenceState: nil,
                        airlineEvent: nil,
                        isMuted: walletEvent.isMuted,
                        remindersEnabled: !walletEvent.isMuted,
                        isInformational: false
                    )
                )
            }
        }

        // 4B. Linked claimable reward deadlines for tracked campaigns (when full walletExpiries is not active)
        if options.contains(.linkedClaimDeadlines) && !options.contains(.walletExpiries) {
            var seenLinkedClaimIDs = Set<String>()
            for ent in entitlements where seenLinkedClaimIDs.insert(ent.id).inserted {
                guard ent.deletedAt == nil,
                      ent.state == .claimable,
                      !isAirlineValidityAccount(ent),
                      let expStr = ent.expiresAt,
                      let parsed = parseDeadline(expStr) else { continue }
                let isLinked = (ent.linkedOfferId.map { trackedOfferIDs.contains($0) } ?? false)
                    || (ent.linkedParticipationId.map { trackedParticipationIDs.contains($0) } ?? false)
                guard isLinked else { continue }
                if let bal = BalanceCalculator.remainingBalance(from: ent.logs), bal.minorUnits <= 0 {
                    continue
                }
                let (localDate, exactTime) = resolveDeadline(parsed, in: localTimeZone)
                guard localDate >= startCivil && localDate <= endCivil else { continue }
                events.append(
                    CalendarEvent(
                        identity: .walletExpiry(entitlementID: ent.id),
                        localDate: localDate,
                        exactTime: exactTime,
                        governingTimeZoneID: localTimeZone.identifier,
                        issuer: ent.issuer,
                        title: "\(ent.issuer) · \(ent.title)",
                        subtitle: "领取截止",
                        periodKey: ent.periodKey,
                        occurrenceState: nil,
                        airlineEvent: nil,
                        isMuted: ent.muted,
                        remindersEnabled: !ent.muted,
                        isInformational: false
                    )
                )
            }
        }

        // 4C. Informational estimated payout dates for promised rewards (never triggers reminders or pending badges)
        if options.contains(.estimatedPayouts) {
            var seenEstimatedIDs = Set<String>()
            for ent in entitlements where seenEstimatedIDs.insert(ent.id).inserted {
                guard ent.deletedAt == nil,
                      ent.state == .promised,
                      let estStr = ent.rewardMetadata.estimatedPayoutDate,
                      let parsed = parseDeadline(estStr) else { continue }
                if !options.contains(.walletExpiries) {
                    let isLinked = (ent.linkedOfferId.map { trackedOfferIDs.contains($0) } ?? false)
                        || (ent.linkedParticipationId.map { trackedParticipationIDs.contains($0) } ?? false)
                    guard isLinked else { continue }
                }
                let (localDate, exactTime) = resolveDeadline(parsed, in: localTimeZone)
                guard localDate >= startCivil && localDate <= endCivil else { continue }
                events.append(
                    CalendarEvent(
                        identity: .estimatedPayout(entitlementID: ent.id),
                        localDate: localDate,
                        exactTime: exactTime,
                        governingTimeZoneID: localTimeZone.identifier,
                        issuer: ent.issuer,
                        title: "\(ent.issuer) · \(ent.title)",
                        subtitle: "预计发放 · 仅供参考",
                        periodKey: ent.periodKey,
                        occurrenceState: nil,
                        airlineEvent: nil,
                        isMuted: ent.muted,
                        remindersEnabled: false,
                        isInformational: true
                    )
                )
            }
        }

        // 5. Airline validity events (Decision D)
        if options.contains(.airlineValidity) {
            let airlineEvents = planAirlineValidityEvents(entitlements: entitlements, localTimeZone: localTimeZone)
            for air in airlineEvents where air.localDate >= startCivil && air.localDate <= endCivil {
                events.append(
                    CalendarEvent(
                        identity: .airlineValidity(air.identity),
                        localDate: air.localDate,
                        exactTime: nil,
                        governingTimeZoneID: air.timeZoneIdentifier,
                        issuer: air.issuer,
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
        }

        // 6. Unwaived card annual fee billing dates (auto-rolled forward by year)
        if options.contains(.walletExpiries) {
            for item in activeCardAnnualFeeEvents(holdings: holdings, asOf: startCivil)
            where item.billingDate >= startCivil && item.billingDate <= endCivil {
                let cardTitle = "\(item.holding.canonicalInstitution) · \(item.holding.name)\(item.holding.last4.map { " ··\($0)" } ?? "")"
                let detailParts = [item.annualFee.formattedAmount, item.annualFee.formattedWaiverSummary]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                events.append(
                    CalendarEvent(
                        identity: .cardAnnualFee(holdingID: item.holding.id, billingDate: item.billingDate),
                        localDate: item.billingDate,
                        exactTime: nil,
                        governingTimeZoneID: localTimeZone.identifier,
                        issuer: item.holding.institution,
                        title: "\(cardTitle) · 年费收取",
                        subtitle: detailParts.joined(separator: " · "),
                        periodKey: nil,
                        occurrenceState: nil,
                        airlineEvent: nil,
                        isMuted: item.annualFee.reminderMuted,
                        remindersEnabled: !item.annualFee.reminderMuted
                    )
                )
            }

            // 7. Unpaid monthly card repayment due dates
            for item in activeCardRepaymentEvents(holdings: holdings, asOf: startCivil)
            where item.dueDate >= startCivil && item.dueDate <= endCivil {
                let cardTitle = "\(item.holding.canonicalInstitution) · \(item.holding.name)\(item.holding.last4.map { " ··\($0)" } ?? "")"
                let subtitle = item.billingCycle.autoRepayEnabled ? "已设自动还款 · 请核对余额" : item.billingCycle.formattedRuleSummary
                events.append(
                    CalendarEvent(
                        identity: .cardRepayment(holdingID: item.holding.id, dueDate: item.dueDate),
                        localDate: item.dueDate,
                        exactTime: nil,
                        governingTimeZoneID: localTimeZone.identifier,
                        issuer: item.holding.institution,
                        title: "\(cardTitle) · 账单还款",
                        subtitle: subtitle,
                        periodKey: nil,
                        occurrenceState: nil,
                        airlineEvent: nil,
                        isMuted: item.billingCycle.reminderMuted,
                        remindersEnabled: !item.billingCycle.reminderMuted
                    )
                )
            }
        }

        return events.sorted { lhs, rhs in
            if lhs.localDate != rhs.localDate { return lhs.localDate < rhs.localDate }
            if let lt = lhs.exactTime, let rt = rhs.exactTime, lt != rt { return lt < rt }
            return lhs.identity.stableID < rhs.identity.stableID
        }
    }

    // MARK: - Internal Helpers (Shared with PendingActionPlanner & WalletRepository)

    public struct CardAnnualFeeEvent: Equatable, Hashable, Sendable {
        public let holding: HoldingRecord
        public let annualFee: CardAnnualFee
        public let billingDate: CivilDate
    }

    public struct CardRepaymentEvent: Equatable, Hashable, Sendable {
        public let holding: HoldingRecord
        public let billingCycle: CardBillingCycle
        public let dueDate: CivilDate
    }

    /// Projects active bank cards with a configured repayment due date not yet marked paid for the current cycle.
    public static func activeCardRepaymentEvents(
        holdings: [HoldingRecord],
        asOf today: CivilDate
    ) -> [CardRepaymentEvent] {
        var result: [CardRepaymentEvent] = []
        for holding in holdings where holding.active && holding.kind == .card {
            guard let cycle = holding.billingCycle,
                  !cycle.isPaidForCurrentCycle(asOf: today),
                  let due = cycle.currentDueDate(asOf: today) else {
                continue
            }
            result.append(CardRepaymentEvent(holding: holding, billingCycle: cycle, dueDate: due))
        }
        return result.sorted { lhs, rhs in
            if lhs.dueDate != rhs.dueDate { return lhs.dueDate < rhs.dueDate }
            return lhs.holding.id < rhs.holding.id
        }
    }

    /// Projects active bank cards with a charged, currently unwaived annual fee and concrete next billing date.
    public static func activeCardAnnualFeeEvents(
        holdings: [HoldingRecord],
        asOf today: CivilDate
    ) -> [CardAnnualFeeEvent] {
        var result: [CardAnnualFeeEvent] = []
        for holding in holdings where holding.active && holding.kind == .card {
            guard let fee = holding.annualFee,
                  fee.policy == .charged,
                  !fee.isWaivedForCurrentCycle(asOf: today),
                  let due = fee.nextBillingDate(asOf: today) else {
                continue
            }
            result.append(CardAnnualFeeEvent(holding: holding, annualFee: fee, billingDate: due))
        }
        return result.sorted { lhs, rhs in
            if lhs.billingDate != rhs.billingDate { return lhs.billingDate < rhs.billingDate }
            return lhs.holding.id < rhs.holding.id
        }
    }

    static func isAirlineValidityAccount(_ entitlement: EntitlementRecord) -> Bool {
        entitlement.family == .pointsMilesAccount
    }

    /// Canonical issuer keys for airlines with at least one active, non-stale `.pointsMilesAccount`
    /// whose expiry batches have been officially verified via direct API sync.
    public static func verifiedOfficialAirlineIssuerKeys(from entitlements: [EntitlementRecord]) -> Set<String> {
        var keys = Set<String>()
        for ent in entitlements where ent.deletedAt == nil && ent.family == .pointsMilesAccount {
            let meta = ent.airlineMetadata
            guard !meta.sessionNeedsReauth, meta.redeemableVerifiedAt != nil else { continue }
            let key = IssuerRegistry.canonicalKey(for: ent.issuer)
            if !key.isEmpty {
                keys.insert(key)
                // Air China and Shenzhen Airlines share the unified PhoenixMiles mileage pool.
                if key == "airchina" {
                    keys.insert("shenzhenair")
                } else if key == "shenzhenair" {
                    keys.insert("airchina")
                }
            }
        }
        return keys
    }

    /// True when an SMS-derived airline mileage-expiry voucher is superseded by a verified official
    /// direct-API account for the same airline (Decision D6).
    public static func isSupersededSMSMileageExpiry(
        _ entitlement: EntitlementRecord,
        verifiedAirlineKeys: Set<String>
    ) -> Bool {
        guard entitlement.isSMSMileageExpiryAlert, !verifiedAirlineKeys.isEmpty else { return false }
        let key = IssuerRegistry.canonicalKey(for: entitlement.issuer)
        return !key.isEmpty && verifiedAirlineKeys.contains(key)
    }

    static func isActiveExpirableEntitlement(_ entitlement: EntitlementRecord) -> Bool {
        entitlement.deletedAt == nil && (entitlement.state == .available || entitlement.state == .claimable)
    }

    /// Returns `true` when the user explicitly stopped tracking the campaign without a strictly
    /// later explicit rejoin (ties resolve in favor of stop). Automatic tracking and undoing
    /// automatic tracking never set an explicit stop timestamp.
    public static func isCampaignExplicitlyStopped(_ offer: OfferRecord) -> Bool {
        offer.trackingState.isExplicitlyStopped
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

    public static func parseDeadline(_ raw: String) -> ParsedDeadline? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isLongTermDeadline(trimmed) else { return nil }
        if trimmed.utf8.count == 10, let civil = CivilDate(isoString: trimmed) {
            return .dateOnly(civil)
        }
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
        guard let predicate = offer.fitPredicate else { return .eligible }
        return FitEvaluator.evaluate(
            offer: offer,
            predicate: predicate,
            holdings: holdings,
            catalogInitialized: profile.catalogInitialized
        )
    }

    public static func governingTimeZone(for offer: OfferRecord) -> TimeZone {
        guard let raw = offer.planningJSON, raw.contains("dropSchedule") else {
            return ISO8601Timestamp.shanghaiTimeZone
        }
        return governingTimeZone(for: offer.planningRules)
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
    public static func offerValidityCutoff(for offer: OfferRecord, periodKey: String? = nil) -> Date? {
        let parsedDeadline = offer.deadline.flatMap(parseDeadline)
        let bounds = periodKey.flatMap(periodBounds(for:))
        guard parsedDeadline != nil || bounds != nil else { return nil }

        // Fast path: timed deadline with no period bounds does not depend on governingTimeZone.
        if case .timed(let instant) = parsedDeadline, bounds == nil {
            return instant
        }

        let govTZ = governingTimeZone(for: offer)
        var earliest: Date?
        if let deadline = parsedDeadline,
           let cutoff = validityCutoffInstant(for: deadline, in: govTZ) {
            earliest = cutoff
        }
        if let bounds,
           let periodEnd = bounds.end.addingDays(1).date(in: govTZ.identifier, hour: 0, minute: 0) {
            earliest = earliest.map { min($0, periodEnd) } ?? periodEnd
        }
        return earliest
    }

    public static func civilDate(of date: Date, in timeZone: TimeZone) -> CivilDate {
        let cal = ISO8601Timestamp.gregorianCalendar(for: timeZone)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        return CivilDate(year: comps.year ?? 1970, month: comps.month ?? 1, day: comps.day ?? 1)
    }

    public static func periodBounds(for periodKey: String) -> (start: CivilDate, end: CivilDate)? {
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
