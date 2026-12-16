import Foundation
import GRDB

// MARK: - PendingFactItem Entitlement Pool Helper

public extension PendingFactItem {
    /// True when this pending item represents an ambiguous allowance-pool usage or balance-checkpoint receipt.
    var isAmbiguousEntitlementPoolReceipt: Bool {
        fact.category == .usage || fact.category == .balanceCheckpoint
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
/// (`EvidenceGuard.stableFactKey`) across both ambiguous pending facts and targeted log entries so
/// concurrent pool availability changes, retries, and post-undo replays never duplicate or resurrect debits.
public final class ReceiptConfirmationService: Sendable {
    private let db: any DatabaseWriter

    public init(container: DatabaseContainer) {
        self.db = container.writer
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

    /// Atomically evaluates and persists a `.usage` or `.balanceCheckpoint` fact inside one GRDB write transaction:
    /// 1. Reads fresh `source`, all `entitlements`, and active `holdings`.
    /// 2. Checks prior effect (both active and tombstoned logs across all entitlements) for the single stable identity.
    /// 3. Validates and resolves allowance-pool uniqueness through `EvidenceGuard`.
    /// 4. Either appends the deterministic log entry to the unique pool, or queues `PendingFactItem` with
    ///    `candidateEntitlementIds` on `source.pending_facts_json`.
    @discardableResult
    public func ingestEntitlementReceipt(
        _ fact: FactReadItem,
        sourceId: String,
        now: String = ISO8601Timestamp.string(),
        reprocessDismissed: Bool = false
    ) throws -> ReceiptIngestOutcome {
        try db.write { db in
            guard var source = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw ReceiptConfirmationError.sourceNotFound(sourceId)
            }
            guard fact.category == .usage || fact.category == .balanceCheckpoint else {
                throw ReceiptConfirmationError.unsupportedFactCategory(fact.category)
            }

            // Pre-check guard invariants (anchor, source authority, polarity, airline, reservation, amount/unit)
            // before consulting pool state so rejected facts never touch DB state.
            let preDecision = EvidenceGuard.validateFact(fact, source: source)
            if case .rejected(let reason) = preDecision {
                return .rejected(reason: reason)
            }

            let anchor = fact.src.trimmingCharacters(in: .whitespacesAndNewlines)
            let receiptKey = EvidenceGuard.stableFactKey(sourceId: source.id, anchor: anchor, item: fact)

            // Read fresh entitlements (including deleted rows) and active holdings inside the SAME write transaction.
            let allEntitlements = try EntitlementRecord.order(Column("id").asc).fetchAll(db)
            let activeEntitlements = allEntitlements.filter { $0.deletedAt == nil }
            let activeHoldings = try HoldingRecord
                .filter(Column("active") == true)
                .order(Column("id").asc)
                .fetchAll(db)

            // Prior-effect stop-loss (active OR tombstoned across all entitlements):
            // prevents duplicating a debit onto another pool when availability changes, or resurrecting/re-queuing after undo.
            if let prior = Self.findPriorEffect(for: receiptKey, in: allEntitlements) {
                let isTombstoned = prior.entry.deletedAt != nil
                if !isTombstoned, Self.removePendingItem(id: receiptKey, from: &source, now: now) {
                    try source.update(db)
                }
                return .alreadyHandled(entitlementId: prior.entitlement.id, isTombstoned: isTombstoned)
            }

            // Source-level dismissal persistence: retries neither rebuild pending nor auto-debit unless explicitly reprocessed.
            if !reprocessDismissed, source.dismissedFactIds.contains(receiptKey) {
                if Self.removePendingItem(id: receiptKey, from: &source, now: now) {
                    try source.update(db)
                }
                return .rejected(reason: "receipt_dismissed")
            }

            // Once queued as pending, keep awaiting explicit Mac decision even if a candidate pool later disappears.
            if let existingPending = source.pendingFacts.first(where: { $0.id == receiptKey }) {
                return .queuedPending(existingPending)
            }

            let decision = EvidenceGuard.validateFact(
                fact,
                source: source,
                candidateEntitlements: activeEntitlements,
                holdings: activeHoldings
            )

            switch decision {
            case .appendTargetedEntitlementLog(let entitlementId, let entry):
                guard var pool = activeEntitlements.first(where: { $0.id == entitlementId }) else {
                    return .rejected(reason: "no_matching_allowance_pool")
                }
                Self.applyLogEntry(entry, sourceId: source.id, to: &pool, now: now)
                try pool.update(db)

                let removedPending = Self.removePendingItem(id: receiptKey, from: &source, now: now)
                let clearedDismissed = Self.removeDismissedId(receiptKey, from: &source, now: now)
                if removedPending || clearedDismissed {
                    try source.update(db)
                }

                let handle = ReceiptUndoHandle(
                    sourceId: source.id,
                    pendingFact: nil,
                    entitlementId: pool.id,
                    logEntryId: entry.id,
                    originKey: receiptKey
                )
                return .applied(
                    ReceiptMutationResult(
                        entitlement: pool,
                        logEntry: entry,
                        remainingBalance: BalanceCalculator.remainingBalance(from: pool.logs),
                        wasNoOp: false,
                        undoHandle: handle
                    )
                )

            case .queueAmbiguousPendingFact(let pending):
                var items = source.pendingFacts
                var sourceChanged = false
                if !items.contains(where: { $0.id == pending.id }) {
                    items.append(pending)
                    source.pendingFacts = items
                    source.updatedAt = now
                    sourceChanged = true
                }
                if Self.removeDismissedId(pending.id, from: &source, now: now) {
                    sourceChanged = true
                }
                if sourceChanged {
                    try source.update(db)
                }
                return .queuedPending(pending)

            case .rejected(let reason):
                return .rejected(reason: reason)

            default:
                return .rejected(reason: "unexpected_guard_decision")
            }
        }
    }

    /// Atomically confirms an ambiguous pending allowance-pool receipt onto `targetEntitlementId`,
    /// writing the deterministic signed `EntitlementLogEntry` under the single stable `pendingFactId` identity
    /// and removing the item from `sources.pending_facts_json` inside one SQLite transaction.
    @discardableResult
    public func confirmEntitlementReceipt(
        sourceId: String,
        pendingFactId: String,
        targetEntitlementId: String,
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

            let allEntitlements = try EntitlementRecord.order(Column("id").asc).fetchAll(db)
            var pendingItems = source.pendingFacts

            guard let pendingIdx = pendingItems.firstIndex(where: { $0.id == pendingFactId }) else {
                // Idempotent retry: already active on targetEntitlementId -> no-op success.
                if let existing = entitlement.logs.first(where: { $0.originKey == pendingFactId }) {
                    if existing.deletedAt != nil {
                        throw ReceiptConfirmationError.alreadyUndoneOnTarget(
                            pendingFactId: pendingFactId,
                            targetEntitlementId: targetEntitlementId
                        )
                    }
                    return ReceiptMutationResult(
                        entitlement: entitlement,
                        logEntry: existing,
                        remainingBalance: BalanceCalculator.remainingBalance(from: entitlement.logs),
                        wasNoOp: true,
                        undoHandle: ReceiptUndoHandle(
                            sourceId: sourceId,
                            pendingFact: nil,
                            entitlementId: entitlement.id,
                            logEntryId: existing.id,
                            originKey: pendingFactId
                        )
                    )
                }
                if let activeElsewhere = Self.findActiveEffect(for: pendingFactId, in: allEntitlements) {
                    throw ReceiptConfirmationError.alreadyConfirmedOnAnotherEntitlement(
                        pendingFactId: pendingFactId,
                        existingEntitlementId: activeElsewhere.entitlement.id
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
                    targetId: targetEntitlementId,
                    candidateIds: pending.candidateEntitlementIds
                )
            }

            if let activeElsewhere = Self.findActiveEffect(for: pendingFactId, in: allEntitlements),
               activeElsewhere.entitlement.id != targetEntitlementId {
                throw ReceiptConfirmationError.alreadyConfirmedOnAnotherEntitlement(
                    pendingFactId: pendingFactId,
                    existingEntitlementId: activeElsewhere.entitlement.id
                )
            }

            // Re-validate fact invariants through EvidenceGuard and verify unit compatibility on the chosen pool
            // without re-running automatic card/service narrowing (explicit confirmation resolves conflicts).
            let decision = EvidenceGuard.validateFact(pending.fact, source: source)
            let validatedEntry: EntitlementLogEntry
            switch decision {
            case .appendEntitlementLog(_, _, let entry):
                if !entitlement.logs.allSatisfy({ $0.deletedAt != nil || $0.unit == entry.unit }) {
                    throw ReceiptConfirmationError.rejectedByEvidenceGuard("no_matching_allowance_pool")
                }
                validatedEntry = entry
            case .rejected(let reason):
                throw ReceiptConfirmationError.rejectedByEvidenceGuard(reason)
            default:
                throw ReceiptConfirmationError.rejectedByEvidenceGuard("unexpected_guard_decision")
            }

            // Enforce single stable identity on target: active -> idempotent no-op; tombstone -> never resurrect!
            if let existing = entitlement.logs.first(where: { $0.originKey == pendingFactId }) {
                if existing.deletedAt != nil {
                    throw ReceiptConfirmationError.alreadyUndoneOnTarget(
                        pendingFactId: pendingFactId,
                        targetEntitlementId: targetEntitlementId
                    )
                }
                pendingItems.remove(at: pendingIdx)
                source.pendingFacts = pendingItems
                _ = Self.removeDismissedId(pendingFactId, from: &source, now: now)
                source.updatedAt = now
                try source.update(db)

                return ReceiptMutationResult(
                    entitlement: entitlement,
                    logEntry: existing,
                    remainingBalance: BalanceCalculator.remainingBalance(from: entitlement.logs),
                    wasNoOp: true,
                    undoHandle: ReceiptUndoHandle(
                        sourceId: sourceId,
                        pendingFact: pending,
                        entitlementId: entitlement.id,
                        logEntryId: existing.id,
                        originKey: pendingFactId
                    )
                )
            }

            Self.applyLogEntry(validatedEntry, sourceId: source.id, to: &entitlement, now: now)
            try entitlement.update(db)

            pendingItems.remove(at: pendingIdx)
            source.pendingFacts = pendingItems
            _ = Self.removeDismissedId(pendingFactId, from: &source, now: now)
            source.updatedAt = now
            try source.update(db)

            return ReceiptMutationResult(
                entitlement: entitlement,
                logEntry: validatedEntry,
                remainingBalance: BalanceCalculator.remainingBalance(from: entitlement.logs),
                wasNoOp: false,
                undoHandle: ReceiptUndoHandle(
                    sourceId: sourceId,
                    pendingFact: pending,
                    entitlementId: entitlement.id,
                    logEntryId: validatedEntry.id,
                    originKey: pendingFactId
                )
            )
        }
    }

    /// Atomically dismisses a pending ambiguous receipt from `sources.pending_facts_json`
    /// and records its stable key in `sources.dismissed_fact_ids_json` without mutating any entitlement.
    @discardableResult
    public func dismissEntitlementReceipt(
        sourceId: String,
        pendingFactId: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> PendingFactItem {
        try db.write { db in
            guard var source = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw ReceiptConfirmationError.sourceNotFound(sourceId)
            }
            var items = source.pendingFacts
            guard let idx = items.firstIndex(where: { $0.id == pendingFactId }) else {
                throw ReceiptConfirmationError.pendingFactNotFound(sourceId: sourceId, pendingFactId: pendingFactId)
            }
            let removed = items.remove(at: idx)
            source.pendingFacts = items
            source.dismissedFactIds = Array(Set(source.dismissedFactIds + [pendingFactId])).sorted()
            source.updatedAt = now
            try source.update(db)
            return removed
        }
    }

    /// Targeted entry-scoped undo: soft-deletes ONLY the exact confirmed `EntitlementLogEntry` identified by
    /// `handle.logEntryId` (preserving all unrelated fields, user timestamps, other logs, and sibling pools)
    /// and optionally restores `handle.pendingFact` to `sources.pending_facts_json` atomically.
    @discardableResult
    public func undoEntitlementReceiptConfirmation(
        _ handle: ReceiptUndoHandle,
        restorePendingFact: Bool = true,
        now: String = ISO8601Timestamp.string()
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
                    entitlementId: handle.entitlementId,
                    logEntryId: handle.logEntryId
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
                let allEntitlements = try EntitlementRecord.order(Column("id").asc).fetchAll(db)
                let alreadyQueued = source.pendingFacts.contains(where: { $0.id == pending.id })
                let activeElsewhere = Self.findActiveEffect(for: pending.id, in: allEntitlements) != nil
                if !alreadyQueued && !activeElsewhere {
                    var items = source.pendingFacts
                    items.append(pending)
                    source.pendingFacts = items
                    _ = Self.removeDismissedId(pending.id, from: &source, now: now)
                    source.updatedAt = now
                    try source.update(db)
                    restored = true
                }
            }

            return ReceiptMutationResult(
                entitlement: entitlement,
                logEntry: logs[idx],
                remainingBalance: BalanceCalculator.remainingBalance(from: entitlement.logs),
                wasNoOp: alreadyUndone,
                pendingRestored: restored,
                undoHandle: nil
            )
        }
    }

    // MARK: - Private Atomic Helpers

    private static func validateTargetPool(_ entitlement: EntitlementRecord) throws {
        if entitlement.deletedAt != nil {
            throw ReceiptConfirmationError.entitlementDeleted(entitlement.id)
        }
        guard entitlement.family == .allowancePool else {
            throw ReceiptConfirmationError.incompatibleEntitlementFamily(entitlement.family)
        }
        if entitlement.state == .expired {
            throw ReceiptConfirmationError.entitlementExpired(entitlement.id)
        }
        guard entitlement.state == .available else {
            throw ReceiptConfirmationError.entitlementNotAvailable(entitlement.id, state: entitlement.state)
        }
    }

    private static func applyLogEntry(
        _ entry: EntitlementLogEntry,
        sourceId: String,
        to entitlement: inout EntitlementRecord,
        now: String
    ) {
        entitlement.logs = SyncMergeRules.mergeEntitlementLogs(entitlement.logs, [entry])
        entitlement.sourceIds = Array(Set(entitlement.sourceIds + [sourceId])).sorted()
        entitlement.systemUpdatedAt = max(now, entitlement.systemUpdatedAt)
        entitlement.syncDirty = true
        entitlement.localRevision += 1
    }

    @discardableResult
    private static func removePendingItem(id: String, from source: inout SourceRecord, now: String) -> Bool {
        var items = source.pendingFacts
        let beforeCount = items.count
        items.removeAll { $0.id == id }
        guard items.count != beforeCount else { return false }
        source.pendingFacts = items
        source.updatedAt = now
        return true
    }

    @discardableResult
    private static func removeDismissedId(_ id: String, from source: inout SourceRecord, now: String) -> Bool {
        var ids = source.dismissedFactIds
        let beforeCount = ids.count
        ids.removeAll { $0 == id }
        guard ids.count != beforeCount else { return false }
        source.dismissedFactIds = ids
        source.updatedAt = now
        return true
    }

    /// Finds any prior effect (active preferred over tombstone, scanning all entitlements including deleted rows)
    /// matching the single stable `receiptKey`.
    private static func findPriorEffect(
        for receiptKey: String,
        in entitlements: [EntitlementRecord]
    ) -> (entitlement: EntitlementRecord, entry: EntitlementLogEntry)? {
        if let active = findActiveEffect(for: receiptKey, in: entitlements) {
            return active
        }
        for ent in entitlements {
            if let tombstoned = ent.logs.first(where: { $0.originKey == receiptKey && $0.deletedAt != nil }) {
                return (ent, tombstoned)
            }
        }
        return nil
    }

    private static func findActiveEffect(
        for receiptKey: String,
        in entitlements: [EntitlementRecord]
    ) -> (entitlement: EntitlementRecord, entry: EntitlementLogEntry)? {
        for ent in entitlements {
            if let active = ent.logs.first(where: { $0.originKey == receiptKey && $0.deletedAt == nil }) {
                return (ent, active)
            }
        }
        return nil
    }
}
