import Foundation

// MARK: - Tracked Campaign Occurrence Identity

public enum OccurrenceKind: String, Codable, Hashable, CaseIterable, Sendable {
    case enrollmentWindow = "enrollment"
    case timedDrop = "drop"
    case campaignDeadline = "deadline"
    case personalReminder = "personal"
}

/// Typed, stable identity for an individual campaign occurrence shared across
/// Tracking, Calendar, Pending Actions, and Notifications.
public struct OccurrenceIdentity: Codable, Hashable, Sendable {
    public let participationID: String
    public let offerID: String
    public let periodKey: String
    public let kind: OccurrenceKind
    /// Deterministic slot discriminator within `(participationID, kind)`:
    /// - Date-only enrollment/deadline: `"YYYY-MM-DD"`
    /// - Timed enrollment/deadline/drop: `"YYYY-MM-DD@HH:mm"` in the governing time zone
    /// - Personal reminder: `PersonalReminderTime.id`
    public let slotKey: String

    public init(
        participationID: String,
        offerID: String,
        periodKey: String,
        kind: OccurrenceKind,
        slotKey: String
    ) {
        self.participationID = participationID
        self.offerID = offerID
        self.periodKey = periodKey
        self.kind = kind
        self.slotKey = slotKey
    }

    /// Key stored inside `ParticipationRecord.occurrenceStates`.
    /// Includes `kind` so skipping a future `.timedDrop` never closes an open `.enrollmentWindow`.
    public var stateKey: String {
        "\(kind.rawValue):\(slotKey)"
    }

    /// Stable cross-surface identifier (`"occ:<participationID>:<kind>:<slotKey>"`).
    public var stableID: String {
        "occ:\(participationID):\(kind.rawValue):\(slotKey)"
    }

    public static func dateSlotKey(_ date: CivilDate) -> String {
        date.isoString
    }

    public static func timedSlotKey(_ date: CivilDate, hour: Int, minute: Int) -> String {
        String(format: "%@@%02d:%02d", date.isoString, hour, minute)
    }
}

/// Per-occurrence state stored in `participations.occurrence_states_json`.
public struct OccurrenceState: Codable, Hashable, Sendable {
    public var status: EnrollmentState
    public var updatedAt: String

    public init(status: EnrollmentState, updatedAt: String = ISO8601Timestamp.string()) {
        self.status = status
        self.updatedAt = updatedAt
    }
}

/// Distinguishes a personal reminder bound to a specific tracked occurrence from an
/// independent campaign/period memo that should survive individual occurrence completion.
public enum PersonalReminderTarget: Codable, Hashable, Sendable {
    /// Bound to a concrete occurrence (`OccurrenceIdentity.stateKey`, e.g. `"enrollment:2026-12-20@10:00"`).
    case occurrence(stateKey: String)
    /// Independent personal memo for the participation period, preserved across occurrence completion.
    case independentMemo

    public static func occurrence(_ identity: OccurrenceIdentity) -> PersonalReminderTarget {
        .occurrence(stateKey: identity.stateKey)
    }
}

/// Optional offline personal reminder instant stored in `participations.personal_reminders_json` (C3).
/// Keeps saved value (`fireAt`) distinct from `enabled`, separate from official offer terms.
public struct PersonalReminderTime: Codable, Hashable, Sendable {
    public let id: String
    public var fireAt: String
    public var timeZone: String
    public var enabled: Bool
    public var label: String?
    public var target: PersonalReminderTarget?
    public var updatedAt: String
    public var deletedAt: String?

    public init(
        id: String = UUID().uuidString,
        fireAt: String,
        timeZone: String = "Asia/Shanghai",
        enabled: Bool = true,
        label: String? = nil,
        target: PersonalReminderTarget? = nil,
        updatedAt: String = ISO8601Timestamp.string(),
        deletedAt: String? = nil
    ) {
        self.id = id
        self.fireAt = fireAt
        self.timeZone = timeZone
        self.enabled = enabled
        self.label = label
        self.target = target
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public var isActive: Bool {
        deletedAt == nil && enabled
    }

    public var isBoundToOccurrence: Bool {
        if case .occurrence = target { return true }
        return false
    }

    /// Validates that a personal reminder is a future instant in a valid IANA time zone.
    public static func isValidFutureInstant(
        fireDate: Date,
        now: Date = Date(),
        timeZoneIdentifier: String
    ) -> Bool {
        guard TimeZone(identifier: timeZoneIdentifier) != nil else { return false }
        return fireDate > now
    }
}

// MARK: - Airline Validity & Decision D Event Identity

/// Fine-grained unit/rule classification on an `EntitlementBucket` for airline validity tracking.
public enum AirlineValidityKind: String, Codable, Hashable, CaseIterable, Sendable {
    case redeemableExpiry = "redeemable_expiry"
    case qualifyingMilesRolloff = "qualifying_miles_rolloff"
    case qualifyingSegmentsRolloff = "qualifying_segments_rolloff"
    case qualifyingEvaluationCutoff = "qualifying_evaluation_cutoff"

    public var eventKind: AirlineEventKind {
        switch self {
        case .redeemableExpiry:
            return .redeemableExpiry
        case .qualifyingMilesRolloff, .qualifyingSegmentsRolloff, .qualifyingEvaluationCutoff:
            return .qualification
        }
    }
}

/// Top-level airline event category under Decision D:
/// - `.redeemableExpiry` stays strictly separate from `.qualification`, even on the same local calendar date.
/// - Same-account, same-local-date qualifying miles and qualifying segments (rolling roll-offs or unified
///   evaluation cutoff) aggregate into one `.qualification` event.
public enum AirlineEventKind: String, Codable, Hashable, CaseIterable, Sendable {
    case redeemableExpiry = "redeemable_expiry"
    case qualification = "qualification"
}

/// Typed, stable identity for an airline validity event shared across
/// Wallet "By Expiry", Member Account panel, Calendar, Pending Actions, and Notifications.
public struct AirlineEventIdentity: Codable, Hashable, Sendable {
    public let entitlementID: String
    public let localDate: CivilDate
    public let kind: AirlineEventKind
    /// Optional stable batch identifier for distinguishing multiple distinct redeemable expiry
    /// batches on the same account and local date. Always `nil` for `.qualification`.
    public let batchID: String?

    public init(
        entitlementID: String,
        localDate: CivilDate,
        kind: AirlineEventKind,
        batchID: String? = nil
    ) {
        self.entitlementID = entitlementID
        self.localDate = localDate
        self.kind = kind
        if kind == .redeemableExpiry, let batchID, !batchID.isEmpty {
            self.batchID = batchID
        } else {
            self.batchID = nil
        }
    }

    public var stableID: String {
        if let batchID {
            return "airline:\(entitlementID):\(localDate.isoString):\(kind.rawValue):\(batchID)"
        }
        return "airline:\(entitlementID):\(localDate.isoString):\(kind.rawValue)"
    }
}

// MARK: - Unified Cross-Surface Action Event Identity

public enum ReminderTriggerKind: String, Codable, Hashable, Sendable {
    case walletExpiry = "wallet_expiry"
    case airlineValidity = "airline_validity"
    case cardAnnualFee = "card_annual_fee"
    case cardRepayment = "card_repayment"
    case trackedDeadline = "tracked_deadline"
    case timedDrop = "timed_drop"
    case overduePayoutCheck = "overdue_payout_check"
    case personalReminder = "personal_reminder"
}

/// Canonical identity for every actionable or schedulable event across
/// Tracking, Calendar, Pending Actions, and Notifications.
public enum ActionEventIdentity: Codable, Hashable, Sendable {
    case trackedOccurrence(OccurrenceIdentity)
    case walletExpiry(entitlementID: String)
    case rollingBatchExpiry(entitlementID: String, expiresAt: CivilDate)
    case airlineValidity(AirlineEventIdentity)
    case cardAnnualFee(holdingID: String, billingDate: CivilDate)
    case cardRepayment(holdingID: String, dueDate: CivilDate)
    case overduePayoutCheck(entitlementID: String)
    case pendingFactConfirmation(sourceID: String, pendingFactID: String)
    case activeProgress(participationID: String)
    case estimatedPayout(entitlementID: String)

    public var stableID: String {
        switch self {
        case .trackedOccurrence(let occ):
            return occ.stableID
        case .walletExpiry(let entitlementID):
            return "wallet:\(entitlementID)"
        case .rollingBatchExpiry(let entitlementID, let expiresAt):
            return "wallet_batch:\(entitlementID):\(expiresAt.isoString)"
        case .airlineValidity(let airline):
            return airline.stableID
        case .cardAnnualFee(let holdingID, let billingDate):
            return "annual_fee:\(holdingID):\(billingDate.isoString)"
        case .cardRepayment(let holdingID, let dueDate):
            return "repayment:\(holdingID):\(dueDate.isoString)"
        case .overduePayoutCheck(let entitlementID):
            return "payout:\(entitlementID)"
        case .pendingFactConfirmation(let sourceID, let pendingFactID):
            return "pending_fact:\(sourceID):\(pendingFactID)"
        case .activeProgress(let participationID):
            return "progress:\(participationID)"
        case .estimatedPayout(let entitlementID):
            return "est_payout:\(entitlementID)"
        }
    }

    public var targetRecordID: String {
        switch self {
        case .trackedOccurrence(let occ):
            return occ.offerID
        case .walletExpiry(let entitlementID):
            return entitlementID
        case .rollingBatchExpiry(let entitlementID, _):
            return entitlementID
        case .airlineValidity(let airline):
            return airline.entitlementID
        case .cardAnnualFee(let holdingID, _):
            return holdingID
        case .cardRepayment(let holdingID, _):
            return holdingID
        case .overduePayoutCheck(let entitlementID):
            return entitlementID
        case .pendingFactConfirmation(let sourceID, _):
            return sourceID
        case .activeProgress(let participationID):
            return participationID
        case .estimatedPayout(let entitlementID):
            return entitlementID
        }
    }

    var reminderTriggerKind: ReminderTriggerKind? {
        switch self {
        case .trackedOccurrence(let occ):
            switch occ.kind {
            case .enrollmentWindow, .campaignDeadline: .trackedDeadline
            case .timedDrop: .timedDrop
            case .personalReminder: .personalReminder
            }
        case .walletExpiry, .rollingBatchExpiry: .walletExpiry
        case .airlineValidity: .airlineValidity
        case .cardAnnualFee: .cardAnnualFee
        case .cardRepayment: .cardRepayment
        case .overduePayoutCheck: .overduePayoutCheck
        case .pendingFactConfirmation, .activeProgress, .estimatedPayout: nil
        }
    }

    var periodKey: String? {
        if case .trackedOccurrence(let occ) = self { return occ.periodKey }
        return nil
    }

    var occurrenceStateKey: String? {
        if case .trackedOccurrence(let occ) = self { return occ.stateKey }
        return nil
    }

    var airlineLocalDate: CivilDate? {
        if case .airlineValidity(let airline) = self { return airline.localDate }
        return nil
    }

    var airlineEventKind: AirlineEventKind? {
        if case .airlineValidity(let airline) = self { return airline.kind }
        return nil
    }
}
