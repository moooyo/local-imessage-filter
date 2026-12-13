import CryptoKit
import Foundation

// MARK: - Unified DealLifecycle

public enum RewardLifecycle: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case available = "available"
    case redeemed = "redeemed"
    case ignored = "ignored"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .available: "待使用"
        case .redeemed: "已使用"
        case .ignored: "已忽略"
        }
    }
}

public enum CampaignLifecycle: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case pendingEnrollment = "pending_enrollment"
    case inProgress = "in_progress"
    case awaitingPayout = "awaiting_payout"
    case completed = "completed"
    case ignored = "ignored"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pendingEnrollment: "待报名"
        case .inProgress: "进行中"
        case .awaitingPayout: "待发奖"
        case .completed: "已完成"
        case .ignored: "已忽略"
        }
    }

    /// Monotonic rank for active progress within the same `periodKey`.
    public var progressRank: Int {
        switch self {
        case .pendingEnrollment: 0
        case .inProgress: 1
        case .awaitingPayout: 2
        case .completed: 3
        case .ignored: -1
        }
    }

    public static var activeStages: [CampaignLifecycle] {
        [.pendingEnrollment, .inProgress, .awaitingPayout, .completed]
    }
}

/// Discriminated union replacing legacy `DealStatus` + `CampaignStage`.
/// Expiration is never persisted; it is derived purely at query/render time via `DealItem.isEffectivelyExpired(now:)`.
public enum DealLifecycle: Hashable, Sendable {
    case reward(RewardLifecycle)
    case campaign(CampaignLifecycle)

    public var rawColumnValue: String {
        switch self {
        case .reward(let r): r.rawValue
        case .campaign(let c): c.rawValue
        }
    }

    public var displayName: String {
        switch self {
        case .reward(let r): r.displayName
        case .campaign(let c): c.displayName
        }
    }

    public init?(offerKind: OfferKind, rawValue: String) {
        switch offerKind {
        case .reward:
            guard let r = RewardLifecycle(rawValue: rawValue) else { return nil }
            self = .reward(r)
        case .campaign:
            guard let c = CampaignLifecycle(rawValue: rawValue) else { return nil }
            self = .campaign(c)
        }
    }

    public static func defaultLifecycle(for offerKind: OfferKind) -> DealLifecycle {
        switch offerKind {
        case .reward: .reward(.available)
        case .campaign: .campaign(.inProgress)
        }
    }

    public var isTerminalDone: Bool {
        switch self {
        case .reward(.redeemed), .campaign(.completed): true
        default: false
        }
    }

    public var isIgnored: Bool {
        switch self {
        case .reward(.ignored), .campaign(.ignored): true
        default: false
        }
    }

    public var isActionable: Bool {
        !isTerminalDone && !isIgnored
    }
}

extension DealLifecycle: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind
        case state
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(OfferKind.self, forKey: .kind)
        let state = try container.decode(String.self, forKey: .state)
        guard let value = DealLifecycle(offerKind: kind, rawValue: state) else {
            throw DecodingError.dataCorruptedError(
                forKey: .state,
                in: container,
                debugDescription: "Invalid lifecycle state '\(state)' for offerKind '\(kind.rawValue)'"
            )
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .reward(let r):
            try container.encode(OfferKind.reward, forKey: .kind)
            try container.encode(r.rawValue, forKey: .state)
        case .campaign(let c):
            try container.encode(OfferKind.campaign, forKey: .kind)
            try container.encode(c.rawValue, forKey: .state)
        }
    }
}

// MARK: - Canonical ISO-8601 CampaignCalendar

/// Locale-independent, allocation-free ISO-8601 calendar for recurring campaign period keys.
/// Prevents Sunday-vs-Monday week mismatches and cross-timezone splits between Mac and iPhone.
public enum CampaignCalendar {
    public static let defaultTimeZoneID = "Asia/Shanghai"

    public static func isoCalendar(timeZoneID: String = defaultTimeZoneID) -> Calendar {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(identifier: timeZoneID) ?? TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    public static func periodKey(
        for recurrence: CampaignRecurrence,
        date: Date,
        timeZoneID: String = defaultTimeZoneID
    ) -> String {
        if recurrence == .oneTime { return "once" }
        let cal = isoCalendar(timeZoneID: timeZoneID)
        switch recurrence {
        case .oneTime:
            return "once"
        case .daily:
            let c = cal.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
        case .weekly:
            let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
            return String(format: "%04d-W%02d", c.yearForWeekOfYear ?? 1970, c.weekOfYear ?? 1)
        case .monthly:
            let c = cal.dateComponents([.year, .month], from: date)
            return String(format: "%04d-%02d", c.year ?? 1970, c.month ?? 1)
        }
    }

    /// Returns the immediately preceding period key for recurring campaigns (or `nil` for `.oneTime`).
    public static func previousPeriodKey(
        for recurrence: CampaignRecurrence,
        relativeTo date: Date,
        timeZoneID: String = defaultTimeZoneID
    ) -> String? {
        guard recurrence != .oneTime else { return nil }
        let cal = isoCalendar(timeZoneID: timeZoneID)
        let prevDate: Date?
        switch recurrence {
        case .oneTime:
            prevDate = nil
        case .daily:
            prevDate = cal.date(byAdding: .day, value: -1, to: date)
        case .weekly:
            prevDate = cal.date(byAdding: .weekOfYear, value: -1, to: date)
        case .monthly:
            prevDate = cal.date(byAdding: .month, value: -1, to: date)
        }
        guard let prevDate else { return nil }
        return periodKey(for: recurrence, date: prevDate, timeZoneID: timeZoneID)
    }

    /// Returns `true` if `date` falls within the first `days` calendar days of its recurring period
    /// (used to route delayed bank completion SMS on days 1-7 of a new month back to the prior cycle).
    public static func isWithinFirstDaysOfPeriod(
        _ date: Date,
        recurrence: CampaignRecurrence,
        days: Int = 7,
        timeZoneID: String = defaultTimeZoneID
    ) -> Bool {
        let cal = isoCalendar(timeZoneID: timeZoneID)
        switch recurrence {
        case .monthly:
            let day = cal.component(.day, from: date)
            return day >= 1 && day <= days
        case .weekly:
            // ISO weekday: 2 = Monday ... 7 = Saturday, 1 = Sunday.
            let weekday = cal.component(.weekday, from: date)
            let isoDay = weekday == 1 ? 7 : weekday - 1
            return isoDay <= min(days, 3)
        case .daily, .oneTime:
            return false
        }
    }

    public static func startOfDay(for date: Date, timeZoneID: String = defaultTimeZoneID) -> Date {
        isoCalendar(timeZoneID: timeZoneID).startOfDay(for: date)
    }

    /// Returns 23:59:59 (`daysAgo` calendar days before `referenceDate`) in `timeZoneID`.
    /// Used for T+1 ("昨日 23:59") and T+2 ("前日 23:59") bank settlement checkpoint cutoffs.
    public static func endOfDay(
        daysAgo: Int,
        from referenceDate: Date = Date(),
        timeZoneID: String = defaultTimeZoneID
    ) -> Date {
        let cal = isoCalendar(timeZoneID: timeZoneID)
        let todayStart = cal.startOfDay(for: referenceDate)
        let clampedOffset = max(0, daysAgo)
        let targetNextDayStart = cal.date(byAdding: .day, value: 1 - clampedOffset, to: todayStart) ?? todayStart
        return targetNextDayStart.addingTimeInterval(-1)
    }

    /// Structured ISO period keys (`"2026-12" > "2026-11"`) always outrank `"once"`.
    public static func isPeriodKeyNewer(_ candidate: String, than existing: String) -> Bool {
        let candIsISO = candidate.first?.isNumber == true
        let existIsISO = existing.first?.isNumber == true
        if candIsISO != existIsISO {
            return candIsISO
        }
        return candidate > existing
    }

    /// Deterministic UUID for an archived recurring cycle so independent offline rollovers on Mac
    /// and iPhone produce identical cycle IDs and never create duplicate rows.
    public static func deterministicCycleID(dealID: UUID, periodKey: String) -> UUID {
        let seed = "cycle:\(dealID.uuidString):\(periodKey)"
        let digest = Array(SHA256.hash(data: Data(seed.utf8)))
        var bytes: uuid_t = (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11],
            digest[12], digest[13], digest[14], digest[15]
        )
        // Set RFC 4122 version 5 / variant bits for a well-formed UUID.
        bytes.6 = (bytes.6 & 0x0F) | 0x50
        bytes.8 = (bytes.8 & 0x3F) | 0x80
        return UUID(uuid: bytes)
    }
}

// MARK: - Event-Sourced Campaign Progress Ledger (True CRDT)

public enum ProgressEventKind: String, Codable, Hashable, Sendable {
    /// Authoritative cumulative snapshot reported by the bank or explicit user override as of `asOf`.
    /// Supersedes all `.delta` events with `effectiveAt <= asOf`.
    case checkpoint = "checkpoint"
    /// Incremental signed adjustment (`+` spend, `-` refund/reversal/correction) occurring at `effectiveAt`.
    case delta = "delta"
}

public enum ProgressEventOrigin: String, Codable, Hashable, Sendable {
    case manualCheckpoint = "manual_checkpoint"
    case manualDelta = "manual_delta"
    case screenshotCheckpoint = "screenshot_checkpoint"
    case completionNoticeCheckpoint = "completion_notice_checkpoint"
    case autoTransactionDelta = "auto_transaction_delta"
    case confirmedTransactionDelta = "confirmed_transaction_delta"
    case transactionReversalDelta = "transaction_reversal_delta"
    case cycleSeedCheckpoint = "cycle_seed_checkpoint"

    public var defaultSourceLabel: String {
        switch self {
        case .manualCheckpoint: "手动校准"
        case .manualDelta: "手动增减"
        case .screenshotCheckpoint: "截图核对"
        case .completionNoticeCheckpoint: "达标消息自动完成"
        case .autoTransactionDelta: "交易短信自动入账"
        case .confirmedTransactionDelta: "交易确认入账"
        case .transactionReversalDelta: "退款 / 冲正扣减"
        case .cycleSeedCheckpoint: "新周期初始化"
        }
    }
}

public struct CampaignProgressEvent: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let dealID: UUID
    public let periodKey: String
    public let kind: ProgressEventKind
    /// Event occurrence time (truncated to whole seconds). For `.checkpoint`, always equals `asOf`.
    public let effectiveAt: Date
    /// Cutoff timestamp for `.checkpoint` events (`nil` for `.delta`).
    public let asOf: Date?
    /// Signed change for `.delta` events (`nil` for `.checkpoint`).
    public let signedDelta: Double?
    /// Non-negative authoritative snapshot for `.checkpoint` events (`nil` for `.delta`).
    public let authoritativeValue: Double?
    public let origin: ProgressEventOrigin
    public let transactionEventID: UUID?
    public let note: String
    public let sourceLabel: String
    public var isExcluded: Bool
    public let createdAt: Date
    /// HLC timestamp of the latest state transition (creation or `isExcluded` toggle).
    public var hlcTimestamp: String

    /// Truncate timestamps to whole seconds so in-memory, SQLite, and ISO-8601 CloudKit
    /// payloads compare identically across devices (preventing sub-second checkpoint/delta cutoff drift).
    public static func truncateToWholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
    }

    public init(
        id: UUID = UUID(),
        dealID: UUID,
        periodKey: String,
        kind: ProgressEventKind,
        effectiveAt: Date,
        asOf: Date?,
        signedDelta: Double?,
        authoritativeValue: Double?,
        origin: ProgressEventOrigin,
        transactionEventID: UUID? = nil,
        note: String = "",
        sourceLabel: String = "",
        isExcluded: Bool = false,
        createdAt: Date = Date(),
        hlcTimestamp: String
    ) {
        self.id = id
        self.dealID = dealID
        self.periodKey = periodKey
        self.kind = kind
        self.effectiveAt = Self.truncateToWholeSecond(effectiveAt)
        self.asOf = asOf.map(Self.truncateToWholeSecond)
        self.signedDelta = signedDelta
        self.authoritativeValue = authoritativeValue.map { max(0, $0) }
        self.origin = origin
        self.transactionEventID = transactionEventID
        self.note = note
        self.sourceLabel = sourceLabel.isEmpty ? origin.defaultSourceLabel : sourceLabel
        self.isExcluded = isExcluded
        self.createdAt = Self.truncateToWholeSecond(createdAt)
        self.hlcTimestamp = hlcTimestamp
    }

    public static func checkpoint(
        id: UUID = UUID(),
        dealID: UUID,
        periodKey: String,
        authoritativeValue: Double,
        asOf: Date = Date(),
        origin: ProgressEventOrigin,
        note: String = "",
        sourceLabel: String = "",
        createdAt: Date = Date(),
        hlcTimestamp: String
    ) -> CampaignProgressEvent {
        let normalizedAsOf = truncateToWholeSecond(asOf)
        return CampaignProgressEvent(
            id: id,
            dealID: dealID,
            periodKey: periodKey,
            kind: .checkpoint,
            effectiveAt: normalizedAsOf,
            asOf: normalizedAsOf,
            signedDelta: nil,
            authoritativeValue: max(0, authoritativeValue),
            origin: origin,
            transactionEventID: nil,
            note: note,
            sourceLabel: sourceLabel,
            isExcluded: false,
            createdAt: createdAt,
            hlcTimestamp: hlcTimestamp
        )
    }

    public static func delta(
        id: UUID = UUID(),
        dealID: UUID,
        periodKey: String,
        signedDelta: Double,
        effectiveAt: Date = Date(),
        origin: ProgressEventOrigin,
        transactionEventID: UUID? = nil,
        note: String = "",
        sourceLabel: String = "",
        createdAt: Date = Date(),
        hlcTimestamp: String
    ) -> CampaignProgressEvent {
        CampaignProgressEvent(
            id: id,
            dealID: dealID,
            periodKey: periodKey,
            kind: .delta,
            effectiveAt: effectiveAt,
            asOf: nil,
            signedDelta: signedDelta,
            authoritativeValue: nil,
            origin: origin,
            transactionEventID: transactionEventID,
            note: note,
            sourceLabel: sourceLabel,
            isExcluded: false,
            createdAt: createdAt,
            hlcTimestamp: hlcTimestamp
        )
    }

    /// Returns a copy with `dealID` re-parented (used during cross-device dedup loser-to-winner merge).
    public func reparented(to newDealID: UUID) -> CampaignProgressEvent {
        CampaignProgressEvent(
            id: id,
            dealID: newDealID,
            periodKey: periodKey,
            kind: kind,
            effectiveAt: effectiveAt,
            asOf: asOf,
            signedDelta: signedDelta,
            authoritativeValue: authoritativeValue,
            origin: origin,
            transactionEventID: transactionEventID,
            note: note,
            sourceLabel: sourceLabel,
            isExcluded: isExcluded,
            createdAt: createdAt,
            hlcTimestamp: hlcTimestamp
        )
    }
}

public struct DerivedCampaignProgress: Equatable, Hashable, Sendable {
    public let periodKey: String
    /// Value from the latest active `.checkpoint` (0 if no active checkpoint exists).
    public let verifiedValue: Double
    /// Cutoff timestamp of the latest active `.checkpoint`, if any.
    public let verifiedAsOf: Date?
    /// Sum of all active `.delta` events strictly after `verifiedAsOf` (may be negative after refunds).
    public let estimatedDelta: Double
    /// Clamped total: `max(0, verifiedValue + estimatedDelta)`.
    public let currentValue: Double
    public let activeCheckpointID: UUID?
    public let supersededDeltaIDs: Set<UUID>
    public let postCheckpointDeltaIDs: Set<UUID>
    public let effectiveTarget: Double
    public let reachedTarget: Bool
    public let reachedTierIDs: [UUID]

    public init(
        periodKey: String,
        verifiedValue: Double,
        verifiedAsOf: Date?,
        estimatedDelta: Double,
        currentValue: Double,
        activeCheckpointID: UUID?,
        supersededDeltaIDs: Set<UUID>,
        postCheckpointDeltaIDs: Set<UUID>,
        effectiveTarget: Double,
        reachedTarget: Bool,
        reachedTierIDs: [UUID]
    ) {
        self.periodKey = periodKey
        self.verifiedValue = verifiedValue
        self.verifiedAsOf = verifiedAsOf
        self.estimatedDelta = estimatedDelta
        self.currentValue = currentValue
        self.activeCheckpointID = activeCheckpointID
        self.supersededDeltaIDs = supersededDeltaIDs
        self.postCheckpointDeltaIDs = postCheckpointDeltaIDs
        self.effectiveTarget = effectiveTarget
        self.reachedTarget = reachedTarget
        self.reachedTierIDs = reachedTierIDs
    }

    /// Dual-component UI breakdown ("银行核对 + 短信估算" / "官方核对 + 手动估算").
    public func formattedBreakdown(unit: ProgressUnit, domain: DealDomain = .bank) -> String {
        let verifiedLabel = domain == .airline ? "官方核对" : "银行核对"
        let deltaLabel = domain == .airline ? "手动估算" : "短信估算"
        let estimatePrefix = domain == .airline ? "手动估算" : "短信/手动估算"
        guard activeCheckpointID != nil else {
            return abs(estimatedDelta) < 0.005
                ? unit.format(0, domain: domain)
                : "\(estimatePrefix) \(unit.format(currentValue, domain: domain))"
        }
        if abs(estimatedDelta) < 0.005 {
            return "\(verifiedLabel) \(unit.format(verifiedValue, domain: domain))"
        }
        let sign = estimatedDelta > 0 ? "+" : "-"
        return "\(verifiedLabel) \(unit.format(verifiedValue, domain: domain)) \(sign) \(deltaLabel) \(unit.format(abs(estimatedDelta), domain: domain))"
    }
}

public enum CampaignProgressLedger {
    public static func derive(
        events: [CampaignProgressEvent],
        periodKey: String,
        targetValue: Double,
        tiers: [CampaignTier],
        unit: ProgressUnit
    ) -> DerivedCampaignProgress {
        let periodEvents = events.filter { $0.periodKey == periodKey && !$0.isExcluded }

        // 1. Select latest active checkpoint with deterministic strict total ordering:
        //    (asOf, hlcTimestamp, id.uuidString)
        let latestCheckpoint = periodEvents
            .filter { $0.kind == .checkpoint && $0.asOf != nil && $0.authoritativeValue != nil }
            .max { lhs, rhs in
                let lhsAsOf = lhs.asOf ?? .distantPast
                let rhsAsOf = rhs.asOf ?? .distantPast
                if lhsAsOf != rhsAsOf { return lhsAsOf < rhsAsOf }
                if lhs.hlcTimestamp != rhs.hlcTimestamp {
                    return compareHLC(lhs.hlcTimestamp, rhs.hlcTimestamp)
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        let verifiedValue = normalize(max(0, latestCheckpoint?.authoritativeValue ?? 0), unit: unit)
        let verifiedAsOf = latestCheckpoint?.asOf

        // 2. Partition active deltas against the checkpoint cutoff.
        var supersededIDs = Set<UUID>()
        var postCheckpointIDs = Set<UUID>()
        var rawEstimatedDelta: Double = 0

        for event in periodEvents where event.kind == .delta {
            guard let delta = event.signedDelta else { continue }
            if let cutoff = verifiedAsOf, event.effectiveAt <= cutoff {
                supersededIDs.insert(event.id)
            } else {
                postCheckpointIDs.insert(event.id)
                rawEstimatedDelta += delta
            }
        }

        let estimatedDelta = normalize(rawEstimatedDelta, unit: unit)
        let currentValue = normalize(max(0, verifiedValue + estimatedDelta), unit: unit)

        let effectiveTarget: Double = {
            if targetValue > 0 { return targetValue }
            if let maxTier = tiers.map(\.targetValue).max(), maxTier > 0 { return maxTier }
            return unit == .checklist ? 1 : 0
        }()

        let reachedTierIDs = tiers
            .filter { currentValue + 1e-6 >= $0.targetValue }
            .sorted { $0.targetValue < $1.targetValue }
            .map(\.id)

        return DerivedCampaignProgress(
            periodKey: periodKey,
            verifiedValue: verifiedValue,
            verifiedAsOf: verifiedAsOf,
            estimatedDelta: estimatedDelta,
            currentValue: currentValue,
            activeCheckpointID: latestCheckpoint?.id,
            supersededDeltaIDs: supersededIDs,
            postCheckpointDeltaIDs: postCheckpointIDs,
            effectiveTarget: effectiveTarget,
            reachedTarget: effectiveTarget > 0 && currentValue + 1e-6 >= effectiveTarget,
            reachedTierIDs: reachedTierIDs
        )
    }

    /// LWW-Element-Set CRDT merge over immutable `CampaignProgressEvent`s keyed by `event.id`.
    /// Payload columns are immutable; only `(isExcluded, hlcTimestamp)` resolves via strict HLC LWW.
    public static func mergeEventSets(
        _ local: [CampaignProgressEvent],
        _ remote: [CampaignProgressEvent]
    ) -> [CampaignProgressEvent] {
        var byID: [UUID: CampaignProgressEvent] = [:]
        for item in local {
            if let existing = byID[item.id] {
                if shouldReplace(existing: existing, with: item) {
                    byID[item.id] = item
                }
            } else {
                byID[item.id] = item
            }
        }
        for candidate in remote {
            if let existing = byID[candidate.id] {
                if shouldReplace(existing: existing, with: candidate) {
                    byID[candidate.id] = candidate
                }
            } else {
                byID[candidate.id] = candidate
            }
        }
        return byID.values.sorted { lhs, rhs in
            if lhs.effectiveAt != rhs.effectiveAt { return lhs.effectiveAt > rhs.effectiveAt }
            if lhs.hlcTimestamp != rhs.hlcTimestamp {
                return compareHLC(rhs.hlcTimestamp, lhs.hlcTimestamp)
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Reconciles campaign lifecycle after progress derivation:
    /// - `.inProgress` -> `.awaitingPayout` when target reached.
    /// - `.awaitingPayout` -> `.inProgress` when value drops below target (refund/exclusion/downward correction).
    /// - `.completed` is NEVER auto-rolled back.
    /// - `.pendingEnrollment` / `.ignored` are preserved unless explicitly transitioned.
    public static func reconcileCampaignLifecycle(
        current: CampaignLifecycle,
        derived: DerivedCampaignProgress
    ) -> CampaignLifecycle {
        guard derived.effectiveTarget > 0 else { return current }
        switch current {
        case .inProgress:
            return derived.reachedTarget ? .awaitingPayout : .inProgress
        case .awaitingPayout:
            return derived.reachedTarget ? .awaitingPayout : .inProgress
        case .completed, .pendingEnrollment, .ignored:
            return current
        }
    }

    /// Atomically replaces a checkpoint's cutoff time (`asOf`) by marking the old checkpoint excluded
    /// and appending a new checkpoint with the adjusted `asOf`, preserving event immutability.
    @discardableResult
    public static func replaceCheckpointCutoff(
        events: inout [CampaignProgressEvent],
        oldEventID: UUID,
        newAsOf: Date,
        hlcExclude: String,
        hlcNew: String,
        now: Date = Date()
    ) -> CampaignProgressEvent? {
        guard let idx = events.firstIndex(where: { $0.id == oldEventID && $0.kind == .checkpoint }),
              let value = events[idx].authoritativeValue else {
            return nil
        }
        let old = events[idx]
        events[idx].isExcluded = true
        events[idx].hlcTimestamp = hlcExclude

        let replacement = CampaignProgressEvent.checkpoint(
            dealID: old.dealID,
            periodKey: old.periodKey,
            authoritativeValue: value,
            asOf: newAsOf,
            origin: old.origin,
            note: old.note.isEmpty ? "已调整对账截止时间" : old.note,
            sourceLabel: old.sourceLabel,
            createdAt: now,
            hlcTimestamp: hlcNew
        )
        events.insert(replacement, at: 0)
        return replacement
    }

    /// Idempotent lazy rollover for a recurring campaign deal.
    /// Archives the closed period into `completedCycles` with a deterministic cycle ID,
    /// advances `periodKey` to `now`'s ISO period, re-derives progress for the new period,
    /// and resets `.completed`/`.awaitingPayout` to `.inProgress` without bumping `restoreEpoch`.
    @discardableResult
    public static func rolloverRecurringCampaignIfNeeded(
        _ deal: inout DealItem,
        now: Date = Date()
    ) -> Bool {
        guard !deal.isDeleted,
              deal.offerKind == .campaign,
              var campaign = deal.campaign,
              campaign.recurrence != .oneTime,
              case .campaign(let currentLifecycle) = deal.lifecycle,
              currentLifecycle != .ignored else {
            return false
        }
        if let expire = deal.expireTime, expire < now {
            return false
        }

        let targetPeriodKey = CampaignCalendar.periodKey(
            for: campaign.recurrence,
            date: now,
            timeZoneID: campaign.timezoneID
        )
        guard CampaignCalendar.isPeriodKeyNewer(targetPeriodKey, than: campaign.periodKey) else {
            return false
        }

        let oldPeriodKey = campaign.periodKey
        let oldDerived = derive(
            events: campaign.progressEvents,
            periodKey: oldPeriodKey,
            targetValue: campaign.targetValue,
            tiers: campaign.tiers,
            unit: campaign.progressUnit
        )

        if oldDerived.currentValue > 0 || currentLifecycle == .awaitingPayout || currentLifecycle == .completed {
            let cycleID = CampaignCalendar.deterministicCycleID(dealID: deal.id, periodKey: oldPeriodKey)
            let cycle = CampaignCycleRecord(
                id: cycleID,
                periodKey: oldPeriodKey,
                completedAt: CampaignProgressEvent.truncateToWholeSecond(now),
                finalValue: oldDerived.currentValue,
                targetValue: oldDerived.effectiveTarget,
                lifecycleAtClose: currentLifecycle,
                earnedValueCNY: nil,
                earnedSummary: campaign.rewardDescription,
                note: "周期自动归档"
            )
            if let existingIdx = campaign.completedCycles.firstIndex(where: { $0.periodKey == oldPeriodKey || $0.id == cycleID }) {
                var merged = campaign.completedCycles[existingIdx]
                merged.finalValue = max(merged.finalValue, cycle.finalValue)
                if cycle.lifecycleAtClose.progressRank > merged.lifecycleAtClose.progressRank {
                    merged.lifecycleAtClose = cycle.lifecycleAtClose
                }
                campaign.completedCycles[existingIdx] = merged
            } else {
                campaign.completedCycles.insert(cycle, at: 0)
            }
        }

        campaign.periodKey = targetPeriodKey
        let newDerived = derive(
            events: campaign.progressEvents,
            periodKey: targetPeriodKey,
            targetValue: campaign.targetValue,
            tiers: campaign.tiers,
            unit: campaign.progressUnit
        )
        campaign.applyDerived(newDerived)

        let nextLifecycle: CampaignLifecycle
        if currentLifecycle == .completed || currentLifecycle == .awaitingPayout {
            nextLifecycle = newDerived.reachedTarget ? .awaitingPayout : .inProgress
        } else {
            nextLifecycle = reconcileCampaignLifecycle(current: currentLifecycle, derived: newDerived)
        }
        deal.lifecycle = .campaign(nextLifecycle)
        deal.campaign = campaign
        deal.updatedAt = now
        return true
    }

    private static func shouldReplace(
        existing: CampaignProgressEvent,
        with candidate: CampaignProgressEvent
    ) -> Bool {
        if existing.hlcTimestamp != candidate.hlcTimestamp {
            return compareHLC(existing.hlcTimestamp, candidate.hlcTimestamp)
        }
        return candidate.isExcluded && !existing.isExcluded
    }

    private static func normalize(_ value: Double, unit: ProgressUnit) -> Double {
        let rounded: Double
        switch unit {
        case .cny, .usd, .points:
            rounded = (value * 100.0).rounded() / 100.0
        case .count, .checklist:
            rounded = value.rounded()
        }
        return abs(rounded) < 1e-9 ? 0 : rounded
    }

    public static func compareHLC(_ a: String, _ b: String) -> Bool {
        if let ha = HybridLogicalClock.parse(a), let hb = HybridLogicalClock.parse(b) {
            return ha < hb
        }
        return a < b
    }
}
