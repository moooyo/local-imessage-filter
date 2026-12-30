import Foundation
import GRDB

// MARK: - Card Annual Fee (Structured Metadata in holdings.metadata_json)

public enum AnnualFeeCurrency: String, Codable, Hashable, CaseIterable, Sendable {
    case cny = "CNY"
    case usd = "USD"
    case hkd = "HKD"
    case eur = "EUR"
    case gbp = "GBP"
    case jpy = "JPY"

    public var symbol: String {
        switch self {
        case .cny: return "¥"
        case .usd: return "$"
        case .hkd: return "HK$"
        case .eur: return "€"
        case .gbp: return "£"
        case .jpy: return "JPY "
        }
    }

    public var displayName: String {
        switch self {
        case .cny: return "人民币 (¥)"
        case .usd: return "美元 ($)"
        case .hkd: return "港币 (HK$)"
        case .eur: return "欧元 (€)"
        case .gbp: return "英镑 (£)"
        case .jpy: return "日元 (JPY)"
        }
    }

    public func formattedAmount(minorUnits: Int64) -> String {
        let dec = Decimal(minorUnits) / Decimal(ScaledQuantity.scaleFactor)
        let num = dec.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
        return "\(symbol)\(num)"
    }
}

public enum AnnualFeeWaiverKind: String, Codable, Hashable, CaseIterable, Sendable {
    case spendCount = "spend_count"
    case spendAmount = "spend_amount"
    case points
    case assetBalance = "asset_balance"
    case rigid
    case custom

    public var displayTitle: String {
        switch self {
        case .spendCount: return "消费笔数达标"
        case .spendAmount: return "消费金额达标"
        case .points: return "积分抵扣"
        case .assetBalance: return "资产达标"
        case .rigid: return "刚性年费（不可减免）"
        case .custom: return "自定义条件"
        }
    }

    public var requiresTargetValue: Bool {
        switch self {
        case .spendCount, .spendAmount, .points, .assetBalance: return true
        case .rigid, .custom: return false
        }
    }

    public var usesCurrency: Bool {
        self == .spendAmount || self == .assetBalance
    }
}

public struct AnnualFeeWaiverRule: Codable, Hashable, Sendable {
    public var kind: AnnualFeeWaiverKind
    /// Signed fixed-point value at scale = 2 (`ScaledQuantity.scaleFactor`), e.g. 600 = 6 笔, 18_000_000 = 180,000.
    public var targetMinorUnits: Int64?
    public var currency: AnnualFeeCurrency?
    public var note: String?

    public init(
        kind: AnnualFeeWaiverKind,
        targetMinorUnits: Int64? = nil,
        currency: AnnualFeeCurrency? = nil,
        note: String? = nil
    ) {
        self.kind = kind
        self.targetMinorUnits = kind.requiresTargetValue ? targetMinorUnits : nil
        self.currency = kind.usesCurrency ? currency : nil
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    public func formattedSummary(defaultCurrency: AnnualFeeCurrency = .cny) -> String {
        let extra = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = (extra?.isEmpty == false) ? " · \(extra!)" : ""

        switch kind {
        case .rigid:
            return "刚性年费\(suffix)"
        case .spendCount:
            if let units = targetMinorUnits, units > 0 {
                let dec = Decimal(units) / Decimal(ScaledQuantity.scaleFactor)
                let num = dec.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
                return "消费满 \(num) 笔免\(suffix)"
            }
            return extra ?? "消费笔数达标免"
        case .spendAmount:
            if let units = targetMinorUnits, units > 0 {
                let cur = currency ?? defaultCurrency
                return "消费满 \(cur.formattedAmount(minorUnits: units)) 免\(suffix)"
            }
            return extra ?? "消费金额达标免"
        case .points:
            if let units = targetMinorUnits, units > 0 {
                let dec = Decimal(units) / Decimal(ScaledQuantity.scaleFactor)
                let num = dec.formatted(.number.grouping(.automatic).precision(.fractionLength(0...2)))
                return "\(num) 积分抵扣\(suffix)"
            }
            return extra ?? "积分抵扣年费"
        case .assetBalance:
            if let units = targetMinorUnits, units > 0 {
                let cur = currency ?? defaultCurrency
                return "资产达 \(cur.formattedAmount(minorUnits: units)) 免\(suffix)"
            }
            return extra ?? "资产达标免"
        case .custom:
            return extra ?? "条件免年费"
        }
    }
}

public enum CardAnnualFeePolicy: String, Codable, Hashable, CaseIterable, Sendable {
    case free
    case charged
}

public struct CardAnnualFee: Codable, Hashable, Sendable {
    public var policy: CardAnnualFeePolicy
    /// Fixed-point fee amount at scale = 2 (`ScaledQuantity.scaleFactor`).
    public var amountMinorUnits: Int64?
    public var currency: AnnualFeeCurrency
    public var waiver: AnnualFeeWaiverRule?
    /// Concrete anchor billing date (month & day define the annual billing anniversary).
    /// Once `today > billingDate`, `nextBillingDate(asOf:)` automatically rolls forward year-by-year.
    public var billingDate: CivilDate?
    /// Exact cycle billing date that was marked waived; automatically expires when the cycle rolls over.
    public var waivedForBillingDate: CivilDate?
    /// Fallback waiver flag used only when `policy == .charged` and `billingDate == nil`.
    public var waivedWithoutBillingDate: Bool
    /// When true, silences OS notifications while keeping 7-day pending actions visible until waived.
    public var reminderMuted: Bool

    public init(
        policy: CardAnnualFeePolicy,
        amountMinorUnits: Int64? = nil,
        currency: AnnualFeeCurrency = .cny,
        waiver: AnnualFeeWaiverRule? = nil,
        billingDate: CivilDate? = nil,
        waivedForBillingDate: CivilDate? = nil,
        waivedWithoutBillingDate: Bool = false,
        reminderMuted: Bool = false
    ) {
        self.policy = policy
        if policy == .free {
            self.amountMinorUnits = nil
            self.currency = currency
            self.waiver = nil
            self.billingDate = nil
            self.waivedForBillingDate = nil
            self.waivedWithoutBillingDate = false
            self.reminderMuted = false
        } else {
            self.amountMinorUnits = amountMinorUnits
            self.currency = currency
            self.waiver = waiver
            self.billingDate = billingDate
            self.waivedForBillingDate = billingDate != nil ? waivedForBillingDate : nil
            self.waivedWithoutBillingDate = billingDate == nil ? waivedWithoutBillingDate : false
            self.reminderMuted = reminderMuted
        }
    }

    public static func anniversaryDate(year: Int, month: Int, day: Int) -> CivilDate {
        let clampedMonth = max(1, min(12, month))
        let maxDay = CalendarPlanner.monthBounds(year: year, month: clampedMonth)?.end.day ?? 28
        let clampedDay = max(1, min(maxDay, day))
        return CivilDate(year: year, month: clampedMonth, day: clampedDay)
    }

    /// Computes the concrete next annual fee billing date on or after `today`.
    /// Automatically rolls forward year-by-year once the anchor billing date has passed,
    /// preserving the original month/day anchor (clamping Feb 29 -> Feb 28 in non-leap years).
    public func nextBillingDate(asOf today: CivilDate) -> CivilDate? {
        guard policy == .charged, let anchor = billingDate else { return nil }
        let clampedAnchor = Self.anniversaryDate(year: anchor.year, month: anchor.month, day: anchor.day)
        if clampedAnchor >= today {
            return clampedAnchor
        }
        var year = today.year
        var candidate = Self.anniversaryDate(year: year, month: anchor.month, day: anchor.day)
        if candidate < today {
            year += 1
            candidate = Self.anniversaryDate(year: year, month: anchor.month, day: anchor.day)
        }
        return candidate
    }

    /// Returns whether the annual fee is waived for the current active billing cycle as of `today`.
    /// Automatically resets to `false` once the cycle rolls forward to a new year.
    public func isWaivedForCurrentCycle(asOf today: CivilDate) -> Bool {
        if policy == .free { return true }
        if let currentDue = nextBillingDate(asOf: today) {
            return waivedForBillingDate == currentDue
        }
        return waivedWithoutBillingDate
    }

    /// Updates waiver status for the current cycle as of `today`, binding it to the concrete next billing date.
    public mutating func setWaivedForCurrentCycle(_ waived: Bool, asOf today: CivilDate) {
        guard policy == .charged else { return }
        if let currentDue = nextBillingDate(asOf: today) {
            waivedForBillingDate = waived ? currentDue : nil
            waivedWithoutBillingDate = false
        } else {
            waivedForBillingDate = nil
            waivedWithoutBillingDate = waived
        }
    }

    public var formattedAmount: String {
        switch policy {
        case .free:
            return "免年费"
        case .charged:
            if let units = amountMinorUnits, units > 0 {
                return currency.formattedAmount(minorUnits: units)
            }
            return "有年费"
        }
    }

    public var formattedWaiverSummary: String? {
        guard policy == .charged else { return nil }
        return waiver?.formattedSummary(defaultCurrency: currency)
    }
}

public enum RepaymentDueRule: Codable, Hashable, Sendable {
    /// Fixed calendar day each month (clamped to month end, e.g., 10th for CCB, 17th for ICBC).
    case fixedDay(Int)
    /// Fixed number of calendar days after the monthly statement day (e.g., +19 days for CITIC, +20 days for CIB).
    case daysAfterStatement(Int)
}

/// Structured monthly statement and repayment schedule stored in `HoldingMetadata`.
public struct CardBillingCycle: Codable, Hashable, Sendable {
    /// Monthly statement generation day (1...31), optional when only the fixed repayment due day is known.
    public var statementDay: Int?
    /// Repayment due date rule (fixed day of month, or N days after statement day).
    public var dueRule: RepaymentDueRule?
    /// Whether bank auto-repayment is enabled for this card.
    public var autoRepayEnabled: Bool
    /// Optional note (e.g., linked debit account or holiday shift notes).
    public var note: String?
    /// Silences monthly repayment notifications when true (defaults to false).
    public var reminderMuted: Bool
    /// Concrete due date of the cycle already marked paid by the user; automatically resets when the next month rolls over.
    public var paidForDueDate: CivilDate?
    /// An exact bank-confirmed due date replaces one occurrence, not the recurring rule.
    public var observedDueDate: CivilDate?
    /// Watermark of the latest accepted bank SMS, including confirmations with unchanged dates.
    public var lastSyncedSourceAt: String?

    public init(
        statementDay: Int? = nil,
        dueRule: RepaymentDueRule? = nil,
        autoRepayEnabled: Bool = false,
        note: String? = nil,
        reminderMuted: Bool = false,
        paidForDueDate: CivilDate? = nil,
        observedDueDate: CivilDate? = nil,
        lastSyncedSourceAt: String? = nil
    ) {
        self.statementDay = statementDay.map { min(31, max(1, $0)) }
        self.dueRule = dueRule
        self.autoRepayEnabled = autoRepayEnabled
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = (trimmed?.isEmpty == false) ? trimmed : nil
        self.reminderMuted = reminderMuted
        self.paidForDueDate = paidForDueDate
        self.observedDueDate = observedDueDate
        self.lastSyncedSourceAt = lastSyncedSourceAt
    }

    public var isEmpty: Bool {
        statementDay == nil && dueRule == nil && observedDueDate == nil && !autoRepayEnabled && (note?.isEmpty ?? true)
    }

    /// Computes the next statement generation date on or after `today`.
    public func nextStatementDate(asOf today: CivilDate) -> CivilDate? {
        guard let day = statementDay else { return nil }
        let thisMonth = Self.clampedDate(year: today.year, month: today.month, day: day)
        if thisMonth >= today { return thisMonth }
        let (ny, nm) = Self.shiftMonth(year: today.year, month: today.month, delta: 1)
        return Self.clampedDate(year: ny, month: nm, day: day)
    }

    /// A bank-confirmed date replaces the closest scheduled occurrence even across month boundaries.
    /// Once it has passed, skip that occurrence rather than showing a second bill for the same cycle.
    public func currentDueDate(asOf today: CivilDate) -> CivilDate? {
        let scheduled = scheduledDueDate(asOf: today)
        guard let observedDueDate else { return scheduled }
        let upcoming = observedDueDate >= today ? observedDueDate : nil
        guard let scheduled else { return upcoming }
        if scheduled == scheduledDueDate(nearestTo: observedDueDate) {
            return upcoming ?? scheduledDueDate(asOf: scheduled.addingDays(1))
        }
        return min(scheduled, upcoming ?? scheduled)
    }

    mutating func applyObservedDueDate(_ due: CivilDate) {
        if let paid = paidForDueDate {
            // A corrected date does not undo payment of that bill, or settle the next one.
            let sameCycle = scheduledDueDate(nearestTo: due).map { $0 == scheduledDueDate(nearestTo: paid) }
                ?? (paid.year == due.year && paid.month == due.month)
            if sameCycle { paidForDueDate = due }
        }
        observedDueDate = due
    }

    private func scheduledDueDate(nearestTo date: CivilDate) -> CivilDate? {
        guard let next = scheduledDueDate(asOf: date) else { return nil }
        // Adjacent monthly dates are at most 31 days apart. Compare civil days without DST shifts.
        guard next != date, let previous = scheduledDueDate(asOf: next.addingDays(-31)),
              let before = previous.date(in: "UTC"), let after = next.date(in: "UTC"),
              let target = date.date(in: "UTC") else { return next }
        return target.timeIntervalSince(before) <= after.timeIntervalSince(target) ? previous : next
    }

    private func scheduledDueDate(asOf today: CivilDate) -> CivilDate? {
        switch dueRule {
        case .fixedDay(let day):
            let thisMonth = Self.clampedDate(year: today.year, month: today.month, day: day)
            if thisMonth >= today { return thisMonth }
            let (ny, nm) = Self.shiftMonth(year: today.year, month: today.month, delta: 1)
            return Self.clampedDate(year: ny, month: nm, day: day)
        case .daysAfterStatement(let rawOffset):
            let offset = max(1, rawOffset)
            return nextStatementDate(asOf: today.addingDays(-offset))?.addingDays(offset)
        case nil:
            return nil
        }
    }

    public func isPaidForCurrentCycle(asOf today: CivilDate) -> Bool {
        guard let due = currentDueDate(asOf: today) else { return false }
        return paidForDueDate == due
    }

    public mutating func setPaidForCurrentCycle(_ paid: Bool, asOf today: CivilDate) {
        if let due = currentDueDate(asOf: today) {
            paidForDueDate = paid ? due : nil
        } else {
            paidForDueDate = nil
        }
    }

    public var formattedRuleSummary: String {
        var parts: [String] = []
        if let st = statementDay {
            parts.append("每月\(st)日出账")
        }
        if let dueRule {
            switch dueRule {
            case .fixedDay(let d):
                parts.append("每月\(d)日还款")
            case .daysAfterStatement(let offset):
                parts.append("账单日后\(offset)天还款")
            }
        } else if let observedDueDate {
            parts.append("短信还款日 \(observedDueDate.isoString)")
        }
        if autoRepayEnabled {
            parts.append("自动还款")
        }
        return parts.isEmpty ? "未设置账单/还款日" : parts.joined(separator: " · ")
    }

    private static func shiftMonth(year: Int, month: Int, delta: Int) -> (Int, Int) {
        let total = year * 12 + (month - 1) + delta
        let y = Int(floor(Double(total) / 12.0))
        let m = total - y * 12 + 1
        return (y, m)
    }

    private static func clampedDate(year: Int, month: Int, day: Int) -> CivilDate {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let maxDay: Int
        if let date = cal.date(from: DateComponents(year: year, month: month, day: 1)),
           let range = cal.range(of: .day, in: .month, for: date) {
            maxDay = range.count
        } else {
            maxDay = 28
        }
        return CivilDate(year: year, month: month, day: min(max(1, day), maxDay))
    }
}

public struct HoldingMetadata: Codable, Hashable, Sendable {
    public var annualFee: CardAnnualFee?
    public var billingCycle: CardBillingCycle?
    /// Only explicit cardholder confirmation can fill this in.
    public var isPrimaryCard: Bool?

    public init(annualFee: CardAnnualFee? = nil, billingCycle: CardBillingCycle? = nil) {
        self.annualFee = annualFee
        self.billingCycle = billingCycle
    }

    public var isEmpty: Bool {
        annualFee == nil && billingCycle == nil && isPrimaryCard == nil
    }
}

// MARK: - HoldingRecord (GRDB Table: holdings)

public struct HoldingRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "holdings"

    public var id: String
    public var kind: HoldingKind
    public var institution: String
    public var canonicalInstitution: String
    public var name: String
    public var network: CardNetwork?
    public var tier: CardTier?
    public var cardType: CardType?
    public var last4: String?
    public var region: String?
    public var metadataJSON: String
    public var active: Bool
    public var createdAt: String
    public var updatedAt: String

    public enum CodingKeys: String, CodingKey {
        case id
        case kind
        case institution
        case canonicalInstitution = "canonical_institution"
        case name
        case network
        case tier
        case cardType = "card_type"
        case last4
        case region
        case metadataJSON = "metadata_json"
        case active
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UUID().uuidString,
        kind: HoldingKind,
        institution: String,
        canonicalInstitution: String? = nil,
        name: String,
        network: CardNetwork? = nil,
        tier: CardTier? = nil,
        cardType: CardType? = nil,
        last4: String? = nil,
        region: String? = nil,
        annualFee: CardAnnualFee? = nil,
        metadataJSON: String = "{}",
        active: Bool = true,
        createdAt: String = ISO8601Timestamp.string(),
        updatedAt: String = ISO8601Timestamp.string()
    ) {
        self.id = id
        self.kind = kind
        self.institution = institution
        self.canonicalInstitution = canonicalInstitution ?? IssuerRegistry.canonicalName(for: institution)
        self.name = name
        self.network = network
        self.tier = tier
        self.cardType = cardType
        self.last4 = last4
        self.region = region
        if let annualFee {
            var meta = (metadataJSON == "{}" || metadataJSON.isEmpty)
                ? HoldingMetadata()
                : CoreJSON.decode(HoldingMetadata.self, from: metadataJSON, default: HoldingMetadata())
            meta.annualFee = annualFee
            self.metadataJSON = meta.isEmpty ? "{}" : CoreJSON.encode(meta)
        } else {
            self.metadataJSON = metadataJSON
        }
        self.active = active
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var holdingMetadata: HoldingMetadata {
        get {
            if metadataJSON == "{}" || metadataJSON.isEmpty { return HoldingMetadata() }
            return CoreJSON.decode(HoldingMetadata.self, from: metadataJSON, default: HoldingMetadata())
        }
        set {
            metadataJSON = newValue.isEmpty ? "{}" : CoreJSON.encode(newValue)
        }
    }

    public var annualFee: CardAnnualFee? {
        get { holdingMetadata.annualFee }
        set {
            var meta = holdingMetadata
            meta.annualFee = newValue
            holdingMetadata = meta
        }
    }

    public var billingCycle: CardBillingCycle? {
        get { holdingMetadata.billingCycle }
        set {
            var meta = holdingMetadata
            meta.billingCycle = (newValue?.isEmpty == true) ? nil : newValue
            holdingMetadata = meta
        }
    }
}

// MARK: - ProgressSnapshot & ParticipationRecord (GRDB Table: participations)

public enum LogOrigin: String, Codable, Hashable, CaseIterable, Sendable {
    case manualMac = "manual_mac"
    case official
    case screenshot

    /// Direct user entry or user-confirmed screenshot import.
    public var isUserConfirmed: Bool {
        self != .official
    }
}

public struct ProgressSnapshot: Codable, Hashable, Sendable {
    public let id: String
    public let originKey: String?
    public let label: String
    public let value: ScaledQuantity?
    public let progressKind: ProgressKind
    public var isRemainingGap: Bool { progressKind == .remainingGap }
    public var isAchieved: Bool { progressKind == .achieved }
    public let cutoffDate: CivilDate?
    public let origin: LogOrigin
    public let sourceId: String?
    public let sourceBlock: String?
    public let createdAt: String
    public var deletedAt: String?
    /// All channels reporting this automatic delta, including those received in other polls.
    var spendEvidence: [AutoSpendEvidence]?

    public init(
        id: String? = nil,
        originKey: String? = nil,
        label: String,
        value: ScaledQuantity? = nil,
        progressKind: ProgressKind = .total,
        cutoffDate: CivilDate? = nil,
        origin: LogOrigin,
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
        self.label = label
        self.value = value
        self.progressKind = progressKind
        self.cutoffDate = cutoffDate
        self.origin = origin
        self.sourceId = sourceId
        self.sourceBlock = sourceBlock
        self.createdAt = createdAt
        self.deletedAt = deletedAt
    }

    public var mergeKey: String {
        originKey ?? id
    }

    /// Stable `originKey` prefix for deterministic bank spend/refund auto-progress deltas.
    public static let autoSpendOriginKeyPrefix = "auto-spend:"

    /// Whether this snapshot is an automatic incremental delta derived from a personal bank spend/refund notice.
    public var isAutoSpendDelta: Bool {
        progressKind == .delta && (originKey?.hasPrefix(Self.autoSpendOriginKeyPrefix) == true)
    }
}

public enum ParticipationTrackingSource: String, Codable, Hashable, CaseIterable, Sendable {
    case none
    case auto
    case explicit
    case stopped
}

public struct ParticipationRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "participations"

    public var id: String
    public var offerId: String
    public var periodKey: String
    public var subjectHoldingId: String?
    public var enrollmentState: EnrollmentState
    /// Earliest confirmed period signup, separate from the time tracking began.
    public var enrollmentConfirmedAt: String?
    public var enrollmentLocked: Bool
    public var trackingEnabled: Bool
    public var trackingSource: ParticipationTrackingSource
    public var trackingGeneration: Int64
    public var reminderLevel: ReminderLevel
    public var occurrenceStatesJSON: String
    public var personalRemindersJSON: String
    public var quotaUseIdsJSON: String
    public var logsJSON: String
    public var sourceIdsJSON: String
    public var createdAt: String

    public enum CodingKeys: String, CodingKey {
        case id
        case offerId = "offer_id"
        case periodKey = "period_key"
        case subjectHoldingId = "subject_holding_id"
        case enrollmentState = "enrollment_state"
        case enrollmentConfirmedAt = "enrollment_confirmed_at"
        case enrollmentLocked = "enrollment_locked"
        case trackingEnabled = "tracking_enabled"
        case trackingSource = "tracking_source"
        case trackingGeneration = "tracking_generation"
        case reminderLevel = "reminder_level"
        case occurrenceStatesJSON = "occurrence_states_json"
        case personalRemindersJSON = "personal_reminders_json"
        case quotaUseIdsJSON = "quota_use_ids_json"
        case logsJSON = "logs_json"
        case sourceIdsJSON = "source_ids_json"
        case createdAt = "created_at"
    }

    public init(
        id: String? = nil,
        offerId: String,
        periodKey: String,
        subjectHoldingId: String? = nil,
        enrollmentState: EnrollmentState = .notEnrolled,
        enrollmentConfirmedAt: String? = nil,
        enrollmentLocked: Bool = false,
        trackingEnabled: Bool = false,
        trackingSource: ParticipationTrackingSource? = nil,
        trackingGeneration: Int64 = 0,
        reminderLevel: ReminderLevel = .off,
        occurrenceStates: [String: OccurrenceState] = [:],
        personalReminders: [PersonalReminderTime] = [],
        quotaUseIds: [String] = [],
        logs: [ProgressSnapshot] = [],
        sourceIds: [String] = [],
        createdAt: String = ISO8601Timestamp.string()
    ) {
        self.id = id ?? DeterministicUUID.participationID(
            offerId: offerId,
            periodKey: periodKey,
            subjectHoldingId: subjectHoldingId
        )
        self.offerId = offerId
        self.periodKey = periodKey
        self.subjectHoldingId = subjectHoldingId
        self.enrollmentState = enrollmentState
        self.enrollmentConfirmedAt = enrollmentState == .enrolled ? (enrollmentConfirmedAt ?? createdAt) : nil
        self.enrollmentLocked = enrollmentLocked
        self.trackingEnabled = trackingEnabled
        self.trackingSource = trackingSource ?? (trackingEnabled ? .explicit : .none)
        self.trackingGeneration = trackingGeneration
        self.reminderLevel = reminderLevel
        self.occurrenceStatesJSON = CoreJSON.encode(occurrenceStates)
        self.personalRemindersJSON = CoreJSON.encode(personalReminders)
        self.quotaUseIdsJSON = CoreJSON.encode(Self.canonicalQuotaIDs(quotaUseIds))
        self.logsJSON = CoreJSON.encode(logs)
        self.sourceIdsJSON = CoreJSON.encode(Array(Set(sourceIds)).sorted())
        self.createdAt = createdAt
    }

    public var occurrenceStates: [String: OccurrenceState] {
        get { CoreJSON.decode([String: OccurrenceState].self, from: occurrenceStatesJSON, default: [:]) }
        set { occurrenceStatesJSON = CoreJSON.encode(newValue) }
    }

    public var personalReminders: [PersonalReminderTime] {
        get { CoreJSON.decode([PersonalReminderTime].self, from: personalRemindersJSON, default: []) }
        set { personalRemindersJSON = CoreJSON.encode(newValue) }
    }

    public func occurrenceState(for identity: OccurrenceIdentity) -> OccurrenceState? {
        occurrenceStates[identity.stateKey]
    }

    public mutating func setOccurrenceState(
        _ status: EnrollmentState,
        for identity: OccurrenceIdentity,
        now: String = ISO8601Timestamp.string()
    ) {
        var states = occurrenceStates
        states[identity.stateKey] = OccurrenceState(status: status, updatedAt: now)
        occurrenceStates = states
    }

    /// Soft-deletes any unexecuted future personal reminders (e.g. when stopping tracking, C3).
    public mutating func clearUnexecutedPersonalReminders(
        after nowDate: Date = Date(),
        now: String = ISO8601Timestamp.string()
    ) {
        var items = personalReminders
        for idx in items.indices {
            guard items[idx].deletedAt == nil else { continue }
            if let fireDate = ISO8601Timestamp.date(from: items[idx].fireAt), fireDate > nowDate {
                items[idx].enabled = false
                items[idx].deletedAt = now
                items[idx].updatedAt = now
            }
        }
        personalReminders = items
    }

    struct QuotaUse {
        let actionId: String
        let occurredOn: CivilDate?
        var encoded: String { occurredOn.map { "\($0.isoString)::\(actionId)" } ?? actionId }
    }

    public var quotaUseIds: [String] {
        get { CoreJSON.decode([String].self, from: quotaUseIdsJSON, default: []) }
        set { quotaUseIdsJSON = CoreJSON.encode(Self.canonicalQuotaIDs(newValue)) }
    }

    // A date belongs to the action, not its identity. Opaque IDs may themselves contain colons.
    static func parseQuotaUse(_ raw: String) -> QuotaUse {
        let prefix = String(raw.prefix(10))
        guard raw.count > 12, raw.dropFirst(10).hasPrefix("::"),
              let day = CivilDate(isoString: prefix), day.isoString == prefix, isValidCalendarDate(day) else {
            return QuotaUse(actionId: raw, occurredOn: nil)
        }
        return QuotaUse(actionId: String(raw.dropFirst(12)), occurredOn: day)
    }

    static func isValidCalendarDate(_ day: CivilDate) -> Bool {
        guard let bounds = CalendarPlanner.monthBounds(year: day.year, month: day.month) else { return false }
        return day >= bounds.start && day <= bounds.end
    }

    // Prefer dated evidence over an undated retry, then the earliest date regardless of merge order.
    static func resolvedQuotaUses(from ids: [String]) -> [QuotaUse] {
        var byAction: [String: QuotaUse] = [:]
        for raw in ids {
            let use = parseQuotaUse(raw)
            guard !use.actionId.isEmpty else { continue }
            if let previous = byAction[use.actionId] {
                guard let day = use.occurredOn, previous.occurredOn.map({ day < $0 }) ?? true else { continue }
            }
            byAction[use.actionId] = use
        }
        return Array(byAction.values)
    }

    static func canonicalQuotaIDs(_ ids: [String]) -> [String] {
        resolvedQuotaUses(from: ids).map(\.encoded).sorted()
    }

    mutating func setPeriodEnrollment(_ state: EnrollmentState, at time: String) {
        if state != .enrolled {
            enrollmentConfirmedAt = nil
        } else if enrollmentState != .enrolled || enrollmentConfirmedAt == nil {
            enrollmentConfirmedAt = time
        }
        enrollmentState = state
    }

    mutating func setEnrollmentSource(_ id: String, present: Bool, now: String) {
        var ids = Set(sourceIds)
        guard ids.contains(id) != present else { return }
        if present { ids.insert(id) } else { ids.remove(id) }
        sourceIds = ids.sorted()
    }

    func hasSameProgress(as other: ParticipationRecord) -> Bool {
        if logsJSON == other.logsJSON { return true }
        return logs.elementsEqual(other.logs) { left, right in
            var lhs = left, rhs = right
            lhs.spendEvidence = nil
            rhs.spendEvidence = nil
            return lhs == rhs
        }
    }

    mutating func appendProgress(_ snapshot: ProgressSnapshot) {
        logs = LocalMerge.mergeProgressLogs(logs, [snapshot])
        if let id = snapshot.sourceId { sourceIds = Set(sourceIds + [id]).sorted() }
    }

    public var logs: [ProgressSnapshot] {
        get { CoreJSON.decode([ProgressSnapshot].self, from: logsJSON, default: []) }
        set { logsJSON = CoreJSON.encode(newValue) }
    }

    public var sourceIds: [String] {
        get { CoreJSON.decode([String].self, from: sourceIdsJSON, default: []) }
        set { sourceIdsJSON = CoreJSON.encode(Array(Set(newValue)).sorted()) }
    }
}

// MARK: - User profile

public struct UserProfileRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "user_profile"
    public static let defaultID = "default"

    public var id: String
    public var catalogInitialized: Bool
    public var quietStartHour: Int
    public var quietEndHour: Int
    public var daytimeReminderHour: Int
    public var ignoredSeriesJSON: String
    public var updatedAt: String

    public enum CodingKeys: String, CodingKey {
        case id
        case catalogInitialized = "catalog_initialized"
        case quietStartHour = "quiet_start_hour"
        case quietEndHour = "quiet_end_hour"
        case daytimeReminderHour = "daytime_reminder_hour"
        case ignoredSeriesJSON = "ignored_series_json"
        case updatedAt = "updated_at"
    }

    public init(
        id: String = UserProfileRecord.defaultID,
        catalogInitialized: Bool = false,
        quietStartHour: Int = 23,
        quietEndHour: Int = 8,
        daytimeReminderHour: Int = 10,
        updatedAt: String = ISO8601Timestamp.string(),
        ignoredSeriesKeys: [String] = []
    ) {
        self.id = id
        self.catalogInitialized = catalogInitialized
        self.quietStartHour = quietStartHour
        self.quietEndHour = quietEndHour
        self.daytimeReminderHour = max(0, min(23, daytimeReminderHour))
        let normalizedSeries = Array(
            Set(ignoredSeriesKeys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        ).sorted()
        self.ignoredSeriesJSON = CoreJSON.encode(normalizedSeries)
        self.updatedAt = updatedAt
    }

    public var ignoredSeriesKeys: [String] {
        get { CoreJSON.decode([String].self, from: ignoredSeriesJSON, default: []) }
        set {
            let normalized = Array(
                Set(newValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            ).sorted()
            ignoredSeriesJSON = CoreJSON.encode(normalized)
        }
    }
}
