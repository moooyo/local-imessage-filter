import Foundation
import GRDB

/// User field patch for local entitlement edits (`updateEntitlementFields`).
/// Double-optional fields distinguish "not edited" (`nil`) from "explicitly cleared" (`.some(nil)`).
public struct EntitlementFieldPatch: Sendable {
    public var title: String?
    public var valueDisplay: String?
    public var credentialCode: String??
    public var expiresAt: String??
    public var expectedPayoutDeadline: String??
    public var entryURL: String??
    public var state: EntitlementState?

    public init(
        title: String? = nil,
        valueDisplay: String? = nil,
        credentialCode: String?? = nil,
        expiresAt: String?? = nil,
        expectedPayoutDeadline: String?? = nil,
        entryURL: String?? = nil,
        state: EntitlementState? = nil
    ) {
        self.title = title
        self.valueDisplay = valueDisplay
        self.credentialCode = credentialCode
        self.expiresAt = expiresAt
        self.expectedPayoutDeadline = expectedPayoutDeadline
        self.entryURL = entryURL
        self.state = state
    }
}

/// Thrown when an `.allowancePool` redemption would exceed `RollingExpiryRule.monthlyRedemptionCapMinorUnits`
/// for the effective Asia/Shanghai civil month.
public struct MonthlyRedemptionCapError: Error, LocalizedError, Equatable, Sendable {
    public let year: Int
    public let month: Int
    public let cap: ScaledQuantity
    public let used: ScaledQuantity
    public let requested: ScaledQuantity
    public let remaining: ScaledQuantity

    public var errorDescription: String? {
        let limit = "\(year)年\(month)月限用 \(cap.formattedString)"
        if remaining.minorUnits == 0 {
            return "\(limit)，已用完。若有误录，可先撤销。"
        }
        return "\(limit)，已用 \(used.formattedString)，最多还可扣减 \(remaining.formattedString)。"
    }
}

extension WalletRepository {
    // MARK: - Usage Ledger, Airline Refresh & Entitlement Controls

    @discardableResult
    public func recordEntitlementUse(
        entitlementId: String,
        entry: EntitlementLogEntry,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard entry.origin == .manualMac else { throw WriteConflict.invalidQuantity }
            if rec.ledger.contains(where: { $0.mergeKey == entry.mergeKey }) { return try Self.resolved(rec, in: db) }
            guard rec.deletedAt == nil, rec.state == .available else { throw WriteConflict.inactive }
            guard entry.kind == .use, entry.deltaMinorUnits < 0, entry.deltaMinorUnits != .min, entry.deletedAt == nil else {
                throw WriteConflict.invalidQuantity
            }
            if rec.family == .voucherInstance, entry.unit != .count || entry.deltaMinorUnits != -100 {
                throw WriteConflict.invalidQuantity
            }
            let today = ISO8601Timestamp.civilDate(from: now)
                ?? CalendarPlanner.civilDate(of: Date(), in: ISO8601Timestamp.shanghaiTimeZone)
            let effectiveDay = ISO8601Timestamp.civilDate(from: entry.effectiveAt) ?? today
            if rec.family == .allowancePool {
                if rec.usesRollingBatches {
                    guard Self.validateRollingPoolUse(for: rec, entry: entry, asOf: today) else {
                        throw WriteConflict.invalidQuantity
                    }
                } else {
                    guard let balance = rec.effectivePoolBalance(asOf: effectiveDay),
                          balance.unit == entry.unit, balance.minorUnits >= -entry.deltaMinorUnits else {
                        throw WriteConflict.invalidQuantity
                    }
                }
                try Self.validateMonthlyRedemptionCap(for: rec, entry: entry, effectiveDay: effectiveDay)
            }
            rec.ledger = LocalMerge.mergeEntitlementLogs(rec.ledger, [entry])
            if let sid = entry.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if rec.family == .voucherInstance {
                rec.state = .used
                rec.lockedFields.insert("state")
            } else if rec.family == .pointsMilesAccount {
                Self.reconcileAirlineCalibrationMetadata(&rec)
            } else if rec.usesRollingBatches {
                Self.syncRollingPoolExpiry(&rec, asOf: today)
            }
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
    }

    /// Validates a proposed rolling-pool `.use` entry by replaying all active uses chronologically in FIFO order
    /// across the pool's batches without overdraft, allowing valid backdated redemptions while blocking overdrafts.
    private static func validateRollingPoolUse(
        for rec: EntitlementRecord,
        entry: EntitlementLogEntry,
        asOf today: CivilDate,
        timeZoneIdentifier: String = "Asia/Shanghai"
    ) -> Bool {
        let rawBatches = rec.buckets.filter { $0.kind == .redeemableExpiry && $0.quantity.minorUnits > 0 }
        let unit = rec.rewardMetadata.rollingExpiryRule?.unit
            ?? rawBatches.first?.quantity.unit
            ?? BalanceCalculator.remainingBalance(from: rec.logs)?.unit
            ?? .points
        guard entry.unit == unit else { return false }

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

        let proposedLogs = LocalMerge.mergeEntitlementLogs(rec.ledger, [entry])
        let activeUses = proposedLogs
            .filter { $0.deletedAt == nil && $0.kind == .use && $0.deltaMinorUnits < 0 && $0.unit == unit }
            .sorted(by: EntitlementLogEntry.chronological)

        for useEntry in activeUses {
            var toConsume = -useEntry.deltaMinorUnits
            let useDay = ISO8601Timestamp.civilDate(from: useEntry.effectiveAt, timeZoneIdentifier: timeZoneIdentifier) ?? today
            var consumedInPass1 = false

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

            if toConsume > 0 && !consumedInPass1 {
                let earlyWindowEnd = useDay.addingDays(5)
                let horizon = max(today, useDay)
                for idx in working.indices where toConsume > 0 && working[idx].remaining > 0 {
                    let b = working[idx].bucket
                    let isNotExpiredOnUseDay = b.expiresAt.map { $0 >= useDay } ?? true
                    let isWithinEarlyWindow = b.availableFrom.map { $0 <= horizon && $0 <= earlyWindowEnd } ?? true
                    guard isNotExpiredOnUseDay && isWithinEarlyWindow else { continue }
                    let take = min(working[idx].remaining, toConsume)
                    working[idx].remaining -= take
                    toConsume -= take
                }
            }

            if toConsume > 0 {
                return false
            }
        }
        return true
    }

    private static func validateMonthlyRedemptionCap(
        for rec: EntitlementRecord,
        entry: EntitlementLogEntry,
        effectiveDay: CivilDate
    ) throws {
        guard let rule = rec.rewardMetadata.rollingExpiryRule,
              let monthlyCap = rule.monthlyRedemptionCapMinorUnits,
              monthlyCap > 0,
              entry.unit == rule.unit else {
            return
        }

        let usedMinorUnits = rec.ledger.reduce(Int64(0)) { total, log in
            guard log.deletedAt == nil,
                  log.kind == .use,
                  log.deltaMinorUnits < 0,
                  log.deltaMinorUnits != .min,
                  log.unit == rule.unit,
                  let logDay = ISO8601Timestamp.civilDate(from: log.effectiveAt)
                      ?? ISO8601Timestamp.civilDate(from: log.createdAt),
                  logDay.year == effectiveDay.year,
                  logDay.month == effectiveDay.month else {
                return total
            }
            let (next, overflow) = total.addingReportingOverflow(-log.deltaMinorUnits)
            return overflow ? Int64.max : next
        }

        let requestedMinorUnits = -entry.deltaMinorUnits
        let remainingMinorUnits = max(Int64(0), monthlyCap - usedMinorUnits)
        guard requestedMinorUnits <= remainingMinorUnits else {
            throw MonthlyRedemptionCapError(
                year: effectiveDay.year,
                month: effectiveDay.month,
                cap: ScaledQuantity(minorUnits: monthlyCap, unit: rule.unit),
                used: ScaledQuantity(minorUnits: usedMinorUnits, unit: rule.unit),
                requested: ScaledQuantity(minorUnits: requestedMinorUnits, unit: rule.unit),
                remaining: ScaledQuantity(minorUnits: remainingMinorUnits, unit: rule.unit)
            )
        }
    }

    /// Manually records a new rolling expiry batch on an `.allowancePool` (e.g. bank bonus / monthly grant).
    @discardableResult
    public func recordRollingBatchGrant(
        entitlementId: String,
        label: String,
        quantity: ScaledQuantity,
        availableFrom: CivilDate?,
        expiresAt: CivilDate,
        batchID: String? = nil,
        asOf referenceDay: CivilDate? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        guard quantity.minorUnits > 0 else { throw WriteConflict.invalidQuantity }
        return try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId),
                  rec.deletedAt == nil,
                  rec.family == .allowancePool else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            let today = referenceDay ?? CalendarPlanner.civilDate(of: Date(), in: ISO8601Timestamp.shanghaiTimeZone)
            let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalLabel = trimmedLabel.isEmpty ? "新增批次" : trimmedLabel
            let resolvedBatchID = (batchID?.isEmpty == false ? batchID : nil) ?? "manual:\(UUID().uuidString)"

            var currentBuckets = rec.buckets
            let newBucket = EntitlementBucket(
                label: finalLabel,
                quantity: quantity,
                availableFrom: availableFrom,
                expiresAt: expiresAt,
                kind: .redeemableExpiry,
                batchID: resolvedBatchID
            )
            if let existingIdx = currentBuckets.firstIndex(where: { $0.kind == .redeemableExpiry && $0.batchID == resolvedBatchID }) {
                currentBuckets[existingIdx] = newBucket
            } else {
                currentBuckets.append(newBucket)
            }
            rec.buckets = currentBuckets

            let grantDate = availableFrom ?? today
            let effectiveAt = grantDate.date(in: ISO8601Timestamp.shanghaiTimeZone.identifier, hour: 0, minute: 0)
                .map { ISO8601Timestamp.string(from: $0) } ?? now
            let grantEntry = EntitlementLogEntry(
                originKey: "rolling-grant:\(resolvedBatchID)",
                kind: .grant,
                deltaMinorUnits: quantity.minorUnits,
                unit: quantity.unit,
                effectiveAt: effectiveAt,
                origin: .manualMac,
                sourceBlock: "\(finalLabel) · 有效至 \(expiresAt.isoString)",
                createdAt: now
            )
            rec.ledger = LocalMerge.mergeEntitlementLogs(rec.ledger, [grantEntry])
            if rec.state == .used || rec.state == .expired {
                rec.state = .available
            }
            Self.syncRollingPoolExpiry(&rec, asOf: today)
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
    }

    /// Idempotently synchronizes a spend-earned rolling batch (keyed by `batchID`, e.g. `"spend:<offerId>:<periodKey>"`)
    /// whenever monthly spend progress changes on a linked tracked campaign.
    /// Enforces `rollingExpiryRule.annualEarnCapMinorUnits` across same-year spend batches when configured.
    @discardableResult
    public func syncSpendEarnedRollingBatch(
        entitlementId: String,
        batchID: String,
        label: String,
        earnedQuantity: ScaledQuantity?,
        availableFrom: CivilDate,
        expiresAt: CivilDate,
        periodYear: Int,
        asOf referenceDay: CivilDate,
        origin: EntitlementOrigin = .manualMac,
        now: String = ISO8601Timestamp.string()
    ) throws -> (record: EntitlementRecord, appliedQuantity: ScaledQuantity?) {
        try db.write { db in
            try Self.syncSpendEarnedRollingBatchInTransaction(
                entitlementId: entitlementId,
                batchID: batchID,
                label: label,
                earnedQuantity: earnedQuantity,
                availableFrom: availableFrom,
                expiresAt: expiresAt,
                periodYear: periodYear,
                asOf: referenceDay,
                origin: origin,
                now: now,
                in: db
            )
        }
    }

    /// Canonical `EntitlementBucket.batchID` for a spend-earned rolling batch.
    /// Scopes per `subjectHoldingId` when present so multiple cards tracking the same offer on a shared
    /// rolling pool maintain independent batches without overwriting one another.
    public static func rollingSpendBatchID(
        offerId: String,
        periodKey: String,
        subjectHoldingId: String?
    ) -> String {
        if let holdingID = subjectHoldingId?.trimmingCharacters(in: .whitespacesAndNewlines), !holdingID.isEmpty {
            return "spend:\(offerId):\(periodKey):\(holdingID)"
        }
        return "spend:\(offerId):\(periodKey)"
    }

    /// Synchronizes all rolling-expiry allowance pools linked to `offer` based on the effective spend progress
    /// of `participation`, inside an existing GRDB write transaction.
    @discardableResult
    static func syncLinkedRollingPoolsInTransaction(
        for offer: OfferRecord,
        participation: ParticipationRecord,
        fallbackCutoff: CivilDate,
        asOf referenceDay: CivilDate,
        origin: EntitlementOrigin,
        now: String,
        in db: Database
    ) throws -> [(record: EntitlementRecord, appliedQuantity: ScaledQuantity?)] {
        guard let rules = offer.planningRules, rules.tiers?.contains(where: { $0.rewardQuantity != nil }) == true else { return [] }
        let linkedPools = try EntitlementRecord
            .filter(Column("deleted_at") == nil)
            .filter(Column("family") == WalletFamily.allowancePool.rawValue)
            .filter(Column("linked_offer_id") == offer.id)
            .fetchAll(db)
            .filter { pool in
                guard pool.rewardMetadata.rollingExpiryRule != nil,
                      !pool.isFormerlyLimitedAllowancePool else { return false }
                guard let card = participation.subjectHoldingId else { return pool.isUnrestrictedAllowancePool }
                return pool.isUnrestrictedAllowancePool || pool.linkedHoldingIds.contains(card)
            }
        guard !linkedPools.isEmpty else { return [] }

        let summary = BalanceCalculator.progressSummary(from: participation.logs)
        // A gap or achievement can lead the display, but is never a cumulative spend value.
        let earned = summary.effectiveTotal.flatMap { rules.earnedRewardQuantity(for: $0) }
        let effectiveCutoff = ([summary.latestTotal?.cutoffDate] + summary.appliedDeltas.map(\.cutoffDate))
            .compactMap { $0 }.max() ?? fallbackCutoff
        let periodParts = participation.periodKey.split(separator: "-")
        let periodYear = (periodParts.count == 2 ? Int(periodParts[0]) : nil) ?? effectiveCutoff.year
        let periodMonthLabel = (periodParts.count == 2 ? Int(periodParts[1]).map { "\($0)月达标" } : nil) ?? "消费达标"
        let batchID = Self.rollingSpendBatchID(
            offerId: offer.id,
            periodKey: participation.periodKey,
            subjectHoldingId: participation.subjectHoldingId
        )
        let legacyBatchID = "spend:\(offer.id):\(participation.periodKey)"
        let cardScopedPartCount: Int? = try {
            guard participation.subjectHoldingId != nil else { return nil }
            return try ParticipationRecord
                .filter(Column("offer_id") == offer.id && Column("period_key") == participation.periodKey && Column("subject_holding_id") != nil)
                .fetchCount(db)
        }()

        var updated: [(record: EntitlementRecord, appliedQuantity: ScaledQuantity?)] = []
        for var pool in linkedPools {
            guard let rule = pool.rewardMetadata.rollingExpiryRule else { continue }
            if let holdingID = participation.subjectHoldingId,
               batchID != legacyBatchID,
               (pool.linkedHoldingIds == [holdingID] || cardScopedPartCount == 1) {
                try Self.migrateLegacySpendBatchIfPresent(
                    on: &pool,
                    from: legacyBatchID,
                    to: batchID,
                    in: db
                )
            }
            let grantDate = rule.grantDate(forPeriodKey: participation.periodKey, fallback: effectiveCutoff)
            let expDate = rule.expiryDate(fromGrantDate: grantDate)
            let result = try syncSpendEarnedRollingBatchInTransaction(
                entitlementId: pool.id,
                batchID: batchID,
                label: periodMonthLabel,
                earnedQuantity: earned,
                availableFrom: grantDate,
                expiresAt: expDate,
                periodYear: periodYear,
                asOf: referenceDay,
                origin: origin,
                now: now,
                in: db
            )
            updated.append(result)
        }
        return updated
    }

    /// Seamlessly rewrites a legacy unscoped `"spend:<offerId>:<period>"` bucket & grant log to the per-card
    /// `"spend:<offerId>:<period>:<holdingId>"` identity on single-card pools.
    private static func migrateLegacySpendBatchIfPresent(
        on pool: inout EntitlementRecord,
        from legacyBatchID: String,
        to scopedBatchID: String,
        in db: Database
    ) throws {
        let legacyLogKey = "rolling-grant:\(legacyBatchID)"
        let scopedLogKey = "rolling-grant:\(scopedBatchID)"
        var buckets = pool.buckets
        var logs = pool.ledger
        var changed = false

        let alreadyHasScopedBucket = buckets.contains { $0.kind == .redeemableExpiry && $0.batchID == scopedBatchID }
        if !alreadyHasScopedBucket,
           let idx = buckets.firstIndex(where: { $0.kind == .redeemableExpiry && $0.batchID == legacyBatchID }) {
            let old = buckets[idx]
            buckets[idx] = EntitlementBucket(
                label: old.label,
                quantity: old.quantity,
                availableFrom: old.availableFrom,
                expiresAt: old.expiresAt,
                kind: old.kind,
                batchID: scopedBatchID
            )
            changed = true
        }
        let alreadyHasScopedLog = logs.contains { $0.originKey == scopedLogKey }
        if !alreadyHasScopedLog,
           let logIdx = logs.firstIndex(where: { $0.originKey == legacyLogKey }) {
            let old = logs[logIdx]
            logs[logIdx] = EntitlementLogEntry(
                id: old.id,
                originKey: scopedLogKey,
                kind: old.kind,
                deltaMinorUnits: old.deltaMinorUnits,
                unit: old.unit,
                effectiveAt: old.effectiveAt,
                origin: old.origin,
                sourceId: old.sourceId,
                sourceBlock: old.sourceBlock,
                createdAt: old.createdAt,
                deletedAt: old.deletedAt
            )
            changed = true
        }
        if changed {
            pool.buckets = buckets
            pool.ledger = logs
            try pool.update(db)
        }
    }

    @discardableResult
    static func syncSpendEarnedRollingBatchInTransaction(
        entitlementId: String,
        batchID: String,
        label: String,
        earnedQuantity: ScaledQuantity?,
        availableFrom: CivilDate,
        expiresAt: CivilDate,
        periodYear: Int,
        asOf referenceDay: CivilDate,
        origin: EntitlementOrigin = .manualMac,
        now: String,
        in db: Database
    ) throws -> (record: EntitlementRecord, appliedQuantity: ScaledQuantity?) {
        guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId),
              rec.deletedAt == nil,
              rec.family == .allowancePool else {
            throw WalletRepositoryError.entitlementNotFound(entitlementId)
        }

        var currentBuckets = rec.buckets
        let existingIdx = currentBuckets.firstIndex { $0.kind == .redeemableExpiry && $0.batchID == batchID }

        // Enforce optional calendar-year earn cap across other spend batches from the same spend year.
        var cappedQuantity = earnedQuantity
        if let qty = earnedQuantity,
           qty.minorUnits > 0,
           let annualCap = rec.rewardMetadata.rollingExpiryRule?.annualEarnCapMinorUnits,
           annualCap > 0 {
            let yearPrefix = ":\(periodYear)-"
            let otherSameYear = currentBuckets.reduce(Int64(0)) { acc, b in
                guard b.kind == .redeemableExpiry,
                      b.batchID != batchID,
                      b.quantity.unit == qty.unit,
                      let bid = b.batchID,
                      bid.hasPrefix("spend:"),
                      bid.contains(yearPrefix) else {
                    return acc
                }
                return acc + b.quantity.minorUnits
            }
            let allowed = max(0, annualCap - otherSameYear)
            let finalUnits = min(qty.minorUnits, allowed)
            cappedQuantity = finalUnits > 0 ? ScaledQuantity(minorUnits: finalUnits, unit: qty.unit) : nil
        }

        let logOriginKey = "rolling-grant:\(batchID)"
        var logs = rec.ledger

        if let finalQty = cappedQuantity, finalQty.minorUnits > 0 {
            let updatedBucket = EntitlementBucket(
                label: label,
                quantity: finalQty,
                availableFrom: availableFrom,
                expiresAt: expiresAt,
                kind: .redeemableExpiry,
                batchID: batchID
            )
            if let idx = existingIdx {
                currentBuckets[idx] = updatedBucket
            } else {
                currentBuckets.append(updatedBucket)
            }

            let effectiveAt = availableFrom.date(in: ISO8601Timestamp.shanghaiTimeZone.identifier, hour: 0, minute: 0)
                .map { ISO8601Timestamp.string(from: $0) } ?? now
            let sourceBlock = "\(label)（预计 \(availableFrom.month)月\(availableFrom.day)日到账 · \(expiresAt.month)月\(expiresAt.day)日过期）"
            if let logIdx = logs.firstIndex(where: { $0.originKey == logOriginKey }) {
                logs[logIdx] = EntitlementLogEntry(
                    id: logs[logIdx].id,
                    originKey: logOriginKey,
                    kind: .grant,
                    deltaMinorUnits: finalQty.minorUnits,
                    unit: finalQty.unit,
                    effectiveAt: effectiveAt,
                    origin: origin,
                    sourceBlock: sourceBlock,
                    createdAt: logs[logIdx].createdAt,
                    deletedAt: nil
                )
            } else {
                logs.append(
                    EntitlementLogEntry(
                        originKey: logOriginKey,
                        kind: .grant,
                        deltaMinorUnits: finalQty.minorUnits,
                        unit: finalQty.unit,
                        effectiveAt: effectiveAt,
                        origin: origin,
                        sourceBlock: sourceBlock,
                        createdAt: now
                    )
                )
            }
            if rec.state == .used || rec.state == .expired {
                rec.state = .available
            }
        } else {
            if let idx = existingIdx {
                currentBuckets.remove(at: idx)
            }
            if let logIdx = logs.firstIndex(where: { $0.originKey == logOriginKey && $0.deletedAt == nil }) {
                logs[logIdx].deletedAt = now
            }
        }

        rec.buckets = currentBuckets
        rec.ledger = logs
        Self.syncRollingPoolExpiry(&rec, asOf: referenceDay)
        try rec.update(db)
        let resolved = try Self.resolved(rec, in: db)
        return (resolved, cappedQuantity)
    }

    static func syncRollingPoolExpiry(_ rec: inout EntitlementRecord, asOf today: CivilDate) {
        guard rec.usesRollingBatches else { return }
        let resolved = rec.resolvedRollingBatches(asOf: today)
        let earliestActive = resolved.active.compactMap(\.expiresAt).min()
        let earliestPending = resolved.pending.compactMap(\.expiresAt).min()
        rec.expiresAt = (earliestActive ?? earliestPending)?.isoString
    }

    /// A missing measurement is not a balance of zero or another observation of the old balance.
    /// Status-only updates preserve all last-known values, dates and batches.
    @discardableResult
    public func recordAirlineRefresh(
        basedOn base: EntitlementRecord, verifiedMetadata: AirlineMetadata?,
        redeemableBatches: [EntitlementBucket]? = nil, availableMiles: ScaledQuantity? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: base.id), rec.deletedAt == nil,
                  rec.family == .pointsMilesAccount,
                  rec.state == .available || rec.state == .claimable else { throw WriteConflict.inactive }
            guard rec.metadataJSON == base.metadataJSON, rec.buckets == base.buckets,
                  rec.logs == base.logs else { throw WriteConflict.stale("airline") }
            var priorMeta = rec.airlineMetadata
            let latestPrior = [
                priorMeta.lastRefreshedAt,
                priorMeta.redeemableVerifiedAt,
                priorMeta.calibratedAt,
                priorMeta.redeemableInvalidatedAt,
                rec.ledger
                    .filter { $0.deletedAt == nil && $0.unit == .miles }
                    .map(\.effectiveAt)
                    .max { FieldClock.key($0) < FieldClock.key($1) },
            ].compactMap { $0 }.reduce(nil as String?) { FieldClock.latest($0, $1) }
            let observation = FieldClock.next(now, after: latestPrior)
            if var metadata = verifiedMetadata {
                let tzID: String = {
                    if let configured = metadata.accountTimeZone, TimeZone(identifier: configured) != nil {
                        return configured
                    }
                    if let prior = priorMeta.accountTimeZone, TimeZone(identifier: prior) != nil {
                        return prior
                    }
                    return ISO8601Timestamp.shanghaiTimeZone.identifier
                }()
                let accountToday = ISO8601Timestamp.civilDate(from: observation, timeZoneIdentifier: tzID)
                    ?? ISO8601Timestamp.civilDate(from: now, timeZoneIdentifier: tzID)
                    ?? CalendarPlanner.civilDate(of: Date(), in: TimeZone(identifier: tzID) ?? ISO8601Timestamp.shanghaiTimeZone)

                if let cutoff = metadata.qualifyingEvaluationCutoff, cutoff < accountToday {
                    metadata.qualifyingEvaluationCutoff = nil
                }

                metadata.calibratedAt = priorMeta.calibratedAt
                metadata.redeemableVerifiedAt = priorMeta.redeemableVerifiedAt
                metadata.redeemableInvalidatedAt = priorMeta.redeemableInvalidatedAt
                metadata.redeemableBatchesPendingVerification = priorMeta.redeemableBatchesPendingVerification
                metadata.sessionNeedsReauth = false
                metadata.lastRefreshedAt = observation

                // Prune past-date qualifying roll-off & evaluation-cutoff buckets relative to the account's current civil date.
                rec.buckets = rec.buckets.filter { bucket in
                    switch bucket.kind {
                    case .qualifyingMilesRolloff, .qualifyingSegmentsRolloff, .qualifyingEvaluationCutoff:
                        guard let exp = bucket.expiresAt else { return true }
                        return exp >= accountToday
                    case .redeemableExpiry:
                        return true
                    }
                }
                if let redeemableBatches {
                    rec.buckets = rec.buckets.filter { $0.kind != .redeemableExpiry } + redeemableBatches
                    metadata.redeemableVerifiedAt = observation
                }
                if let quantity = availableMiles {
                    guard quantity.unit == .miles, quantity.minorUnits >= 0 else { throw WriteConflict.invalidQuantity }
                    let entry = EntitlementLogEntry(
                        originKey: "airline:\(rec.id):\(observation)", kind: .balanceCheckpoint,
                        deltaMinorUnits: quantity.minorUnits, unit: .miles,
                        effectiveAt: observation, origin: .airlineAPI, createdAt: observation
                    )
                    rec.ledger = LocalMerge.mergeEntitlementLogs(rec.ledger, [entry])
                    rec.valueDisplay = quantity.formattedString
                }
                rec.airlineMetadata = metadata
                if rec.hasDisprovedRedeemableExpiryBatches {
                    metadata.redeemableInvalidatedAt = FieldClock.latest(metadata.redeemableInvalidatedAt, observation)
                    rec.airlineMetadata = metadata
                }
                Self.reconcileAirlineCalibrationMetadata(&rec)
                try Self.syncLinkedAirlineHoldings(for: rec, metadata: metadata, now: observation, in: db)
            } else {
                if priorMeta.sessionNeedsReauth { return rec }
                priorMeta.sessionNeedsReauth = true
                rec.airlineMetadata = priorMeta
            }
            try rec.update(db)
            return rec
        }
    }

    /// Atomically creates or links a 1:1 paired airline membership `HoldingRecord` and `.pointsMilesAccount`
    /// `EntitlementRecord` inside a single SQLite write transaction (Decision D3/D5).
    @discardableResult
    public func createOrUpdateConnectedAirlineAccount(
        entitlementId: String,
        existingHoldingId: String? = nil,
        issuer: String,
        programName: String,
        memberNumber: String? = nil,
        eliteTier: String? = nil,
        accountTimeZone: String = "Asia/Shanghai",
        now: String = ISO8601Timestamp.string()
    ) throws -> (holding: HoldingRecord, entitlement: EntitlementRecord) {
        let canonical = IssuerRegistry.canonicalName(for: issuer)
        let trimmedProgram = programName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedProgram = trimmedProgram.isEmpty ? canonical : trimmedProgram
        let normalizedTail = Self.normalizedMemberTail(memberNumber)
        let mappedTier = Self.mappedHoldingTier(from: eliteTier)

        return try db.write { db in
            let holding: HoldingRecord
            if let existingHoldingId,
               var found = try HoldingRecord.fetchOne(db, key: existingHoldingId) {
                found.active = true
                if let normalizedTail, !normalizedTail.isEmpty {
                    found.last4 = normalizedTail
                }
                if let mappedTier {
                    found.tier = mappedTier
                }
                found.updatedAt = now
                try found.update(db)
                holding = found
            } else {
                let draft = HoldingRecord(
                    kind: .membership,
                    institution: canonical,
                    name: resolvedProgram,
                    tier: mappedTier,
                    last4: normalizedTail,
                    region: "中国内地",
                    active: true,
                    createdAt: now,
                    updatedAt: now
                )
                try draft.insert(db)
                holding = draft
            }

            if var existingEnt = try EntitlementRecord.fetchOne(db, key: entitlementId) {
                existingEnt.deletedAt = nil
                if !existingEnt.linkedHoldingIds.contains(holding.id) {
                    existingEnt.linkedHoldingIds = Array(Set(existingEnt.linkedHoldingIds + [holding.id])).sorted()
                }
                var meta = existingEnt.airlineMetadata
                meta.programName = resolvedProgram
                if let memberNumber = memberNumber?.trimmingCharacters(in: .whitespacesAndNewlines), !memberNumber.isEmpty {
                    meta.memberNumber = memberNumber
                }
                if let eliteTier = eliteTier?.trimmingCharacters(in: .whitespacesAndNewlines), !eliteTier.isEmpty {
                    meta.eliteTier = eliteTier
                }
                meta.accountTimeZone = accountTimeZone
                existingEnt.airlineMetadata = meta
                try existingEnt.update(db)
                return (holding, existingEnt)
            }

            let meta = AirlineMetadata(
                programName: resolvedProgram,
                memberNumber: Self.nonEmpty(memberNumber),
                eliteTier: Self.nonEmpty(eliteTier),
                accountTimeZone: accountTimeZone
            )
            let entitlement = EntitlementRecord(
                id: entitlementId,
                originKey: "airline-account:\(holding.id):\(entitlementId)",
                family: .pointsMilesAccount,
                issuer: canonical,
                title: "\(resolvedProgram)会员账户",
                valueDisplay: "未刷新",
                linkedHoldingIds: [holding.id],
                airlineMetadata: meta,
                state: .available,
                createdAt: now
            )
            try entitlement.insert(db)
            return (holding, entitlement)
        }
    }

    /// Atomically soft-deletes a `.pointsMilesAccount` entitlement and deactivates any exclusive linked
    /// airline membership/account holdings so neither half is left orphaned (Decision D5).
    @discardableResult
    public func deleteConnectedAirlineAccount(
        entitlementId: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> (entitlement: EntitlementRecord, deactivatedHoldingIds: [String]) {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            rec.deletedAt = now
            try rec.update(db)
            try Self.pruneTravelProgramEntitlementLinks([rec.id], in: db, now: now)

            var deactivated: [String] = []
            if rec.family == .pointsMilesAccount {
                for holdingId in rec.linkedHoldingIds {
                    guard var holding = try HoldingRecord.fetchOne(db, key: holdingId),
                          holding.kind != .card,
                          holding.active else { continue }
                    let otherActiveCount = try Int.fetchOne(
                        db,
                        sql: """
                            SELECT COUNT(*) FROM entitlements
                            WHERE deleted_at IS NULL
                              AND id != ?
                              AND EXISTS (SELECT 1 FROM json_each(linked_holding_ids_json) WHERE value = ?)
                        """,
                        arguments: [rec.id, holdingId]
                    ) ?? 0
                    if otherActiveCount == 0 {
                        holding.active = false
                        holding.updatedAt = now
                        try holding.update(db)
                        try Self.deactivateHoldingRelationships(holdingId, in: db, now: now)
                        deactivated.append(holdingId)
                    }
                }
            }
            return (rec, deactivated)
        }
    }

    /// Hard-deletes a newly created onboarding pair when direct API verification fails and no fallback snapshot exists,
    /// guaranteeing cancelled or failed onboarding leaves zero empty shells or trash entries.
    public func rollbackFailedAirlineOnboarding(entitlementId: String, createdHoldingId: String?) throws {
        try db.write { db in
            _ = try EntitlementRecord.deleteOne(db, key: entitlementId)
            if let createdHoldingId {
                let remaining = try Int.fetchOne(
                    db,
                    sql: """
                        SELECT COUNT(*) FROM entitlements
                        WHERE EXISTS (SELECT 1 FROM json_each(linked_holding_ids_json) WHERE value = ?)
                    """,
                    arguments: [createdHoldingId]
                ) ?? 0
                if remaining == 0 {
                    _ = try HoldingRecord.deleteOne(db, key: createdHoldingId)
                }
            }
        }
    }

    private static func syncLinkedAirlineHoldings(
        for entitlement: EntitlementRecord,
        metadata: AirlineMetadata,
        now: String,
        in db: Database
    ) throws {
        let linkedIDs = entitlement.linkedHoldingIds
        guard !linkedIDs.isEmpty else { return }
        let normalizedTail = normalizedMemberTail(metadata.memberNumber)
        let mappedTier = mappedHoldingTier(from: metadata.eliteTier)

        for holdingId in linkedIDs {
            guard var holding = try HoldingRecord.fetchOne(db, key: holdingId),
                  holding.kind != .card else { continue }
            var changed = false
            if let normalizedTail, !normalizedTail.isEmpty, holding.last4 != normalizedTail {
                holding.last4 = normalizedTail
                changed = true
            }
            if let mappedTier, holding.tier != mappedTier {
                holding.tier = mappedTier
                changed = true
            }
            if let program = metadata.programName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !program.isEmpty,
               holding.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                holding.name = program
                changed = true
            }
            if changed {
                holding.updatedAt = now
                try holding.update(db)
            }
        }
    }

    private static func normalizedMemberTail(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let alnum = raw.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        guard !alnum.isEmpty else { return nil }
        return String(alnum.suffix(4))
    }

    private static func mappedHoldingTier(from rawTier: String?) -> CardTier? {
        guard let raw = rawTier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return nil }
        if raw.contains("钻石") || raw.contains("终白") || raw.contains("无限") || raw.contains("diamond") {
            return .infinite
        }
        if raw.contains("白金") || raw.contains("铂金") || raw.contains("platinum") {
            return .platinum
        }
        if raw.contains("金") || raw.contains("gold") {
            return .gold
        }
        if raw.contains("银") || raw.contains("普") || raw.contains("明珠") || raw.contains("classic") || raw.contains("silver") || raw.contains("green") {
            return .classic
        }
        return nil
    }

    @discardableResult
    public func recordBalanceCheckpoint(
        entitlementId: String,
        checkpoint: EntitlementLogEntry,
        basedOn base: EntitlementRecord,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            guard !rec.usesRollingBatches else { throw WriteConflict.invalidQuantity }
            guard checkpoint.kind == .calibration,
                  checkpoint.origin == .manualMac,
                  checkpoint.deltaMinorUnits >= 0, checkpoint.deletedAt == nil else { throw WriteConflict.invalidQuantity }
            if rec.ledger.contains(where: { $0.mergeKey == checkpoint.mergeKey }) { return rec }
            guard base.id == rec.id, base.logs == rec.logs, base.buckets == rec.buckets else {
                throw WriteConflict.stale("balance")
            }
            if let balance = BalanceCalculator.remainingBalance(from: rec.logs), balance.unit != checkpoint.unit {
                throw WriteConflict.invalidQuantity
            }
            var storedCheckpoint = checkpoint
            if rec.family == .pointsMilesAccount {
                let prior = [
                    rec.airlineMetadata.calibratedAt,
                    rec.airlineMetadata.redeemableVerifiedAt,
                    rec.airlineMetadata.lastRefreshedAt,
                    rec.ledger
                        .filter { $0.deletedAt == nil && $0.unit == checkpoint.unit }
                        .map(\.effectiveAt)
                        .max { FieldClock.key($0) < FieldClock.key($1) },
                ].compactMap { $0 }.reduce(nil as String?) { FieldClock.latest($0, $1) }
                let stamped = FieldClock.next(FieldClock.latest(checkpoint.effectiveAt, now), after: prior)
                if stamped != checkpoint.effectiveAt {
                    storedCheckpoint = EntitlementLogEntry(
                        id: checkpoint.id,
                        originKey: checkpoint.originKey,
                        kind: checkpoint.kind,
                        deltaMinorUnits: checkpoint.deltaMinorUnits,
                        unit: checkpoint.unit,
                        effectiveAt: stamped,
                        origin: checkpoint.origin,
                        sourceId: checkpoint.sourceId,
                        sourceBlock: checkpoint.sourceBlock,
                        createdAt: FieldClock.latest(checkpoint.createdAt, stamped),
                        deletedAt: checkpoint.deletedAt
                    )
                }
                rec.airlineMetadata.calibratedAt = stamped
                rec.airlineMetadata.redeemableBatchesPendingVerification = true
            }
            rec.logs = LocalMerge.mergeEntitlementLogs(rec.logs, [storedCheckpoint])
            if let sid = storedCheckpoint.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if rec.family == .pointsMilesAccount,
               let updatedBalance = BalanceCalculator.remainingBalance(from: rec.logs) {
                rec.valueDisplay = updatedBalance.formattedString
            }
            try rec.update(db)
            return rec
        }
    }

    @discardableResult
    public func softDeleteEntitlementLog(
        entitlementId: String,
        logId: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            var logs = rec.ledger
            guard let idx = logs.firstIndex(where: { $0.id == logId && $0.deletedAt == nil }) else { return try Self.resolved(rec, in: db) }
            logs[idx].deletedAt = now
            rec.ledger = logs
            let previous = rec.state
            rec.reconcileVoucherState()
            if rec.state != previous {
                rec.lockedFields.insert("state")
            }
            if rec.family == .pointsMilesAccount {
                Self.reconcileAirlineCalibrationMetadata(&rec)
                if let updatedBalance = BalanceCalculator.remainingBalance(from: rec.logs) {
                    rec.valueDisplay = updatedBalance.formattedString
                }
            } else if rec.usesRollingBatches {
                let today = ISO8601Timestamp.civilDate(from: now)
                    ?? CalendarPlanner.civilDate(of: Date(), in: ISO8601Timestamp.shanghaiTimeZone)
                Self.syncRollingPoolExpiry(&rec, asOf: today)
            }
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
    }

    /// Reconciles `airlineMetadata.calibratedAt`, `redeemableInvalidatedAt`, and
    /// `redeemableBatchesPendingVerification` from the tombstone-preserving ledger relative to
    /// `redeemableVerifiedAt` without altering official observation timestamps, `sessionNeedsReauth`,
    /// qualifying figures, or buckets.
    static func reconcileAirlineCalibrationMetadata(_ entitlement: inout EntitlementRecord) {
        guard entitlement.family == .pointsMilesAccount else { return }
        let calibrations = entitlement.ledger.filter { $0.kind == .calibration }
        let hasTombstonedCalibration = calibrations.contains { $0.deletedAt != nil }
        let hasTombstonedUse = entitlement.ledger.contains { $0.kind == .use && $0.deletedAt != nil }
        var metadata = entitlement.airlineMetadata
        var changed = false

        if hasTombstonedCalibration {
            let activeCalibrations = calibrations.filter { $0.deletedAt == nil }
            let reconciledCalibratedAt = activeCalibrations.max(by: EntitlementLogEntry.chronological)?.effectiveAt
            if metadata.calibratedAt != reconciledCalibratedAt {
                metadata.calibratedAt = reconciledCalibratedAt
                changed = true
            }
        }

        let drops = entitlement.redeemableDrops
        if let officialDropAt = drops.official {
            let nextInvalidated = FieldClock.latest(metadata.redeemableInvalidatedAt, officialDropAt)
            if metadata.redeemableInvalidatedAt != nextInvalidated {
                metadata.redeemableInvalidatedAt = nextInvalidated
                changed = true
            }
        }

        let latestInvalidation = FieldClock.latest(
            FieldClock.latest(metadata.calibratedAt, metadata.redeemableInvalidatedAt),
            drops.use
        )
        let expectedPending: Bool
        if entitlement.hasDisprovedRedeemableExpiryBatches {
            expectedPending = true
        } else if let latestInvalidation {
            expectedPending = FieldClock.key(latestInvalidation) >= FieldClock.key(metadata.redeemableVerifiedAt)
        } else if metadata.redeemableVerifiedAt != nil || hasTombstonedCalibration || hasTombstonedUse {
            expectedPending = false
        } else {
            expectedPending = metadata.redeemableBatchesPendingVerification
        }

        if metadata.redeemableBatchesPendingVerification != expectedPending {
            metadata.redeemableBatchesPendingVerification = expectedPending
            changed = true
        }
        if changed {
            entitlement.airlineMetadata = metadata
        }
    }

    @discardableResult
    public func setHoldingLink(
        entitlementId: String, holdingId: String, linked: Bool, now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId), rec.deletedAt == nil else {
                throw WriteConflict.inactive
            }
            if linked {
                guard try HoldingRecord.fetchOne(db, key: holdingId)?.active == true else { throw WriteConflict.inactive }
            }
            try Self.persistMembership(&rec, holdingId: holdingId, linked: linked, in: db, now: now)
            return try Self.resolved(rec, in: db)
        }
    }

    /// Explicitly changes an `.allowancePool`'s holding-eligibility scope.
    /// Switching to `.unrestricted` unlinks any currently linked holdings and marks the pool as client-wide.
    @discardableResult
    public func setAllowancePoolEligibility(
        entitlementId: String,
        eligibility: AllowancePoolEligibility,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId),
                  rec.deletedAt == nil,
                  rec.family == .allowancePool else {
                throw WriteConflict.inactive
            }
            if eligibility == .unrestricted {
                rec.unlinkedHoldingIds.append(contentsOf: rec.linkedHoldingIds)
                rec.linkedHoldingIds = []
            }
            rec.allowancePoolEligibility = eligibility
            try rec.update(db)
            return rec
        }
    }

    @discardableResult
    public func setEntitlementMuted(
        entitlementId: String,
        muted: Bool,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            rec.muted = muted
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
    }

    @discardableResult
    public func attachEntitlementMedia(
        entitlementId: String,
        attachment: AttachmentRef,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            let merged = LocalMerge.mergeAttachments(rec.attachments, [attachment])
            guard merged != rec.attachments else { return try Self.resolved(rec, in: db) }
            rec.attachments = merged
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
    }

    // MARK: - Manual Entitlement Field Editing, Lifecycle Transitions & Trash Listing

    public func fetchTrashEntitlements() throws -> [EntitlementRecord] {
        try db.read { db in
            try EntitlementRecord
                .filter(Column("deleted_at") != nil)
                .order(Column("deleted_at").desc, Column("created_at").desc)
                .fetchAll(db)
        }
    }

    /// Updates user-edited entitlement fields with optimistic concurrency checks against `base`,
    /// locking any modified AI-overwritable fields (`credential_code`, `expires_at`,
    /// `expected_payout_deadline`, `value_display`, `state`) in `locked_fields_json`.
    @discardableResult
    public func updateEntitlementFields(
        entitlementId: String,
        patch: EntitlementFieldPatch,
        basedOn base: EntitlementRecord,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        _ = now
        return try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            guard rec.lockedFieldsJSON == base.lockedFieldsJSON else {
                throw WriteConflict.stale("locked_fields_json")
            }

            var locks = rec.lockedFields
            var changed = false

            if let newTitle = patch.title {
                let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw WriteConflict.invalidQuantity }
                guard rec.title == base.title else { throw WriteConflict.stale("title") }
                if rec.title != trimmed {
                    rec.title = trimmed
                    changed = true
                }
            }
            if let newValue = patch.valueDisplay {
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw WriteConflict.invalidQuantity }
                guard rec.valueDisplay == base.valueDisplay else { throw WriteConflict.stale("value_display") }
                if rec.valueDisplay != trimmed {
                    rec.valueDisplay = trimmed
                    // A correction to the full rule invalidates its previous summary and calculation.
                    if rec.rewardMetadata.cardSpendNotice != nil {
                        rec.rewardMetadata.cardSpendNotice = nil
                    }
                    locks.insert("value_display")
                    changed = true
                }
            }
            if let newCode = patch.credentialCode {
                // Grouped anonymous vouchers must pair via `pairVoucherCode` so sibling snapshots stay atomic.
                guard rec.rewardMetadata.voucherGroup == nil, base.voucherView == nil else {
                    throw WriteConflict.stale("credential_code")
                }
                guard rec.storedCode == base.storedCode else { throw WriteConflict.stale("credential_code") }
                let normalized = Self.nonEmpty(newCode)
                if rec.storedCode != normalized {
                    rec.storedCode = normalized
                    locks.insert("credential_code")
                    changed = true
                }
            }
            if let newExpiry = patch.expiresAt {
                guard rec.storedExpiry == base.storedExpiry else { throw WriteConflict.stale("expires_at") }
                let normalized = Self.nonEmpty(newExpiry)
                let clearingProjectedGroupExpiry = normalized == nil && base.expiresAt != nil && !locks.contains("expires_at")
                if rec.storedExpiry != normalized || clearingProjectedGroupExpiry {
                    rec.storedExpiry = normalized
                    locks.insert("expires_at")
                    changed = true
                }
            }
            if let newPayout = patch.expectedPayoutDeadline {
                guard rec.expectedPayoutDeadline == base.expectedPayoutDeadline else {
                    throw WriteConflict.stale("expected_payout_deadline")
                }
                let normalized = Self.nonEmpty(newPayout)
                if rec.expectedPayoutDeadline != normalized {
                    rec.expectedPayoutDeadline = normalized
                    locks.insert("expected_payout_deadline")
                    changed = true
                }
            }
            if let newEntryURL = patch.entryURL {
                guard rec.entryURL == base.entryURL else { throw WriteConflict.stale("entry_url") }
                let normalized = Self.nonEmpty(newEntryURL)
                if rec.entryURL != normalized {
                    rec.entryURL = normalized
                    changed = true
                }
            }
            if let newState = patch.state {
                guard rec.state == base.state else { throw WriteConflict.stale("state") }
                if rec.state != newState {
                    rec.state = newState
                    locks.insert("state")
                    changed = true
                }
            }

            if changed {
                rec.lockedFields = locks
                try rec.update(db)
            }
            return try Self.resolved(rec, in: db)
        }
    }

    /// Removes a single field lock from `locked_fields_json`, allowing future AI refreshes to enrich that field.
    @discardableResult
    public func unlockEntitlementField(
        entitlementId: String,
        fieldKey: String,
        basedOn base: EntitlementRecord
    ) throws -> EntitlementRecord {
        try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            guard rec.isFieldLocked(fieldKey), base.isFieldLocked(fieldKey) else {
                throw WriteConflict.stale(fieldKey)
            }
            var locks = rec.lockedFields
            locks.remove(fieldKey)
            rec.lockedFields = locks
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
    }

    /// Transitions a `.claimable` entitlement to `.promised` (waiting for delivery/payout) on Mac
    /// and locks `"state"` so subsequent receipt replays never regress it back to `.claimable`.
    @discardableResult
    public func recordManualClaim(
        entitlementId: String,
        basedOn base: EntitlementRecord,
        expectedPayoutDeadline: String? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> EntitlementRecord {
        _ = now
        return try db.write { db in
            guard var rec = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard rec.deletedAt == nil else { throw WriteConflict.inactive }
            guard rec.state == .claimable, base.state == .claimable else {
                throw WriteConflict.stale("state")
            }
            guard rec.lockedFieldsJSON == base.lockedFieldsJSON else {
                throw WriteConflict.stale("locked_fields_json")
            }
            rec.state = .promised
            var locks = rec.lockedFields
            locks.insert("state")
            // Claim deadline belonged to `.claimable`; `.promised` tracks `expectedPayoutDeadline`.
            if rec.storedExpiry != nil {
                rec.storedExpiry = nil
                locks.insert("expires_at")
            }
            if let deadline = Self.nonEmpty(expectedPayoutDeadline) {
                rec.expectedPayoutDeadline = deadline
                locks.insert("expected_payout_deadline")
            }
            rec.lockedFields = locks
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
    }

    /// Atomically closes a `.claimable` or `.promised` entitlement into `.fulfilled` and inserts the
    /// delivered usable `.available` voucher or allowance pool (or `.credited` cash credit), working
    /// identically for both campaign-linked and standalone manual entitlements.
    @discardableResult
    public func recordManualDelivery(
        entitlementId: String,
        basedOn base: EntitlementRecord,
        deliveredFamily: WalletFamily = .voucherInstance,
        isCashCredit: Bool = false,
        credentialCode: String? = nil,
        expiresAt: String? = nil,
        valueDisplay: String? = nil,
        title: String? = nil,
        initialBalance: ScaledQuantity? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> (fulfilledSource: EntitlementRecord, delivered: EntitlementRecord) {
        guard deliveredFamily == .voucherInstance || deliveredFamily == .allowancePool else {
            throw WriteConflict.invalidQuantity
        }
        if isCashCredit && deliveredFamily != .voucherInstance {
            throw WriteConflict.invalidQuantity
        }
        if let initialBalance, initialBalance.minorUnits < 0 {
            throw WriteConflict.invalidQuantity
        }

        return try db.write { db in
            guard var source = try EntitlementRecord.fetchOne(db, key: entitlementId) else {
                throw WalletRepositoryError.entitlementNotFound(entitlementId)
            }
            guard source.deletedAt == nil else { throw WriteConflict.inactive }
            guard source.state == .claimable || source.state == .promised,
                  source.state == base.state else {
                throw WriteConflict.stale("state")
            }
            guard source.lockedFieldsJSON == base.lockedFieldsJSON else {
                throw WriteConflict.stale("locked_fields_json")
            }

            let resolvedTitle = Self.nonEmpty(title) ?? source.title
            let resolvedValue = Self.nonEmpty(valueDisplay) ?? source.valueDisplay
            let resolvedCode = Self.nonEmpty(credentialCode)
            let resolvedExpiry = Self.nonEmpty(expiresAt)

            let deliveredID = UUID().uuidString
            var deliveredLogs: [EntitlementLogEntry] = []
            if deliveredFamily == .allowancePool, let initialBalance {
                deliveredLogs.append(
                    EntitlementLogEntry(
                        originKey: "manual-delivery:\(deliveredID):grant",
                        kind: .grant,
                        deltaMinorUnits: initialBalance.minorUnits,
                        unit: initialBalance.unit,
                        effectiveAt: now,
                        origin: .manualMac,
                        createdAt: now
                    )
                )
            }

            var deliveredMeta = RewardMetadata()
            deliveredMeta.rewardKind = deliveredFamily == .voucherInstance
                ? (isCashCredit ? .cashCredit : .voucher)
                : nil
            deliveredMeta.fulfillsIds = [source.id]

            var deliveredLocks: Set<String> = []
            if resolvedCode != nil { deliveredLocks.insert("credential_code") }
            if resolvedExpiry != nil { deliveredLocks.insert("expires_at") }
            if Self.nonEmpty(valueDisplay) != nil { deliveredLocks.insert("value_display") }

            var delivered = EntitlementRecord(
                id: deliveredID,
                family: deliveredFamily,
                issuer: source.issuer,
                canonicalIssuer: source.canonicalIssuer,
                title: resolvedTitle,
                valueDisplay: resolvedValue,
                credentialCode: resolvedCode,
                entryURL: source.entryURL,
                linkedHoldingIds: source.linkedHoldingIds,
                linkedOfferId: source.linkedOfferId,
                linkedParticipationId: source.linkedParticipationId,
                periodKey: source.periodKey,
                expiresAt: resolvedExpiry,
                logs: deliveredLogs,
                state: isCashCredit ? .credited : .available,
                muted: source.muted,
                sourceIds: source.sourceIds,
                createdAt: now,
                lockedFields: deliveredLocks
            )
            delivered.rewardMetadata = deliveredMeta
            if deliveredFamily == .allowancePool {
                delivered.allowancePoolEligibility = source.linkedHoldingIds.isEmpty
                    ? .unrestricted
                    : .limitedToLinkedHoldings
            }
            try delivered.insert(db)

            var sourceMeta = source.rewardMetadata
            sourceMeta.fulfilledFrom = sourceMeta.fulfilledFrom ?? source.state
            sourceMeta.fulfilledByIds = Array(Set((sourceMeta.fulfilledByIds ?? []) + [delivered.id])).sorted()
            source.rewardMetadata = sourceMeta
            source.state = .fulfilled
            source.lockedFields.insert("state")
            try source.update(db)

            return (
                fulfilledSource: try Self.resolved(source, in: db),
                delivered: try Self.resolved(delivered, in: db)
            )
        }
    }
}
