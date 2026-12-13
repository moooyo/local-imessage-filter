import Foundation
import GRDB

public enum DealRepositoryError: Error, LocalizedError, Equatable {
    case dealNotFound(UUID)
    case eventNotFound(UUID)
    case matchNotFound(UUID)
    case notACampaign(UUID)

    public var errorDescription: String? {
        switch self {
        case .dealNotFound(let id): "Deal not found: \(id.uuidString)"
        case .eventNotFound(let id): "Progress event not found: \(id.uuidString)"
        case .matchNotFound(let id): "Transaction match not found: \(id.uuidString)"
        case .notACampaign(let id): "Deal is not a campaign: \(id.uuidString)"
        }
    }
}

/// Single cross-platform persistence chokepoint (`actor`) for macOS and iOS.
/// Owns all GRDB writes, transactional HLC ticking, CRDT progress ledger mutations,
/// durable outbox persistence, local wallet/transaction tables, AI calibration feedback,
/// and post-commit `AsyncStream<RepositoryChange>` fan-out.
public actor DealRepository {
    public nonisolated let container: DatabaseContainer
    public nonisolated let dbPool: DatabasePool
    public nonisolated let attachments: AttachmentStore
    public nonisolated let nodeID: String

    private let continuationsLock = NSLock()
    private nonisolated(unsafe) var changeContinuations: [UUID: AsyncStream<RepositoryChange>.Continuation] = [:]

    private static let hlcLastKey = "hlc_last"
    private static let nodeIDKey = "sync_node_id"
    private static let settingsKey = "app_settings"
    private static let lastMessageRowIDKey = "last_message_rowid"
    private static let lastTransactionRowIDKey = "last_transaction_rowid"
    private static let syncEngineStateKey = "ck_sync_engine_state"

    public nonisolated var databaseURL: URL { container.databaseURL }
    public nonisolated var attachmentsDirectoryURL: URL { container.attachmentsDirectoryURL }

    public nonisolated var fileSizeBytes: Int64 {
        let fm = FileManager.default
        let base = (try? fm.attributesOfItem(atPath: databaseURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let wal = (try? fm.attributesOfItem(atPath: databaseURL.path + "-wal")[.size] as? NSNumber)?.int64Value ?? 0
        return base + wal
    }

    public init(container: DatabaseContainer) throws {
        self.container = container
        self.dbPool = container.dbPool
        self.attachments = container.attachments
        self.nodeID = try Self.loadOrCreateNodeID(in: container.dbPool)
    }

    public init(databaseURL: URL? = nil, attachmentsDirectoryURL: URL? = nil) throws {
        let container = try DatabaseContainer(
            databaseURL: databaseURL,
            attachmentsDirectoryURL: attachmentsDirectoryURL
        )
        try self.init(container: container)
    }

    // MARK: - Post-Commit Change Stream (Synchronous Zero-Race Registration)

    public nonisolated func changes() -> AsyncStream<RepositoryChange> {
        let token = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(256)) { continuation in
            continuationsLock.withLock {
                changeContinuations[token] = continuation
            }
            continuation.onTermination = { [weak self] _ in
                self?.removeContinuation(token)
            }
        }
    }

    private nonisolated func removeContinuation(_ token: UUID) {
        continuationsLock.withLock {
            _ = changeContinuations.removeValue(forKey: token)
        }
    }

    internal nonisolated func broadcast(_ change: RepositoryChange) {
        let active = continuationsLock.withLock { Array(changeContinuations.values) }
        for continuation in active {
            continuation.yield(change)
        }
    }

    // MARK: - Transactional HLC Helpers

    private static func loadOrCreateNodeID(in pool: DatabasePool) throws -> String {
        try pool.write { db in
            if let existing = try KVStoreRow.filter(KVStoreRow.CodingKeys.key == nodeIDKey).fetchOne(db),
               let str = String(data: existing.value, encoding: .utf8),
               !str.isEmpty {
                return str
            }
            let generated = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
            try KVStoreRow(key: nodeIDKey, value: Data(generated.utf8)).save(db)
            return generated
        }
    }

    internal static func tickHLC(
        in db: Database,
        nodeID: String,
        remoteHint: HybridLogicalClock? = nil,
        now: Date = Date()
    ) throws -> HybridLogicalClock {
        let stored: HybridLogicalClock? = try KVStoreRow
            .filter(KVStoreRow.CodingKeys.key == hlcLastKey)
            .fetchOne(db)
            .flatMap { String(data: $0.value, encoding: .utf8) }
            .flatMap(HybridLogicalClock.parse)

        let next: HybridLogicalClock
        if let remoteHint {
            next = HybridLogicalClock.receive(local: stored, remote: remoteHint, now: now, nodeID: nodeID)
        } else {
            next = HybridLogicalClock.tick(previous: stored, now: now, nodeID: nodeID)
        }
        try KVStoreRow(key: hlcLastKey, value: Data(next.encodedString.utf8), updatedAt: now).save(db)
        return next
    }

    /// Reads the latest persisted HLC clock (useful for concurrency & rollback tests).
    public func currentHLC() async throws -> HybridLogicalClock? {
        try await dbPool.read { db in
            try KVStoreRow
                .filter(KVStoreRow.CodingKeys.key == Self.hlcLastKey)
                .fetchOne(db)
                .flatMap { String(data: $0.value, encoding: .utf8) }
                .flatMap(HybridLogicalClock.parse)
        }
    }

    // MARK: - Canonical Deal Write Chokepoints

    /// Upserts a local deal while protecting existing campaign progress ledgers from stale snapshots.
    /// Progress mutations must use `appendProgressDelta`, `appendProgressCheckpoint`,
    /// `setProgressEventExcluded`, or `replaceCheckpointCutoff`.
    @discardableResult
    public func upsertLocalDeal(
        _ deal: DealItem,
        origin: ChangeOrigin = .localUser,
        preserveExistingLedger: Bool = true
    ) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            var updated = deal
            updated.updatedAt = max(updated.updatedAt, now)
            updated.hlcTimestamp = hlc.encodedString
            try DealRelationalMapper.writeDealNormalized(
                updated,
                preserveExistingLedger: preserveExistingLedger,
                hlc: hlc.encodedString,
                markSyncDirty: true,
                in: db
            )
            let hydrated = try DealRelationalMapper.hydrateDeal(id: updated.id, in: db, attachments: attachments) ?? updated
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [result.0.id], origin: origin))
        return result
    }

    /// Persists a batch of deals inside one transaction and emits a single `.dealsUpserted` change event.
    @discardableResult
    public func upsertLocalDealsBatch(
        _ deals: [DealItem],
        origin: ChangeOrigin = .localIngestion
    ) async throws -> [DealItem] {
        guard !deals.isEmpty else { return [] }
        let nodeID = self.nodeID
        let attachments = self.attachments
        let persisted: [DealItem] = try await dbPool.write { db in
            let now = Date()
            var out: [DealItem] = []
            for deal in deals {
                let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
                var updated = deal
                updated.updatedAt = max(updated.updatedAt, now)
                updated.hlcTimestamp = hlc.encodedString
                try DealRelationalMapper.writeDealNormalized(
                    updated,
                    preserveExistingLedger: true,
                    hlc: hlc.encodedString,
                    markSyncDirty: true,
                    in: db
                )
                if let hydrated = try DealRelationalMapper.hydrateDeal(id: updated.id, in: db, attachments: attachments) {
                    out.append(hydrated)
                }
            }
            return out
        }
        broadcast(.dealsUpserted(ids: persisted.map(\.id), origin: origin))
        return persisted
    }

    @discardableResult
    public func transitionLifecycle(
        dealID: UUID,
        to lifecycle: DealLifecycle,
        explicitRestore: Bool = false
    ) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) else {
                throw DealRepositoryError.dealNotFound(dealID)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            let wasDone = deal.isDone
            deal.lifecycle = lifecycle
            deal.lifecycleChangedAt = now
            if explicitRestore || (wasDone && !lifecycle.isTerminalDone) {
                deal.restoreEpoch += 1
            }
            // Derived expiration checks `expire_time < now` for actionable lifecycles; clear a past
            // `expireTime` on explicit restore (preserving `rawTimeText`) so the deal exits Expired.
            if explicitRestore && lifecycle.isActionable, let expire = deal.expireTime, expire < now {
                deal.expireTime = nil
            }
            deal.isRead = true
            deal.userEdited = true
            deal.updatedAt = now
            deal.hlcTimestamp = hlc.encodedString

            // When manually moving a campaign to awaitingPayout/completed below target, record a checkpoint.
            if case .campaign(let cStage) = lifecycle,
               (cStage == .awaitingPayout || cStage == .completed),
               var details = deal.campaign,
               details.effectiveTarget > 0,
               details.currentValue < details.effectiveTarget {
                let cp = CampaignProgressEvent.checkpoint(
                    dealID: dealID,
                    periodKey: details.periodKey,
                    authoritativeValue: details.effectiveTarget,
                    asOf: now,
                    origin: .manualCheckpoint,
                    note: "手动切换至「\(cStage.displayName)」",
                    sourceLabel: "阶段切换",
                    createdAt: now,
                    hlcTimestamp: hlc.encodedString
                )
                details.progressEvents.insert(cp, at: 0)
                details.recomputeDerivedProgress()
                deal.campaign = details
                try DealRelationalMapper.writeDealNormalized(
                    deal,
                    preserveExistingLedger: false,
                    hlc: hlc.encodedString,
                    markSyncDirty: true,
                    in: db
                )
            } else {
                try DealRelationalMapper.writeDealNormalized(
                    deal,
                    preserveExistingLedger: true,
                    hlc: hlc.encodedString,
                    markSyncDirty: true,
                    in: db
                )
            }

            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [dealID], origin: .localUser))
        return result
    }

    @discardableResult
    public func convertOfferKind(
        dealID: UUID,
        to kind: OfferKind
    ) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) else {
                throw DealRepositoryError.dealNotFound(dealID)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            if deal.offerKind != kind {
                let wasDone = deal.isDone
                let wasIgnored = deal.isIgnored
                deal.offerKind = kind
                deal.userEdited = true
                if kind == .campaign {
                    if deal.campaign == nil {
                        deal.campaign = CampaignDetails(rewardDescription: deal.benefitSummary)
                    }
                    deal.lifecycle = .campaign(wasDone ? .completed : (wasIgnored ? .ignored : .inProgress))
                } else {
                    deal.campaign = nil
                    deal.lifecycle = .reward(wasDone ? .redeemed : (wasIgnored ? .ignored : .available))
                }
                deal.lifecycleChangedAt = now
                deal.updatedAt = now
                deal.hlcTimestamp = hlc.encodedString
                try DealRelationalMapper.writeDealNormalized(
                    deal,
                    preserveExistingLedger: true,
                    hlc: hlc.encodedString,
                    markSyncDirty: true,
                    in: db
                )
            }
            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [dealID], origin: .localUser))
        return result
    }

    public func markRead(dealID: UUID) async throws {
        let changed = try await dbPool.write { db -> Bool in
            try db.execute(
                sql: "UPDATE deals SET is_read = 1 WHERE id = ? AND is_read = 0",
                arguments: [dealID.uuidString]
            )
            return db.changesCount > 0
        }
        if changed {
            broadcast(.dealsUpserted(ids: [dealID], origin: .localUser))
        }
    }

    /// Batch-marks the specified deals as read in a single transaction.
    @discardableResult
    public func markAllRead(ids: [UUID]) async throws -> Int {
        guard !ids.isEmpty else { return 0 }
        let updatedIDs = try await dbPool.write { db -> [UUID] in
            var changed: [UUID] = []
            for id in ids {
                try db.execute(
                    sql: "UPDATE deals SET is_read = 1 WHERE id = ? AND is_read = 0",
                    arguments: [id.uuidString]
                )
                if db.changesCount > 0 {
                    changed.append(id)
                }
            }
            return changed
        }
        if !updatedIDs.isEmpty {
            broadcast(.dealsUpserted(ids: updatedIDs, origin: .localUser))
        }
        return updatedIDs.count
    }

    @discardableResult
    public func softDeleteDeals(
        ids: [UUID],
        deletedAt: Date = Date(),
        markSyncDirty: Bool = true,
        origin: ChangeOrigin = .localUser
    ) async throws -> HybridLogicalClock {
        let nodeID = self.nodeID
        let hlc = try await dbPool.write { db -> HybridLogicalClock in
            let next = try Self.tickHLC(in: db, nodeID: nodeID, now: deletedAt)
            for id in ids {
                try db.execute(
                    sql: """
                    UPDATE deals
                    SET is_deleted = 1, deleted_at = ?, updated_at = ?, hlc_timestamp = ?
                    WHERE id = ?
                    """,
                    arguments: [deletedAt.timeIntervalSince1970, deletedAt.timeIntervalSince1970, next.encodedString, id.uuidString]
                )
                try db.execute(
                    sql: """
                    INSERT INTO deal_sync_state (deal_id, sync_dirty) VALUES (?, ?)
                    ON CONFLICT(deal_id) DO UPDATE SET sync_dirty = ?
                    """,
                    arguments: [id.uuidString, markSyncDirty ? 1 : 0, markSyncDirty ? 1 : 0]
                )
            }
            return next
        }
        if !ids.isEmpty {
            broadcast(.dealsSoftDeleted(ids: ids, origin: origin))
        }
        return hlc
    }

    @discardableResult
    public func restoreSoftDeletedDeal(id: UUID) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            guard try DealRow.filter(DealRow.CodingKeys.id == id.uuidString).fetchOne(db) != nil else {
                throw DealRepositoryError.dealNotFound(id)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            try db.execute(
                sql: """
                UPDATE deals
                SET is_deleted = 0, deleted_at = NULL, merged_into_id = NULL,
                    updated_at = ?, hlc_timestamp = ?
                WHERE id = ?
                """,
                arguments: [now.timeIntervalSince1970, hlc.encodedString, id.uuidString]
            )
            try db.execute(
                sql: """
                INSERT INTO deal_sync_state (deal_id, sync_dirty) VALUES (?, 1)
                ON CONFLICT(deal_id) DO UPDATE SET sync_dirty = 1
                """,
                arguments: [id.uuidString]
            )
            guard let hydrated = try DealRelationalMapper.hydrateDeal(id: id, in: db, attachments: attachments) else {
                throw DealRepositoryError.dealNotFound(id)
            }
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [id], origin: .localUser))
        return result
    }

    // MARK: - Event-Sourced Progress Ledger Mutations

    @discardableResult
    public func appendProgressDelta(
        dealID: UUID,
        signedDelta: Double,
        effectiveAt: Date = Date(),
        origin: ProgressEventOrigin = .manualDelta,
        transactionEventID: UUID? = nil,
        note: String = "",
        sourceLabel: String = "",
        changeOrigin: ChangeOrigin = .localUser
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock) {
        let res = try await appendProgressDeltaReturningEvent(
            dealID: dealID,
            signedDelta: signedDelta,
            effectiveAt: effectiveAt,
            origin: origin,
            transactionEventID: transactionEventID,
            note: note,
            sourceLabel: sourceLabel,
            changeOrigin: changeOrigin
        )
        return (res.deal, res.derived, res.hlc)
    }

    /// Appends a signed progress delta and returns the exact newly inserted `CampaignProgressEvent`
    /// so callers (e.g., transaction match binding) never rely on sorted `progressEvents.first`.
    @discardableResult
    public func appendProgressDeltaReturningEvent(
        dealID: UUID,
        signedDelta: Double,
        effectiveAt: Date = Date(),
        origin: ProgressEventOrigin = .manualDelta,
        transactionEventID: UUID? = nil,
        note: String = "",
        sourceLabel: String = "",
        changeOrigin: ChangeOrigin = .localUser
    ) async throws -> (deal: DealItem, derived: DerivedCampaignProgress, event: CampaignProgressEvent, hlc: HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result = try await dbPool.write { db in
            try Self.appendProgressDeltaInTransaction(
                in: db,
                nodeID: nodeID,
                attachments: attachments,
                dealID: dealID,
                signedDelta: signedDelta,
                effectiveAt: effectiveAt,
                origin: origin,
                transactionEventID: transactionEventID,
                note: note,
                sourceLabel: sourceLabel,
                changeOrigin: changeOrigin
            )
        }
        broadcast(.progressUpdated(dealID: dealID, derived: result.derived, origin: changeOrigin))
        return result
    }

    private static func appendProgressDeltaInTransaction(
        in db: Database,
        nodeID: String,
        attachments: AttachmentStore,
        dealID: UUID,
        signedDelta: Double,
        effectiveAt: Date,
        origin: ProgressEventOrigin,
        transactionEventID: UUID?,
        note: String,
        sourceLabel: String,
        changeOrigin: ChangeOrigin
    ) throws -> (deal: DealItem, derived: DerivedCampaignProgress, event: CampaignProgressEvent, hlc: HybridLogicalClock) {
        guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) else {
            throw DealRepositoryError.dealNotFound(dealID)
        }
        let now = Date()
        // Perform inline lazy rollover before appending new delta if recurring period advanced.
        _ = CampaignProgressLedger.rolloverRecurringCampaignIfNeeded(&deal, now: effectiveAt)
        let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)

        var details = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
        let targetPeriodKey = details.recurrence == .oneTime
            ? details.periodKey
            : CampaignCalendar.periodKey(for: details.recurrence, date: effectiveAt, timeZoneID: details.timezoneID)

        let event = CampaignProgressEvent.delta(
            dealID: dealID,
            periodKey: targetPeriodKey,
            signedDelta: signedDelta,
            effectiveAt: effectiveAt,
            origin: origin,
            transactionEventID: transactionEventID,
            note: note,
            sourceLabel: sourceLabel,
            createdAt: now,
            hlcTimestamp: hlc.encodedString
        )
        let eventRow = CampaignProgressEventRow(
            id: event.id,
            dealID: event.dealID,
            periodKey: event.periodKey,
            kind: event.kind.rawValue,
            effectiveAt: event.effectiveAt,
            asOf: nil,
            signedDelta: event.signedDelta,
            authoritativeValue: nil,
            origin: event.origin.rawValue,
            transactionEventID: event.transactionEventID,
            note: event.note,
            sourceLabel: event.sourceLabel,
            isExcluded: false,
            createdAt: event.createdAt,
            hlcTimestamp: event.hlcTimestamp
        )
        try eventRow.insert(db)

        details.progressEvents.insert(event, at: 0)
        let derived = details.recomputeDerivedProgress()
        let currentStage = deal.campaignLifecycle ?? .inProgress
        let nextStage: CampaignLifecycle = {
            if currentStage == .pendingEnrollment && derived.currentValue > 0 {
                return derived.reachedTarget ? .awaitingPayout : .inProgress
            }
            return CampaignProgressLedger.reconcileCampaignLifecycle(current: currentStage, derived: derived)
        }()

        deal.campaign = details
        deal.lifecycle = .campaign(nextStage)
        deal.updatedAt = now
        deal.hlcTimestamp = hlc.encodedString
        deal.userEdited = deal.userEdited || (changeOrigin == .localUser)

        try DealRelationalMapper.writeDealNormalized(
            deal,
            preserveExistingLedger: false,
            hlc: hlc.encodedString,
            markSyncDirty: true,
            in: db
        )
        let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
        return (hydrated, derived, event, hlc)
    }

    @discardableResult
    public func appendProgressCheckpoint(
        dealID: UUID,
        authoritativeValue: Double,
        asOf: Date = Date(),
        origin: ProgressEventOrigin = .manualCheckpoint,
        targetOverride: Double? = nil,
        note: String = "",
        sourceLabel: String = "",
        forceCompleted: Bool = false,
        changeOrigin: ChangeOrigin = .localUser
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, DerivedCampaignProgress, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) else {
                throw DealRepositoryError.dealNotFound(dealID)
            }
            let now = Date()
            _ = CampaignProgressLedger.rolloverRecurringCampaignIfNeeded(&deal, now: now)
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)

            var details = deal.campaign ?? CampaignDetails(rewardDescription: deal.benefitSummary)
            if let targetOverride, targetOverride > 0 {
                details.targetValue = targetOverride
                if details.progressUnit == .checklist {
                    details.progressUnit = .cny
                }
            }

            let clamped = max(0, authoritativeValue)
            let resolvedValue = (forceCompleted && details.effectiveTarget > 0 && clamped < details.effectiveTarget)
                ? details.effectiveTarget
                : clamped

            let checkpoint = CampaignProgressEvent.checkpoint(
                dealID: dealID,
                periodKey: details.periodKey,
                authoritativeValue: resolvedValue,
                asOf: asOf,
                origin: origin,
                note: note,
                sourceLabel: sourceLabel,
                createdAt: now,
                hlcTimestamp: hlc.encodedString
            )
            let evRow = CampaignProgressEventRow(
                id: checkpoint.id,
                dealID: checkpoint.dealID,
                periodKey: checkpoint.periodKey,
                kind: checkpoint.kind.rawValue,
                effectiveAt: checkpoint.effectiveAt,
                asOf: checkpoint.asOf,
                signedDelta: nil,
                authoritativeValue: checkpoint.authoritativeValue,
                origin: checkpoint.origin.rawValue,
                transactionEventID: nil,
                note: checkpoint.note,
                sourceLabel: checkpoint.sourceLabel,
                isExcluded: false,
                createdAt: checkpoint.createdAt,
                hlcTimestamp: checkpoint.hlcTimestamp
            )
            try evRow.insert(db)

            details.progressEvents.insert(checkpoint, at: 0)
            let derived = details.recomputeDerivedProgress()
            try Self.reconcilePendingTransactionMatchesCutoff(
                in: db,
                dealID: dealID,
                periodKey: details.periodKey,
                activeCutoff: derived.verifiedAsOf,
                now: now
            )
            let currentStage = deal.campaignLifecycle ?? .inProgress
            let reached = forceCompleted || derived.reachedTarget
            let nextStage: CampaignLifecycle
            if reached && (currentStage == .pendingEnrollment || currentStage == .inProgress) {
                nextStage = .awaitingPayout
            } else if !reached && currentStage == .pendingEnrollment && derived.currentValue > 0 {
                nextStage = .inProgress
            } else {
                nextStage = CampaignProgressLedger.reconcileCampaignLifecycle(current: currentStage, derived: derived)
            }

            deal.campaign = details
            deal.lifecycle = .campaign(nextStage)
            deal.updatedAt = now
            deal.hlcTimestamp = hlc.encodedString
            deal.userEdited = true

            try DealRelationalMapper.writeDealNormalized(
                deal,
                preserveExistingLedger: false,
                hlc: hlc.encodedString,
                markSyncDirty: true,
                in: db
            )
            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, derived, hlc)
        }
        broadcast(.progressUpdated(dealID: dealID, derived: result.1, origin: changeOrigin))
        return result
    }

    @discardableResult
    public func setProgressEventExcluded(
        dealID: UUID,
        eventID: UUID,
        isExcluded: Bool
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, DerivedCampaignProgress, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments),
                  var details = deal.campaign,
                  let evIdx = details.progressEvents.firstIndex(where: { $0.id == eventID }) else {
                throw DealRepositoryError.eventNotFound(eventID)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)

            try db.execute(
                sql: """
                UPDATE campaign_progress_events
                SET is_excluded = ?, hlc_timestamp = ?
                WHERE id = ? AND deal_id = ?
                """,
                arguments: [isExcluded ? 1 : 0, hlc.encodedString, eventID.uuidString, dealID.uuidString]
            )

            if details.progressEvents[evIdx].transactionEventID != nil {
                try db.execute(
                    sql: """
                    UPDATE transaction_matches
                    SET status = ?, updated_at = ?
                    WHERE progress_event_id = ?
                    """,
                    arguments: [isExcluded ? "reverted" : "applied", now.timeIntervalSince1970, eventID.uuidString]
                )
            }

            details.progressEvents[evIdx].isExcluded = isExcluded
            details.progressEvents[evIdx].hlcTimestamp = hlc.encodedString
            let derived = details.recomputeDerivedProgress()
            if details.progressEvents[evIdx].kind == .checkpoint {
                try Self.reconcilePendingTransactionMatchesCutoff(
                    in: db,
                    dealID: dealID,
                    periodKey: details.periodKey,
                    activeCutoff: derived.verifiedAsOf,
                    now: now
                )
            }
            let nextStage = CampaignProgressLedger.reconcileCampaignLifecycle(
                current: deal.campaignLifecycle ?? .inProgress,
                derived: derived
            )

            deal.campaign = details
            deal.lifecycle = .campaign(nextStage)
            deal.updatedAt = now
            deal.hlcTimestamp = hlc.encodedString

            try DealRelationalMapper.writeDealNormalized(
                deal,
                preserveExistingLedger: false,
                hlc: hlc.encodedString,
                markSyncDirty: true,
                in: db
            )
            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, derived, hlc)
        }
        broadcast(.progressUpdated(dealID: dealID, derived: result.1, origin: .localUser))
        return result
    }

    @discardableResult
    public func replaceCheckpointCutoff(
        dealID: UUID,
        oldEventID: UUID,
        newAsOf: Date
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, DerivedCampaignProgress, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments),
                  var details = deal.campaign else {
                throw DealRepositoryError.dealNotFound(dealID)
            }
            let now = Date()
            let hlcExclude = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            let hlcNew = try Self.tickHLC(in: db, nodeID: nodeID, now: now)

            guard CampaignProgressLedger.replaceCheckpointCutoff(
                events: &details.progressEvents,
                oldEventID: oldEventID,
                newAsOf: newAsOf,
                hlcExclude: hlcExclude.encodedString,
                hlcNew: hlcNew.encodedString,
                now: now
            ) != nil else {
                throw DealRepositoryError.eventNotFound(oldEventID)
            }

            let derived = details.recomputeDerivedProgress()
            try Self.reconcilePendingTransactionMatchesCutoff(
                in: db,
                dealID: dealID,
                periodKey: details.periodKey,
                activeCutoff: derived.verifiedAsOf,
                now: now
            )
            let nextStage = CampaignProgressLedger.reconcileCampaignLifecycle(
                current: deal.campaignLifecycle ?? .inProgress,
                derived: derived
            )
            deal.campaign = details
            deal.lifecycle = .campaign(nextStage)
            deal.updatedAt = now
            deal.hlcTimestamp = hlcNew.encodedString

            try DealRelationalMapper.writeDealNormalized(
                deal,
                preserveExistingLedger: false,
                hlc: hlcNew.encodedString,
                markSyncDirty: true,
                in: db
            )
            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, derived, hlcNew)
        }
        broadcast(.progressUpdated(dealID: dealID, derived: result.1, origin: .localUser))
        return result
    }

    /// Synchronizes `pendingConfirm` <-> `superseded` transaction matches against the active checkpoint cutoff.
    /// Moving a cutoff earlier (e.g., T+1 bank settlement lag) reopens post-cutoff matches for confirmation;
    /// moving it later or adding a newer checkpoint supersedes matches covered by the snapshot.
    private static func reconcilePendingTransactionMatchesCutoff(
        in db: Database,
        dealID: UUID,
        periodKey: String,
        activeCutoff: Date?,
        now: Date
    ) throws {
        let nowEpoch = now.timeIntervalSince1970
        if let cutoff = activeCutoff {
            let cutoffEpoch = cutoff.timeIntervalSince1970
            try db.execute(
                sql: """
                UPDATE transaction_matches
                SET status = 'superseded', updated_at = ?
                WHERE deal_id = ?
                  AND period_key = ?
                  AND status = 'pendingConfirm'
                  AND matched_at <= ?
                """,
                arguments: [nowEpoch, dealID.uuidString, periodKey, cutoffEpoch]
            )
            try db.execute(
                sql: """
                UPDATE transaction_matches
                SET status = 'pendingConfirm', updated_at = ?
                WHERE deal_id = ?
                  AND period_key = ?
                  AND status = 'superseded'
                  AND matched_at > ?
                """,
                arguments: [nowEpoch, dealID.uuidString, periodKey, cutoffEpoch]
            )
        } else {
            try db.execute(
                sql: """
                UPDATE transaction_matches
                SET status = 'pendingConfirm', updated_at = ?
                WHERE deal_id = ?
                  AND period_key = ?
                  AND status = 'superseded'
                """,
                arguments: [nowEpoch, dealID.uuidString, periodKey]
            )
        }
    }

    @discardableResult
    public func advanceCampaignToNextPeriod(
        dealID: UUID,
        earnedValueCNY: Double? = nil,
        earnedSummary: String = "",
        note: String = ""
    ) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            guard var deal = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments),
                  var details = deal.campaign else {
                throw DealRepositoryError.notACampaign(dealID)
            }
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            let summaryText = earnedSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            let cycle = CampaignCycleRecord(
                id: CampaignCalendar.deterministicCycleID(dealID: dealID, periodKey: details.periodKey),
                periodKey: details.periodKey,
                completedAt: now,
                finalValue: details.currentValue,
                targetValue: details.effectiveTarget,
                lifecycleAtClose: deal.campaignLifecycle ?? .inProgress,
                earnedValueCNY: earnedValueCNY.flatMap { $0 > 0 ? $0 : nil },
                earnedSummary: summaryText.isEmpty ? details.rewardDescription : summaryText,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            details.completedCycles.removeAll { $0.periodKey == cycle.periodKey }
            details.completedCycles.insert(cycle, at: 0)

            let nextPeriod = CampaignCalendar.periodKey(for: details.recurrence, date: now, timeZoneID: details.timezoneID)
            details.periodKey = nextPeriod
            let seed = CampaignProgressEvent.checkpoint(
                dealID: dealID,
                periodKey: nextPeriod,
                authoritativeValue: 0,
                asOf: now,
                origin: .cycleSeedCheckpoint,
                note: "已归档 \(cycle.periodKey)，开启新周期 \(nextPeriod)",
                sourceLabel: "周期重置",
                createdAt: now,
                hlcTimestamp: hlc.encodedString
            )
            details.progressEvents.insert(seed, at: 0)
            details.recomputeDerivedProgress()
            deal.campaign = details
            deal.lifecycle = .campaign(.inProgress)
            deal.updatedAt = now
            deal.hlcTimestamp = hlc.encodedString
            deal.userEdited = true

            try DealRelationalMapper.writeDealNormalized(
                deal,
                preserveExistingLedger: false,
                hlc: hlc.encodedString,
                markSyncDirty: true,
                in: db
            )
            let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) ?? deal
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [dealID], origin: .localUser))
        return result
    }

    @discardableResult
    public func deleteCampaignCycle(dealID: UUID, cycleID: UUID) async throws -> (DealItem, HybridLogicalClock) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let result: (DealItem, HybridLogicalClock) = try await dbPool.write { db in
            let now = Date()
            let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
            try db.execute(
                sql: "UPDATE campaign_cycles SET is_deleted = 1, hlc_timestamp = ? WHERE id = ? AND deal_id = ?",
                arguments: [hlc.encodedString, cycleID.uuidString, dealID.uuidString]
            )
            try db.execute(
                sql: "UPDATE deals SET updated_at = ?, hlc_timestamp = ? WHERE id = ?",
                arguments: [now.timeIntervalSince1970, hlc.encodedString, dealID.uuidString]
            )
            try db.execute(
                sql: "UPDATE deal_sync_state SET sync_dirty = 1 WHERE deal_id = ?",
                arguments: [dealID.uuidString]
            )
            guard let hydrated = try DealRelationalMapper.hydrateDeal(id: dealID, in: db, attachments: attachments) else {
                throw DealRepositoryError.dealNotFound(dealID)
            }
            return (hydrated, hlc)
        }
        broadcast(.dealsUpserted(ids: [dealID], origin: .localUser))
        return result
    }

    @discardableResult
    public func rolloverRecurringCampaignsIfNeeded(now: Date = Date()) async throws -> [UUID] {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let rolledIDs: [UUID] = try await dbPool.write { db in
            let candidateRows = try DealRow.fetchAll(
                db,
                sql: """
                SELECT d.*
                FROM deals d
                JOIN campaign_rules cr ON cr.deal_id = d.id
                WHERE d.is_deleted = 0
                  AND d.offer_kind = 'campaign'
                  AND d.lifecycle_state != 'ignored'
                  AND cr.recurrence != 'one_time'
                  AND (d.expire_time IS NULL OR d.expire_time >= ?)
                """,
                arguments: [now.timeIntervalSince1970]
            )
            let hydrated = try DealRelationalMapper.hydrateDeals(rows: candidateRows, in: db, attachments: attachments)
            var changedIDs: [UUID] = []
            for var deal in hydrated {
                if CampaignProgressLedger.rolloverRecurringCampaignIfNeeded(&deal, now: now) {
                    let hlc = try Self.tickHLC(in: db, nodeID: nodeID, now: now)
                    deal.hlcTimestamp = hlc.encodedString
                    try DealRelationalMapper.writeDealNormalized(
                        deal,
                        preserveExistingLedger: false,
                        hlc: hlc.encodedString,
                        markSyncDirty: true,
                        in: db
                    )
                    changedIDs.append(deal.id)
                }
            }
            return changedIDs
        }
        if !rolledIDs.isEmpty {
            broadcast(.dealsUpserted(ids: rolledIDs, origin: .rollover))
        }
        return rolledIDs
    }

    // MARK: - Remote Sync Merge & Cross-Device Dedup

    @discardableResult
    public func applyRemoteDeal(
        _ remote: DealItem,
        systemFields: Data? = nil,
        syncedManifest: Data? = nil
    ) async throws -> (merged: DealItem, needsPushBack: Bool) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let outcome: (merged: DealItem, needsPushBack: Bool) = try await dbPool.write { db in
            if let remoteHLC = remote.hlcTimestamp.flatMap(HybridLogicalClock.parse) {
                _ = try Self.tickHLC(in: db, nodeID: nodeID, remoteHint: remoteHLC)
            }
            let local = try DealRelationalMapper.hydrateDeal(id: remote.id, in: db, attachments: attachments)
            let merged: DealItem
            let needsPushBack: Bool
            if let local {
                merged = SyncMergeService.merge(local: local, remote: remote)
                needsPushBack = Self.differsForSync(merged, remote)
            } else {
                merged = remote
                needsPushBack = false
            }

            let hlcStr: String
            if let existing = merged.hlcTimestamp, !existing.isEmpty {
                hlcStr = existing
            } else {
                hlcStr = try Self.tickHLC(in: db, nodeID: nodeID).encodedString
            }

            try DealRelationalMapper.writeDealNormalized(
                merged,
                preserveExistingLedger: false,
                hlc: hlcStr,
                markSyncDirty: needsPushBack,
                in: db
            )
            // Explicitly set sync_dirty = 0 when clean remote apply (writeDealNormalized preserves existing dirty bit).
            if !needsPushBack {
                try db.execute(
                    sql: "UPDATE deal_sync_state SET sync_dirty = 0 WHERE deal_id = ?",
                    arguments: [merged.id.uuidString]
                )
            }
            if let systemFields {
                try db.execute(
                    sql: "UPDATE deal_sync_state SET ck_system_fields = ? WHERE deal_id = ?",
                    arguments: [systemFields, merged.id.uuidString]
                )
            }
            if let syncedManifest {
                let manifestStr = String(data: syncedManifest, encoding: .utf8)
                try db.execute(
                    sql: "UPDATE deal_sync_state SET last_synced_manifest = ? WHERE deal_id = ?",
                    arguments: [manifestStr, merged.id.uuidString]
                )
            }
            let hydrated = try DealRelationalMapper.hydrateDeal(id: merged.id, in: db, attachments: attachments) ?? merged
            return (hydrated, needsPushBack)
        }
        if outcome.merged.isDeleted {
            broadcast(.dealsSoftDeleted(ids: [outcome.merged.id], origin: .remoteSync))
        } else {
            broadcast(.dealsUpserted(ids: [outcome.merged.id], origin: .remoteSync))
        }
        return outcome
    }

    @discardableResult
    public func applyCrossDeviceDedup(now: Date = Date()) async throws -> [CrossDeviceDedupService.MergeDirective] {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let directives: [CrossDeviceDedupService.MergeDirective] = try await dbPool.write { db in
            let activeRows = try DealRow
                .filter(DealRow.CodingKeys.isDeleted == false)
                .order(DealRow.CodingKeys.id.asc)
                .fetchAll(db)
            let activeDeals = try DealRelationalMapper.hydrateDeals(rows: activeRows, in: db, attachments: attachments)
            let found = CrossDeviceDedupService.findMergeDirectives(in: activeDeals, now: now, nodeID: nodeID)
            for directive in found {
                let winHLC: String
                if let existingHLC = directive.winner.hlcTimestamp {
                    winHLC = existingHLC
                } else {
                    winHLC = try Self.tickHLC(in: db, nodeID: nodeID, now: now).encodedString
                }
                try DealRelationalMapper.writeDealNormalized(
                    directive.winner,
                    preserveExistingLedger: false,
                    hlc: winHLC,
                    markSyncDirty: true,
                    in: db
                )
                let loseHLC = directive.loserTombstone.hlcTimestamp ?? winHLC
                let loserIDStr = directive.loserTombstone.id.uuidString
                let deletedAtEpoch = (directive.loserTombstone.deletedAt ?? now).timeIntervalSince1970
                let updatedAtEpoch = directive.loserTombstone.updatedAt.timeIntervalSince1970
                // Update ONLY tombstone columns on the loser row and clean up any leftover un-reparented
                // child rows still attached to `loserIDStr` (rows already reparented onto `winner.id` are untouched).
                try db.execute(
                    sql: """
                    UPDATE deals
                    SET is_deleted = 1, deleted_at = ?, merged_into_id = ?, updated_at = ?, hlc_timestamp = ?
                    WHERE id = ?
                    """,
                    arguments: [
                        deletedAtEpoch,
                        directive.winner.id.uuidString,
                        updatedAtEpoch,
                        loseHLC,
                        loserIDStr
                    ]
                )
                try db.execute(
                    sql: "UPDATE deal_attachments SET is_deleted = 1 WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: "UPDATE action_entries SET is_deleted = 1, attachment_sha256 = NULL WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: "UPDATE campaign_tiers SET is_deleted = 1 WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: "UPDATE campaign_cycles SET is_deleted = 1 WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: "DELETE FROM campaign_rules WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: "DELETE FROM associated_sources WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                let winnerIDStr = directive.winner.id.uuidString
                // Reparent campaign<->reward links from loser onto winner (skipping self-links & existing pairs).
                try db.execute(
                    sql: """
                    INSERT OR IGNORE INTO deal_links (campaign_deal_id, reward_deal_id, created_at, hlc_timestamp)
                    SELECT ?, reward_deal_id, created_at, hlc_timestamp
                    FROM deal_links
                    WHERE campaign_deal_id = ? AND reward_deal_id != ?
                    """,
                    arguments: [winnerIDStr, loserIDStr, winnerIDStr]
                )
                try db.execute(
                    sql: """
                    INSERT OR IGNORE INTO deal_links (campaign_deal_id, reward_deal_id, created_at, hlc_timestamp)
                    SELECT campaign_deal_id, ?, created_at, hlc_timestamp
                    FROM deal_links
                    WHERE reward_deal_id = ? AND campaign_deal_id != ?
                    """,
                    arguments: [winnerIDStr, loserIDStr, winnerIDStr]
                )
                try db.execute(
                    sql: "DELETE FROM deal_links WHERE campaign_deal_id = ? OR reward_deal_id = ?",
                    arguments: [loserIDStr, loserIDStr]
                )
                // Reparent transaction_matches onto winner (skipping rows that collide on (transaction_id, deal_id, period_key)).
                try db.execute(
                    sql: "UPDATE OR IGNORE transaction_matches SET deal_id = ?, updated_at = ? WHERE deal_id = ?",
                    arguments: [winnerIDStr, now.timeIntervalSince1970, loserIDStr]
                )
                try db.execute(
                    sql: "DELETE FROM transaction_matches WHERE deal_id = ?",
                    arguments: [loserIDStr]
                )
                try db.execute(
                    sql: """
                    INSERT INTO deal_sync_state (deal_id, sync_dirty) VALUES (?, 1)
                    ON CONFLICT(deal_id) DO UPDATE SET sync_dirty = 1
                    """,
                    arguments: [loserIDStr]
                )
            }
            return found
        }
        if !directives.isEmpty {
            broadcast(.dealsUpserted(ids: directives.map(\.winner.id), origin: .maintenance))
            broadcast(.dealsSoftDeleted(ids: directives.map(\.loserTombstone.id), origin: .maintenance))
        }
        return directives
    }

    public func resolveCanonicalDealID(for id: UUID) async -> UUID {
        (try? await dbPool.read { db in
            CrossDeviceDedupService.resolveCanonicalID(for: id) { current in
                guard let targetStr = try? String.fetchOne(
                    db,
                    sql: "SELECT merged_into_id FROM deals WHERE id = ? AND merged_into_id IS NOT NULL",
                    arguments: [current.uuidString]
                ) else {
                    return nil
                }
                return UUID(uuidString: targetStr)
            }
        }) ?? id
    }

    private static func differsForSync(_ a: DealItem, _ b: DealItem) -> Bool {
        func normalized(_ d: DealItem) -> DealItem {
            var copy = d
            copy.discoveredAt = CampaignProgressEvent.truncateToWholeSecond(d.discoveredAt)
            copy.updatedAt = CampaignProgressEvent.truncateToWholeSecond(d.updatedAt)
            copy.deletedAt = d.deletedAt.map(CampaignProgressEvent.truncateToWholeSecond)
            copy.lifecycleChangedAt = d.lifecycleChangedAt.map(CampaignProgressEvent.truncateToWholeSecond)
            copy.startTime = d.startTime.map(CampaignProgressEvent.truncateToWholeSecond)
            copy.expireTime = d.expireTime.map(CampaignProgressEvent.truncateToWholeSecond)
            copy.imageFilePaths = d.imageFilePaths.map(DealRelationalMapper.portableAttachmentKey(from:))
            return copy
        }
        return normalized(a) != normalized(b)
    }

    // MARK: - Sync State & Durable Outbox

    public func loadDirtyDealIDs() async throws -> [UUID] {
        try await dbPool.read { db in
            try String.fetchAll(db, sql: "SELECT deal_id FROM deal_sync_state WHERE sync_dirty = 1")
                .compactMap(UUID.init(uuidString:))
        }
    }

    public func loadDirtyDeals() async throws -> [DealItem] {
        let attachments = self.attachments
        return try await dbPool.read { db in
            let rows = try DealRow.fetchAll(
                db,
                sql: """
                SELECT d.*
                FROM deals d
                JOIN deal_sync_state s ON s.deal_id = d.id
                WHERE s.sync_dirty = 1
                ORDER BY d.updated_at ASC
                """
            )
            return try DealRelationalMapper.hydrateDeals(rows: rows, in: db, attachments: attachments)
        }
    }

    public func markDealsSynced(ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        try await dbPool.write { db in
            for id in ids {
                try db.execute(
                    sql: "UPDATE deal_sync_state SET sync_dirty = 0 WHERE deal_id = ?",
                    arguments: [id.uuidString]
                )
            }
        }
    }

    /// HLC-guarded compare-and-clear for `deal_sync_state.sync_dirty`.
    /// Only clears `sync_dirty` when the current `deals.hlc_timestamp` is less than or equal to
    /// the uploaded record's HLC, preventing concurrent local edits from losing their dirty bit
    /// while a CloudKit upload is in flight. Returns deal IDs that remained dirty.
    @discardableResult
    public func markDealsSynced(syncedHLCByID: [UUID: String]) async throws -> [UUID] {
        guard !syncedHLCByID.isEmpty else { return [] }
        return try await dbPool.write { db in
            var stillDirty: [UUID] = []
            for (id, uploadedHLC) in syncedHLCByID {
                let currentHLC = try String.fetchOne(
                    db,
                    sql: "SELECT hlc_timestamp FROM deals WHERE id = ?",
                    arguments: [id.uuidString]
                )
                if HybridLogicalClock.compare(currentHLC, uploadedHLC) != .orderedDescending {
                    try db.execute(
                        sql: "UPDATE deal_sync_state SET sync_dirty = 0 WHERE deal_id = ?",
                        arguments: [id.uuidString]
                    )
                } else {
                    stillDirty.append(id)
                }
            }
            return stillDirty
        }
    }

    @discardableResult
    public func purgeSyncedTombstones(olderThan cutoff: Date) async throws -> Int {
        try await dbPool.write { db in
            try db.execute(
                sql: """
                DELETE FROM deals
                WHERE is_deleted = 1
                  AND COALESCE(deleted_at, updated_at) < ?
                  AND id IN (SELECT deal_id FROM deal_sync_state WHERE sync_dirty = 0)
                """,
                arguments: [cutoff.timeIntervalSince1970]
            )
            return db.changesCount
        }
    }

    public func saveCloudKitSystemFields(_ data: Data, for dealID: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: """
                INSERT INTO deal_sync_state (deal_id, sync_dirty, ck_system_fields)
                VALUES (?, 0, ?)
                ON CONFLICT(deal_id) DO UPDATE SET ck_system_fields = excluded.ck_system_fields
                """,
                arguments: [dealID.uuidString, data]
            )
        }
    }

    public func loadCloudKitSystemFields(for dealID: UUID) async -> Data? {
        try? await dbPool.read { db in
            try Data.fetchOne(
                db,
                sql: "SELECT ck_system_fields FROM deal_sync_state WHERE deal_id = ?",
                arguments: [dealID.uuidString]
            )
        }
    }

    public func saveSyncedImageManifest(_ data: Data, for dealID: UUID) async throws {
        let str = String(data: data, encoding: .utf8) ?? ""
        try await dbPool.write { db in
            try db.execute(
                sql: """
                INSERT INTO deal_sync_state (deal_id, sync_dirty, last_synced_manifest)
                VALUES (?, 0, ?)
                ON CONFLICT(deal_id) DO UPDATE SET last_synced_manifest = excluded.last_synced_manifest
                """,
                arguments: [dealID.uuidString, str]
            )
        }
    }

    public func loadSyncedImageManifest(for dealID: UUID) async -> Data? {
        try? await dbPool.read { db in
            guard let str = try String.fetchOne(
                db,
                sql: "SELECT last_synced_manifest FROM deal_sync_state WHERE deal_id = ?",
                arguments: [dealID.uuidString]
            ) else {
                return nil
            }
            return Data(str.utf8)
        }
    }

    public func saveSyncEngineState(_ data: Data) async throws {
        try await saveKV(key: Self.syncEngineStateKey, value: data)
    }

    public func loadSyncEngineState() async -> Data? {
        await loadKV(key: Self.syncEngineStateKey)
    }

    // Durable Outbox (`outbox_tasks` + `outbox_task_attachments`)

    public func enqueueOutboxTask(_ task: OutboxTaskRecord) async throws {
        try await dbPool.write { db in
            let row = OutboxTaskRow(
                id: task.id,
                intent: task.intent,
                targetCampaignID: task.targetCampaignID,
                rawText: task.rawText,
                sourceNote: task.sourceNote,
                state: task.state.rawValue,
                retryCount: task.retryCount,
                lastError: task.lastError,
                createdAt: task.createdAt,
                updatedAt: task.updatedAt
            )
            try row.save(db)
            try db.execute(sql: "DELETE FROM outbox_task_attachments WHERE task_id = ?", arguments: [task.id.uuidString])
            for (idx, sha) in task.attachmentSHAs.enumerated() where DealRelationalMapper.isSHA256Hex(sha) {
                let exists = try AttachmentRow.filter(AttachmentRow.CodingKeys.sha256 == sha).fetchCount(db) > 0
                if exists {
                    try OutboxTaskAttachmentRow(taskID: task.id, attachmentSHA256: sha, sortOrder: idx).save(db)
                }
            }
        }
        broadcast(.outboxEnqueued(taskID: task.id))
    }

    public func loadOutboxTasks() async throws -> [OutboxTaskRecord] {
        try await dbPool.read { db in
            let rows = try OutboxTaskRow.order(OutboxTaskRow.CodingKeys.createdAt.asc).fetchAll(db)
            let attRows = try OutboxTaskAttachmentRow.order(OutboxTaskAttachmentRow.CodingKeys.sortOrder.asc).fetchAll(db)
            let attsByTask = Dictionary(grouping: attRows, by: \.taskID)
            return rows.map { row in
                OutboxTaskRecord(
                    id: row.id,
                    intent: row.intent,
                    targetCampaignID: row.targetCampaignID,
                    rawText: row.rawText,
                    sourceNote: row.sourceNote,
                    state: OutboxTaskState(rawValue: row.state) ?? .queued,
                    retryCount: row.retryCount,
                    lastError: row.lastError,
                    attachmentSHAs: (attsByTask[row.id] ?? []).map(\.attachmentSHA256),
                    createdAt: row.createdAt,
                    updatedAt: row.updatedAt
                )
            }
        }
    }

    public func loadOutboxTask(id: UUID) async -> OutboxTaskRecord? {
        try? await dbPool.read { db in
            guard let row = try OutboxTaskRow.filter(OutboxTaskRow.CodingKeys.id == id.uuidString).fetchOne(db) else {
                return nil
            }
            let shas = try OutboxTaskAttachmentRow
                .filter(OutboxTaskAttachmentRow.CodingKeys.taskID == id.uuidString)
                .order(OutboxTaskAttachmentRow.CodingKeys.sortOrder.asc)
                .fetchAll(db)
                .map(\.attachmentSHA256)
            return OutboxTaskRecord(
                id: row.id,
                intent: row.intent,
                targetCampaignID: row.targetCampaignID,
                rawText: row.rawText,
                sourceNote: row.sourceNote,
                state: OutboxTaskState(rawValue: row.state) ?? .queued,
                retryCount: row.retryCount,
                lastError: row.lastError,
                attachmentSHAs: shas,
                createdAt: row.createdAt,
                updatedAt: row.updatedAt
            )
        }
    }

    public func deleteOutboxTask(id: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(sql: "DELETE FROM outbox_tasks WHERE id = ?", arguments: [id.uuidString])
        }
        broadcast(.outboxUpdated(taskID: id, state: .uploaded))
    }

    /// Updates durable outbox task state (e.g., `queued -> uploading -> failed`), incrementing `retry_count` on failure.
    public func updateOutboxTaskState(
        id: UUID,
        state: OutboxTaskState,
        incrementRetry: Bool = false,
        lastError: String? = nil
    ) async throws {
        let now = Date().timeIntervalSince1970
        let updated: Bool = try await dbPool.write { db in
            if incrementRetry {
                try db.execute(
                    sql: """
                    UPDATE outbox_tasks
                    SET state = ?, retry_count = retry_count + 1, last_error = ?, updated_at = ?
                    WHERE id = ?
                    """,
                    arguments: [state.rawValue, lastError, now, id.uuidString]
                )
            } else {
                try db.execute(
                    sql: """
                    UPDATE outbox_tasks
                    SET state = ?, last_error = ?, updated_at = ?
                    WHERE id = ?
                    """,
                    arguments: [state.rawValue, lastError, now, id.uuidString]
                )
            }
            return db.changesCount > 0
        }
        if updated {
            broadcast(.outboxUpdated(taskID: id, state: state))
        }
    }

    /// Resets a single failed outbox task back to `queued` so CloudKit retries uploading it.
    @discardableResult
    public func retryOutboxTask(id: UUID) async throws -> Bool {
        let now = Date().timeIntervalSince1970
        let updated: Bool = try await dbPool.write { db in
            try db.execute(
                sql: """
                UPDATE outbox_tasks
                SET state = 'queued', last_error = NULL, updated_at = ?
                WHERE id = ? AND state = 'failed'
                """,
                arguments: [now, id.uuidString]
            )
            return db.changesCount > 0
        }
        if updated {
            broadcast(.outboxEnqueued(taskID: id))
        }
        return updated
    }

    /// Resets all failed outbox tasks back to `queued` and broadcasts wake-ups for `CloudKitSyncCoordinator`.
    @discardableResult
    public func retryFailedOutboxTasks() async throws -> [UUID] {
        let now = Date().timeIntervalSince1970
        let retriedIDs: [UUID] = try await dbPool.write { db in
            let ids = try String.fetchAll(
                db,
                sql: "SELECT id FROM outbox_tasks WHERE state = 'failed' ORDER BY created_at ASC"
            ).compactMap(UUID.init(uuidString:))
            guard !ids.isEmpty else { return [] }
            try db.execute(
                sql: """
                UPDATE outbox_tasks
                SET state = 'queued', last_error = NULL, updated_at = ?
                WHERE state = 'failed'
                """,
                arguments: [now]
            )
            return ids
        }
        for id in retriedIDs {
            broadcast(.outboxEnqueued(taskID: id))
        }
        return retriedIDs
    }

    // MARK: - Reads, Search & Export

    public func loadAllDeals(includeDeleted: Bool = false) async throws -> [DealItem] {
        let attachments = self.attachments
        return try await dbPool.read { db in
            let rows: [DealRow]
            if includeDeleted {
                rows = try DealRow.order(DealRow.CodingKeys.discoveredAt.desc).fetchAll(db)
            } else {
                rows = try DealRow
                    .filter(DealRow.CodingKeys.isDeleted == false)
                    .order(DealRow.CodingKeys.discoveredAt.desc)
                    .fetchAll(db)
            }
            return try DealRelationalMapper.hydrateDeals(rows: rows, in: db, attachments: attachments)
        }
    }

    public func loadDeal(id: UUID) async -> DealItem? {
        let attachments = self.attachments
        return try? await dbPool.read { db in
            try DealRelationalMapper.hydrateDeal(id: id, in: db, attachments: attachments)
        }
    }

    /// Loads ALL known `source_message_id`s and `content_hash`es across active deals, soft-deleted deal tombstones,
    /// and merged `associated_sources` so merged or user-deleted deals are never re-analyzed or resurrected.
    public func loadDealDeduplicationKeys() async -> (messageIDs: Set<String>, contentHashes: Set<String>) {
        (try? await dbPool.read { db in
            let msgIDs = try String.fetchAll(
                db,
                sql: """
                SELECT source_message_id FROM deals WHERE source_message_id IS NOT NULL
                UNION
                SELECT source_message_id FROM associated_sources WHERE source_message_id IS NOT NULL
                """
            )
            let hashes = try String.fetchAll(
                db,
                sql: """
                SELECT content_hash FROM deals WHERE content_hash != ''
                UNION
                SELECT content_hash FROM associated_sources WHERE content_hash != ''
                """
            )
            return (Set(msgIDs), Set(hashes))
        }) ?? ([], [])
    }

    public func hasDealMatching(sourceMessageID: String?, contentHash: String) async -> Bool {
        (try? await dbPool.read { db in
            if let sourceMessageID, !sourceMessageID.isEmpty {
                let exists = try Bool.fetchOne(
                    db,
                    sql: """
                    SELECT EXISTS(
                        SELECT 1 FROM deals WHERE source_message_id = ?
                        UNION ALL
                        SELECT 1 FROM associated_sources WHERE source_message_id = ?
                    )
                    """,
                    arguments: [sourceMessageID, sourceMessageID]
                ) ?? false
                if exists { return true }
            }
            if !contentHash.isEmpty {
                let exists = try Bool.fetchOne(
                    db,
                    sql: """
                    SELECT EXISTS(
                        SELECT 1 FROM deals WHERE content_hash = ?
                        UNION ALL
                        SELECT 1 FROM associated_sources WHERE content_hash = ?
                    )
                    """,
                    arguments: [contentHash, contentHash]
                ) ?? false
                if exists { return true }
            }
            return false
        }) ?? false
    }

    public func loadExpiredDealIDs(now: Date = Date()) async throws -> [UUID] {
        try await dbPool.read { db in
            let expiredExpr = DealExpirationSQL.isEffectivelyExpiredSQL(nowExpr: ":now")
            let ids = try String.fetchAll(
                db,
                sql: """
                SELECT d.id
                FROM deals d
                LEFT JOIN campaign_rules cr ON cr.deal_id = d.id
                WHERE d.is_deleted = 0 AND \(expiredExpr)
                """,
                arguments: ["now": now.timeIntervalSince1970]
            )
            return ids.compactMap(UUID.init(uuidString:))
        }
    }

    public func searchDealIDs(query: String) async -> Set<UUID> {
        (try? await dbPool.read { db in
            let strings = try SchemaMigrations.searchActiveDealIDs(in: db, query: query)
            return Set(strings.compactMap(UUID.init(uuidString:)))
        }) ?? []
    }

    public nonisolated func searchDealIDsSync(query: String) -> Set<UUID> {
        (try? dbPool.read { db in
            let strings = try SchemaMigrations.searchActiveDealIDs(in: db, query: query)
            return Set(strings.compactMap(UUID.init(uuidString:)))
        }) ?? []
    }

    public nonisolated func exportDealsJSON(_ deals: [DealItem]) throws -> Data {
        let prettyEncoder = JSONEncoder()
        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        prettyEncoder.dateEncodingStrategy = .iso8601
        return try prettyEncoder.encode(deals)
    }

    public nonisolated func exportDealsMarkdown(_ deals: [DealItem]) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var lines: [String] = ["# DealRadar 优惠归档导出", ""]
        for deal in deals {
            lines.append("## [\(deal.offerKind.displayName)] \(deal.issuerName) · \(deal.title)")
            lines.append("- **状态**: \(deal.isEffectivelyExpired() ? "已过期" : deal.lifecycle.displayName) | **所属**: \(deal.domain.displayName)")
            if deal.offerKind == .campaign, let c = deal.campaign {
                lines.append("- **活动进度**: \(deal.lifecycle.displayName) · \(deal.campaignProgressSummaryText)（\(c.recurrence.displayName)）")
                if !c.rewardDescription.isEmpty {
                    lines.append("- **达标奖励**: \(c.rewardDescription)")
                }
                if !c.payoutTiming.isEmpty {
                    lines.append("- **发放说明**: \(c.payoutTiming)")
                }
                if !c.completedCycles.isEmpty {
                    let earnedTotal = c.totalRecordedEarningsCNY
                    let earnedSuffix = earnedTotal > 0 ? String(format: "，累计收益 ¥%.2f", earnedTotal) : ""
                    lines.append("- **历史周期**: 已归档 \(c.completedCycles.count) 期\(earnedSuffix)")
                }
            }
            if !deal.benefitSummary.isEmpty {
                lines.append("- **优惠力度**: \(deal.benefitSummary)")
            }
            if let expire = deal.expireTime {
                lines.append("- **截止时间**: \(formatter.string(from: expire))")
            } else if !deal.rawTimeText.isEmpty {
                lines.append("- **时间说明**: \(deal.rawTimeText)")
            }
            if !deal.actionEntries.isEmpty {
                lines.append("- **使用方式**:")
                for entry in deal.actionEntries {
                    lines.append("  - \(entry.label): `\(entry.value)`")
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Wallet & Local Transactions (NEVER synced)

    public func loadUserCards(activeOnly: Bool = false) async throws -> [UserCard] {
        try await dbPool.read { db in
            let rows: [UserCardRow]
            if activeOnly {
                rows = try UserCardRow
                    .filter(UserCardRow.CodingKeys.isActive == true)
                    .order(UserCardRow.CodingKeys.issuerName.asc, UserCardRow.CodingKeys.cardLast4.asc)
                    .fetchAll(db)
            } else {
                rows = try UserCardRow
                    .order(UserCardRow.CodingKeys.issuerName.asc, UserCardRow.CodingKeys.cardLast4.asc)
                    .fetchAll(db)
            }
            return rows.map {
                UserCard(
                    id: $0.id,
                    issuerName: $0.issuerName,
                    cardLast4: $0.cardLast4,
                    cardKind: CardKind(rawValue: $0.cardKind) ?? .unknown,
                    network: $0.network,
                    productName: $0.productName,
                    isActive: $0.isActive
                )
            }
        }
    }

    public func upsertUserCard(_ card: UserCard) async throws {
        try await dbPool.write { db in
            let now = Date()
            if let existingID = try String.fetchOne(
                db,
                sql: "SELECT id FROM user_cards WHERE issuer_name = ? AND card_last4 = ? AND id != ?",
                arguments: [card.issuerName, card.cardLast4, card.id.uuidString]
            ) {
                try db.execute(
                    sql: """
                    UPDATE user_cards
                    SET card_kind = ?, network = ?, product_name = ?, is_active = ?, updated_at = ?
                    WHERE id = ?
                    """,
                    arguments: [card.cardKind.rawValue, card.network, card.productName, card.isActive ? 1 : 0, now.timeIntervalSince1970, existingID]
                )
            } else {
                let row = UserCardRow(
                    id: card.id,
                    issuerName: card.issuerName,
                    cardLast4: card.cardLast4,
                    cardKind: card.cardKind.rawValue,
                    network: card.network,
                    productName: card.productName,
                    isActive: card.isActive,
                    createdAt: now,
                    updatedAt: now
                )
                try row.save(db)
            }
        }
        broadcast(.walletChanged)
    }

    public func deleteUserCard(id: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(sql: "DELETE FROM user_cards WHERE id = ?", arguments: [id.uuidString])
        }
        broadcast(.walletChanged)
    }

    public enum TransactionUpsertStatus: Sendable, Equatable {
        case inserted
        case mergedIntoExisting
        case duplicateSourceMessage
    }

    /// Inserts a local `TransactionEvent` or merges/enriches an existing paired alert within a sliding time window
    /// (default `±120s`), eliminating fixed 2-minute bucket boundary misses when bank SMS and payment-platform SMS
    /// arrive straddling a minute boundary (e.g., `14:01:59` vs `14:02:01`), and populates `matched_card_id`.
    public func upsertTransactionEventSlidingWindow(
        _ event: TransactionEvent,
        resolvedCardID: UUID? = nil,
        windowSeconds: TimeInterval = 120
    ) async throws -> (event: TransactionEvent, status: TransactionUpsertStatus) {
        let outcome: (event: TransactionEvent, status: TransactionUpsertStatus) = try await dbPool.write { db in
            // 1. Exact sourceMessageID idempotency
            if let existingRow = try TransactionEventRow.fetchOne(
                db,
                sql: "SELECT * FROM transaction_events WHERE source_message_id = ?",
                arguments: [event.sourceMessageID]
            ) {
                return (Self.hydrateTransactionEvent(existingRow), .duplicateSourceMessage)
            }

            // 2. Sliding-window lookup for paired alerts (same amount/currency/direction within ±windowSeconds)
            let lowTime = event.transactionTime.timeIntervalSince1970 - windowSeconds
            let highTime = event.transactionTime.timeIntervalSince1970 + windowSeconds
            let candidates = try TransactionEventRow.fetchAll(
                db,
                sql: """
                SELECT * FROM transaction_events
                WHERE transaction_time BETWEEN ? AND ?
                  AND UPPER(currency) = UPPER(?)
                  AND direction = ?
                  AND ABS(amount - ?) < 0.005
                ORDER BY ABS(transaction_time - ?) ASC
                """,
                arguments: [
                    lowTime,
                    highTime,
                    event.currency,
                    event.direction.rawValue,
                    event.amount,
                    event.transactionTime.timeIntervalSince1970
                ]
            )

            let incomingCanonical = IssuerRegistry.canonicalName(for: event.issuerName)
            let incomingDomain = IssuerRegistry.matchKnownIssuer(rawIssuer: incomingCanonical)?.domain

            if let pairedRow = candidates.first(where: { candidate in
                let candCanonical = IssuerRegistry.canonicalName(for: candidate.issuerName)
                let candDomain = IssuerRegistry.matchKnownIssuer(rawIssuer: candCanonical)?.domain
                let candChannel = PaymentChannel(rawValue: candidate.channel) ?? .unknown

                // Case A: Same canonical issuer and compatible cardLast4 (nil matches anything; both non-nil must match)
                if candCanonical == incomingCanonical {
                    if let c4 = candidate.cardLast4, let i4 = event.cardLast4, !c4.isEmpty, !i4.isEmpty, c4 != i4 {
                        return false
                    }
                    return true
                }

                // Case B: Paired bank/cardNetwork SMS + payment-platform SMS (e.g., 招商银行 + 支付宝 / 微信支付 / 京东支付)
                let isBankAndPaymentPair = (
                    (candDomain == .bank || candDomain == .cardNetwork) && incomingDomain == .payment
                ) || (
                    candDomain == .payment && (incomingDomain == .bank || incomingDomain == .cardNetwork)
                )
                guard isBankAndPaymentPair else { return false }

                if let c4 = candidate.cardLast4, let i4 = event.cardLast4, !c4.isEmpty, !i4.isEmpty, c4 != i4 {
                    return false
                }
                // If both carry specific payment channels, they must agree
                if candChannel.canonicalPaymentIssuerName != nil,
                   event.channel.canonicalPaymentIssuerName != nil,
                   candChannel != event.channel {
                    return false
                }
                return true
            }) {
                // Merge & enrich the paired row while keeping its original `id`, `source_message_id`, and `dedup_hash`
                let existing = Self.hydrateTransactionEvent(pairedRow)
                let candCanonical = IssuerRegistry.canonicalName(for: existing.issuerName)
                let candDomain = IssuerRegistry.matchKnownIssuer(rawIssuer: candCanonical)?.domain

                let mergedIssuer: String = {
                    if candDomain == .payment && (incomingDomain == .bank || incomingDomain == .cardNetwork) {
                        return event.issuerName
                    }
                    return existing.issuerName
                }()
                let mergedLast4 = (existing.cardLast4?.isEmpty == false) ? existing.cardLast4 : event.cardLast4
                let mergedCardKind: CardKind = existing.cardKind != .unknown ? existing.cardKind : event.cardKind
                let mergedChannel: PaymentChannel = {
                    if existing.channel.canonicalPaymentIssuerName != nil { return existing.channel }
                    if event.channel.canonicalPaymentIssuerName != nil { return event.channel }
                    if existing.channel != .unknown { return existing.channel }
                    return event.channel
                }()
                let mergedMerchant: String? = {
                    if let m = existing.merchantName, !m.isEmpty { return m }
                    return event.merchantName
                }()
                let mergedTime = min(existing.transactionTime, event.transactionTime)
                let mergedConfidence = max(existing.confidence, event.confidence)
                let mergedCardID = pairedRow.matchedCardID ?? resolvedCardID

                try db.execute(
                    sql: """
                    UPDATE transaction_events
                    SET issuer_name = ?,
                        card_last4 = ?,
                        card_kind = ?,
                        transaction_time = ?,
                        channel = ?,
                        merchant_name = ?,
                        matched_card_id = ?,
                        confidence = ?
                    WHERE id = ?
                    """,
                    arguments: [
                        mergedIssuer,
                        mergedLast4,
                        mergedCardKind.rawValue,
                        mergedTime.timeIntervalSince1970,
                        mergedChannel.rawValue,
                        mergedMerchant,
                        mergedCardID?.uuidString,
                        mergedConfidence,
                        existing.id.uuidString
                    ]
                )

                var enriched = existing
                enriched.issuerName = mergedIssuer
                enriched.cardLast4 = mergedLast4
                enriched.cardKind = mergedCardKind
                enriched.transactionTime = mergedTime
                enriched.channel = mergedChannel
                enriched.merchantName = mergedMerchant
                enriched.confidence = mergedConfidence
                return (enriched, .mergedIntoExisting)
            }

            // 3. Insert fresh transaction event with resolved `matched_card_id`
            try db.execute(
                sql: """
                INSERT OR IGNORE INTO transaction_events (
                    id, issuer_name, card_last4, card_kind, transaction_time, amount,
                    currency, direction, channel, merchant_name, matched_card_id, source_message_id,
                    dedup_hash, sanitized_snippet, confidence, extraction_method, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    event.id.uuidString,
                    event.issuerName,
                    event.cardLast4,
                    event.cardKind.rawValue,
                    event.transactionTime.timeIntervalSince1970,
                    event.amount,
                    event.currency,
                    event.direction.rawValue,
                    event.channel.rawValue,
                    event.merchantName,
                    resolvedCardID?.uuidString,
                    event.sourceMessageID,
                    event.dedupHash,
                    event.sanitizedSnippet,
                    event.confidence,
                    event.extractionMethod.rawValue,
                    Date().timeIntervalSince1970
                ]
            )
            return (event, db.changesCount > 0 ? .inserted : .duplicateSourceMessage)
        }

        if outcome.status != .duplicateSourceMessage {
            broadcast(.transactionsChanged)
        }
        return outcome
    }

    @discardableResult
    public func insertTransactionEventIfNew(_ event: TransactionEvent) async throws -> Bool {
        let result = try await upsertTransactionEventSlidingWindow(event)
        return result.status == .inserted
    }

    private static func hydrateTransactionEvent(_ row: TransactionEventRow) -> TransactionEvent {
        TransactionEvent(
            id: row.id,
            issuerName: row.issuerName,
            cardLast4: row.cardLast4,
            cardKind: CardKind(rawValue: row.cardKind) ?? .unknown,
            transactionTime: row.transactionTime,
            amount: row.amount,
            currency: row.currency,
            direction: TransactionDirection(rawValue: row.direction) ?? .debit,
            channel: PaymentChannel(rawValue: row.channel) ?? .unknown,
            merchantName: row.merchantName,
            sourceMessageID: row.sourceMessageID,
            dedupHash: row.dedupHash,
            sanitizedSnippet: row.sanitizedSnippet,
            confidence: row.confidence,
            extractionMethod: TransactionExtractionMethod(rawValue: row.extractionMethod) ?? .deterministic
        )
    }

    public func loadRecentTransactionEvents(limit: Int = 300) async throws -> [TransactionEvent] {
        try await dbPool.read { db in
            let rows = try TransactionEventRow
                .order(TransactionEventRow.CodingKeys.transactionTime.desc)
                .limit(limit)
                .fetchAll(db)
            return rows.map(Self.hydrateTransactionEvent)
        }
    }

    public func loadTransactionEvents(since startDate: Date, limit: Int = 2000) async throws -> [TransactionEvent] {
        try await dbPool.read { db in
            let rows = try TransactionEventRow.fetchAll(
                db,
                sql: """
                SELECT * FROM transaction_events
                WHERE transaction_time >= ?
                ORDER BY transaction_time ASC
                LIMIT ?
                """,
                arguments: [startDate.timeIntervalSince1970, limit]
            )
            return rows.map(Self.hydrateTransactionEvent)
        }
    }

    public func upsertTransactionMatch(
        _ record: TransactionMatchRecord,
        progressEventID: UUID? = nil
    ) async throws {
        try await dbPool.write { db in
            let now = Date()
            try db.execute(
                sql: """
                INSERT INTO transaction_matches (
                    id, transaction_id, deal_id, period_key, delta_value, unit,
                    status, progress_event_id, matched_at, reason, transaction_dedup_hash, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(transaction_id, deal_id, period_key) DO UPDATE SET
                    delta_value = excluded.delta_value,
                    status = excluded.status,
                    progress_event_id = COALESCE(excluded.progress_event_id, transaction_matches.progress_event_id),
                    reason = excluded.reason,
                    updated_at = excluded.updated_at
                """,
                arguments: [
                    record.id.uuidString,
                    record.transactionID.uuidString,
                    record.dealID.uuidString,
                    record.periodKey,
                    record.deltaValue,
                    record.unit.rawValue,
                    record.status.rawValue,
                    progressEventID?.uuidString,
                    record.matchedAt.timeIntervalSince1970,
                    record.reason,
                    record.transactionDedupHash,
                    now.timeIntervalSince1970
                ]
            )
        }
        broadcast(.transactionsChanged)
    }

    public func loadTransactionMatches(forDealID dealID: UUID? = nil) async throws -> [TransactionMatchRecord] {
        try await dbPool.read { db in
            let rows: [TransactionMatchRow]
            if let dealID {
                rows = try TransactionMatchRow
                    .filter(TransactionMatchRow.CodingKeys.dealID == dealID.uuidString)
                    .order(TransactionMatchRow.CodingKeys.matchedAt.desc)
                    .fetchAll(db)
            } else {
                rows = try TransactionMatchRow
                    .order(TransactionMatchRow.CodingKeys.matchedAt.desc)
                    .fetchAll(db)
            }
            return rows.map {
                TransactionMatchRecord(
                    id: $0.id,
                    transactionID: $0.transactionID,
                    dealID: $0.dealID,
                    periodKey: $0.periodKey,
                    deltaValue: $0.deltaValue,
                    unit: ProgressUnit(rawValue: $0.unit) ?? .cny,
                    status: TransactionMatchStatus(rawValue: $0.status) ?? .pendingConfirm,
                    matchedAt: $0.matchedAt,
                    reason: $0.reason,
                    transactionDedupHash: $0.transactionDedupHash
                )
            }
        }
    }

    @discardableResult
    public func confirmTransactionMatch(matchID: UUID) async throws -> (DealItem, DerivedCampaignProgress) {
        let nodeID = self.nodeID
        let attachments = self.attachments
        let outcome: (deal: DealItem, derived: DerivedCampaignProgress, didApply: Bool) = try await dbPool.write { db in
            guard let matchRow = try TransactionMatchRow
                .filter(TransactionMatchRow.CodingKeys.id == matchID.uuidString)
                .fetchOne(db) else {
                throw DealRepositoryError.matchNotFound(matchID)
            }
            // Idempotency guard: if already applied/rejected/superseded (e.g., double-tap), do not double-count.
            guard matchRow.status == TransactionMatchStatus.pendingConfirm.rawValue else {
                guard let existingDeal = try DealRelationalMapper.hydrateDeal(id: matchRow.dealID, in: db, attachments: attachments) else {
                    throw DealRepositoryError.dealNotFound(matchRow.dealID)
                }
                let existingDerived = existingDeal.campaign?.derivedProgress ?? DerivedCampaignProgress(
                    periodKey: matchRow.periodKey,
                    verifiedValue: 0,
                    verifiedAsOf: nil,
                    estimatedDelta: 0,
                    currentValue: 0,
                    activeCheckpointID: nil,
                    supersededDeltaIDs: [],
                    postCheckpointDeltaIDs: [],
                    effectiveTarget: 0,
                    reachedTarget: false,
                    reachedTierIDs: []
                )
                return (existingDeal, existingDerived, false)
            }

            let txnRow = try TransactionEventRow
                .filter(TransactionEventRow.CodingKeys.id == matchRow.transactionID.uuidString)
                .fetchOne(db)
            // Build a structured non-SMS summary note so raw bank SMS text (`sanitizedSnippet`)
            // never leaks into `CampaignProgressEvent.note` or CloudKit sync payloads.
            let note: String
            if let txnRow {
                var noteParts: [String] = []
                if let direction = TransactionDirection(rawValue: txnRow.direction), direction.isNegative {
                    noteParts.append(direction.displayName)
                }
                if !txnRow.issuerName.isEmpty {
                    noteParts.append(txnRow.issuerName)
                }
                if let last4 = txnRow.cardLast4, !last4.isEmpty {
                    noteParts.append("*\(last4)")
                }
                if let channel = PaymentChannel(rawValue: txnRow.channel), channel != .unknown {
                    noteParts.append(channel.displayName)
                }
                if let merchant = txnRow.merchantName, !merchant.isEmpty {
                    noteParts.append(merchant)
                }
                note = noteParts.isEmpty ? "已确认消费匹配" : noteParts.joined(separator: " · ")
            } else {
                note = "已确认消费匹配"
            }
            let appended = try Self.appendProgressDeltaInTransaction(
                in: db,
                nodeID: nodeID,
                attachments: attachments,
                dealID: matchRow.dealID,
                signedDelta: matchRow.deltaValue,
                effectiveAt: txnRow?.transactionTime ?? matchRow.matchedAt,
                origin: matchRow.deltaValue < 0 ? .transactionReversalDelta : .confirmedTransactionDelta,
                transactionEventID: matchRow.transactionID,
                note: note,
                sourceLabel: "手动确认入账",
                changeOrigin: .localTransaction
            )
            try db.execute(
                sql: "UPDATE transaction_matches SET status = 'applied', progress_event_id = ?, updated_at = ? WHERE id = ?",
                arguments: [appended.event.id.uuidString, Date().timeIntervalSince1970, matchID.uuidString]
            )
            return (appended.deal, appended.derived, true)
        }
        if outcome.didApply {
            broadcast(.progressUpdated(dealID: outcome.deal.id, derived: outcome.derived, origin: .localTransaction))
            broadcast(.transactionsChanged)
        }
        return (outcome.deal, outcome.derived)
    }

    public func rejectTransactionMatch(matchID: UUID) async throws {
        try await dbPool.write { db in
            try db.execute(
                sql: "UPDATE transaction_matches SET status = 'rejected', updated_at = ? WHERE id = ?",
                arguments: [Date().timeIntervalSince1970, matchID.uuidString]
            )
        }
        broadcast(.transactionsChanged)
    }

    // MARK: - Scan Logs (Normalized + Attachment Ref-Counted)

    public func upsertScanLog(_ entry: ScanLogEntry) async throws {
        try await upsertScanLogs([entry])
    }

    /// Upserts a failed `ScanLogEntry` while collapsing any prior `.failed` row for the same `sourceMessageID`
    /// so automatic watcher retries never flood `scan_logs` with duplicate failure rows.
    public func upsertDeduplicatedFailedScanLog(_ entry: ScanLogEntry) async throws {
        if let msgID = entry.sourceMessageID, !msgID.isEmpty, entry.outcome == .failed {
            try await dbPool.write { db in
                try db.execute(
                    sql: "DELETE FROM scan_logs WHERE outcome = 'failed' AND source_message_id = ? AND id != ?",
                    arguments: [msgID, entry.id.uuidString]
                )
            }
        }
        try await upsertScanLogs([entry])
    }

    public func upsertScanLogs(_ entries: [ScanLogEntry]) async throws {
        guard !entries.isEmpty else { return }
        try await dbPool.write { db in
            for entry in entries {
                let traceJSON: String = {
                    guard !entry.validationTrace.isEmpty,
                          let data = try? JSONEncoder().encode(entry.validationTrace),
                          let str = String(data: data, encoding: .utf8) else {
                        return "[]"
                    }
                    return str
                }()
                let row = ScanLogRow(
                    id: entry.id,
                    timestamp: entry.timestamp,
                    messageDate: entry.messageDate,
                    sourceKind: entry.sourceKind.rawValue,
                    sender: entry.sender,
                    sourceMessageID: entry.sourceMessageID,
                    contentHash: entry.contentHash,
                    snippet: entry.snippet,
                    rawText: entry.rawText,
                    outcome: entry.outcome.rawValue,
                    aiReason: entry.aiReason,
                    errorMessage: entry.errorMessage,
                    providerName: entry.providerName,
                    linkedDealID: entry.linkedDealID,
                    stateAction: entry.stateAction?.rawValue,
                    routingTier: entry.routingTier?.rawValue,
                    auditTraceJSON: traceJSON
                )
                // Only link deal_id if the deal row exists so FK never fails.
                var safeRow = row
                if let linkedID = entry.linkedDealID {
                    let exists = try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS(SELECT 1 FROM deals WHERE id = ?)",
                        arguments: [linkedID.uuidString]
                    ) ?? false
                    if !exists { safeRow.linkedDealID = nil }
                }
                try safeRow.save(db)

                try db.execute(sql: "DELETE FROM scan_log_attachments WHERE scan_log_id = ?", arguments: [entry.id.uuidString])
                for (idx, path) in entry.imageFilePaths.enumerated() {
                    if let sha = DealRelationalMapper.extractSHA256Key(from: path),
                       try AttachmentRow.filter(AttachmentRow.CodingKeys.sha256 == sha).fetchCount(db) > 0 {
                        try ScanLogAttachmentRow(scanLogID: entry.id, attachmentSHA256: sha, sortOrder: idx).save(db)
                    }
                }
            }
        }
        broadcast(.scanLogsChanged)
    }

    public func loadAllScanLogs(limit: Int = 500) async throws -> [ScanLogEntry] {
        try await loadScanLogs(channel: .all, outcome: nil, sender: nil, searchQuery: "", limit: limit)
    }

    public func loadScanLogs(ids: [UUID]) async throws -> [ScanLogEntry] {
        guard !ids.isEmpty else { return [] }
        let attachments = self.attachments
        let idStrings = ids.map(\.uuidString)
        return try await dbPool.read { db in
            let rows = try ScanLogRow
                .filter(idStrings.contains(ScanLogRow.CodingKeys.id))
                .order(ScanLogRow.CodingKeys.timestamp.desc)
                .fetchAll(db)
            return try Self.hydrateScanLogs(rows: rows, in: db, attachments: attachments)
        }
    }

    /// SQL-pushed filtered scan log query so high-volume channels (e.g. 25,000+ WeChat logs)
    /// never crowd out SMS or manual logs in the display window.
    public func loadScanLogs(
        channel: ScanLogChannelFilter = .all,
        outcome: ScanOutcome? = nil,
        sender: String? = nil,
        searchQuery: String = "",
        limit: Int = 500
    ) async throws -> [ScanLogEntry] {
        let attachments = self.attachments
        return try await dbPool.read { db in
            var whereClauses: [String] = []
            var params: [String: (any DatabaseValueConvertible)?] = [:]

            switch channel {
            case .all:
                break
            case .wechat:
                whereClauses.append("source_kind = 'wechat'")
            case .messages:
                whereClauses.append("source_kind = 'messages'")
            case .manual:
                whereClauses.append("source_kind IN ('manualPaste', 'manualImage', 'snippetRescan')")
            }

            if let outcome {
                whereClauses.append("outcome = :outcome")
                params["outcome"] = outcome.rawValue
            }

            if let sender = sender?.trimmingCharacters(in: .whitespacesAndNewlines), !sender.isEmpty {
                whereClauses.append("sender = :sender")
                params["sender"] = sender
            }

            let trimmedSearch = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSearch.isEmpty {
                whereClauses.append("""
                (
                    sender LIKE :likePattern ESCAPE '\\' OR
                    snippet LIKE :likePattern ESCAPE '\\' OR
                    raw_text LIKE :likePattern ESCAPE '\\' OR
                    ai_reason LIKE :likePattern ESCAPE '\\' OR
                    COALESCE(error_message, '') LIKE :likePattern ESCAPE '\\'
                )
                """)
                params["likePattern"] = SchemaMigrations.escapedLikePattern(for: trimmedSearch)
            }

            let whereSQL = whereClauses.isEmpty ? "" : "WHERE \(whereClauses.joined(separator: " AND "))"
            params["limit"] = max(1, limit)
            let sql = """
            SELECT *
            FROM scan_logs
            \(whereSQL)
            ORDER BY COALESCE(message_date, timestamp) DESC, timestamp DESC
            LIMIT :limit
            """
            let rows = try ScanLogRow.fetchAll(db, sql: sql, arguments: StatementArguments(params))
            return try Self.hydrateScanLogs(rows: rows, in: db, attachments: attachments)
        }
    }

    /// Returns distinct non-empty senders for the selected scan log channel, ordered by frequency.
    public func loadScanLogSenders(
        channel: ScanLogChannelFilter = .all,
        failedOnly: Bool = false
    ) async throws -> [String] {
        try await dbPool.read { db in
            var whereClauses: [String] = ["length(trim(sender)) > 0"]
            switch channel {
            case .all:
                break
            case .wechat:
                whereClauses.append("source_kind = 'wechat'")
            case .messages:
                whereClauses.append("source_kind = 'messages'")
            case .manual:
                whereClauses.append("source_kind IN ('manualPaste', 'manualImage', 'snippetRescan')")
            }
            if failedOnly {
                whereClauses.append("outcome = 'failed'")
            }
            let sql = """
            SELECT sender
            FROM scan_logs
            WHERE \(whereClauses.joined(separator: " AND "))
            GROUP BY sender
            ORDER BY COUNT(*) DESC, sender ASC
            LIMIT 80
            """
            return try String.fetchAll(db, sql: sql)
        }
    }

    /// Single-pass conditional aggregate for per-channel scan log counts.
    public func loadScanLogChannelCounts(failedOnly: Bool = false) async throws -> ScanLogChannelCounts {
        try await dbPool.read { db in
            let whereSQL = failedOnly ? "WHERE outcome = 'failed'" : ""
            let row = try Row.fetchOne(
                db,
                sql: """
                SELECT
                    COUNT(*) AS all_count,
                    COALESCE(SUM(CASE WHEN source_kind = 'wechat' THEN 1 ELSE 0 END), 0) AS wechat_count,
                    COALESCE(SUM(CASE WHEN source_kind = 'messages' THEN 1 ELSE 0 END), 0) AS messages_count,
                    COALESCE(SUM(CASE WHEN source_kind IN ('manualPaste', 'manualImage', 'snippetRescan') THEN 1 ELSE 0 END), 0) AS manual_count
                FROM scan_logs
                \(whereSQL)
                """
            )
            guard let row else { return .zero }
            return ScanLogChannelCounts(
                all: row["all_count"] ?? 0,
                wechat: row["wechat_count"] ?? 0,
                messages: row["messages_count"] ?? 0,
                manual: row["manual_count"] ?? 0
            )
        }
    }

    public func loadFailedScanLogs(
        channel: ScanLogChannelFilter = .all,
        sender: String? = nil,
        searchQuery: String = ""
    ) async throws -> [ScanLogEntry] {
        try await loadScanLogs(
            channel: channel,
            outcome: .failed,
            sender: sender,
            searchQuery: searchQuery,
            limit: 500
        )
    }

    public func countFailedScanLogs() async -> Int {
        (try? await dbPool.read { db in
            try ScanLogRow
                .filter(ScanLogRow.CodingKeys.outcome == ScanOutcome.failed.rawValue)
                .fetchCount(db)
        }) ?? 0
    }

    public func loadProcessedNonFailedKeys() async -> (messageIDs: Set<String>, contentHashes: Set<String>) {
        (try? await dbPool.read { db in
            let msgIDs = try String.fetchAll(
                db,
                sql: "SELECT source_message_id FROM scan_logs WHERE outcome != 'failed' AND source_message_id IS NOT NULL"
            )
            let hashes = try String.fetchAll(
                db,
                sql: "SELECT content_hash FROM scan_logs WHERE outcome != 'failed' AND content_hash != ''"
            )
            return (Set(msgIDs), Set(hashes))
        }) ?? ([], [])
    }

    private static func hydrateScanLogs(
        rows: [ScanLogRow],
        in db: Database,
        attachments: AttachmentStore
    ) throws -> [ScanLogEntry] {
        guard !rows.isEmpty else { return [] }
        let ids = rows.map { $0.id.uuidString }
        let attRows = try ScanLogAttachmentRow
            .filter(ids.contains(ScanLogAttachmentRow.CodingKeys.scanLogID))
            .order(ScanLogAttachmentRow.CodingKeys.sortOrder.asc)
            .fetchAll(db)
        let byLog = Dictionary(grouping: attRows, by: \.scanLogID)
        return rows.map { row in
            let paths = (byLog[row.id] ?? []).map { attachments.fileURL(for: $0.attachmentSHA256).path }
            let trace: [RuleAuditEvent] = {
                guard row.auditTraceJSON != "[]",
                      let data = row.auditTraceJSON.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode([RuleAuditEvent].self, from: data) else {
                    return []
                }
                return decoded
            }()
            return ScanLogEntry(
                id: row.id,
                timestamp: row.timestamp,
                messageDate: row.messageDate,
                sourceKind: SourceKind(rawValue: row.sourceKind) ?? .messages,
                sender: row.sender,
                sourceMessageID: row.sourceMessageID,
                contentHash: row.contentHash,
                snippet: row.snippet,
                rawText: row.rawText,
                imageFilePaths: paths,
                outcome: ScanOutcome(rawValue: row.outcome) ?? .notDeal,
                aiReason: row.aiReason,
                errorMessage: row.errorMessage,
                providerName: row.providerName,
                linkedDealID: row.linkedDealID,
                stateAction: row.stateAction.flatMap { OfferDecisionActionKind(rawValue: $0) },
                routingTier: row.routingTier.flatMap { RoutingTier(rawValue: $0) },
                validationTrace: trace
            )
        }
    }

    // MARK: - AI Calibration Feedback (`ai_feedback_records`)

    public func recordAIFeedback(_ record: AIFeedbackRecord) async throws {
        try await dbPool.write { db in
            var safeDealID = record.dealID
            if let did = safeDealID {
                let exists = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM deals WHERE id = ?)", arguments: [did.uuidString]) ?? false
                if !exists { safeDealID = nil }
            }
            let row = AIFeedbackRow(
                id: record.id,
                dealID: safeDealID,
                snippet: record.snippet,
                normalizedText: record.normalizedText,
                isDeal: record.isDeal,
                issuerName: record.issuerName,
                domain: record.domain.rawValue,
                offerKind: record.offerKind.rawValue,
                correctionKind: record.correctionKind.rawValue,
                failedStage: record.failedStage?.rawValue,
                offendingRuleID: record.offendingRuleID,
                createdAt: record.createdAt,
                updatedAt: record.updatedAt
            )
            try row.save(db)
        }
    }

    /// Loads recent AI feedback records (newest first) for offline evaluation harvesting & semantic recall.
    public func loadAIFeedbackRecords(limit: Int = 200) async throws -> [AIFeedbackRecord] {
        guard limit > 0 else { return [] }
        return try await dbPool.read { db in
            let rows = try AIFeedbackRow
                .order(AIFeedbackRow.CodingKeys.updatedAt.desc)
                .limit(limit)
                .fetchAll(db)
            return rows.map { row in
                AIFeedbackRecord(
                    id: row.id,
                    dealID: row.dealID,
                    snippet: row.snippet,
                    normalizedText: row.normalizedText,
                    isDeal: row.isDeal,
                    issuerName: row.issuerName,
                    domain: DealDomain(rawValue: row.domain) ?? .bank,
                    offerKind: OfferKind(rawValue: row.offerKind) ?? .reward,
                    correctionKind: AIFeedbackCorrectionKind(rawValue: row.correctionKind) ?? .editedMetadata,
                    failedStage: row.failedStage.flatMap { AIFeedbackFailedStage(rawValue: $0) },
                    offendingRuleID: row.offendingRuleID,
                    createdAt: row.createdAt,
                    updatedAt: row.updatedAt
                )
            }
        }
    }

    /// Aggregates `offending_rule_id` counts across False-Negative rescue records (M4 Medium Loop).
    public func loadOffendingRuleRescueCounts(minCount: Int = 1) async throws -> [(ruleID: String, count: Int)] {
        try await dbPool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT offending_rule_id, COUNT(*) AS rescue_count
                FROM ai_feedback_records
                WHERE offending_rule_id IS NOT NULL
                  AND offending_rule_id != ''
                  AND correction_kind IN ('rescued_false_negative', 'promoted_from_log')
                GROUP BY offending_rule_id
                HAVING COUNT(*) >= ?
                ORDER BY rescue_count DESC, offending_rule_id ASC
                """,
                arguments: [max(1, minCount)]
            )
            return rows.compactMap { row -> (String, Int)? in
                guard let id: String = row["offending_rule_id"],
                      let cnt: Int = row["rescue_count"] else { return nil }
                return (id, cnt)
            }
        }
    }

    public func retrieveFeedbackExamples(for probeText: String, limit: Int = 2) async throws -> [UserFeedbackExample] {
        try await SemanticFeedbackStore(repository: self).retrieveExamples(for: probeText, limit: limit)
    }

    private static func bigrams(of s: String) -> Set<String> {
        let chars = Array(s)
        guard chars.count >= 2 else { return s.isEmpty ? [] : [s] }
        var out = Set<String>()
        for i in 0..<(chars.count - 1) {
            out.insert(String([chars[i], chars[i + 1]]))
        }
        return out
    }

    // MARK: - Settings, Cursors & Reset

    public nonisolated func loadSettingsSync() -> AppSettings {
        guard let data = try? dbPool.read({ db in
            try Data.fetchOne(db, sql: "SELECT value FROM kv_store WHERE key = ?", arguments: [Self.settingsKey])
        }),
        let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    public func loadSettings() async -> AppSettings {
        loadSettingsSync()
    }

    public func saveSettings(_ settings: AppSettings) async throws {
        let data = try JSONEncoder().encode(settings)
        try await saveKV(key: Self.settingsKey, value: data)
        broadcast(.settingsChanged(settings))
    }

    public func loadLastMessageRowID() async -> Int64? {
        guard let data = await loadKV(key: Self.lastMessageRowIDKey),
              let str = String(data: data, encoding: .utf8) else { return nil }
        return Int64(str)
    }

    public func saveLastMessageRowID(_ rowID: Int64) async throws {
        try await saveKV(key: Self.lastMessageRowIDKey, value: Data(String(rowID).utf8))
    }

    public func loadLastTransactionRowID() async -> Int64? {
        guard let data = await loadKV(key: Self.lastTransactionRowIDKey),
              let str = String(data: data, encoding: .utf8) else { return nil }
        return Int64(str)
    }

    public func saveLastTransactionRowID(_ rowID: Int64) async throws {
        try await saveKV(key: Self.lastTransactionRowIDKey, value: Data(String(rowID).utf8))
    }

    public func resetAllData() async throws {
        let clearedMileageIDs: [UUID] = try await dbPool.write { db in
            let mileageIDs = try String.fetchAll(db, sql: "SELECT id FROM mileage_accounts")
                .compactMap(UUID.init(uuidString:))
            try db.execute(sql: """
            DELETE FROM mileage_sync_state;
            DELETE FROM mileage_events;
            DELETE FROM mileage_expiry_batches;
            DELETE FROM mileage_accounts;
            DELETE FROM wechat_sync_cursors;
            DELETE FROM wechat_sync_state;
            DELETE FROM scan_log_attachments;
            DELETE FROM scan_logs;
            DELETE FROM ai_feedback_records;
            DELETE FROM transaction_matches;
            DELETE FROM transaction_events;
            DELETE FROM user_cards;
            DELETE FROM outbox_task_attachments;
            DELETE FROM outbox_tasks;
            DELETE FROM deal_sync_state;
            DELETE FROM deal_attachments;
            DELETE FROM deal_links;
            DELETE FROM associated_sources;
            DELETE FROM action_entries;
            DELETE FROM campaign_progress_events;
            DELETE FROM campaign_cycles;
            DELETE FROM campaign_tiers;
            DELETE FROM campaign_rules;
            DELETE FROM deals;
            DELETE FROM attachments;
            DELETE FROM kv_store WHERE key IN ('last_message_rowid', 'last_transaction_rowid', 'ck_sync_engine_state', 'wechat_config_local_backup')
               OR key LIKE 'mileage_sms_seen:%';
            """)
            return mileageIDs
        }
        _ = try? await attachments.runGarbageCollection(graceInterval: 0)
        broadcast(.dealsSoftDeleted(ids: [], origin: .maintenance))
        broadcast(.mileageAccountsChanged(ids: clearedMileageIDs, origin: .maintenance))
        broadcast(.scanLogsChanged)
        broadcast(.transactionsChanged)
        broadcast(.walletChanged)
    }

    private func saveKV(key: String, value: Data) async throws {
        try await dbPool.write { db in
            try KVStoreRow(key: key, value: value, updatedAt: Date()).save(db)
        }
    }

    private func loadKV(key: String) async -> Data? {
        try? await dbPool.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM kv_store WHERE key = ?", arguments: [key])
        }
    }
}
