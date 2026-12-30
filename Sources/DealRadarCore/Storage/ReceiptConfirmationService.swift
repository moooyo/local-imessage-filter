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
    fileprivate let version: Int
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

public struct ReceiptUndoHandle: Equatable, Hashable, Sendable {
    fileprivate let scope: UUID
    fileprivate let decisionVersion: Int
    public let sourceId: String
    public let pendingFact: PendingFactItem?
    public let entitlementId: String
    public let logEntryId: String
    public let originKey: String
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

    /// Returns all pending ambiguous allowance-pool receipts ordered deterministically by `(received_at DESC, id ASC)`,
    /// recomputing currently eligible allowance pools on load so UI and callers never see stale candidates.
    public func fetchPendingEntitlementReceipts() throws -> [PendingEntitlementReceipt] {
        try db.read { db in
            let sources = try ReceiptFact.pendingSources(in: db)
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
                undoScope: undoScope, in: db
            )
        }
    }

    @discardableResult
    static func ingestEntitlementReceipt(
        _ fact: FactReadItem,
        sourceId: String,
        now: String,
        allowReprocessDismissed: Bool = false,
        undoScope: UUID, in db: Database
    ) throws -> ReceiptIngestOutcome {
        guard let source = try SourceRecord.fetchOne(db, key: sourceId) else {
            throw ReceiptConfirmationError.sourceNotFound(sourceId)
        }
        guard fact.category.isPoolReceipt else {
            throw ReceiptConfirmationError.unsupportedFactCategory(fact.category)
        }

        let canonicalIssuer: String
        let validatedEntry: EntitlementLogEntry
        var evidence = EvidenceGuard.ResolvedFact(fact, source: source)
        let priorFact: ReceiptFact?
        do { priorFact = try ReceiptFact.previous(evidence, in: db) }
        catch WriteConflict.stale("ambiguous_evidence") {
            // A summary spanning previously recorded uses cannot be a new debit.
            return .rejected(reason: "ambiguous_evidence")
        }
        if let priorFact { evidence.key = priorFact.id }
        switch EvidenceGuard.validate(evidence, match: .unresolved([])) {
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

        if let priorFact {
            if priorFact.decision == .dismissed && !allowReprocessDismissed { return .rejected(reason: "receipt_dismissed") }
            if let id = priorFact.entitlementIDs.first, let pool = try EntitlementRecord.fetchOne(db, key: id),
               let entry = pool.logs.first(where: { $0.originKey == receiptKey }) {
                return .alreadyHandled(entitlementId: id, isTombstoned: entry.deletedAt != nil)
            }
            if priorFact.decision == .retired { return .rejected(reason: "receipt_retired") }
            if priorFact.decision == .pending {
                // Only an unlocated pending stub with no prior execution or manual selection may re-route
                // when newly located multi-action evidence arrives; version is strictly a stale-op guard.
                let canUpgradeUnlocatedPending = priorFact.evidenceOffset == nil
                    && evidence.offset != nil
                    && priorFact.entitlementIDs.isEmpty
                    && priorFact.logID == nil
                    && priorFact.review.selections.isEmpty
                if !canUpgradeUnlocatedPending {
                    var cache: [String: (pools: [EntitlementRecord], holdings: [HoldingRecord])] = [:]
                    let refreshed = try Self.refreshedPendingPoolItem(
                        priorFact.review, source: source, cache: &cache, in: db
                    )
                    if refreshed != priorFact.review {
                        var updated = priorFact
                        updated.review = refreshed
                        updated.version += 1
                        try updated.update(db)
                    }
                    return .queuedPending(refreshed)
                }
            }
            if priorFact.decision == .applied { return .rejected(reason: "receipt_effect_unavailable") }
        }
        if let prior = try Self.findPriorEffect(for: receiptKey, in: db) {
            return .alreadyHandled(entitlementId: prior.entitlementId, isTombstoned: prior.isTombstoned)
        }

        let (candidatePools, activeHoldings) = try Self.fetchCurrentCandidatePoolsAndHoldings(
            canonicalIssuer: canonicalIssuer, in: db
        )
        guard !candidatePools.isEmpty else { return .rejected(reason: "no_matching_allowance_pool") }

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

            let createdAt = priorFact?.review.createdAt ?? source.receivedAt
            let review = PendingFactItem(id: receiptKey, fact: fact, createdAt: createdAt)
            var record = priorFact ?? ReceiptFact(source: source, review: review)
            record.review = review
            record.entitlementIDs = [pool.id]
            record.logID = entry.id
            record.decision = .applied
            record.evidenceOffset = evidence.offset
            record.version = (priorFact?.version ?? 0) + 1
            try record.save(db)

            return .applied(Self.mutationResult(
                scope: undoScope, version: record.version, sourceId: source.id, pending: nil, entitlement: pool,
                entry: entry, logs: mergedLogs, originKey: receiptKey, wasNoOp: false
            ))

        case .queueAmbiguousPendingFact(let pending):
            let queuedPending = PendingFactItem(
                id: pending.id,
                fact: pending.fact,
                candidateEntitlementIds: pending.candidateEntitlementIds,
                createdAt: priorFact?.review.createdAt ?? pending.createdAt
            )
            var record = priorFact ?? ReceiptFact(source: source, review: queuedPending)
            record.review = queuedPending
            record.decision = .pending
            record.version = (priorFact?.version ?? 0) + 1
            record.evidenceOffset = evidence.offset
            try record.save(db)
            return .queuedPending(queuedPending)

        case .rejected(let reason):
            return .rejected(reason: reason)
        default:
            return .rejected(reason: "unexpected_guard_decision")
        }
    }

    /// Atomically confirms an ambiguous pending allowance-pool receipt onto `targetEntitlementId`,
    /// writing the deterministic signed `EntitlementLogEntry` under the single stable `pendingFactId` identity
    /// and resolving the corresponding local receipt fact inside one SQLite transaction.
    @discardableResult
    public func confirmEntitlementReceipt(
        sourceId: String, pendingFactId: String, targetEntitlementId: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> ReceiptMutationResult {
        let outcome: Result<ReceiptMutationResult, ReceiptConfirmationError> = try db.write { db in
            guard let source = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw ReceiptConfirmationError.sourceNotFound(sourceId)
            }
            guard var entitlement = try EntitlementRecord.fetchOne(db, key: targetEntitlementId) else {
                throw ReceiptConfirmationError.entitlementNotFound(targetEntitlementId)
            }
            try Self.validateTargetPool(entitlement)

            let targetLogs = entitlement.logs
            let previous = try ReceiptFact.fetchOne(db, key: pendingFactId)
            guard previous?.sourceID == sourceId else {
                throw ReceiptConfirmationError.pendingFactNotFound(sourceId: sourceId, pendingFactId: pendingFactId)
            }
            guard var record = previous, record.decision == .pending else {
                if let existing = targetLogs.first(where: { $0.originKey == pendingFactId }) {
                    guard existing.deletedAt == nil else {
                        throw ReceiptConfirmationError.alreadyUndoneOnTarget(
                            pendingFactId: pendingFactId, targetEntitlementId: targetEntitlementId
                        )
                    }
                    return .success(Self.mutationResult(
                        scope: undoScope, version: previous?.version ?? 0, sourceId: sourceId, pending: nil, entitlement: entitlement,
                        entry: existing, logs: targetLogs, originKey: pendingFactId, wasNoOp: true
                    ))
                }
                if let existingID = try Self.findPriorEffect(
                    for: pendingFactId, excluding: targetEntitlementId, activeOnly: true, in: db
                )?.entitlementId {
                    throw ReceiptConfirmationError.alreadyConfirmedOnAnotherEntitlement(
                        pendingFactId: pendingFactId, existingEntitlementId: existingID
                    )
                }
                throw ReceiptConfirmationError.pendingFactNotFound(sourceId: sourceId, pendingFactId: pendingFactId)
            }

            let pending = record.review
            guard pending.isAmbiguousEntitlementPoolReceipt else {
                throw ReceiptConfirmationError.unsupportedFactCategory(pending.fact.category)
            }

            let expectedIssuer = IssuerRegistry.canonicalName(for: pending.fact.issuer)
            let actualIssuer = IssuerRegistry.canonicalName(for: entitlement.issuer)
            guard expectedIssuer == actualIssuer else {
                throw ReceiptConfirmationError.issuerMismatch(expected: expectedIssuer, actual: actualIssuer)
            }
            if let existingID = try Self.findPriorEffect(
                for: pendingFactId, excluding: targetEntitlementId, activeOnly: true, in: db
            )?.entitlementId {
                throw ReceiptConfirmationError.alreadyConfirmedOnAnotherEntitlement(
                    pendingFactId: pendingFactId, existingEntitlementId: existingID
                )
            }

            // Re-validate fact invariants against fresh source/pool state (explicit confirm resolves conflicts).
            let canonicalIssuer: String
            let validatedEntry: EntitlementLogEntry
            var evidence = EvidenceGuard.ResolvedFact(pending.fact, source: source)
            evidence.key = record.id
            switch EvidenceGuard.validate(evidence, match: .unresolved([])) {
            case .appendEntitlementLog(_, let issuer, let entry):
                canonicalIssuer = issuer
                validatedEntry = entry
            case .rejected(let reason):
                throw ReceiptConfirmationError.rejectedByEvidenceGuard(reason)
            default:
                throw ReceiptConfirmationError.rejectedByEvidenceGuard("unexpected_guard_decision")
            }

            // Reuse current pool eligibility resolution so unbound/ineligible pools are rejected and
            // candidates stay refreshed, while genuine multi-pool conflicts remain manually resolvable.
            let anchor = validatedEntry.sourceBlock ?? pending.fact.src.trimmingCharacters(in: .whitespacesAndNewlines)
            let (candidatePools, activeHoldings) = try Self.fetchCurrentCandidatePoolsAndHoldings(
                canonicalIssuer: canonicalIssuer, in: db
            )
            let currentCandidateIDs = EvidenceGuard.resolveAllowancePoolCandidates(
                for: pending.fact,
                source: source,
                anchor: anchor,
                candidateEntitlements: candidatePools,
                holdings: activeHoldings
            ).map(\.id)

            let refreshedPending = PendingFactItem(id: pending.id, fact: pending.fact,
                candidateEntitlementIds: currentCandidateIDs, createdAt: pending.createdAt)

            guard currentCandidateIDs.contains(targetEntitlementId) else {
                if refreshedPending != pending {
                    record.review = refreshedPending
                    record.version += 1
                    try record.update(db)
                }
                if currentCandidateIDs.isEmpty {
                    return .failure(.rejectedByEvidenceGuard("no_matching_allowance_pool"))
                }
                return .failure(.targetNotInCandidates(targetId: targetEntitlementId, candidateIds: currentCandidateIDs))
            }

            guard EvidenceGuard.poolAcceptsUnit(validatedEntry.unit, pool: entitlement) else {
                throw ReceiptConfirmationError.rejectedByEvidenceGuard("no_matching_allowance_pool")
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

            record.review = refreshedPending
            record.entitlementIDs = [entitlement.id]
            record.logID = resultEntry.id
            try record.transition(to: .applied, in: db)
            try db.execute(sql: "UPDATE sources SET updated_at = ? WHERE id = ?", arguments: [now, source.id])

            return .success(Self.mutationResult(
                scope: undoScope, version: record.version, sourceId: sourceId, pending: refreshedPending, entitlement: entitlement,
                entry: resultEntry, logs: resultLogs, originKey: pendingFactId, wasNoOp: wasNoOp
            ))
        }
        return try outcome.get()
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
        guard !pending.isAmbiguousEntitlementPoolReceipt, pending.fact.category != .communityReport else {
            throw ReceiptConfirmationError.unsupportedFactCategory(pending.fact.category)
        }
        let reviewed = try dismiss(sourceId: sourceId, id: pending.id, campaign: pending, now: now)
        return CampaignDismissalUndo(scope: undoScope, sourceId: sourceId, revision: reviewed.revision, version: reviewed.version, pending: pending)
    }

    // Both queues persist the decision on the source. Neither path applies a business effect.
    private func dismiss(
        sourceId: String, id: String, campaign: PendingFactItem?, now: String
    ) throws -> (pending: PendingFactItem, revision: Int, version: Int) {
        try db.write { db in
            guard let source = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw ReceiptConfirmationError.sourceNotFound(sourceId)
            }
            guard var record = try ReceiptFact.fetchOne(db, key: id), record.sourceID == sourceId,
                  record.decision == .pending else {
                throw ReceiptConfirmationError.pendingFactNotFound(sourceId: sourceId, pendingFactId: id)
            }
            let item = record.review
            guard item.isAmbiguousEntitlementPoolReceipt == (campaign == nil) else {
                throw ReceiptConfirmationError.unsupportedFactCategory(item.fact.category)
            }
            if let campaign, item != campaign { throw WriteConflict.stale("receipt") }
            try record.transition(to: .dismissed, in: db)
            return (item, source.revision, record.version)
        }
    }

    public func undoCampaignDismissal(_ undo: CampaignDismissalUndo, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            let id = undo.pending.id
            guard undo.scope == undoScope, let source = try SourceRecord.fetchOne(db, key: undo.sourceId),
                  source.revision == undo.revision, var record = try ReceiptFact.fetchOne(db, key: id),
                  record.sourceID == source.id, record.decision == .dismissed, record.version == undo.version
            else { throw WriteConflict.stale("receipt") }
            try record.transition(to: .pending, in: db)
        }
    }

    /// Bulk-dismisses stale pending receipts whose observed timestamp is older than `days` before `now`
    /// using a single LEFT JOIN + batched narrow UPDATE (no N+1 full `SourceRecord` loads).
    @discardableResult
    public func dismissPendingReceiptsOlderThan(
        days: Int = 30,
        now: Date = Date()
    ) throws -> Int {
        let cutoff = now.addingTimeInterval(-Double(max(1, days)) * 86_400)
        return try db.write { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT rf.id, COALESCE(s.received_at, json_extract(rf.review_json, '$.createdAt')) AS observed_at
                    FROM receipt_facts rf
                    LEFT JOIN sources s ON s.id = rf.source_id
                    WHERE rf.decision = ?
                """,
                arguments: [ReceiptFact.Decision.pending.rawValue]
            )
            var expiredIDs: [String] = []
            for row in rows {
                guard let id: String = row["id"],
                      let rawDate: String = row["observed_at"],
                      let ts = ISO8601Timestamp.date(from: rawDate),
                      ts < cutoff else { continue }
                expiredIDs.append(id)
            }
            guard !expiredIDs.isEmpty else { return 0 }
            let chunkSize = 400
            var dismissedCount = 0
            for start in stride(from: 0, to: expiredIDs.count, by: chunkSize) {
                let chunk = Array(expiredIDs[start..<min(start + chunkSize, expiredIDs.count)])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                var args: [any DatabaseValueConvertible] = [ReceiptFact.Decision.dismissed.rawValue]
                args.append(contentsOf: chunk)
                try db.execute(
                    sql: """
                        UPDATE receipt_facts
                        SET decision = ?, version = version + 1
                        WHERE decision = 'pending' AND id IN (\(placeholders))
                    """,
                    arguments: StatementArguments(args)
                )
                dismissedCount += db.changesCount
            }
            return dismissedCount
        }
    }

    /// Targeted entry-scoped undo: soft-deletes ONLY the exact confirmed `EntitlementLogEntry` identified by
    /// `handle.logEntryId` (preserving all unrelated fields, user timestamps, other logs, and sibling pools)
    /// and optionally restores the pending decision atomically.
    @discardableResult
    public func undoEntitlementReceiptConfirmation(
        _ handle: ReceiptUndoHandle, restorePendingFact: Bool = true, now: String = ISO8601Timestamp.string()
    ) throws -> ReceiptMutationResult {
        try db.write { db in
            guard handle.scope == undoScope else { throw WriteConflict.stale("receipt") }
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
            var restored = false
            if !alreadyUndone {
                guard var record = try ReceiptFact.fetchOne(db, key: handle.originKey),
                      record.sourceID == handle.sourceId, record.decision == .applied,
                      record.version == handle.decisionVersion, record.entitlementIDs == [handle.entitlementId]
                else { throw WriteConflict.stale("receipt") }
                logs[idx].deletedAt = now
                entitlement.logs = logs
                if entitlement.usesRollingBatches {
                    let asOf = Self.rollingSyncDay(entryEffectiveAt: logs[idx].effectiveAt, now: now)
                    WalletRepository.syncRollingPoolExpiry(&entitlement, asOf: asOf)
                }
                try entitlement.update(db)

                if restorePendingFact, let pending = handle.pendingFact,
                   !logs.contains(where: { $0.originKey == pending.id && $0.deletedAt == nil }),
                   try Self.findPriorEffect(
                       for: pending.id, excluding: handle.entitlementId, activeOnly: true, in: db
                   ) == nil {
                    record.review = pending
                    restored = true
                }
                // Keep the reference to the tombstoned effect for replay, not an active decision.
                try record.transition(to: restored ? .pending : .retired, in: db)
                try db.execute(sql: "UPDATE sources SET updated_at = ? WHERE id = ?", arguments: [now, handle.sourceId])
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
        scope: UUID, version: Int, sourceId: String, pending: PendingFactItem?, entitlement: EntitlementRecord,
        entry: EntitlementLogEntry, logs: [EntitlementLogEntry], originKey: String, wasNoOp: Bool
    ) -> ReceiptMutationResult {
        ReceiptMutationResult(
            entitlement: entitlement, logEntry: entry,
            remainingBalance: BalanceCalculator.remainingBalance(from: logs), wasNoOp: wasNoOp,
            undoHandle: wasNoOp ? nil : ReceiptUndoHandle(
                scope: scope, decisionVersion: version, sourceId: sourceId, pendingFact: pending, entitlementId: entitlement.id,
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

    private static func rollingSyncDay(entryEffectiveAt: String, now: String) -> CivilDate {
        ISO8601Timestamp.civilDate(from: now)
            ?? ISO8601Timestamp.civilDate(from: entryEffectiveAt)
            ?? CalendarPlanner.civilDate(of: Date(), in: ISO8601Timestamp.shanghaiTimeZone)
    }

    @discardableResult
    private static func applyLogEntry(
        _ entry: EntitlementLogEntry, sourceId: String, to entitlement: inout EntitlementRecord,
        existingLogs: [EntitlementLogEntry]? = nil, now: String
    ) -> [EntitlementLogEntry] {
        let merged = LocalMerge.mergeEntitlementLogs(existingLogs ?? entitlement.logs, [entry])
        entitlement.logs = merged
        entitlement.sourceIds = Array(Set(entitlement.sourceIds + [sourceId])).sorted()
        if entitlement.usesRollingBatches {
            let asOf = rollingSyncDay(entryEffectiveAt: entry.effectiveAt, now: now)
            WalletRepository.syncRollingPoolExpiry(&entitlement, asOf: asOf)
        }
        return merged
    }

    /// Recomputes live eligible allowance-pool candidates for pending pool `ReceiptFact` rows.
    static func refreshPendingPoolReviews(
        _ facts: inout [ReceiptFact],
        sources loaded: [SourceRecord]? = nil,
        activeEntitlements: [EntitlementRecord]? = nil,
        activeHoldings: [HoldingRecord]? = nil,
        in db: Database
    ) throws {
        let pendingPoolIndices = facts.indices.filter {
            facts[$0].decision == .pending && facts[$0].review.isAmbiguousEntitlementPoolReceipt
        }
        guard !pendingPoolIndices.isEmpty else { return }
        let sourceIDs = Array(Set(pendingPoolIndices.map { facts[$0].sourceID }))
        let records = try loaded ?? SourceRecord.filter(keys: sourceIDs).fetchAll(db)
        let sources = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        var cache: [String: (pools: [EntitlementRecord], holdings: [HoldingRecord])] = [:]
        if let activeEntitlements, let activeHoldings {
            let holdingsByID = Dictionary(uniqueKeysWithValues: activeHoldings.filter(\.active).map { ($0.id, $0) })
            let poolsByIssuer = Dictionary(
                grouping: activeEntitlements
                    .filter { $0.deletedAt == nil && $0.state == .available && $0.family == .allowancePool }
                    .sorted { $0.id < $1.id },
                by: \.canonicalIssuer
            )
            for idx in pendingPoolIndices {
                guard let source = sources[facts[idx].sourceID] else { continue }
                let canonicalIssuer = IssuerRegistry.canonicalName(for: facts[idx].review.fact.issuer)
                let (pools, holdings): ([EntitlementRecord], [HoldingRecord])
                if let cached = cache[canonicalIssuer] {
                    (pools, holdings) = cached
                } else {
                    let issuerPools = poolsByIssuer[canonicalIssuer] ?? []
                    let linkedIds = Set(issuerPools.flatMap(\.linkedHoldingIds))
                    let issuerHoldings = linkedIds.compactMap { holdingsByID[$0] }
                    let entry = (issuerPools, issuerHoldings)
                    cache[canonicalIssuer] = entry
                    (pools, holdings) = entry
                }
                let anchor = facts[idx].review.fact.src.trimmingCharacters(in: .whitespacesAndNewlines)
                var updated = facts[idx].review
                updated.candidateEntitlementIds = EvidenceGuard.resolveAllowancePoolCandidates(
                    for: updated.fact, source: source, anchor: anchor, candidateEntitlements: pools, holdings: holdings
                ).map(\.id)
                facts[idx].review = updated
            }
            return
        }
        for idx in pendingPoolIndices {
            guard let source = sources[facts[idx].sourceID] else { continue }
            facts[idx].review = try refreshedPendingPoolItem(facts[idx].review, source: source, cache: &cache, in: db)
        }
    }

    private static func refreshedPendingPoolItem(
        _ item: PendingFactItem,
        source: SourceRecord,
        cache: inout [String: (pools: [EntitlementRecord], holdings: [HoldingRecord])],
        in db: Database
    ) throws -> PendingFactItem {
        let canonicalIssuer = IssuerRegistry.canonicalName(for: item.fact.issuer)
        let (candidatePools, activeHoldings): ([EntitlementRecord], [HoldingRecord])
        if let cached = cache[canonicalIssuer] {
            (candidatePools, activeHoldings) = cached
        } else {
            let fetched = try fetchCurrentCandidatePoolsAndHoldings(canonicalIssuer: canonicalIssuer, in: db)
            cache[canonicalIssuer] = fetched
            (candidatePools, activeHoldings) = fetched
        }
        let anchor = item.fact.src.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = item
        result.candidateEntitlementIds = EvidenceGuard.resolveAllowancePoolCandidates(
            for: item.fact, source: source, anchor: anchor, candidateEntitlements: candidatePools, holdings: activeHoldings
        ).map(\.id)
        return result
    }

    private static func fetchCurrentCandidatePoolsAndHoldings(
        canonicalIssuer: String,
        in db: Database
    ) throws -> (pools: [EntitlementRecord], holdings: [HoldingRecord]) {
        guard !canonicalIssuer.isEmpty else { return ([], []) }
        let candidatePools = try EntitlementRecord
            .filter(
                Column("deleted_at") == nil
                    && Column("state") == EntitlementState.available.rawValue
                    && Column("family") == WalletFamily.allowancePool.rawValue
                    && Column("canonical_issuer") == canonicalIssuer
            )
            .order(Column("id").asc)
            .fetchAll(db)
        let linkedIds = Set(candidatePools.flatMap(\.linkedHoldingIds))
        guard !linkedIds.isEmpty else { return (candidatePools, []) }
        let holdings = try HoldingRecord.filter(keys: Array(linkedIds)).filter(Column("active") == true).fetchAll(db)
        return (candidatePools, holdings)
    }

    /// Extracts the trailing ASCII hex fingerprint (`:<16-hex>"`) from a deterministic `receiptKey`
    /// so SQLite `instr()` skips `json_each()` on unrelated pools without allocating a JSON encoder;
    /// returns `""` to bypass the pre-filter for non-standard keys.
    private static func jsonFingerprintNeedle(for receiptKey: String) -> String {
        guard let colon = receiptKey.lastIndex(of: ":") else { return "" }
        let suffix = receiptKey[receiptKey.index(after: colon)...]
        guard suffix.count == 16, suffix.allSatisfy(\.isHexDigit) else { return "" }
        return ":\(suffix)\""
    }

    /// Finds any prior effect across all allowance pools (including soft-deleted/other-issuer rows),
    /// ordering active entries before tombstones so active-only callers can simply check `!isTombstoned`.
    private static func findPriorEffect(
        for receiptKey: String,
        excluding excludedEntitlementId: String? = nil,
        activeOnly: Bool = false,
        in db: Database
    ) throws -> (entitlementId: String, isTombstoned: Bool)? {
        let needle = jsonFingerprintNeedle(for: receiptKey)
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
                  AND (? = '' OR instr(e.logs_json, ?) > 0 OR instr(e.logs_json, '\\u') > 0)
                  AND json_extract(log.value, '$.originKey') = ?
                  AND (? = 0 OR json_extract(log.value, '$.deletedAt') IS NULL)
                ORDER BY is_tombstoned ASC, e.id ASC
                LIMIT 1
            """,
            arguments: [
                WalletFamily.allowancePool.rawValue,
                excludedEntitlementId,
                excludedEntitlementId,
                needle,
                needle,
                receiptKey,
                activeOnly ? 1 : 0,
            ]
        ) else {
            return nil
        }
        return (row["id"], (row["is_tombstoned"] as Int) != 0)
    }
}
