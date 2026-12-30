import Foundation
import GRDB

// MARK: - Entitlement Sub-Models

public enum EntitlementLogKind: String, Codable, Hashable, CaseIterable, Sendable {
    case grant
    case use
    case balanceCheckpoint = "balance_checkpoint"
    case calibration
}

public enum EntitlementOrigin: String, Codable, Hashable, CaseIterable, Sendable {
    case manualMac = "manual_mac"
    case official
    case airlineAPI = "airline_api"
}

public struct EntitlementLogEntry: Codable, Hashable, Sendable {
    public let id: String
    public let originKey: String?
    public let kind: EntitlementLogKind
    /// ALWAYS SIGNED at scale = 2 (grant > 0, use < 0, balanceCheckpoint/calibration = absolute balance).
    public let deltaMinorUnits: Int64
    public let unit: MeasureUnit
    public let effectiveAt: String
    public let origin: EntitlementOrigin
    public let sourceId: String?
    public let sourceBlock: String?
    public let createdAt: String
    public var deletedAt: String?

    public init(
        id: String? = nil,
        originKey: String? = nil,
        kind: EntitlementLogKind,
        deltaMinorUnits: Int64,
        unit: MeasureUnit,
        effectiveAt: String = ISO8601Timestamp.string(),
        origin: EntitlementOrigin,
        sourceId: String? = nil,
        sourceBlock: String? = nil,
        createdAt: String = ISO8601Timestamp.string(),
        deletedAt: String? = nil
    ) {
        if let id {
            self.id = id
        } else if let originKey {
            self.id = DeterministicUUID.logEntryID(originKey: originKey)
        } else {
            self.id = UUID().uuidString
        }
        self.originKey = originKey
        self.kind = kind
        // Deterministically enforce sign semantics on construction
        let absUnits = deltaMinorUnits == Int64.min ? Int64.max : abs(deltaMinorUnits)
        switch kind {
        case .use:
            self.deltaMinorUnits = -absUnits
        case .grant:
            self.deltaMinorUnits = absUnits
        case .balanceCheckpoint, .calibration:
            self.deltaMinorUnits = deltaMinorUnits
        }
        self.unit = unit
        self.effectiveAt = effectiveAt
        self.origin = origin
        self.sourceId = sourceId
        self.sourceBlock = sourceBlock
        self.createdAt = createdAt
        self.deletedAt = deletedAt
    }

    public static func chronological(_ a: Self, _ b: Self) -> Bool {
        let left = FieldClock.key(a.effectiveAt), right = FieldClock.key(b.effectiveAt)
        if left != right { return left < right }
        let created = FieldClock.key(a.createdAt), other = FieldClock.key(b.createdAt)
        if created != other { return created < other }
        return a.id < b.id
    }

    public var mergeKey: String {
        originKey ?? id
    }
}

public struct EntitlementBucket: Codable, Hashable, Sendable {
    public let label: String
    public let quantity: ScaledQuantity
    /// Optional civil date when this batch becomes active/usable (e.g., next-month grant from spend progress).
    public let availableFrom: CivilDate?
    public let expiresAt: CivilDate?
    public let kind: AirlineValidityKind
    /// Optional stable batch identifier to keep distinct same-date redeemable expiry batches separate.
    public let batchID: String?

    public init(
        label: String,
        quantity: ScaledQuantity,
        availableFrom: CivilDate? = nil,
        expiresAt: CivilDate? = nil,
        kind: AirlineValidityKind = .redeemableExpiry,
        batchID: String? = nil
    ) {
        self.label = label
        self.quantity = quantity
        self.availableFrom = availableFrom
        self.expiresAt = expiresAt
        self.kind = kind
        self.batchID = batchID
    }

    public static func evaluationCutoff(
        label: String = "本期考核截止",
        expiresAt: CivilDate
    ) -> EntitlementBucket {
        EntitlementBucket(
            label: label,
            quantity: ScaledQuantity(minorUnits: 0, unit: .count),
            availableFrom: nil,
            expiresAt: expiresAt,
            kind: .qualifyingEvaluationCutoff,
            batchID: nil
        )
    }
}

/// Defines when earned rolling points/credits are granted after a qualifying spend period.
public enum RollingGrantSchedule: Codable, Hashable, Sendable {
    /// Granted immediately on the qualifying date.
    case immediate
    /// Granted on day `day` of the month following the `YYYY-MM` spend period
    /// (e.g., CITIC 36+1: day 1 -> next month 1st; CIB Xingqingnian: day 3 -> next month 3rd).
    case nextMonthOnDay(Int)
}

/// Defines how each granted rolling batch expires after its grant date.
public enum RollingExpirySchedule: Codable, Hashable, Sendable {
    /// Valid until day `day` (inclusive) of the month following the grant date
    /// (e.g., CITIC 36+1: granted in month M -> expires on day 5 of month M+1 inclusive).
    case nextMonthDay(Int)
    /// The grant date is day one. The returned date is the last usable day.
    case daysAfterGrant(Int)
    /// Valid until the last day of `months` months after the grant month.
    case monthsEndAfterGrant(Int)
}

/// Data-driven rolling issuance & expiry rule attached to an `.allowancePool` via `RewardMetadata`.
public struct RollingExpiryRule: Codable, Hashable, Sendable {
    public var grantSchedule: RollingGrantSchedule
    public var expirySchedule: RollingExpirySchedule
    /// Optional per-month redemption cap (e.g., CITIC 36+1: 3 points = 300 minor units).
    public var monthlyRedemptionCapMinorUnits: Int64?
    /// Optional calendar-year earn cap (e.g., CITIC 36+1: 36 points = 3600 minor units).
    public var annualEarnCapMinorUnits: Int64?
    /// Measure unit for batches produced by this rule (default `.points`).
    public var unit: MeasureUnit

    public init(
        grantSchedule: RollingGrantSchedule,
        expirySchedule: RollingExpirySchedule,
        monthlyRedemptionCapMinorUnits: Int64? = nil,
        annualEarnCapMinorUnits: Int64? = nil,
        unit: MeasureUnit = .points
    ) {
        self.grantSchedule = grantSchedule
        self.expirySchedule = expirySchedule
        self.monthlyRedemptionCapMinorUnits = monthlyRedemptionCapMinorUnits
        self.annualEarnCapMinorUnits = annualEarnCapMinorUnits
        self.unit = unit
    }

    public func grantDate(forPeriodKey periodKey: String, fallback: CivilDate) -> CivilDate {
        switch grantSchedule {
        case .immediate:
            return fallback
        case .nextMonthOnDay(let rawDay):
            let parts = periodKey.split(separator: "-")
            let baseYear: Int
            let baseMonth: Int
            if parts.count == 2, let y = Int(parts[0]), let m = Int(parts[1]), (1...12).contains(m) {
                baseYear = y
                baseMonth = m
            } else {
                baseYear = fallback.year
                baseMonth = fallback.month
            }
            let (nextYear, nextMonth) = Self.shiftMonth(year: baseYear, month: baseMonth, delta: 1)
            let clampedDay = min(max(1, rawDay), Self.daysInMonth(year: nextYear, month: nextMonth))
            return CivilDate(year: nextYear, month: nextMonth, day: clampedDay)
        }
    }

    public func expiryDate(fromGrantDate grantDate: CivilDate) -> CivilDate {
        switch expirySchedule {
        case .nextMonthDay(let rawDay):
            let (nextYear, nextMonth) = Self.shiftMonth(year: grantDate.year, month: grantDate.month, delta: 1)
            let clampedDay = min(max(1, rawDay), Self.daysInMonth(year: nextYear, month: nextMonth))
            return CivilDate(year: nextYear, month: nextMonth, day: clampedDay)
        case .daysAfterGrant(let days):
            return grantDate.addingDays(max(1, days) - 1)
        case .monthsEndAfterGrant(let months):
            let (targetYear, targetMonth) = Self.shiftMonth(year: grantDate.year, month: grantDate.month, delta: max(1, months))
            return CivilDate(year: targetYear, month: targetMonth, day: Self.daysInMonth(year: targetYear, month: targetMonth))
        }
    }

    public var summaryText: String {
        var parts: [String] = []
        switch grantSchedule {
        case .immediate:
            parts.append("达标即发放")
        case .nextMonthOnDay(let day):
            parts.append(day <= 1 ? "次月1日到账" : "次月\(day)日前到账")
        }
        switch expirySchedule {
        case .nextMonthDay(let day):
            parts.append("到账后至次月\(day)日(含)有效")
        case .daysAfterGrant(let days):
            parts.append("自发放日（含）起\(days)天有效")
        case .monthsEndAfterGrant(let months):
            parts.append("有效期\(months)个月(至月末)")
        }
        if let cap = monthlyRedemptionCapMinorUnits, cap > 0 {
            let qty = ScaledQuantity(minorUnits: cap, unit: unit).formattedString
            parts.append("月限用\(qty)")
        }
        if let annual = annualEarnCapMinorUnits, annual > 0 {
            let qty = ScaledQuantity(minorUnits: annual, unit: unit).formattedString
            parts.append("年上限\(qty)")
        }
        return parts.joined(separator: " · ")
    }

    private static func shiftMonth(year: Int, month: Int, delta: Int) -> (Int, Int) {
        let total = year * 12 + (month - 1) + delta
        let y = Int(floor(Double(total) / 12.0))
        let m = total - y * 12 + 1
        return (y, m)
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = DateComponents(year: year, month: month, day: 1)
        guard let date = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: date) else {
            return 28
        }
        return range.count
    }
}

/// Deterministic FIFO-replayed rolling batch snapshot for an `.allowancePool` as of a civil date.
public struct RollingBatchResolution: Equatable, Hashable, Sendable {
    public let active: [EntitlementBucket]
    public let pending: [EntitlementBucket]
    public let expired: [EntitlementBucket]
    public let unit: MeasureUnit

    public var activeTotalMinorUnits: Int64 {
        active.reduce(Int64(0)) { $0 + $1.quantity.minorUnits }
    }

    public var pendingTotalMinorUnits: Int64 {
        pending.reduce(Int64(0)) { $0 + $1.quantity.minorUnits }
    }

    public var activeBalance: ScaledQuantity {
        ScaledQuantity(minorUnits: activeTotalMinorUnits, unit: unit)
    }
}

/// Distinguishes a client-wide (unrestricted) allowance pool from a holding-limited pool,
/// including a formerly limited pool whose linked holdings were all unlinked or deleted.
public enum AllowancePoolEligibility: String, Codable, Hashable, Sendable {
    /// Never limited to specific holdings, or explicitly set to client-wide shared scope.
    case unrestricted
    /// Limited to currently linked holdings (`linkedHoldingIds`); an empty `linkedHoldingIds`
    /// indicates a formerly limited pool that must not match unrelated or unlinked cards.
    case limitedToLinkedHoldings = "limited_to_linked_holdings"
}

public struct AirlineMetadata: Codable, Hashable, Sendable {
    public var programName: String?
    public var memberNumber: String?
    public var eliteTier: String?
    public var qualifyingMiles: ScaledQuantity?
    public var qualifyingMilesTarget: ScaledQuantity?
    public var qualifyingSegments: ScaledQuantity?
    public var qualifyingSegmentsTarget: ScaledQuantity?
    public var lifetimeQualifyingMiles: ScaledQuantity?
    public var lastRefreshedAt: String?
    public var sessionNeedsReauth: Bool
    public var redeemableVerifiedAt: String?
    /// Timestamp of the latest balance observation that invalidated previously verified redeemable batches.
    public var redeemableInvalidatedAt: String?
    public var calibratedAt: String?
    /// Explicit unified qualification evaluation cutoff (never auto-zeros progress; distinct from tier expiry).
    public var qualifyingEvaluationCutoff: CivilDate?
    /// Elite membership tier expiration date (strictly distinct from qualification evaluation cutoff).
    public var tierExpiresAt: CivilDate?
    /// True after manual balance calibration or a conflicting balance refresh until the next verified batch refresh.
    public var redeemableBatchesPendingVerification: Bool
    /// Optional governing IANA time zone for the airline account's civil calendar dates.
    public var accountTimeZone: String?

    public init(
        programName: String? = nil,
        memberNumber: String? = nil,
        eliteTier: String? = nil,
        qualifyingMiles: ScaledQuantity? = nil,
        qualifyingMilesTarget: ScaledQuantity? = nil,
        qualifyingSegments: ScaledQuantity? = nil,
        qualifyingSegmentsTarget: ScaledQuantity? = nil,
        lifetimeQualifyingMiles: ScaledQuantity? = nil,
        lastRefreshedAt: String? = nil,
        sessionNeedsReauth: Bool = false,
        qualifyingEvaluationCutoff: CivilDate? = nil,
        tierExpiresAt: CivilDate? = nil,
        redeemableBatchesPendingVerification: Bool = false,
        accountTimeZone: String? = nil
    ) {
        self.programName = programName
        self.memberNumber = memberNumber
        self.eliteTier = eliteTier
        self.qualifyingMiles = qualifyingMiles
        self.qualifyingMilesTarget = qualifyingMilesTarget
        self.qualifyingSegments = qualifyingSegments
        self.qualifyingSegmentsTarget = qualifyingSegmentsTarget
        self.lifetimeQualifyingMiles = lifetimeQualifyingMiles
        self.lastRefreshedAt = lastRefreshedAt
        self.sessionNeedsReauth = sessionNeedsReauth
        self.qualifyingEvaluationCutoff = qualifyingEvaluationCutoff
        self.tierExpiresAt = tierExpiresAt
        self.redeemableBatchesPendingVerification = redeemableBatchesPendingVerification
        self.accountTimeZone = accountTimeZone
    }
}

/// Authored notes on a standing privilege. The example calculation is not a balance or a task target.
public struct CardSpendNotice: Codable, Hashable, Sendable {
    public struct Item: Codable, Hashable, Sendable {
        public let label: String
        public let text: String

        public init(label: String, text: String) {
            self.label = label
            self.text = text
        }
    }

    public let items: [Item]
    public let calculation: String?
    public let references: [OfferEntry]

    public init(items: [Item], calculation: String? = nil, references: [OfferEntry] = []) {
        self.items = items
        self.calculation = calculation
        self.references = references
    }
}

/// Structured reward metadata persisted in `entitlements.metadata_json` for non-airline entitlements.
public struct RewardMetadata: Codable, Hashable, Sendable {
    /// Candidate credentials are not redeemable codes. Keep only the unresolved units of one issuance.
    public struct VoucherPairing: Codable, Hashable, Sendable {
        public let entitlementIDs: [String]
        public let codes: [String]
        public let hasExpiryEvidence: Bool
    }
    public internal(set) var pairing: VoucherPairing?
    /// Single-Mac atomic voucher group snapshot replicated across all surviving group members.
    /// Deleting or purging any member atomically updates surviving siblings in one SQLite transaction.
    struct VoucherGroup: Codable, Hashable, Sendable {
        var revision: Int64 = 1
        var members: [String]
        var codes: [String] = []
        // Only credential-specific evidence belongs here. Conflicting dates imply no deadline.
        var expiriesByCode: [String: [String]]?
        var assignments: [String: String] = [:]
        // Explicitly known deleted credentials; prevents replay/duplicate-SMS resurrection while survivors exist.
        var retiredCodes: [String]?
        // Set when an unassigned member is deleted so later pairing never assumes elimination onto remaining codes (1A).
        var hadUnassignedDeletion: Bool?

        var retiredCodeSet: Set<String> { Set(retiredCodes ?? []) }

        mutating func observe(_ code: String, expiry: String?) {
            guard !retiredCodeSet.contains(code) else { return }
            if !codes.contains(code) { codes = Set(codes + [code]).sorted() }
            guard let expiry else { return }
            if expiriesByCode == nil { expiriesByCode = [:] }
            let dates = expiriesByCode?[code] ?? []
            expiriesByCode?[code] = Set(dates + [expiry]).sorted()
        }

        mutating func retireCode(_ code: String) {
            codes.removeAll { $0 == code }
            expiriesByCode?.removeValue(forKey: code)
            if expiriesByCode?.isEmpty == true { expiriesByCode = nil }
            assignments = assignments.filter { $0.value != code }
            retiredCodes = Set((retiredCodes ?? []) + [code]).sorted()
        }

        mutating func unretireCode(_ code: String) {
            guard var retired = retiredCodes else { return }
            retired.removeAll { $0 == code }
            retiredCodes = retired.isEmpty ? nil : retired
        }

        var remaining: VoucherPairing? {
            let assigned = Set(assignments.values)
            let retired = retiredCodeSet
            let available = codes.filter { !assigned.contains($0) && !retired.contains($0) }
            let unmatched = members.filter { assignments[$0] == nil }
            guard !available.isEmpty, !unmatched.isEmpty else { return nil }
            return VoucherPairing(
                entitlementIDs: unmatched,
                codes: available,
                hasExpiryEvidence: available.contains { expiriesByCode?[$0]?.isEmpty == false }
            )
        }
    }
    var voucherGroup: VoucherGroup?
    public var rewardKind: RewardKind?
    public var amountMinorUnits: Int64?
    public var amountUnit: MeasureUnit?
    /// Non-authoritative estimated payout date (never schedules D+1/D+8 overdue checks).
    public var estimatedPayoutDate: String?
    /// Only an automatic settlement records its previous state so a new receipt can reopen it.
    var fulfilledFrom: EntitlementState?
    /// IDs of later-stage entitlements that closed/fulfilled this claimable or promised stage.
    public var fulfilledByIds: [String]?
    /// IDs of prior claimable/promised entitlements closed/fulfilled by this entitlement.
    public var fulfillsIds: [String]?
    /// Explicit card-eligibility scope for `.allowancePool` entitlements.
    public var allowanceEligibility: AllowancePoolEligibility?
    /// Optional rolling grant/expiry rule for batch-tracked `.allowancePool` entitlements (e.g., CITIC 36+1, CIB Xingqingnian).
    public var rollingExpiryRule: RollingExpiryRule?
    public var cardSpendNotice: CardSpendNotice?

    public init(
        rewardKind: RewardKind? = nil,
        amountMinorUnits: Int64? = nil,
        amountUnit: MeasureUnit? = nil,
        estimatedPayoutDate: String? = nil,
        fulfilledByIds: [String]? = nil,
        fulfillsIds: [String]? = nil,
        allowanceEligibility: AllowancePoolEligibility? = nil,
        rollingExpiryRule: RollingExpiryRule? = nil,
        cardSpendNotice: CardSpendNotice? = nil
    ) {
        self.cardSpendNotice = cardSpendNotice
        self.rewardKind = rewardKind
        self.amountMinorUnits = amountMinorUnits
        self.amountUnit = amountUnit
        self.estimatedPayoutDate = estimatedPayoutDate
        self.fulfilledByIds = fulfilledByIds.flatMap { $0.isEmpty ? nil : Array(Set($0)).sorted() }
        self.fulfillsIds = fulfillsIds.flatMap { $0.isEmpty ? nil : Array(Set($0)).sorted() }
        self.allowanceEligibility = allowanceEligibility
        self.rollingExpiryRule = rollingExpiryRule
    }

    public var isEmpty: Bool {
        voucherGroup == nil && rewardKind == nil
            && amountMinorUnits == nil
            && amountUnit == nil
            && estimatedPayoutDate == nil
            && fulfilledFrom == nil
            && (fulfilledByIds ?? []).isEmpty
            && (fulfillsIds ?? []).isEmpty
            && allowanceEligibility == nil
            && rollingExpiryRule == nil
            && cardSpendNotice == nil
    }
}

// MARK: - EntitlementRecord (GRDB Table: entitlements)

public struct EntitlementRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "entitlements"

    public var id: String
    public var originKey: String?
    public var family: WalletFamily
    public var issuer: String
    public var canonicalIssuer: String
    public var title: String
    public var valueDisplay: String
    // Read projections are never persisted as a second credential.
    var storedCode: String?
    // A single unit's projected group view.
    struct VoucherView: Hashable, Sendable {
        let revision: Int64
        let members: [String]
        let code: String?
        let expiry: String?
        let pairing: RewardMetadata.VoucherPairing?
    }
    var voucherView: VoucherView?
    public var credentialCode: String? {
        get { voucherView?.code ?? storedCode }
        set { storedCode = newValue }
    }
    public var entryURL: String?
    public var attachmentsJSON: String
    public var linkedHoldingIdsJSON: String
    public var linkedOfferId: String?
    public var linkedParticipationId: String?
    public var periodKey: String?
    public var issuanceBatchId: String?
    var storedExpiry: String?
    public var expiresAt: String? {
        get {
            guard storedExpiry == nil, let expiry = voucherView?.expiry,
                  !isFieldLocked("expires_at") else { return storedExpiry }
            return expiry
        }
        set { storedExpiry = newValue }
    }
    public var expectedPayoutDeadline: String?
    public var bucketsJSON: String
    public var metadataJSON: String
    public var logsJSON: String
    public var state: EntitlementState
    public var muted: Bool
    public var sourceIdsJSON: String
    public var deletedAt: String?
    public var createdAt: String
    public var lockedFieldsJSON: String
    public var unlinkedHoldingIdsJSON: String

    public enum CodingKeys: String, CodingKey {
        case id
        case originKey = "origin_key"
        case family
        case issuer
        case canonicalIssuer = "canonical_issuer"
        case title
        case valueDisplay = "value_display"
        case storedCode = "credential_code"
        case entryURL = "entry_url"
        case attachmentsJSON = "attachments_json"
        case linkedHoldingIdsJSON = "linked_holding_ids_json"
        case linkedOfferId = "linked_offer_id"
        case linkedParticipationId = "linked_participation_id"
        case periodKey = "period_key"
        case issuanceBatchId = "issuance_batch_id"
        case storedExpiry = "expires_at"
        case expectedPayoutDeadline = "expected_payout_deadline"
        case bucketsJSON = "buckets_json"
        case metadataJSON = "metadata_json"
        case logsJSON = "logs_json"
        case state
        case muted
        case sourceIdsJSON = "source_ids_json"
        case deletedAt = "deleted_at"
        case createdAt = "created_at"
        case lockedFieldsJSON = "locked_fields_json"
        case unlinkedHoldingIdsJSON = "unlinked_holding_ids_json"
    }

    public init(
        id: String? = nil,
        originKey: String? = nil,
        family: WalletFamily,
        issuer: String,
        canonicalIssuer: String? = nil,
        title: String,
        valueDisplay: String,
        credentialCode: String? = nil,
        entryURL: String? = nil,
        attachments: [AttachmentRef] = [],
        linkedHoldingIds: [String] = [],
        allowanceEligibility: AllowancePoolEligibility? = nil,
        linkedOfferId: String? = nil,
        linkedParticipationId: String? = nil,
        periodKey: String? = nil,
        issuanceBatchId: String? = nil,
        expiresAt: String? = nil,
        expectedPayoutDeadline: String? = nil,
        buckets: [EntitlementBucket] = [],
        airlineMetadata: AirlineMetadata? = nil,
        rewardMetadata: RewardMetadata? = nil,
        logs: [EntitlementLogEntry] = [],
        state: EntitlementState = .available,
        muted: Bool = false,
        sourceIds: [String] = [],
        deletedAt: String? = nil,
        createdAt: String = ISO8601Timestamp.string(),
        lockedFields: Set<String> = [],
        unlinkedHoldingIds: [String] = []
    ) {
        if let id {
            self.id = id
        } else if let originKey {
            self.id = DeterministicUUID.entitlementID(originKey: originKey)
        } else {
            self.id = UUID().uuidString
        }
        self.originKey = originKey
        self.family = family
        self.issuer = issuer
        self.canonicalIssuer = canonicalIssuer ?? IssuerRegistry.canonicalName(for: issuer)
        self.title = title
        self.valueDisplay = valueDisplay
        self.storedCode = credentialCode
        self.entryURL = entryURL
        self.attachmentsJSON = CoreJSON.encode(attachments)
        let normalizedHoldingIds = Array(Set(linkedHoldingIds)).sorted()
        self.linkedHoldingIdsJSON = CoreJSON.encode(normalizedHoldingIds)
        self.linkedOfferId = linkedOfferId
        self.linkedParticipationId = linkedParticipationId
        self.periodKey = periodKey
        self.issuanceBatchId = issuanceBatchId
        self.storedExpiry = expiresAt
        self.expectedPayoutDeadline = expectedPayoutDeadline
        self.bucketsJSON = CoreJSON.encode(buckets)
        if let airlineMetadata {
            self.metadataJSON = CoreJSON.encode(airlineMetadata)
        } else {
            var resolvedRewardMeta = rewardMetadata ?? RewardMetadata()
            if family == .allowancePool {
                if !normalizedHoldingIds.isEmpty {
                    resolvedRewardMeta.allowanceEligibility = .limitedToLinkedHoldings
                } else if let allowanceEligibility {
                    resolvedRewardMeta.allowanceEligibility = allowanceEligibility
                }
            }
            self.metadataJSON = resolvedRewardMeta.isEmpty ? "{}" : CoreJSON.encode(resolvedRewardMeta)
        }
        self.logsJSON = CoreJSON.encode(logs)
        self.state = state
        self.muted = muted
        self.sourceIdsJSON = CoreJSON.encode(Array(Set(sourceIds)).sorted())
        self.deletedAt = deletedAt
        self.createdAt = createdAt
        self.lockedFieldsJSON = CoreJSON.encode(lockedFields.sorted())
        self.unlinkedHoldingIdsJSON = CoreJSON.encode(Array(Set(unlinkedHoldingIds)).sorted())
    }

    public var attachments: [AttachmentRef] {
        get { CoreJSON.decode([AttachmentRef].self, from: attachmentsJSON, default: []) }
        set { attachmentsJSON = CoreJSON.encode(newValue) }
    }

    public var linkedHoldingIds: [String] {
        get { CoreJSON.decode([String].self, from: linkedHoldingIdsJSON, default: []) }
        set {
            let normalized = Array(Set(newValue)).sorted()
            linkedHoldingIdsJSON = CoreJSON.encode(normalized)
            if family == .allowancePool && !normalized.isEmpty {
                var meta = rewardMetadata
                meta.allowanceEligibility = .limitedToLinkedHoldings
                rewardMetadata = meta
            }
        }
    }

    /// Explicit card-eligibility scope for `.allowancePool` entitlements.
    /// Non-empty `linkedHoldingIds` always implies `.limitedToLinkedHoldings`.
    /// When `linkedHoldingIds` is empty, an explicit `.allowanceEligibility` value takes precedence;
    /// otherwise any recorded `unlinkedHoldingIds` indicates a formerly limited pool rather than a client-wide pool.
    public var allowancePoolEligibility: AllowancePoolEligibility {
        get {
            guard family == .allowancePool else { return .unrestricted }
            if linkedHoldingIdsJSON != "[]" && !linkedHoldingIds.isEmpty {
                return .limitedToLinkedHoldings
            }
            if metadataJSON != "{}", let explicit = rewardMetadata.allowanceEligibility {
                return explicit
            }
            if unlinkedHoldingIdsJSON != "[]" && !unlinkedHoldingIds.isEmpty {
                return .limitedToLinkedHoldings
            }
            return .unrestricted
        }
        set {
            guard family == .allowancePool else { return }
            if newValue == .unrestricted {
                linkedHoldingIdsJSON = "[]"
            }
            var meta = rewardMetadata
            meta.allowanceEligibility = newValue
            rewardMetadata = meta
        }
    }

    /// True when an `.allowancePool` is an unrestricted client-wide pool eligible for any holding of its issuer.
    public var isUnrestrictedAllowancePool: Bool {
        guard family == .allowancePool else { return false }
        if linkedHoldingIdsJSON != "[]" && !linkedHoldingIds.isEmpty { return false }
        if metadataJSON != "{}", let explicit = rewardMetadata.allowanceEligibility {
            return explicit == .unrestricted
        }
        return unlinkedHoldingIdsJSON == "[]" || unlinkedHoldingIds.isEmpty
    }

    /// True when an `.allowancePool` was restricted to specific holdings that have all been unlinked or deleted.
    public var isFormerlyLimitedAllowancePool: Bool {
        guard family == .allowancePool else { return false }
        if linkedHoldingIdsJSON != "[]" && !linkedHoldingIds.isEmpty { return false }
        if metadataJSON != "{}", let explicit = rewardMetadata.allowanceEligibility {
            return explicit == .limitedToLinkedHoldings
        }
        return unlinkedHoldingIdsJSON != "[]" && !unlinkedHoldingIds.isEmpty
    }

    /// Total positive redeemable-expiry mileage across `.redeemableExpiry` buckets (`scale = 2`).
    /// Strictly excludes qualifying miles/segments roll-offs and evaluation cutoffs.
    public var totalPositiveRedeemableExpiryMinorUnits: Int64 {
        positiveRedeemableExpiryMinorUnits(in: buckets)
    }

    private func positiveRedeemableExpiryMinorUnits(in buckets: [EntitlementBucket]) -> Int64 {
        guard family == .pointsMilesAccount else { return 0 }
        return buckets.reduce(Int64(0)) { partial, bucket in
            guard bucket.kind == .redeemableExpiry,
                  bucket.quantity.unit == .miles,
                  bucket.quantity.minorUnits > 0 else {
                return partial
            }
            let (sum, overflow) = partial.addingReportingOverflow(bucket.quantity.minorUnits)
            return overflow ? Int64.max : sum
        }
    }

    /// True when a known ledger miles balance contradicts positive redeemable-expiry batches
    /// (zero/negative balance, or balance strictly lower than total expiring redeemable miles).
    /// A missing ledger measurement (`remainingBalance == nil`) is never treated as zero.
    public var hasDisprovedRedeemableExpiryBatches: Bool {
        hasDisprovedRedeemableExpiryBatches(using: buckets)
    }

    func hasDisprovedRedeemableExpiryBatches(using buckets: [EntitlementBucket]) -> Bool {
        guard family == .pointsMilesAccount else { return false }
        let expiringMinorUnits = positiveRedeemableExpiryMinorUnits(in: buckets)
        guard expiringMinorUnits > 0 else { return false }
        guard let balance = BalanceCalculator.remainingBalance(from: logs), balance.unit == .miles else {
            return false
        }
        return balance.minorUnits <= 0 || expiringMinorUnits > balance.minorUnits
    }

    /// A refresh without batches cannot verify how a decrease affected the last known batches.
    /// Recompute the official balance chronologically across checkpoints and active grants;
    /// reversible uses are tracked separately and manual calibrations are not observations.
    var redeemableDrops: (official: String?, use: String?) {
        guard family == .pointsMilesAccount, totalPositiveRedeemableExpiryMinorUnits > 0 else { return (nil, nil) }
        let verified = FieldClock.key(airlineMetadata.redeemableVerifiedAt)
        var officialBalance: Int64?
        var official: String?
        var use: String?
        var checkpointSource: String?
        for entry in ledger.sorted(by: EntitlementLogEntry.chronological) where entry.deletedAt == nil && entry.unit == .miles {
            let key = FieldClock.key(entry.effectiveAt)
            switch entry.kind {
            case .balanceCheckpoint where entry.origin == .airlineAPI || entry.origin == .official:
                if key > verified, let running = officialBalance, entry.deltaMinorUnits < running {
                    official = entry.effectiveAt
                }
                officialBalance = entry.deltaMinorUnits
                checkpointSource = entry.sourceId
            case .grant where entry.deltaMinorUnits > 0:
                if checkpointSource == nil || checkpointSource != entry.sourceId {
                    if let running = officialBalance {
                        let (sum, overflow) = running.addingReportingOverflow(entry.deltaMinorUnits)
                        officialBalance = overflow ? Int64.max : sum
                    } else {
                        officialBalance = entry.deltaMinorUnits
                    }
                }
            case .use where entry.deltaMinorUnits < 0:
                if key >= verified, checkpointSource == nil || checkpointSource != entry.sourceId {
                    use = entry.effectiveAt
                }
            default:
                break
            }
        }
        return (official, use)
    }

    public var buckets: [EntitlementBucket] {
        get { CoreJSON.decode([EntitlementBucket].self, from: bucketsJSON, default: []) }
        set { bucketsJSON = CoreJSON.encode(newValue) }
    }

    public var airlineMetadata: AirlineMetadata {
        get {
            if metadataJSON == "{}" || metadataJSON.isEmpty { return AirlineMetadata() }
            return CoreJSON.decode(AirlineMetadata.self, from: metadataJSON, default: AirlineMetadata())
        }
        set { metadataJSON = CoreJSON.encode(newValue) }
    }

    public var rewardMetadata: RewardMetadata {
        get {
            guard family != .pointsMilesAccount else { return RewardMetadata() }
            var value = (metadataJSON == "{}" || metadataJSON.isEmpty)
                ? RewardMetadata()
                : CoreJSON.decode(RewardMetadata.self, from: metadataJSON, default: RewardMetadata())
            value.pairing = voucherView?.pairing
            return value
        }
        set {
            guard family != .pointsMilesAccount else { return }
            var stored = newValue
            stored.pairing = nil
            metadataJSON = stored.isEmpty ? "{}" : CoreJSON.encode(stored)
        }
    }

    /// True when this record represents a settled historical cash credit rather than a redeemable voucher.
    public var isCashCredit: Bool {
        state == .credited || rewardMetadata.rewardKind == .cashCredit
    }

    /// True when this record is an active, redeemable wallet voucher instance.
    public var isRedeemableVoucher: Bool {
        deletedAt == nil && family == .voucherInstance && state == .available && !isCashCredit
    }

    /// True when this record is an SMS-derived airline mileage/points expiry reminder stored as a
    /// standalone voucher instance (as opposed to an actual flight discount coupon such as `¥50 机票优惠券`).
    public var isSMSMileageExpiryAlert: Bool {
        guard deletedAt == nil, family == .voucherInstance else { return false }
        guard IssuerRegistry.inferDomain(for: issuer) == .airline else { return false }
        // A real coupon with a credential code or monetary amount is never a mileage expiry notice.
        if storedCode != nil || credentialCode != nil { return false }
        if let unit = rewardMetadata.amountUnit {
            if unit == .miles {
                return expiresAt != nil
            }
            if unit == .cny || unit == .usd || unit == .hkd {
                return false
            }
        }
        let combined = "\(title) \(valueDisplay)".lowercased()
        let isDiscountCoupon = combined.contains("优惠券")
            || combined.contains("代金券")
            || combined.contains("机票券")
            || combined.contains("立减券")
            || combined.contains("满减券")
            || combined.contains("抵扣券")
            || combined.contains("升舱券")
            || combined.contains("¥")
            || combined.contains("￥")
        if isDiscountCoupon { return false }
        let mentionsMileageUnit = combined.contains("里程")
            || combined.contains("里数")
            || combined.contains("积分")
            || combined.contains("公里")
            || combined.contains("miles")
        guard mentionsMileageUnit else { return false }
        let mentionsExpiry = combined.contains("到期")
            || combined.contains("过期")
            || combined.contains("清零")
            || combined.contains("失效")
            || combined.contains("expir")
        return mentionsExpiry
    }

    // MARK: - Rolling Allowance Pool Batches (Deterministic FIFO Replay)

    /// True when an `.allowancePool` tracks points/credits in per-batch rolling expiry buckets.
    public var usesRollingBatches: Bool {
        guard family == .allowancePool else { return false }
        if rewardMetadata.rollingExpiryRule != nil { return true }
        return bucketsJSON != "[]" && buckets.contains { $0.kind == .redeemableExpiry }
    }

    /// Deterministically replays active `.use` ledger entries in chronological FIFO order against
    /// granted `.redeemableExpiry` batches, separating active, pending (`availableFrom > today`),
    /// and expired (`expiresAt < today`) remaining balances.
    public func resolvedRollingBatches(
        asOf today: CivilDate,
        timeZoneIdentifier: String = "Asia/Shanghai"
    ) -> RollingBatchResolution {
        let ruleUnit = rewardMetadata.rollingExpiryRule?.unit
        let rawBatches = buckets.filter { $0.kind == .redeemableExpiry && $0.quantity.minorUnits > 0 }
        let unit = ruleUnit ?? rawBatches.first?.quantity.unit ?? BalanceCalculator.remainingBalance(from: logs)?.unit ?? .points

        struct MutableBatch {
            let bucket: EntitlementBucket
            var remaining: Int64
        }

        var working: [MutableBatch] = rawBatches
            .sorted { lhs, rhs in
                switch (lhs.expiresAt, rhs.expiresAt) {
                case let (l?, r?) where l != r: return l < r
                case (_?, nil): return true
                case (nil, _?): return false
                default:
                    if lhs.availableFrom != rhs.availableFrom {
                        return (lhs.availableFrom ?? CivilDate(year: 1970, month: 1, day: 1))
                            < (rhs.availableFrom ?? CivilDate(year: 1970, month: 1, day: 1))
                    }
                    return (lhs.batchID ?? lhs.label) < (rhs.batchID ?? rhs.label)
                }
            }
            .map { MutableBatch(bucket: $0, remaining: $0.quantity.minorUnits) }

        let activeUses = ledger
            .filter { $0.deletedAt == nil && $0.kind == .use && $0.deltaMinorUnits < 0 && $0.unit == unit }
            .sorted(by: EntitlementLogEntry.chronological)

        for useEntry in activeUses {
            var toConsume = -useEntry.deltaMinorUnits
            let useDay = ISO8601Timestamp.civilDate(from: useEntry.effectiveAt, timeZoneIdentifier: timeZoneIdentifier) ?? today
            var consumedInPass1 = false

            // Pass 1: consume FIFO from batches that were active on `useDay`.
            for idx in working.indices where toConsume > 0 && working[idx].remaining > 0 {
                let b = working[idx].bucket
                let isAvailable = b.availableFrom.map { $0 <= useDay } ?? true
                let isNotExpired = b.expiresAt.map { $0 >= useDay } ?? true
                guard isAvailable && isNotExpired else { continue }
                let take = min(working[idx].remaining, toConsume)
                working[idx].remaining -= take
                toConsume -= take
                consumedInPass1 = true
            }

            // Pass 2: narrow fallback for usage logged a few days before nominal `availableFrom`
            // (e.g. bank granted at month-end before nominal day-1/day-3). Never absorb into an
            // already-expired batch and never steal from a later month's batch after an earlier batch shrank.
            if toConsume > 0 && !consumedInPass1 {
                let earlyWindowEnd = useDay.addingDays(5)
                for idx in working.indices where toConsume > 0 && working[idx].remaining > 0 {
                    let b = working[idx].bucket
                    let isNotExpiredOnUseDay = b.expiresAt.map { $0 >= useDay } ?? true
                    let isWithinEarlyWindow = b.availableFrom.map { $0 <= today && $0 <= earlyWindowEnd } ?? true
                    guard isNotExpiredOnUseDay && isWithinEarlyWindow else { continue }
                    let take = min(working[idx].remaining, toConsume)
                    working[idx].remaining -= take
                    toConsume -= take
                }
            }
        }

        var active: [EntitlementBucket] = []
        var pending: [EntitlementBucket] = []
        var expired: [EntitlementBucket] = []

        for item in working where item.remaining > 0 {
            let b = item.bucket
            let adjusted = EntitlementBucket(
                label: b.label,
                quantity: ScaledQuantity(minorUnits: item.remaining, unit: b.quantity.unit),
                availableFrom: b.availableFrom,
                expiresAt: b.expiresAt,
                kind: b.kind,
                batchID: b.batchID
            )
            if let avail = b.availableFrom, avail > today {
                pending.append(adjusted)
            } else if let exp = b.expiresAt, exp < today {
                expired.append(adjusted)
            } else {
                active.append(adjusted)
            }
        }

        return RollingBatchResolution(active: active, pending: pending, expired: expired, unit: unit)
    }

    /// Unified remaining balance helper: uses FIFO rolling-batch resolution for rolling pools,
    /// and standard ledger `BalanceCalculator` for all other entitlements.
    public func effectivePoolBalance(
        asOf today: CivilDate,
        timeZoneIdentifier: String = "Asia/Shanghai"
    ) -> ScaledQuantity? {
        if usesRollingBatches {
            return resolvedRollingBatches(asOf: today, timeZoneIdentifier: timeZoneIdentifier).activeBalance
        }
        return BalanceCalculator.remainingBalance(from: logs)
    }

    /// Returns the earliest expiring active rolling batch (aggregated by date) with days remaining from `today`.
    public func earliestRollingExpiryBatch(
        asOf today: CivilDate,
        timeZoneIdentifier: String = "Asia/Shanghai"
    ) -> (quantity: ScaledQuantity, date: CivilDate, daysRemaining: Int)? {
        guard usesRollingBatches else { return nil }
        let res = resolvedRollingBatches(asOf: today, timeZoneIdentifier: timeZoneIdentifier)
        let dated = res.active.compactMap { bucket -> (EntitlementBucket, CivilDate)? in
            guard let exp = bucket.expiresAt, exp >= today, bucket.quantity.minorUnits > 0 else { return nil }
            return (bucket, exp)
        }
        guard let earliestDate = dated.map(\.1).min() else { return nil }
        let total = dated.filter { $0.1 == earliestDate }.reduce(Int64(0)) { $0 + $1.0.quantity.minorUnits }
        guard total > 0 else { return nil }
        let days = Self.civilDayDistance(from: today, to: earliestDate)
        return (ScaledQuantity(minorUnits: total, unit: res.unit), earliestDate, days)
    }

    private static func civilDayDistance(from start: CivilDate, to end: CivilDate) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let d1 = cal.date(from: DateComponents(year: start.year, month: start.month, day: start.day)),
              let d2 = cal.date(from: DateComponents(year: end.year, month: end.month, day: end.day)) else {
            return 0
        }
        return cal.dateComponents([.day], from: d1, to: d2).day ?? 0
    }

    // Preserve individual action IDs so each undo targets only its own observation;
    // a single voucher exposes at most one active `.use` entry in `logs`.
    var ledger: [EntitlementLogEntry] {
        get { CoreJSON.decode([EntitlementLogEntry].self, from: logsJSON, default: []) }
        set { logsJSON = CoreJSON.encode(newValue) }
    }

    public var logs: [EntitlementLogEntry] {
        get {
            let entries = ledger
            guard family == .voucherInstance else { return entries }
            var consumed = false
            return entries.filter { entry in
                guard entry.kind == .use, entry.deletedAt == nil else { return true }
                defer { consumed = true }
                return !consumed
            }
        }
        set {
            if family == .voucherInstance {
                ledger = LocalMerge.mergeEntitlementLogs(ledger, newValue)
            } else {
                ledger = newValue
            }
        }
    }

    mutating func reconcileVoucherState() {
        guard family == .voucherInstance, !isCashCredit, state == .used || state == .available else { return }
        let uses = ledger.filter { $0.kind == .use }
        guard !uses.isEmpty else { return }
        state = uses.contains { $0.deletedAt == nil } ? .used : .available
    }

    public var sourceIds: [String] {
        get { CoreJSON.decode([String].self, from: sourceIdsJSON, default: []) }
        set { sourceIdsJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }

    public var lockedFields: Set<String> {
        get { Set(CoreJSON.decode([String].self, from: lockedFieldsJSON, default: [])) }
        set { lockedFieldsJSON = CoreJSON.encode(newValue.sorted()) }
    }

    public func isFieldLocked(_ fieldKey: String) -> Bool {
        lockedFields.contains(fieldKey)
    }

    public var unlinkedHoldingIds: [String] {
        get { CoreJSON.decode([String].self, from: unlinkedHoldingIdsJSON, default: []) }
        set { unlinkedHoldingIdsJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }
}
