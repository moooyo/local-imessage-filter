import Foundation

/// Scheduled notification request whose routing fields and stable identifier are derived directly
/// from its required `eventIdentity` and `offsetLabel`, preventing contradictory routing metadata.
public struct ScheduledReminder: Equatable, Hashable, Sendable {
    public let eventIdentity: ActionEventIdentity
    public let offsetLabel: String
    public let kind: ReminderTriggerKind
    public let title: String
    public let body: String
    public let fireDate: Date
    public let isMustGrab: Bool
    private let payoutPeriodKey: String?
    public let governingTimeZoneID: String?

    public init?(
        eventIdentity: ActionEventIdentity,
        offsetLabel: String,
        title: String,
        body: String,
        fireDate: Date,
        isMustGrab: Bool = false,
        payoutPeriodKey: String? = nil,
        governingTimeZoneID: String? = nil
    ) {
        let trimmedOffset = offsetLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let kind = eventIdentity.reminderTriggerKind,
              !trimmedOffset.isEmpty,
              !isMustGrab || kind == .timedDrop else {
            return nil
        }

        if case .overduePayoutCheck = eventIdentity {
            let trimmed = payoutPeriodKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.payoutPeriodKey = (trimmed?.isEmpty == false) ? trimmed : nil
        } else {
            guard payoutPeriodKey == nil else { return nil }
            self.payoutPeriodKey = nil
        }

        self.eventIdentity = eventIdentity
        self.offsetLabel = trimmedOffset
        self.kind = kind
        self.title = title
        self.body = body
        self.fireDate = fireDate
        self.isMustGrab = isMustGrab
        self.governingTimeZoneID = governingTimeZoneID
    }

    public var stableID: String { "\(eventIdentity.stableID):\(offsetLabel)" }
    public var targetRecordID: String { eventIdentity.targetRecordID }
    public var periodKey: String? { eventIdentity.periodKey ?? payoutPeriodKey }
    public var occurrenceStateKey: String? { eventIdentity.occurrenceStateKey }
    public var airlineLocalDate: CivilDate? { eventIdentity.airlineLocalDate }
    public var airlineEventKind: AirlineEventKind? { eventIdentity.airlineEventKind }

    /// Typed routing metadata embedded into `UNNotificationContent.userInfo` for direct tap-to-open (C9, R22).
    public var routingUserInfo: [String: String] {
        var info: [String: String] = [
            "kind": kind.rawValue,
            "targetRecordID": targetRecordID,
            "eventStableID": eventIdentity.stableID,
        ]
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

extension CalendarPlanner {
    // MARK: - Scheduled-Only Notification Planning

    public static func planReminders(
        offers: [OfferRecord],
        participations: [ParticipationRecord],
        entitlements: [EntitlementRecord],
        holdings: [HoldingRecord] = [],
        profile: UserProfileRecord = UserProfileRecord(),
        now: Date = Date(),
        horizonDays: Int = 30,
        localTimeZone: TimeZone = .current
    ) -> [ScheduledReminder] {
        let horizonEnd = now.addingTimeInterval(TimeInterval(horizonDays) * 86_400)
        let daytimeHour = max(0, min(23, profile.daytimeReminderHour))
        var reminders: [ScheduledReminder] = []

        // MARK: Trigger 1A & Trigger 4 — Wallet Expiry (7d + 1d) & Bounded Overdue Payout Checks (D+1, D+8)
        do {
            let todayCivil = civilDate(of: now, in: localTimeZone)
            for walletEvent in projectWalletEvents(entitlements: entitlements, localTimeZone: localTimeZone, asOf: todayCivil)
            where !walletEvent.isMuted {
                switch walletEvent.kind {
                case .expiry(let isClaimable):
                    let bodyPrefix = isClaimable ? "待领取权益即将截止" : "卡包权益即将到期"
                    switch walletEvent.deadline {
                    case .dateOnly(let civil):
                        reminders.append(contentsOf: makeDateOnlyLeadReminders(
                            eventIdentity: walletEvent.identity,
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
                        if let reminder = ScheduledReminder(
                            eventIdentity: walletEvent.identity,
                            offsetLabel: label,
                            title: walletEvent.displayTitle,
                            body: "已过官方最晚发放日，请核对奖励到账情况（\(label.uppercased())）",
                            fireDate: finalFire,
                            payoutPeriodKey: walletEvent.periodKey,
                            governingTimeZoneID: localTimeZone.identifier
                        ) {
                            reminders.append(reminder)
                        }
                    }
                }
            }

            // MARK: Trigger 1B — Verified Airline Validity Events (Decision D, 7d + 1d, Q1, C5)
            let airlineEvents = planAirlineValidityEvents(entitlements: entitlements, localTimeZone: localTimeZone)
            for air in airlineEvents where !air.isMuted {
                reminders.append(contentsOf: makeDateOnlyLeadReminders(
                    eventIdentity: .airlineValidity(air.identity),
                    title: air.title,
                    bodyPrefix: air.detailSummary,
                    localDate: air.localDate,
                    dayLeads: [("7d", 7), ("1d", 1)],
                    daytimeHour: daytimeHour,
                    governingTimeZoneID: air.timeZoneIdentifier,
                    profile: profile,
                    now: now,
                    horizonEnd: horizonEnd,
                    localTimeZone: localTimeZone
                ))
            }

            // MARK: Trigger 1C — Unwaived Card Annual Fee Billing Dates (7d + 1d)
            let today = civilDate(of: now, in: localTimeZone)
            let feeRangeEnd = civilDate(of: horizonEnd, in: localTimeZone).addingDays(7)
            for feeEvent in activeCardAnnualFeeEvents(holdings: holdings, from: today, to: feeRangeEnd)
            where !feeEvent.annualFee.reminderMuted {
                let holding = feeEvent.holding
                let fee = feeEvent.annualFee
                let cardLabel = "\(holding.canonicalInstitution) · \(holding.name)\(holding.last4.map { " ··\($0)" } ?? "")"
                let waiverSuffix = fee.formattedWaiverSummary.map { "（\($0)）" } ?? ""
                reminders.append(contentsOf: makeDateOnlyLeadReminders(
                    eventIdentity: .cardAnnualFee(holdingID: holding.id, billingDate: feeEvent.billingDate),
                    title: "\(cardLabel) · 年费收取",
                    bodyPrefix: "本轮年费 \(fee.formattedAmount) 尚未标记免除\(waiverSuffix)",
                    localDate: feeEvent.billingDate,
                    dayLeads: [("7d", 7), ("1d", 1)],
                    daytimeHour: daytimeHour,
                    governingTimeZoneID: localTimeZone.identifier,
                    profile: profile,
                    now: now,
                    horizonEnd: horizonEnd,
                    localTimeZone: localTimeZone
                ))
            }

            // MARK: Trigger 1D — Unpaid Monthly Card Repayment Due Dates (3d + 1d)
            for repayEvent in activeCardRepaymentEvents(holdings: holdings, asOf: today)
            where !repayEvent.billingCycle.reminderMuted {
                let holding = repayEvent.holding
                let cycle = repayEvent.billingCycle
                let cardLabel = "\(holding.canonicalInstitution) · \(holding.name)\(holding.last4.map { " ··\($0)" } ?? "")"
                let bodyPrefix = cycle.autoRepayEnabled
                    ? "信用卡即将自动扣款还款，请核对还款卡余额"
                    : "信用卡本期账单即将到期还款"
                reminders.append(contentsOf: makeDateOnlyLeadReminders(
                    eventIdentity: .cardRepayment(holdingID: holding.id, dueDate: repayEvent.dueDate),
                    title: "\(cardLabel) · 账单还款",
                    bodyPrefix: bodyPrefix,
                    localDate: repayEvent.dueDate,
                    dayLeads: [("3d", 3), ("1d", 1)],
                    daytimeHour: daytimeHour,
                    governingTimeZoneID: localTimeZone.identifier,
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
        let quotaIndex = makeQuotaIndex(offers: offers, participations: participations)
        let occurrences = expandTrackedOccurrences(
            offers: offers,
            participations: participations,
            holdings: holdings,
            profile: profile,
            from: now,
            to: expansionEnd,
            localTimeZone: localTimeZone,
            includeInactiveStates: false,
            quotaIndex: quotaIndex,
            includeDistinctCampaignDeadlines: false
        )

        let offerByID = Dictionary(
            uniqueKeysWithValues: offers.filter { $0.deletedAt == nil }.map { ($0.id, $0) }
        )
        var ruleFireDatesByParticipation: [String: [Date]] = [:]
        var ruleFireDatesByOccurrenceKey: [String: [String: [Date]]] = [:]

        for occ in occurrences where occ.remindersEnabled {
            let eventID = ActionEventIdentity.trackedOccurrence(occ.identity)

            switch occ.identity.kind {
            case .enrollmentWindow, .campaignDeadline:
                // Unknown enrollment mechanisms prompt verification instead of scheduling a mandatory signup alert.
                guard !occ.requiresEnrollmentVerification else { continue }
                let bodyPrefix = occ.identity.kind == .campaignDeadline ? "活动截止提醒" : "活动报名/截止提醒"
                let generated: [ScheduledReminder]
                if let deadline = occ.exactTime {
                    generated = makeTimedLeadReminders(
                        eventIdentity: eventID,
                        title: "\(occ.issuer) · \(occ.offerTitle)",
                        bodyPrefix: bodyPrefix,
                        deadline: deadline,
                        leads: [("1d", 86_400), ("1h", 3_600)],
                        isMustGrab: false,
                        governingTimeZoneID: occ.governingTimeZoneID,
                        profile: profile,
                        now: now,
                        horizonEnd: horizonEnd,
                        localTimeZone: localTimeZone
                    )
                } else {
                    // C3: Date-only deadlines use designated daytime reminder hour; NEVER fabricate 18:00 or 1h lead.
                    let offerCutoff = offerByID[occ.offerID].flatMap { offerValidityCutoff(for: $0, periodKey: occ.periodKey) }
                    generated = makeDateOnlyLeadReminders(
                        eventIdentity: eventID,
                        title: "\(occ.issuer) · \(occ.offerTitle)",
                        bodyPrefix: bodyPrefix,
                        localDate: occ.localDate,
                        dayLeads: [("1d", 1)],
                        daytimeHour: daytimeHour,
                        governingTimeZoneID: occ.governingTimeZoneID,
                        maxDeadline: offerCutoff,
                        profile: profile,
                        now: now,
                        horizonEnd: horizonEnd,
                        localTimeZone: localTimeZone
                    )
                }
                for r in generated {
                    ruleFireDatesByParticipation[occ.participationID, default: []].append(r.fireDate)
                    ruleFireDatesByOccurrenceKey[occ.participationID, default: [:]][occ.identity.stateKey, default: []].append(r.fireDate)
                }
                reminders.append(contentsOf: generated)

            case .timedDrop:
                guard let opening = occ.exactTime else { continue }
                let isMustGrab = occ.reminderLevel == .mustGrab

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
                if let reminder = ScheduledReminder(
                    eventIdentity: eventID,
                    offsetLabel: "10m",
                    title: "\(occ.issuer) · \(occ.offerTitle)",
                    body: isPreQuiet ? "免打扰时段内开抢，已提前提醒" : "10 分钟后定时开抢",
                    fireDate: finalFire,
                    isMustGrab: isMustGrab,
                    governingTimeZoneID: occ.governingTimeZoneID
                ) {
                    ruleFireDatesByParticipation[occ.participationID, default: []].append(finalFire)
                    ruleFireDatesByOccurrenceKey[occ.participationID, default: [:]][occ.identity.stateKey, default: []].append(finalFire)
                    reminders.append(reminder)
                }

            case .personalReminder:
                continue
            }
        }

        // MARK: Trigger 5 — Personal Reminder Times (C3, deduplicated against rule plans)
        do {
            for part in participations {
                guard part.trackingEnabled else { continue }
                guard part.enrollmentState != .skipped else { continue }
                guard isSubjectHoldingActive(part.subjectHoldingId, in: holdings) else { continue }
                guard part.personalRemindersJSON != "[]" else { continue }
                guard let offer = offerByID[part.offerId] else { continue }
                guard !isCampaignExplicitlyStopped(offer) else { continue }

                let fitStatus = evaluateEffectiveFit(offer: offer, holdings: holdings, profile: profile)
                if fitStatus == .ineligible {
                    continue
                }

                let effectiveCutoff = offerValidityCutoff(for: offer, periodKey: part.periodKey)
                if let effectiveCutoff, now >= effectiveCutoff {
                    continue
                }

                let activePersonalReminders = part.personalReminders
                    .filter(\.isActive)
                    .sorted { lhs, rhs in
                        let left = FieldClock.key(lhs.fireAt), right = FieldClock.key(rhs.fireAt)
                        if left != right { return left < right }
                        return lhs.id < rhs.id
                    }
                guard !activePersonalReminders.isEmpty else { continue }

                let anchorDates = [now] + activePersonalReminders.compactMap { ISO8601Timestamp.date(from: $0.fireAt) }
                let periodOccurrences = expandParticipationOccurrences(
                    offer: offer,
                    participation: part,
                    holdings: holdings,
                    profile: profile,
                    anchorDates: anchorDates,
                    localTimeZone: localTimeZone,
                    quotaIndex: quotaIndex
                )

                let existingRuleFires = ruleFireDatesByParticipation[part.id] ?? []
                let existingRuleFiresByKey = ruleFireDatesByOccurrenceKey[part.id] ?? [:]
                let occurrenceStates = part.occurrenceStates
                enum EmittedPersonalKey: Hashable {
                    case occurrence(String, Date)
                    case unbound(Date)
                }
                var emittedPersonalKeys = Set<EmittedPersonalKey>()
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
                    if let st = occurrenceStates[occID.stateKey]?.status, st == .skipped || st == .enrolled {
                        continue
                    }
                    guard let finalFire = adjustOrdinaryReminderForQuietHours(
                        fireDate: rawFire,
                        deadline: effectiveCutoff,
                        profile: profile,
                        localTimeZone: localTimeZone
                    ),
                    PersonalReminderTime.isValidFutureInstant(fireDate: finalFire, now: now, timeZoneIdentifier: pr.timeZone),
                    finalFire <= horizonEnd else {
                        continue
                    }
                    guard isPersonalReminderTargetOpen(
                        pr,
                        offer: offer,
                        participation: part,
                        rawFire: rawFire,
                        finalFire: finalFire,
                        at: now,
                        periodOccurrences: periodOccurrences,
                        profile: profile,
                        localTimeZone: localTimeZone,
                        quotaIndex: quotaIndex
                    ) else {
                        continue
                    }
                    // Deduplicate action-bound and unbound reminders against final (post-quiet-hour) rule fire times
                    // within 10 minutes and against duplicate non-memo reminders targeting the same action & instant;
                    // preserve all distinct independent memos even when quiet hours align them to `quietEndHour:00`.
                    switch pr.target {
                    case .independentMemo:
                        break
                    case .occurrence(let stateKey):
                        let targetRuleFires = existingRuleFiresByKey[stateKey] ?? []
                        if targetRuleFires.contains(where: { abs($0.timeIntervalSince(finalFire)) <= 600 }) {
                            continue
                        }
                        guard emittedPersonalKeys.insert(.occurrence(stateKey, finalFire)).inserted else {
                            continue
                        }
                    case nil:
                        if existingRuleFires.contains(where: { abs($0.timeIntervalSince(finalFire)) <= 600 }) {
                            continue
                        }
                        guard emittedPersonalKeys.insert(.unbound(finalFire)).inserted else {
                            continue
                        }
                    }
                    if let reminder = ScheduledReminder(
                        eventIdentity: .trackedOccurrence(occID),
                        offsetLabel: "at",
                        title: "\(offer.issuer) · \(offer.title)",
                        body: pr.label ?? "个人活动提醒",
                        fireDate: finalFire,
                        governingTimeZoneID: pr.timeZone
                    ) {
                        reminders.append(reminder)
                    }
                }
            }
        }

        // Deduplicate by stableID and sort by urgency (fireDate, must_grab, stableID)
        var uniqueByID: [String: ScheduledReminder] = [:]
        for r in reminders {
            uniqueByID[r.stableID] = r
        }
        return uniqueByID.values.sorted { lhs, rhs in
            if lhs.fireDate != rhs.fireDate { return lhs.fireDate < rhs.fireDate }
            if lhs.isMustGrab != rhs.isMustGrab { return lhs.isMustGrab }
            return lhs.stableID < rhs.stableID
        }
    }

    // MARK: - Personal Reminder Target Binding Helpers (Shared with WalletRepository)

    static func occurrenceDeadline(for occ: TrackedOccurrence, offer: OfferRecord) -> Date? {
        let offerCutoff = offerValidityCutoff(for: offer, periodKey: occ.periodKey)
        if let exact = occ.exactTime {
            return offerCutoff.map { min(exact, $0) } ?? exact
        }
        let endOfDay = occ.localDate.addingDays(1).date(in: occ.governingTimeZoneID, hour: 0, minute: 0)
        switch (endOfDay, offerCutoff) {
        case (let a?, let b?): return min(a, b)
        case (let a?, nil): return a
        case (nil, let b?): return b
        case (nil, nil): return nil
        }
    }

    static func expandParticipationOccurrences(
        offer: OfferRecord,
        participation: ParticipationRecord,
        holdings: [HoldingRecord],
        profile: UserProfileRecord,
        anchorDates: [Date],
        localTimeZone: TimeZone,
        quotaIndex: QuotaIndex
    ) -> [TrackedOccurrence] {
        let govTZ = governingTimeZone(for: offer)
        let start: Date
        let end: Date
        if let bounds = periodBounds(for: participation.periodKey),
           let bStart = bounds.start.addingDays(-1).date(in: govTZ.identifier, hour: 0, minute: 0),
           let bEnd = bounds.end.addingDays(2).date(in: govTZ.identifier, hour: 0, minute: 0) {
            start = bStart
            end = bEnd
        } else {
            let minAnchor = anchorDates.min() ?? Date()
            let maxAnchor = anchorDates.max() ?? minAnchor
            let cutoffEnd = offerValidityCutoff(for: offer, periodKey: participation.periodKey)
                .map { $0.addingTimeInterval(2 * 86_400) }
            start = minAnchor.addingTimeInterval(-2 * 86_400)
            end = max(maxAnchor.addingTimeInterval(60 * 86_400), cutoffEnd ?? maxAnchor)
        }
        return expandTrackedOccurrences(
            offers: [offer],
            participations: [participation],
            holdings: holdings,
            profile: profile,
            from: start,
            to: end,
            localTimeZone: localTimeZone,
            includeInactiveStates: true,
            quotaIndex: quotaIndex,
            includeDistinctCampaignDeadlines: false
        )
    }

    /// Computes post-quiet-hour rule-reminder fire instants for an occurrence regardless of its current
    /// completion state, so deduplicated personal reminders can be matched to their intended action.
    static func ruleFireDatesForOccurrence(
        _ occ: TrackedOccurrence,
        offer: OfferRecord,
        profile: UserProfileRecord,
        localTimeZone: TimeZone
    ) -> [Date] {
        let daytimeHour = max(0, min(23, profile.daytimeReminderHour))
        switch occ.identity.kind {
        case .enrollmentWindow, .campaignDeadline:
            guard !occ.requiresEnrollmentVerification else { return [] }
            if let deadline = occ.exactTime {
                return [86_400.0, 3_600.0].compactMap { offset in
                    let rawFire = deadline.addingTimeInterval(-offset)
                    guard let finalFire = adjustOrdinaryReminderForQuietHours(
                        fireDate: rawFire,
                        deadline: deadline,
                        profile: profile,
                        localTimeZone: localTimeZone
                    ), finalFire < deadline else {
                        return nil
                    }
                    return finalFire
                }
            } else {
                let endOfValidityDay = occurrenceDeadline(for: occ, offer: offer)
                let reminderDate = occ.localDate.addingDays(-1)
                guard let rawFire = reminderDate.date(in: localTimeZone.identifier, hour: daytimeHour, minute: 0),
                      let finalFire = adjustOrdinaryReminderForQuietHours(
                          fireDate: rawFire,
                          deadline: endOfValidityDay,
                          profile: profile,
                          localTimeZone: localTimeZone
                      ) else {
                    return []
                }
                return [finalFire]
            }

        case .timedDrop:
            guard let opening = occ.exactTime else { return [] }
            let isMustGrab = occ.reminderLevel == .mustGrab
            let rawFire = opening.addingTimeInterval(-600)
            guard let finalFire = adjustTimedDropForQuietHours(
                rawFireDate: rawFire,
                opening: opening,
                isMustGrab: isMustGrab,
                profile: profile,
                now: .distantPast,
                localTimeZone: localTimeZone
            ), finalFire < opening else {
                return []
            }
            return [finalFire]

        case .personalReminder:
            return []
        }
    }

    /// Resolves an unambiguous target when a caller saves a personal reminder without specifying `target`:
    /// - Single open upcoming occurrence -> bind to that occurrence.
    /// - Zero open upcoming occurrences -> bind as an independent memo (e.g. post-enrollment or unscheduled offer).
    /// - Multiple open occurrences with a unique rule-reminder collision within 10 minutes -> bind to that occurrence.
    /// - Otherwise leave unbound (`nil`).
    static func resolvePersonalReminderTarget(
        fireDate: Date,
        offer: OfferRecord,
        participation: ParticipationRecord,
        periodOccurrences: [TrackedOccurrence],
        holdings: [HoldingRecord],
        profile: UserProfileRecord,
        localTimeZone: TimeZone
    ) -> PersonalReminderTarget? {
        guard evaluateEffectiveFit(offer: offer, holdings: holdings, profile: profile) != .ineligible else {
            return nil
        }
        let openOccurrences = periodOccurrences.filter { occ in
            guard occ.effectiveState == .notEnrolled else { return false }
            if let deadline = occurrenceDeadline(for: occ, offer: offer), fireDate >= deadline {
                return false
            }
            return true
        }
        if openOccurrences.isEmpty {
            return .independentMemo
        }
        if openOccurrences.count == 1 {
            return .occurrence(stateKey: openOccurrences[0].identity.stateKey)
        }
        let cutoff = offerValidityCutoff(for: offer, periodKey: participation.periodKey)
        let adjustedFire = adjustOrdinaryReminderForQuietHours(
            fireDate: fireDate,
            deadline: cutoff,
            profile: profile,
            localTimeZone: localTimeZone
        ) ?? fireDate
        let ruleMatches = openOccurrences.filter { occ in
            let fires = ruleFireDatesForOccurrence(occ, offer: offer, profile: profile, localTimeZone: localTimeZone)
            return fires.contains {
                abs($0.timeIntervalSince(adjustedFire)) <= 600 || abs($0.timeIntervalSince(fireDate)) <= 600
            }
        }
        if ruleMatches.count == 1 {
            return .occurrence(stateKey: ruleMatches[0].identity.stateKey)
        }
        return nil
    }

    /// Evaluates whether a personal reminder's target is still open for scheduling/action at `now`.
    static func isPersonalReminderTargetOpen(
        _ reminder: PersonalReminderTime,
        offer: OfferRecord,
        participation: ParticipationRecord,
        rawFire: Date,
        finalFire: Date,
        at now: Date,
        periodOccurrences: [TrackedOccurrence],
        profile: UserProfileRecord,
        localTimeZone: TimeZone,
        quotaIndex: QuotaIndex
    ) -> Bool {
        switch reminder.target {
        case .independentMemo:
            return true

        case .occurrence(let stateKey):
            guard let targetOcc = periodOccurrences.first(where: { $0.identity.stateKey == stateKey }),
                  targetOcc.effectiveState == .notEnrolled else {
                return false
            }
            if let deadline = occurrenceDeadline(for: targetOcc, offer: offer) {
                if rawFire >= deadline || finalFire >= deadline {
                    return false
                }
                let pastDeadline = targetOcc.exactTime != nil ? (now > deadline) : (now >= deadline)
                if pastDeadline {
                    return false
                }
            }
            return true

        case nil:
            let govTZ = governingTimeZone(for: offer)
            let checkCivil = civilDate(of: finalFire, in: govTZ)
            if quotaIndex.isExhausted(for: participation, quota: offer.planningRules?.periodQuota, on: checkCivil) {
                return false
            }
            let relevant = periodOccurrences.filter { occ in
                occurrenceDeadline(for: occ, offer: offer).map { rawFire < $0 } ?? true
            }
            if !relevant.isEmpty {
                let hasOpenUnexpired = relevant.contains { occ in
                    guard occ.effectiveState == .notEnrolled else { return false }
                    if let deadline = occurrenceDeadline(for: occ, offer: offer) {
                        if occ.exactTime != nil {
                            guard finalFire < deadline, now <= deadline else { return false }
                        } else {
                            let occTZ = TimeZone(identifier: occ.governingTimeZoneID) ?? govTZ
                            guard civilDate(of: finalFire, in: occTZ) <= occ.localDate,
                                  finalFire < deadline,
                                  now < deadline else {
                                return false
                            }
                        }
                    }
                    return true
                }
                if !hasOpenUnexpired {
                    return false
                }
            }
            // Prevent unbound reminders that previously deduplicated against a now-completed occurrence's
            // rule reminder from resurrecting once that occurrence is completed or skipped.
            if participation.reminderLevel != .off {
                let matchesCompletedRule = periodOccurrences.contains { occ in
                    occ.effectiveState != .notEnrolled &&
                    ruleFireDatesForOccurrence(occ, offer: offer, profile: profile, localTimeZone: localTimeZone)
                        .contains { abs($0.timeIntervalSince(finalFire)) <= 600 }
                }
                if matchesCompletedRule {
                    let matchesOpenRule = periodOccurrences.contains { occ in
                        occ.effectiveState == .notEnrolled &&
                        ruleFireDatesForOccurrence(occ, offer: offer, profile: profile, localTimeZone: localTimeZone)
                            .contains { abs($0.timeIntervalSince(finalFire)) <= 600 }
                    }
                    if !matchesOpenRule {
                        return false
                    }
                }
            }
            return true
        }
    }

    // MARK: - Lead Reminder Builders

    private static func makeDateOnlyLeadReminders(
        eventIdentity: ActionEventIdentity,
        title: String,
        bodyPrefix: String,
        localDate: CivilDate,
        dayLeads: [(String, Int)],
        daytimeHour: Int,
        governingTimeZoneID: String,
        maxDeadline: Date? = nil,
        profile: UserProfileRecord,
        now: Date,
        horizonEnd: Date,
        localTimeZone: TimeZone
    ) -> [ScheduledReminder] {
        // Business validity ends at the end of `localDate` in the governing zone (clamped by any tighter offer cutoff).
        let endOfDay = localDate.addingDays(1).date(in: governingTimeZoneID, hour: 0, minute: 0)
        let endOfValidityDay: Date?
        switch (endOfDay, maxDeadline) {
        case (let a?, let b?): endOfValidityDay = min(a, b)
        case (let a?, nil): endOfValidityDay = a
        case (nil, let b?): endOfValidityDay = b
        case (nil, nil): endOfValidityDay = nil
        }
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
            if let reminder = ScheduledReminder(
                eventIdentity: eventIdentity,
                offsetLabel: label,
                title: title,
                body: "\(bodyPrefix)（\(leadText)）",
                fireDate: finalFire,
                governingTimeZoneID: governingTimeZoneID
            ) {
                out.append(reminder)
            }
        }
        return out
    }

    private static func makeTimedLeadReminders(
        eventIdentity: ActionEventIdentity,
        title: String,
        bodyPrefix: String,
        deadline: Date,
        leads: [(String, TimeInterval)],
        isMustGrab: Bool,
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
            if let reminder = ScheduledReminder(
                eventIdentity: eventIdentity,
                offsetLabel: label,
                title: title,
                body: "\(bodyPrefix)（提前 \(label)）",
                fireDate: fire,
                isMustGrab: isMustGrab,
                governingTimeZoneID: governingTimeZoneID
            ) {
                out.append(reminder)
            }
        }
        return out
    }

    // MARK: - Quiet Hours Rules (C7)

    private static func isInQuietHours(_ date: Date, profile: UserProfileRecord, localTimeZone: TimeZone) -> Bool {
        let start = profile.quietStartHour
        let end = profile.quietEndHour
        guard start != end else { return false }
        let cal = ISO8601Timestamp.gregorianCalendar(for: localTimeZone)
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

        let cal = ISO8601Timestamp.gregorianCalendar(for: localTimeZone)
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
    /// Also rejects any raw fire date already at or after `deadline`.
    static func adjustOrdinaryReminderForQuietHours(
        fireDate: Date,
        deadline: Date?,
        profile: UserProfileRecord,
        localTimeZone: TimeZone
    ) -> Date? {
        if let deadline, fireDate >= deadline {
            return nil
        }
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
}
