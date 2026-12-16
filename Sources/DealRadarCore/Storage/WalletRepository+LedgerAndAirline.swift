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
            if rec.family == .allowancePool {
                guard let balance = BalanceCalculator.remainingBalance(from: rec.logs),
                      balance.unit == entry.unit, balance.minorUnits >= -entry.deltaMinorUnits else {
                    throw WriteConflict.invalidQuantity
                }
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
            }
            try rec.update(db)
            return try Self.resolved(rec, in: db)
        }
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
                  rec.family == .pointsMilesAccount else { throw WriteConflict.inactive }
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
                metadata.calibratedAt = priorMeta.calibratedAt
                metadata.redeemableVerifiedAt = priorMeta.redeemableVerifiedAt
                metadata.redeemableInvalidatedAt = priorMeta.redeemableInvalidatedAt
                metadata.redeemableBatchesPendingVerification = priorMeta.redeemableBatchesPendingVerification
                metadata.sessionNeedsReauth = false
                metadata.lastRefreshedAt = observation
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
                }
                rec.airlineMetadata = metadata
                if rec.hasDisprovedRedeemableExpiryBatches {
                    metadata.redeemableInvalidatedAt = FieldClock.latest(metadata.redeemableInvalidatedAt, observation)
                    rec.airlineMetadata = metadata
                }
                Self.reconcileAirlineCalibrationMetadata(&rec)
            } else {
                if priorMeta.sessionNeedsReauth { return rec }
                priorMeta.sessionNeedsReauth = true
                rec.airlineMetadata = priorMeta
            }
            try rec.update(db)
            return rec
        }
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
            rec.logs = LocalMerge.mergeEntitlementLogs(rec.logs, [checkpoint])
            if let sid = checkpoint.sourceId {
                rec.sourceIds = Array(Set(rec.sourceIds + [sid])).sorted()
            }
            if rec.family == .pointsMilesAccount {
                let prior = FieldClock.latest(rec.airlineMetadata.calibratedAt, rec.airlineMetadata.redeemableVerifiedAt)
                rec.airlineMetadata.calibratedAt = FieldClock.next(now, after: prior)
                rec.airlineMetadata.redeemableBatchesPendingVerification = true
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
                if rec.storedExpiry != normalized {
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
