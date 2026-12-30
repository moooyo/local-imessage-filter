import Foundation

// MARK: - Airline Validity Projection (Shared by Wallet, Member Account, Calendar, Pending & Notifications)

/// Single verified projection of an airline validity event under Decision D.
public struct AirlineValidityEvent: Equatable, Hashable, Sendable {
    public let identity: AirlineEventIdentity
    public var entitlementID: String { identity.entitlementID }
    public let issuer: String
    public let accountTitle: String
    public let programName: String?
    public var localDate: CivilDate { identity.localDate }
    public let timeZoneIdentifier: String
    public var kind: AirlineEventKind { identity.kind }
    public let isMuted: Bool
    public let redeemableMiles: ScaledQuantity?
    public let qualifyingMilesRolloff: ScaledQuantity?
    public let qualifyingSegmentsRolloff: ScaledQuantity?
    public let hasEvaluationCutoff: Bool
    public let sourceBuckets: [EntitlementBucket]

    public var title: String {
        switch kind {
        case .redeemableExpiry:
            return "\(issuer) · 可兑换里程到期"
        case .qualification:
            return hasEvaluationCutoff ? "\(issuer) · 本期考核截止" : "\(issuer) · 定级变化"
        }
    }

    public var detailSummary: String {
        switch kind {
        case .redeemableExpiry:
            if let miles = redeemableMiles {
                return "\(miles.formattedString)可兑换里程到期"
            }
            return "可兑换里程即将到期"
        case .qualification:
            var parts: [String] = []
            if hasEvaluationCutoff {
                parts.append("本期考核截止")
            }
            var rolloffs: [String] = []
            if let qm = qualifyingMilesRolloff {
                rolloffs.append("定级里程 \(qm.formattedString)")
            }
            if let qs = qualifyingSegmentsRolloff {
                let segText = qs.unit == .count
                    ? qs.formattedString.replacingOccurrences(of: "次", with: "航段")
                    : qs.formattedString
                rolloffs.append("定级航段 \(segText)")
            }
            if !rolloffs.isEmpty {
                parts.append("\(rolloffs.joined(separator: "、"))不再计入")
            }
            return parts.joined(separator: " · ")
        }
    }
}

// MARK: - Pending Action Summary (Business-Record Derived, Decoupled from OS Notifications)

public enum PendingActionSection: Int, Codable, Hashable, Comparable, CaseIterable, Sendable {
    case needsConfirmation = 0
    case expiringWallet = 1
    case trackedDeadlinesAndDrops = 2
    case activeProgress = 3

    public var countsTowardBadge: Bool {
        self != .activeProgress
    }

    public static func < (lhs: PendingActionSection, rhs: PendingActionSection) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct PendingActionItem: Equatable, Hashable, Sendable {
    public let identity: ActionEventIdentity
    public let section: PendingActionSection
    public var targetRecordID: String { identity.targetRecordID }
    public let title: String
    public let detail: String
    public let localDate: CivilDate
    public let exactTime: Date?
    public let governingTimeZoneID: String
    public let isMuted: Bool
    public let remindersEnabled: Bool
    public let requiresFitVerification: Bool
    public let requiresEnrollmentVerification: Bool
    public var requiresVerification: Bool { requiresFitVerification || requiresEnrollmentVerification }
    public let airlineEvent: AirlineValidityEvent?

    public init(
        identity: ActionEventIdentity,
        section: PendingActionSection,
        title: String,
        detail: String,
        localDate: CivilDate,
        exactTime: Date?,
        governingTimeZoneID: String,
        isMuted: Bool,
        remindersEnabled: Bool,
        requiresFitVerification: Bool,
        requiresEnrollmentVerification: Bool = false,
        airlineEvent: AirlineValidityEvent?
    ) {
        self.identity = identity
        self.section = section
        self.title = title
        self.detail = detail
        self.localDate = localDate
        self.exactTime = exactTime
        self.governingTimeZoneID = governingTimeZoneID
        self.isMuted = isMuted
        self.remindersEnabled = remindersEnabled
        self.requiresFitVerification = requiresFitVerification
        self.requiresEnrollmentVerification = requiresEnrollmentVerification
        self.airlineEvent = airlineEvent
    }
}

public struct PendingActionSummary: Equatable, Sendable {
    public let items: [PendingActionItem]

    public init(items: [PendingActionItem]) {
        self.items = items
    }

    public var badgeCount: Int {
        items.filter(\.section.countsTowardBadge).count
    }

    public var actionableItems: [PendingActionItem] {
        items.filter(\.section.countsTowardBadge)
    }

    public func items(in section: PendingActionSection) -> [PendingActionItem] {
        items.filter { $0.section == section }
    }
}

// MARK: - Calendar Projection Model

public struct CalendarEvent: Equatable, Hashable, Sendable {
    public let identity: ActionEventIdentity
    public var targetRecordID: String { identity.targetRecordID }
    public let localDate: CivilDate
    public let exactTime: Date?
    public let governingTimeZoneID: String
    public let issuer: String?
    public let title: String
    public let subtitle: String
    public let periodKey: String?
    public let occurrenceState: EnrollmentState?
    public let airlineEvent: AirlineValidityEvent?
    public let isMuted: Bool
    public let remindersEnabled: Bool
    public let isInformational: Bool

    public init(
        identity: ActionEventIdentity,
        localDate: CivilDate,
        exactTime: Date?,
        governingTimeZoneID: String,
        issuer: String? = nil,
        title: String,
        subtitle: String,
        periodKey: String?,
        occurrenceState: EnrollmentState?,
        airlineEvent: AirlineValidityEvent?,
        isMuted: Bool,
        remindersEnabled: Bool,
        isInformational: Bool = false
    ) {
        self.identity = identity
        self.localDate = localDate
        self.exactTime = exactTime
        self.governingTimeZoneID = governingTimeZoneID
        self.issuer = issuer
        self.title = title
        self.subtitle = subtitle
        self.periodKey = periodKey
        self.occurrenceState = occurrenceState
        self.airlineEvent = airlineEvent
        self.isMuted = isMuted
        self.remindersEnabled = remindersEnabled
        self.isInformational = isInformational
    }
}

/// Derives the 7-day Pending Actions summary and entry badge directly from business records (C10, S20).
/// Decoupled from OS notification state: muting an entitlement, disabling reminders, or denying OS
/// notification permission never hides a real pending action.
public enum PendingActionPlanner {
    public static let defaultWindowDays = 7

    public static func plan(
        offers: [OfferRecord],
        participations: [ParticipationRecord],
        entitlements: [EntitlementRecord],
        sourcesWithPendingFacts: [SourceRecord] = [],
        holdings: [HoldingRecord] = [],
        profile: UserProfileRecord = UserProfileRecord(),
        now: Date = Date(),
        windowDays: Int = PendingActionPlanner.defaultWindowDays,
        localTimeZone: TimeZone = .current
    ) -> PendingActionSummary {
        let today = CalendarPlanner.civilDate(of: now, in: localTimeZone)
        let windowEndCivil = today.addingDays(windowDays)
        let windowEndInstant = now.addingTimeInterval(TimeInterval(windowDays) * 86_400)

        var byIdentity: [ActionEventIdentity: PendingActionItem] = [:]

        // MARK: Section 1 — Needs Confirmation (receipt_facts)
        if !sourcesWithPendingFacts.isEmpty {
            let availablePoolIDs = Set(
                entitlements.lazy
                    .filter {
                        $0.deletedAt == nil
                            && $0.family == .allowancePool
                            && $0.state == .available
                            && !$0.isFormerlyLimitedAllowancePool
                    }
                    .map(\.id)
            )
            let calendar = ISO8601Timestamp.gregorianCalendar(for: localTimeZone)
            var parsedTimestamps: [String: (exact: Date?, civil: CivilDate)] = [:]

            for source in sourcesWithPendingFacts {
                for pendingFact in source.pendingFacts where pendingFact.fact.category != .progress {
                    let hasActionableTarget = pendingFact.isAmbiguousEntitlementPoolReceipt
                        ? pendingFact.candidateEntitlementIds.contains { availablePoolIDs.contains($0) }
                        : (!pendingFact.candidateOfferIds.isEmpty || !pendingFact.candidateEntitlementIds.isEmpty)
                    guard hasActionableTarget else { continue }
                    let identity = ActionEventIdentity.pendingFactConfirmation(
                        sourceID: source.id,
                        pendingFactID: pendingFact.id
                    )
                    let ts = parsedTimestamps[pendingFact.createdAt] ?? {
                        let exact = ISO8601Timestamp.date(from: pendingFact.createdAt)
                        let civil: CivilDate
                        if pendingFact.createdAt.count == 10, let direct = CivilDate(isoString: pendingFact.createdAt) {
                            civil = direct
                        } else if let exact {
                            let c = calendar.dateComponents([.year, .month, .day], from: exact)
                            civil = c.year.flatMap { y in c.month.flatMap { m in c.day.map { CivilDate(year: y, month: m, day: $0) } } } ?? today
                        } else {
                            civil = today
                        }
                        let entry = (exact, civil)
                        parsedTimestamps[pendingFact.createdAt] = entry
                        return entry
                    }()
                    let title = "\(pendingFact.fact.issuer) · \(pendingFact.fact.campaignName ?? pendingFact.fact.summary)"
                    byIdentity[identity] = PendingActionItem(
                        identity: identity,
                        section: .needsConfirmation,
                        title: title,
                        detail: pendingFact.fact.summary,
                        localDate: ts.civil,
                        exactTime: ts.exact,
                        governingTimeZoneID: localTimeZone.identifier,
                        isMuted: false,
                        remindersEnabled: false,
                        requiresFitVerification: false,
                        airlineEvent: nil
                    )
                }
            }
        }

        // MARK: Section 2A — Expiring Wallet Items, Claim Deadlines & Overdue Official Payouts
        // Shares `CalendarPlanner.projectWalletEvents` with Calendar & Notifications; visibility ignores `muted` (Q1, C10).
        for walletEvent in CalendarPlanner.projectWalletEvents(entitlements: entitlements, localTimeZone: localTimeZone, asOf: today) {
            switch walletEvent.kind {
            case .expiry(let isClaimable):
                let inWindow: Bool
                switch walletEvent.deadline {
                case .dateOnly(let civil):
                    inWindow = civil >= today && civil <= windowEndCivil
                case .timed(let instant):
                    inWindow = instant > now && instant <= windowEndInstant
                }
                guard inWindow else { continue }
                byIdentity[walletEvent.identity] = PendingActionItem(
                    identity: walletEvent.identity,
                    section: .expiringWallet,
                    title: walletEvent.displayTitle,
                    detail: isClaimable ? "待领取权益即将截止" : "卡包权益即将到期",
                    localDate: walletEvent.localDate,
                    exactTime: walletEvent.exactTime,
                    governingTimeZoneID: localTimeZone.identifier,
                    isMuted: walletEvent.isMuted,
                    remindersEnabled: !walletEvent.isMuted,
                    requiresFitVerification: false,
                    airlineEvent: nil
                )

            case .promisedPayoutDeadline:
                // D+1/D+8 checks belong to scheduling, not the forward-looking action badge.
                continue
            }
        }

        // MARK: Section 2B — Verified Airline Validity Events (Decision D)
        // Same-account same-local-date qualifying miles & segments merge into 1 item / 1 badge count;
        // redeemable mile expiry counts separately; stale logins & manual calibrations excluded; mute NEVER hides!
        let airlineEvents = CalendarPlanner.planAirlineValidityEvents(
            entitlements: entitlements,
            localTimeZone: localTimeZone
        )
        var tzWindowCache: [String: (today: CivilDate, end: CivilDate)] = [:]
        func windowBounds(for tzIdentifier: String) -> (today: CivilDate, end: CivilDate) {
            if let cached = tzWindowCache[tzIdentifier] { return cached }
            let tz = TimeZone(identifier: tzIdentifier) ?? localTimeZone
            let today = CalendarPlanner.civilDate(of: now, in: tz)
            let bounds = (today: today, end: today.addingDays(windowDays))
            tzWindowCache[tzIdentifier] = bounds
            return bounds
        }

        for air in airlineEvents {
            let bounds = windowBounds(for: air.timeZoneIdentifier)
            guard air.localDate >= bounds.today && air.localDate <= bounds.end else { continue }

            let identity = ActionEventIdentity.airlineValidity(air.identity)
            byIdentity[identity] = PendingActionItem(
                identity: identity,
                section: .expiringWallet,
                title: air.title,
                detail: air.detailSummary,
                localDate: air.localDate,
                exactTime: nil,
                governingTimeZoneID: air.timeZoneIdentifier,
                isMuted: air.isMuted,
                remindersEnabled: !air.isMuted,
                requiresFitVerification: false,
                airlineEvent: air
            )
        }

        // MARK: Section 2C — Upcoming Unwaived Card Annual Fees (7-day window; mute never hides)
        for feeEvent in CalendarPlanner.activeCardAnnualFeeEvents(holdings: holdings, from: today, to: windowEndCivil) {
            let holding = feeEvent.holding
            let fee = feeEvent.annualFee
            let identity = ActionEventIdentity.cardAnnualFee(holdingID: holding.id, billingDate: feeEvent.billingDate)
            let cardLabel = "\(holding.canonicalInstitution) · \(holding.name)\(holding.last4.map { " ··\($0)" } ?? "")"
            let detailParts = [fee.formattedAmount, fee.formattedWaiverSummary]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            byIdentity[identity] = PendingActionItem(
                identity: identity,
                section: .expiringWallet,
                title: "\(cardLabel) · 年费收取",
                detail: detailParts.isEmpty ? "本轮未免年费" : "\(detailParts.joined(separator: " · ")) · 本轮未免",
                localDate: feeEvent.billingDate,
                exactTime: nil,
                governingTimeZoneID: localTimeZone.identifier,
                isMuted: fee.reminderMuted,
                remindersEnabled: !fee.reminderMuted,
                requiresFitVerification: false,
                airlineEvent: nil
            )
        }

        // MARK: Section 2D — Upcoming Unpaid Card Repayments (7-day window; mute never hides)
        for repayEvent in CalendarPlanner.activeCardRepaymentEvents(holdings: holdings, asOf: today)
        where repayEvent.dueDate >= today && repayEvent.dueDate <= windowEndCivil {
            let holding = repayEvent.holding
            let cycle = repayEvent.billingCycle
            let identity = ActionEventIdentity.cardRepayment(holdingID: holding.id, dueDate: repayEvent.dueDate)
            let cardLabel = "\(holding.canonicalInstitution) · \(holding.name)\(holding.last4.map { " ··\($0)" } ?? "")"
            let detail = cycle.autoRepayEnabled ? "已设自动还款 · 请核对扣款余额" : cycle.formattedRuleSummary
            byIdentity[identity] = PendingActionItem(
                identity: identity,
                section: .expiringWallet,
                title: "\(cardLabel) · 账单还款",
                detail: detail,
                localDate: repayEvent.dueDate,
                exactTime: nil,
                governingTimeZoneID: localTimeZone.identifier,
                isMuted: cycle.reminderMuted,
                remindersEnabled: !cycle.reminderMuted,
                requiresFitVerification: false,
                airlineEvent: nil
            )
        }

        // MARK: Section 3 — Tracked Enrollment Deadlines & Timed Drops Within 7 Days
        // Visibility is strictly independent of `participation.reminderLevel` (C10).
        // Pad expansion end by 1 day so DST transitions never clip a date-only item on `govToday + windowDays`.
        let occurrences = CalendarPlanner.expandTrackedOccurrences(
            offers: offers,
            participations: participations,
            holdings: holdings,
            profile: profile,
            from: now,
            to: windowEndInstant.addingTimeInterval(86_400),
            localTimeZone: localTimeZone,
            includeInactiveStates: false
        )
        for occ in occurrences {
            let isWithinWindow: Bool
            if let exact = occ.exactTime {
                isWithinWindow = exact > now && exact <= windowEndInstant
            } else {
                let bounds = windowBounds(for: occ.governingTimeZoneID)
                isWithinWindow = occ.localDate >= bounds.today && occ.localDate <= bounds.end
            }
            guard isWithinWindow else { continue }

            let identity = ActionEventIdentity.trackedOccurrence(occ.identity)
            byIdentity[identity] = PendingActionItem(
                identity: identity,
                section: .trackedDeadlinesAndDrops,
                title: "\(occ.issuer) · \(occ.offerTitle)",
                detail: occ.label,
                localDate: occ.localDate,
                exactTime: occ.exactTime,
                governingTimeZoneID: occ.governingTimeZoneID,
                isMuted: false,
                remindersEnabled: occ.remindersEnabled && !occ.requiresEnrollmentVerification,
                requiresFitVerification: occ.requiresFitVerification,
                requiresEnrollmentVerification: occ.requiresEnrollmentVerification,
                airlineEvent: nil
            )
        }

        // MARK: Section 4 — Active Progress Snapshots (Uncounted)
        let activeOffersByID = Dictionary(
            uniqueKeysWithValues: offers
                .filter { $0.deletedAt == nil && !$0.trackingState.isExplicitlyStopped }
                .map { ($0.id, $0) }
        )
        for part in participations where part.trackingEnabled && part.enrollmentState != .skipped {
            guard CalendarPlanner.isSubjectHoldingActive(part.subjectHoldingId, in: holdings) else { continue }
            guard let offer = activeOffersByID[part.offerId] else { continue }
            if part.subjectHoldingId != nil {
                guard part.cardPeriod(for: offer, at: now) == .current else { continue }
            } else {
                guard !OfferVisibility.hasEnded(offer, now: now) else { continue }
                if let bounds = CalendarPlanner.periodBounds(for: part.periodKey) {
                    let govToday = CalendarPlanner.civilDate(of: now, in: CalendarPlanner.governingTimeZone(for: offer))
                    guard govToday >= bounds.start && govToday <= bounds.end else { continue }
                }
            }
            guard let latest = BalanceCalculator.headlineProgressSnapshot(from: part.logs) else {
                continue
            }
            let detail = formatProgressDetail(snapshot: latest, offer: offer)
            let identity = ActionEventIdentity.activeProgress(participationID: part.id)
            byIdentity[identity] = PendingActionItem(
                identity: identity,
                section: .activeProgress,
                title: "\(offer.issuer) · \(offer.title)",
                detail: detail,
                localDate: today,
                exactTime: nil,
                governingTimeZoneID: localTimeZone.identifier,
                isMuted: false,
                remindersEnabled: false,
                requiresFitVerification: false,
                airlineEvent: nil
            )
        }

        let sorted = byIdentity.values.sorted { lhs, rhs in
            if lhs.section != rhs.section { return lhs.section < rhs.section }
            if lhs.localDate != rhs.localDate { return lhs.localDate < rhs.localDate }
            if let lt = lhs.exactTime, let rt = rhs.exactTime, lt != rt { return lt < rt }
            return lhs.identity.stableID < rhs.identity.stableID
        }
        return PendingActionSummary(items: sorted)
    }

    private static func formatProgressDetail(snapshot: ProgressSnapshot, offer: OfferRecord) -> String {
        let trimmedLabel = snapshot.label.trimmingCharacters(in: .whitespacesAndNewlines)
        var summary: String
        if let val = snapshot.value {
            let formatted = val.formattedString
            if trimmedLabel.isEmpty {
                summary = formatted
            } else if trimmedLabel.contains(formatted) {
                summary = trimmedLabel
            } else {
                summary = "\(trimmedLabel) (\(formatted))"
            }
            if let tiers = offer.planningRules?.tiers, !tiers.isEmpty {
                let matchingTiers = tiers.filter { $0.threshold.unit == val.unit }
                let targetTier = matchingTiers
                    .sorted { $0.threshold.minorUnits < $1.threshold.minorUnits }
                    .first { $0.threshold.minorUnits > val.minorUnits }
                    ?? matchingTiers.max { $0.threshold.minorUnits < $1.threshold.minorUnits }
                if let targetTier {
                    summary += " / 目标 \(targetTier.threshold.formattedString)"
                }
            }
        } else {
            summary = trimmedLabel.isEmpty ? "进度已更新" : trimmedLabel
        }
        if let cutoff = snapshot.cutoffDate {
            summary += " · 截至 \(cutoff.isoString)"
        }
        return summary
    }
}
