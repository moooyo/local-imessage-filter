import Foundation
import GRDB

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
}
