import Foundation
import GRDB

// MARK: - PendingFactItem Entitlement Pool Helper

public extension PendingFactItem {
    /// True when this pending item represents an ambiguous allowance-pool usage or balance-checkpoint receipt.
    var isAmbiguousEntitlementPoolReceipt: Bool {
        fact.category.isPoolReceipt
    }
}

// MARK: - Receipt Command Types

public enum ReceiptConfirmationError: Error, Equatable, Sendable {
    case sourceNotFound(String)
    case pendingFactNotFound(sourceId: String, pendingFactId: String)
    case entitlementNotFound(String)
    case entitlementDeleted(String)
    case entitlementExpired(String)
    case entitlementNotAvailable(String, state: EntitlementState)
    case incompatibleEntitlementFamily(WalletFamily)
    case unsupportedFactCategory(FactCategory)
    case issuerMismatch(expected: String, actual: String)
    case targetNotInCandidates(targetId: String, candidateIds: [String])
    case rejectedByEvidenceGuard(String)
    case alreadyConfirmedOnAnotherEntitlement(pendingFactId: String, existingEntitlementId: String)
    case alreadyUndoneOnTarget(pendingFactId: String, targetEntitlementId: String)
    case logEntryNotFound(entitlementId: String, logEntryId: String)
}

public struct CampaignDismissalUndo: Hashable, Sendable {
    fileprivate let scope: UUID
    fileprivate let sourceId: String
    fileprivate let revision: Int
    fileprivate let pending: PendingFactItem
}

public struct PendingEntitlementReceipt: Equatable, Hashable, Sendable {
    public let sourceId: String
    public let sourceReceivedAt: String
    public let item: PendingFactItem

    public var pendingFactId: String { item.id }
    public var candidateEntitlementIds: [String] { item.candidateEntitlementIds }

    public init(sourceId: String, sourceReceivedAt: String, item: PendingFactItem) {
        self.sourceId = sourceId
        self.sourceReceivedAt = sourceReceivedAt
        self.item = item
    }
}

public struct ReceiptUndoHandle: Codable, Equatable, Hashable, Sendable {
    public let sourceId: String
    public let pendingFact: PendingFactItem?
    public let entitlementId: String
    public let logEntryId: String
    public let originKey: String

    public init(
        sourceId: String,
        pendingFact: PendingFactItem?,
        entitlementId: String,
        logEntryId: String,
        originKey: String
    ) {
        self.sourceId = sourceId
        self.pendingFact = pendingFact
        self.entitlementId = entitlementId
        self.logEntryId = logEntryId
        self.originKey = originKey
    }
}

/// Unified mutation result for receipt ingest (unique match), explicit Mac confirmation, and targeted undo.
public struct ReceiptMutationResult: Equatable, Sendable {
    public let entitlement: EntitlementRecord
    public let logEntry: EntitlementLogEntry
    public let remainingBalance: ScaledQuantity?
    public let wasNoOp: Bool
    public let pendingRestored: Bool
    public let undoHandle: ReceiptUndoHandle?

    public init(
        entitlement: EntitlementRecord,
        logEntry: EntitlementLogEntry,
        remainingBalance: ScaledQuantity?,
        wasNoOp: Bool,
        pendingRestored: Bool = false,
        undoHandle: ReceiptUndoHandle? = nil
    ) {
        self.entitlement = entitlement
        self.logEntry = logEntry
        self.remainingBalance = remainingBalance
        self.wasNoOp = wasNoOp
        self.pendingRestored = pendingRestored
        self.undoHandle = undoHandle
    }
}

public enum ReceiptIngestOutcome: Equatable, Sendable {
    case applied(ReceiptMutationResult)
    case queuedPending(PendingFactItem)
    case alreadyHandled(entitlementId: String, isTombstoned: Bool)
    case rejected(reason: String)
}

// MARK: - Atomic Receipt Ingest, Mac Confirmation & Targeted Undo Service

/// Executes atomic allowance-pool receipt ingestion, explicit Mac confirmation, dismissal, and targeted undo.
///
/// Every command runs inside a single GRDB write transaction using one stable receipt identity
/// (`EvidenceGuard.ResolvedFact.key`) across both ambiguous pending facts and targeted log entries so
/// concurrent pool availability changes, retries, and post-undo replays never duplicate or resurrect debits.
public final class ReceiptConfirmationService: Sendable {
    private let db: any DatabaseWriter
    private let undoScope: UUID

    public init(container: DatabaseContainer) {
        self.db = container.writer
        self.undoScope = container.undoScope
    }

    /// Returns all pending ambiguous allowance-pool receipts ordered deterministically by `(received_at DESC, id ASC)`.
    public func fetchPendingEntitlementReceipts() throws -> [PendingEntitlementReceipt] {
        try db.read { db in
            let sources = try SourceRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM sources
                    WHERE pending_facts_json != '[]'
                    ORDER BY received_at DESC, id ASC
                """
            )
            var result: [PendingEntitlementReceipt] = []
            for source in sources {
                for item in source.pendingFacts where item.isAmbiguousEntitlementPoolReceipt {
                    result.append(
                        PendingEntitlementReceipt(
                            sourceId: source.id,
                            sourceReceivedAt: source.receivedAt,
                            item: item
                        )
                    )
                }
            }
            return result
        }
    }

    /// Atomically evaluates and persists a `.usage` or `.balanceCheckpoint` fact inside one GRDB write transaction.
    @discardableResult
    public func ingestEntitlementReceipt(
        _ fact: FactReadItem, sourceId: String, now: String = ISO8601Timestamp.string()
    ) throws -> ReceiptIngestOutcome {
        try ingestEntitlementReceipt(fact, sourceId: sourceId, now: now, allowReprocessDismissed: false)
    }

    /// Explicitly clears any prior source-level dismissal and re-evaluates the receipt against current pools.
    @discardableResult
    public func reprocessDismissedReceipt(
        _ fact: FactReadItem, sourceId: String, now: String = ISO8601Timestamp.string()
    ) throws -> ReceiptIngestOutcome {
        try ingestEntitlementReceipt(fact, sourceId: sourceId, now: now, allowReprocessDismissed: true)
    }

    private func ingestEntitlementReceipt(
        _ fact: FactReadItem, sourceId: String, now: String, allowReprocessDismissed: Bool
    ) throws -> ReceiptIngestOutcome {
        try db.write { db in
            try Self.ingestEntitlementReceipt(
                fact,
                sourceId: sourceId,
                now: now,
                allowReprocessDismissed: allowReprocessDismissed,
                in: db
            )
        }
    }

    @discardableResult
    static func ingestEntitlementReceipt(
        _ fact: FactReadItem,
        sourceId: String,
        now: String,
        allowReprocessDismissed: Bool = false,
        in db: Database
    ) throws -> ReceiptIngestOutcome {
        guard var source = try SourceRecord.fetchOne(db, key: sourceId) else {
            throw ReceiptConfirmationError.sourceNotFound(sourceId)
        }
        guard fact.category.isPoolReceipt else {
            throw ReceiptConfirmationError.unsupportedFactCategory(fact.category)
        }

        let canonicalIssuer: String
        let validatedEntry: EntitlementLogEntry
        switch EvidenceGuard.validateFact(fact, source: source) {
        case .appendEntitlementLog(_, let issuer, let entry):
            canonicalIssuer = issuer
            validatedEntry = entry
        case .rejected(let reason):
            return .rejected(reason: reason)
        default:
            return .rejected(reason: "unexpected_guard_decision")
        }

        let anchor = validatedEntry.sourceBlock ?? fact.src.trimmingCharacters(in: .whitespacesAndNewlines)
        let receiptKey = validatedEntry.originKey ?? EvidenceGuard.ResolvedFact(fact, source: source).key

        if let prior = try Self.findPriorEffect(for: receiptKey, in: db) {
            if !prior.isTombstoned, Self.removePendingItem(id: receiptKey, from: &source, now: now) {
                try source.update(db)
            }
            return .alreadyHandled(entitlementId: prior.entitlementId, isTombstoned: prior.isTombstoned)
        }

        if !allowReprocessDismissed, source.dismissedFactIdsJSON != "[]", source.dismissedFactIds.contains(receiptKey) {
            if Self.removePendingItem(id: receiptKey, from: &source, now: now) {
                try source.update(db)
            }
            return .rejected(reason: "receipt_dismissed")
        }

        if source.pendingFactsJSON != "[]",
           let existingPending = source.pendingFacts.first(where: { $0.id == receiptKey }) {
            return .queuedPending(existingPending)
        }

        guard !canonicalIssuer.isEmpty else { return .rejected(reason: "no_matching_allowance_pool") }

        let candidatePools = try EntitlementRecord
            .filter(
                Column("deleted_at") == nil
                    && Column("state") == EntitlementState.available.rawValue
                    && Column("family") == WalletFamily.allowancePool.rawValue
                    && Column("canonical_issuer") == canonicalIssuer
            )
            .order(Column("id").asc)
            .fetchAll(db)
        guard !candidatePools.isEmpty else { return .rejected(reason: "no_matching_allowance_pool") }

        let activeHoldings: [HoldingRecord]
        if fact.cardLast4?.filter(\.isNumber).count == 4 {
            let linkedIds = Array(Set(candidatePools.flatMap(\.linkedHoldingIds)))
            if linkedIds.isEmpty {
                activeHoldings = []
            } else {
                // Fetch active holdings explicitly linked to candidate pools so card-network and
                // third-party provider pools can match cards issued by a different bank.
                activeHoldings = try HoldingRecord
                    .filter(keys: linkedIds)
                    .filter(Column("active") == true)
                    .order(Column("id").asc)
                    .fetchAll(db)
            }
        } else {
            activeHoldings = []
        }

        let decision = EvidenceGuard.routeValidatedEntitlementLog(
            for: fact, source: source, anchor: anchor, entry: validatedEntry,
            candidateEntitlements: candidatePools, holdings: activeHoldings
        )

        switch decision {
        case .appendTargetedEntitlementLog(let entitlementId, let entry):
            guard var pool = candidatePools.first(where: { $0.id == entitlementId }) else {
                return .rejected(reason: "no_matching_allowance_pool")
            }
            let mergedLogs = Self.applyLogEntry(entry, sourceId: source.id, to: &pool, now: now)
            try pool.update(db)

            let removedPending = Self.removePendingItem(id: receiptKey, from: &source, now: now)
            let clearedDismissed = Self.removeDismissedId(receiptKey, from: &source, now: now)
            if removedPending || clearedDismissed { try source.update(db) }

            return .applied(Self.mutationResult(
                sourceId: source.id, pending: nil, entitlement: pool,
                entry: entry, logs: mergedLogs, originKey: receiptKey, wasNoOp: false
            ))

        case .queueAmbiguousPendingFact(let pending):
            var items = source.pendingFacts
            var sourceChanged = false
            if !items.contains(where: { $0.id == pending.id }) {
                items.append(pending)
                source.pendingFacts = items
                source.updatedAt = now
                sourceChanged = true
            }
            if Self.removeDismissedId(pending.id, from: &source, now: now) { sourceChanged = true }
            if sourceChanged { try source.update(db) }
            return .queuedPending(pending)

        case .rejected(let reason):
            return .rejected(reason: reason)
        default:
            return .rejected(reason: "unexpected_guard_decision")
        }
    }

    /// Atomically confirms an ambiguous pending allowance-pool receipt onto `targetEntitlementId`,
    /// writing the deterministic signed `EntitlementLogEntry` under the single stable `pendingFactId` identity
    /// and removing the item from `sources.pending_facts_json` inside one SQLite transaction.
    @discardableResult
    public func confirmEntitlementReceipt(
        sourceId: String, pendingFactId: String, targetEntitlementId: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> ReceiptMutationResult {
        try db.write { db in
            guard var source = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw ReceiptConfirmationError.sourceNotFound(sourceId)
            }
            guard var entitlement = try EntitlementRecord.fetchOne(db, key: targetEntitlementId) else {
                throw ReceiptConfirmationError.entitlementNotFound(targetEntitlementId)
            }
            try Self.validateTargetPool(entitlement)

            let targetLogs = entitlement.logs
            var pendingItems = source.pendingFacts

            guard let pendingIdx = pendingItems.firstIndex(where: { $0.id == pendingFactId }) else {
                if let existing = targetLogs.first(where: { $0.originKey == pendingFactId }) {
                    guard existing.deletedAt == nil else {
                        throw ReceiptConfirmationError.alreadyUndoneOnTarget(
                            pendingFactId: pendingFactId, targetEntitlementId: targetEntitlementId
                        )
                    }
                    return Self.mutationResult(
                        sourceId: sourceId, pending: nil, entitlement: entitlement,
                        entry: existing, logs: targetLogs, originKey: pendingFactId, wasNoOp: true
                    )
                }
                if let prior = try Self.findPriorEffect(for: pendingFactId, excluding: targetEntitlementId, in: db),
                   !prior.isTombstoned {
                    throw ReceiptConfirmationError.alreadyConfirmedOnAnotherEntitlement(
                        pendingFactId: pendingFactId, existingEntitlementId: prior.entitlementId
                    )
                }
                throw ReceiptConfirmationError.pendingFactNotFound(sourceId: sourceId, pendingFactId: pendingFactId)
            }

            let pending = pendingItems[pendingIdx]
            guard pending.isAmbiguousEntitlementPoolReceipt else {
                throw ReceiptConfirmationError.unsupportedFactCategory(pending.fact.category)
            }

            let expectedIssuer = IssuerRegistry.canonicalName(for: pending.fact.issuer)
            let actualIssuer = IssuerRegistry.canonicalName(for: entitlement.issuer)
            guard expectedIssuer == actualIssuer else {
                throw ReceiptConfirmationError.issuerMismatch(expected: expectedIssuer, actual: actualIssuer)
            }
            if !pending.candidateEntitlementIds.isEmpty, !pending.candidateEntitlementIds.contains(targetEntitlementId) {
                throw ReceiptConfirmationError.targetNotInCandidates(
                    targetId: targetEntitlementId, candidateIds: pending.candidateEntitlementIds
                )
            }
            if let prior = try Self.findPriorEffect(for: pendingFactId, excluding: targetEntitlementId, in: db),
               !prior.isTombstoned {
                throw ReceiptConfirmationError.alreadyConfirmedOnAnotherEntitlement(
                    pendingFactId: pendingFactId, existingEntitlementId: prior.entitlementId
                )
            }

            // Re-validate fact invariants against fresh source/pool state (explicit confirm resolves conflicts).
            let validatedEntry: EntitlementLogEntry
            switch EvidenceGuard.validateFact(pending.fact, source: source) {
            case .appendEntitlementLog(_, _, let entry):
                guard targetLogs.allSatisfy({ $0.deletedAt != nil || $0.unit == entry.unit }) else {
                    throw ReceiptConfirmationError.rejectedByEvidenceGuard("no_matching_allowance_pool")
                }
                validatedEntry = entry
            case .rejected(let reason):
                throw ReceiptConfirmationError.rejectedByEvidenceGuard(reason)
            default:
                throw ReceiptConfirmationError.rejectedByEvidenceGuard("unexpected_guard_decision")
            }

            // Enforce single stable identity on target: active -> idempotent no-op; tombstone -> never resurrect.
            let resultEntry: EntitlementLogEntry
            let resultLogs: [EntitlementLogEntry]
            let wasNoOp: Bool
            if let existing = targetLogs.first(where: { $0.originKey == pendingFactId }) {
                guard existing.deletedAt == nil else {
                    throw ReceiptConfirmationError.alreadyUndoneOnTarget(
                        pendingFactId: pendingFactId, targetEntitlementId: targetEntitlementId
                    )
                }
                resultEntry = existing
                resultLogs = targetLogs
                wasNoOp = true
            } else {
                resultLogs = Self.applyLogEntry(
                    validatedEntry, sourceId: source.id, to: &entitlement, existingLogs: targetLogs, now: now
                )
                try entitlement.update(db)
                resultEntry = validatedEntry
                wasNoOp = false
            }

            pendingItems.remove(at: pendingIdx)
            source.pendingFacts = pendingItems
            _ = Self.removeDismissedId(pendingFactId, from: &source, now: now)
            source.updatedAt = now
            try source.update(db)

            return Self.mutationResult(
                sourceId: sourceId, pending: pending, entitlement: entitlement,
                entry: resultEntry, logs: resultLogs, originKey: pendingFactId, wasNoOp: wasNoOp
            )
        }
    }

    @discardableResult
    public func dismissEntitlementReceipt(
        sourceId: String, pendingFactId: String, now: String = ISO8601Timestamp.string()
    ) throws -> PendingFactItem {
        try dismiss(sourceId: sourceId, id: pendingFactId, campaign: nil, now: now).pending
    }

    @discardableResult
    public func dismissCampaignFact(
        sourceId: String, pending: PendingFactItem, now: String = ISO8601Timestamp.string()
    ) throws -> CampaignDismissalUndo {
        guard !pending.isAmbiguousEntitlementPoolReceipt, pending.candidateEntitlementIds.isEmpty,
              pending.fact.category != .communityReport else {
            throw ReceiptConfirmationError.unsupportedFactCategory(pending.fact.category)
        }
        let reviewed = try dismiss(sourceId: sourceId, id: pending.id, campaign: pending, now: now)
        return CampaignDismissalUndo(scope: undoScope, sourceId: sourceId, revision: reviewed.revision, pending: pending)
    }

    // Both queues persist the decision on the source. Neither path applies a business effect.
    private func dismiss(
        sourceId: String, id: String, campaign: PendingFactItem?, now: String
    ) throws -> (pending: PendingFactItem, revision: Int) {
        try db.write { db in
            guard var source = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw ReceiptConfirmationError.sourceNotFound(sourceId)
            }
            var items = source.pendingFacts
            guard let idx = items.firstIndex(where: { $0.id == id }) else {
                throw ReceiptConfirmationError.pendingFactNotFound(sourceId: sourceId, pendingFactId: id)
            }
            let item = items.remove(at: idx)
            guard item.isAmbiguousEntitlementPoolReceipt == (campaign == nil) else {
                throw ReceiptConfirmationError.unsupportedFactCategory(item.fact.category)
            }
            if let campaign, item != campaign { throw WriteConflict.stale("receipt") }
            source.pendingFacts = items
            source.dismissedFactIds = Set(source.dismissedFactIds + [id]).sorted()
            source.updatedAt = now
            try source.update(db)
            return (item, source.revision)
        }
    }

    public func undoCampaignDismissal(_ undo: CampaignDismissalUndo, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            let id = undo.pending.id
            guard undo.scope == undoScope, var source = try SourceRecord.fetchOne(db, key: undo.sourceId),
                  source.revision == undo.revision, !source.appliedFactIds.contains(id),
                  !source.pendingFacts.contains(where: { $0.id == id }),
                  Self.removeDismissedId(id, from: &source, now: now) else { throw WriteConflict.stale("receipt") }
            source.pendingFacts.append(undo.pending)
            try source.update(db)
        }
    }

    /// Targeted entry-scoped undo: soft-deletes ONLY the exact confirmed `EntitlementLogEntry` identified by
    /// `handle.logEntryId` (preserving all unrelated fields, user timestamps, other logs, and sibling pools)
    /// and optionally restores `handle.pendingFact` to `sources.pending_facts_json` atomically.
    @discardableResult
    public func undoEntitlementReceiptConfirmation(
        _ handle: ReceiptUndoHandle, restorePendingFact: Bool = true, now: String = ISO8601Timestamp.string()
    ) throws -> ReceiptMutationResult {
        try db.write { db in
            guard var entitlement = try EntitlementRecord.fetchOne(db, key: handle.entitlementId) else {
                throw ReceiptConfirmationError.entitlementNotFound(handle.entitlementId)
            }
            var logs = entitlement.logs
            guard let idx = logs.firstIndex(where: {
                $0.id == handle.logEntryId && $0.originKey == handle.originKey && $0.sourceId == handle.sourceId
            }) else {
                throw ReceiptConfirmationError.logEntryNotFound(
                    entitlementId: handle.entitlementId, logEntryId: handle.logEntryId
                )
            }

            let alreadyUndone = logs[idx].deletedAt != nil
            if !alreadyUndone {
                logs[idx].deletedAt = now
                entitlement.logs = logs
                entitlement.syncDirty = true
                entitlement.localRevision += 1
                try entitlement.update(db)
            }

            var restored = false
            if !alreadyUndone, restorePendingFact,
               let pending = handle.pendingFact, pending.id == handle.originKey,
               var source = try SourceRecord.fetchOne(db, key: handle.sourceId) {
                var items = source.pendingFacts
                if !items.contains(where: { $0.id == pending.id }),
                   try Self.findPriorEffect(for: pending.id, in: db)?.isTombstoned != false {
                    items.append(pending)
                    source.pendingFacts = items
                    _ = Self.removeDismissedId(pending.id, from: &source, now: now)
                    source.updatedAt = now
                    try source.update(db)
                    restored = true
                }
            }

            return ReceiptMutationResult(
                entitlement: entitlement, logEntry: logs[idx],
                remainingBalance: BalanceCalculator.remainingBalance(from: logs),
                wasNoOp: alreadyUndone, pendingRestored: restored, undoHandle: nil
            )
        }
    }

    // MARK: - Private Atomic Helpers

    private static func mutationResult(
        sourceId: String, pending: PendingFactItem?, entitlement: EntitlementRecord,
        entry: EntitlementLogEntry, logs: [EntitlementLogEntry], originKey: String, wasNoOp: Bool
    ) -> ReceiptMutationResult {
        ReceiptMutationResult(
            entitlement: entitlement, logEntry: entry,
            remainingBalance: BalanceCalculator.remainingBalance(from: logs), wasNoOp: wasNoOp,
            undoHandle: ReceiptUndoHandle(
                sourceId: sourceId, pendingFact: pending, entitlementId: entitlement.id,
                logEntryId: entry.id, originKey: originKey
            )
        )
    }

    private static func validateTargetPool(_ entitlement: EntitlementRecord) throws {
        if entitlement.deletedAt != nil { throw ReceiptConfirmationError.entitlementDeleted(entitlement.id) }
        guard entitlement.family == .allowancePool else {
            throw ReceiptConfirmationError.incompatibleEntitlementFamily(entitlement.family)
        }
        if entitlement.state == .expired { throw ReceiptConfirmationError.entitlementExpired(entitlement.id) }
        guard entitlement.state == .available else {
            throw ReceiptConfirmationError.entitlementNotAvailable(entitlement.id, state: entitlement.state)
        }
    }

    @discardableResult
    private static func applyLogEntry(
        _ entry: EntitlementLogEntry, sourceId: String, to entitlement: inout EntitlementRecord,
        existingLogs: [EntitlementLogEntry]? = nil, now: String
    ) -> [EntitlementLogEntry] {
        let merged = SyncMergeRules.mergeEntitlementLogs(existingLogs ?? entitlement.logs, [entry])
        entitlement.logs = merged
        entitlement.sourceIds = Array(Set(entitlement.sourceIds + [sourceId])).sorted()
        entitlement.systemUpdatedAt = max(now, entitlement.systemUpdatedAt)
        entitlement.syncDirty = true
        entitlement.localRevision += 1
        return merged
    }

    @discardableResult
    private static func removePendingItem(id: String, from source: inout SourceRecord, now: String) -> Bool {
        guard source.pendingFactsJSON != "[]" else { return false }
        var items = source.pendingFacts
        let before = items.count
        items.removeAll { $0.id == id }
        guard items.count != before else { return false }
        source.pendingFacts = items
        source.updatedAt = now
        return true
    }

    @discardableResult
    private static func removeDismissedId(_ id: String, from source: inout SourceRecord, now: String) -> Bool {
        guard source.dismissedFactIdsJSON != "[]" else { return false }
        var ids = source.dismissedFactIds
        let before = ids.count
        ids.removeAll { $0 == id }
        guard ids.count != before else { return false }
        source.dismissedFactIds = ids
        source.updatedAt = now
        return true
    }

    /// Finds any prior effect across all allowance pools (including soft-deleted/other-issuer rows),
    /// ordering active entries before tombstones so active-only callers can simply check `!isTombstoned`.
    private static func findPriorEffect(
        for receiptKey: String, excluding excludedEntitlementId: String? = nil, in db: Database
    ) throws -> (entitlementId: String, isTombstoned: Bool)? {
        guard let row = try Row.fetchOne(
            db,
            sql: """
                SELECT e.id,
                       CASE WHEN json_extract(log.value, '$.deletedAt') IS NOT NULL THEN 1 ELSE 0 END AS is_tombstoned
                FROM entitlements AS e
                JOIN json_each(e.logs_json) AS log
                WHERE e.family = ?
                  AND (? IS NULL OR e.id != ?)
                  AND e.logs_json != '[]'
                  AND json_extract(log.value, '$.originKey') = ?
                ORDER BY is_tombstoned ASC, e.id ASC
                LIMIT 1
            """,
            arguments: [WalletFamily.allowancePool.rawValue, excludedEntitlementId, excludedEntitlementId, receiptKey]
        ) else {
            return nil
        }
        return (row["id"], (row["is_tombstoned"] as Int) != 0)
    }
}
