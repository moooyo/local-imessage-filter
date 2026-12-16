import Foundation
import GRDB

public enum SourceRepositoryError: Error, Equatable, Sendable {
    case sourceNotFound(String)
}

/// Aggregated queue and attachment health metrics for the Mac Operations Center.
public struct SourceHealthStats: Equatable, Sendable {
    public let totalCount: Int
    public let discoverPending: Int
    public let discoverDone: Int
    public let discoverFailed: Int
    public let factPending: Int
    public let factDone: Int
    public let factFailed: Int
    public let pendingAttachmentRetryCount: Int
    public let exhaustedAttachmentCount: Int
    public let latestCapturedAt: String?

    public init(
        totalCount: Int,
        discoverPending: Int,
        discoverDone: Int,
        discoverFailed: Int,
        factPending: Int,
        factDone: Int,
        factFailed: Int,
        pendingAttachmentRetryCount: Int,
        exhaustedAttachmentCount: Int,
        latestCapturedAt: String?
    ) {
        self.totalCount = totalCount
        self.discoverPending = discoverPending
        self.discoverDone = discoverDone
        self.discoverFailed = discoverFailed
        self.factPending = factPending
        self.factDone = factDone
        self.factFailed = factFailed
        self.pendingAttachmentRetryCount = pendingAttachmentRetryCount
        self.exhaustedAttachmentCount = exhaustedAttachmentCount
        self.latestCapturedAt = latestCapturedAt
    }

    public var failedCount: Int { max(discoverFailed, factFailed) }
}

/// Manages Mac-local `sources` dual-lane queue, atomic stream cursors in `local_kv`,
/// bounded `.icloud` attachment retries (max 2) and ambiguous `receipt_facts` confirmation flow.
public final class SourceRepository: Sendable {
    public static let maxAttachmentRetryAttempts = 2

    let db: any DatabaseWriter
    let undoScope: UUID
    public let receipts: ReceiptConfirmationService

    public init(container: DatabaseContainer) {
        self.db = container.writer
        undoScope = container.undoScope
        self.receipts = ReceiptConfirmationService(container: container)
    }

    // MARK: - Capture & Atomic Stream Cursors

    /// Captures a source row idempotently by `(stream_key, upstream_id)` and advances the cursor
    /// inside the exact same SQLite write transaction.
    @discardableResult
    public func captureSource(
        _ source: SourceRecord,
        cursorKey: String? = nil,
        cursorValue: Int64? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> SourceRecord {
        try db.write { db in
            let saved: SourceRecord
            if let uid = source.upstreamId,
               let existing = try SourceRecord
                .filter(Column("stream_key") == source.streamKey && Column("upstream_id") == uid)
                .fetchOne(db) {
                saved = existing
            } else {
                var inserted = source
                inserted.pendingFacts = []
                try inserted.insert(db)
                saved = inserted
            }

            if let cursorKey, let cursorValue {
                try LocalKVStore.writeCodable(cursorValue, key: cursorKey, in: db, now: now)
            }
            return saved
        }
    }

    public func readCursor(key: String) throws -> Int64? {
        try db.read { db in
            try LocalKVStore.readCodable(Int64.self, key: key, in: db)
        }
    }

    public func writeCursor(key: String, value: Int64, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            try LocalKVStore.writeCodable(value, key: key, in: db, now: now)
        }
    }

    /// Atomically initializes a stream's live and backfill cursors inside a single write transaction.
    /// If an interrupted prior state left only one cursor behind, repairs the missing cursor without discarding history.
    @discardableResult
    public func initializeStreamCursorsIfNeeded(
        liveKey: String,
        backfillKey: String,
        latestRowID: Int64,
        now: String = ISO8601Timestamp.string()
    ) throws -> (live: Int64, backfill: Int64) {
        try db.write { db in
            let existingLive = try LocalKVStore.readCodable(Int64.self, key: liveKey, in: db)
            let existingBackfill = try LocalKVStore.readCodable(Int64.self, key: backfillKey, in: db)

            switch (existingLive, existingBackfill) {
            case (let live?, let backfill?):
                return (live, backfill)
            case (nil, nil):
                let live = latestRowID
                let backfill = latestRowID + 1
                try LocalKVStore.writeCodable(live, key: liveKey, in: db, now: now)
                try LocalKVStore.writeCodable(backfill, key: backfillKey, in: db, now: now)
                return (live, backfill)
            case (let live?, nil):
                let backfill = live + 1
                try LocalKVStore.writeCodable(backfill, key: backfillKey, in: db, now: now)
                return (live, backfill)
            case (nil, let backfill?):
                let live = backfill > 0 ? (backfill - 1) : latestRowID
                try LocalKVStore.writeCodable(live, key: liveKey, in: db, now: now)
                return (live, backfill)
            }
        }
    }

    public func fetchPendingSources(limit: Int = 50) throws -> [SourceRecord] {
        try db.read { db in
            try SourceRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM sources
                    WHERE discover_status = 'pending'
                       OR (discover_status IN ('done', 'skipped') AND fact_status = 'pending')
                    ORDER BY received_at DESC
                    LIMIT ?
                """,
                arguments: [limit]
            )
        }
    }

    public func markSourceLaneStatus(
        sourceId: String,
        discoverStatus: LaneStatus? = nil,
        factStatus: LaneStatus? = nil,
        failureReason: String? = nil,
        expectedRevision: Int? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws {
        try db.write { db in
            guard var src = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw SourceRepositoryError.sourceNotFound(sourceId)
            }
            if let expectedRevision, src.revision != expectedRevision { return }
            if discoverStatus == .failed && src.discoverStatus != .pending { return }
            if factStatus == .failed && src.factStatus != .pending { return }
            if let d = discoverStatus { src.discoverStatus = d }
            if let f = factStatus { src.factStatus = f }
            src.failureReason = failureReason
            src.updatedAt = now
            try src.update(db)
        }
    }

    // MARK: - Bounded .icloud Attachment Retries (Max 2)

    public func listAttachmentRetrySources() throws -> [SourceRecord] {
        try db.read { db in
            try SourceRecord
                .filter(Column("attachment_retry_attempts") > 0 && Column("attachment_retry_attempts") <= Self.maxAttachmentRetryAttempts)
                .order(Column("received_at").desc)
                .fetchAll(db)
        }
    }

    /// Records a missing attachment retry attempt (stopping cleanly after `maxAttachmentRetryAttempts = 2`),
    /// or attaches newly materialized files and detected Vision QR regions and bumps `sources.revision`.
    @discardableResult
    public func updateAttachmentRetry(
        sourceId: String,
        materializedHashes: [String] = [],
        visionCodes: [VisionCodeRegion] = [],
        stillMissing: Bool = false,
        now: String = ISO8601Timestamp.string()
    ) throws -> SourceRecord {
        try db.write { db in
            guard var src = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw SourceRepositoryError.sourceNotFound(sourceId)
            }
            var changedMaterial = false
            if !materializedHashes.isEmpty {
                var merged = src.assetHashes
                for hash in materializedHashes {
                    let trimmed = hash.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !merged.contains(trimmed) else { continue }
                    merged.append(trimmed)
                }
                if merged != src.assetHashes {
                    src.assetHashes = merged
                    changedMaterial = true
                }
            }
            if !visionCodes.isEmpty {
                let mergedCodes = VisionCodeRegion.merging(src.visionCodes, with: visionCodes)
                if mergedCodes != src.visionCodes {
                    src.visionCodes = mergedCodes
                    changedMaterial = true
                }
            }
            if changedMaterial {
                src.revision += 1
                // Attachment-only changes leave the text blocks behind pending reviews intact.
                try db.execute(sql: """
                    UPDATE receipt_facts SET source_revision = ?, version = version + 1
                    WHERE source_id = ? AND decision = 'pending'
                    """, arguments: [src.revision, src.id])
                src.discoverStatus = .pending
                src.failureReason = nil
            }
            if stillMissing {
                let next = src.attachmentRetryAttempts + 1
                // Cap at maxAttachmentRetryAttempts + 1 (terminal exhausted state) so retries stop cleanly.
                src.attachmentRetryAttempts = min(next, Self.maxAttachmentRetryAttempts + 1)
            } else {
                src.attachmentRetryAttempts = 0
            }
            src.updatedAt = now
            try src.update(db)
            return src
        }
    }

    /// Read the original material and current reviews in a single snapshot,
    /// recomputing live allowance-pool candidates for pending pool receipts.
    public func fetchSourcesWithPendingFacts() throws -> [SourceRecord] {
        try db.read { try ReceiptFact.pendingSources(in: $0) }
    }

    // MARK: - Source Inspection, Failure Recovery & Reanalysis Queries

    public func fetchSource(id: String) throws -> SourceRecord? {
        try db.read { db in
            try SourceRecord.fetchOne(db, key: id)
        }
    }

    public func fetchSources(ids: [String]) throws -> [SourceRecord] {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [] }
        return try db.read { db in
            try SourceRecord
                .filter(unique.contains(Column("id")))
                .order(Column("received_at").desc, Column("id").asc)
                .fetchAll(db)
        }
    }

    public func fetchSources(
        from startISO: String? = nil,
        to endISO: String? = nil,
        limit: Int? = nil
    ) throws -> [SourceRecord] {
        try db.read { db in
            var req = SourceRecord.all()
            if let startISO {
                req = req.filter(sql: "julianday(received_at) >= julianday(?)", arguments: [startISO])
            }
            if let endISO {
                req = req.filter(sql: "julianday(received_at) <= julianday(?)", arguments: [endISO])
            }
            req = req.order(Column("received_at").desc, Column("id").asc)
            if let limit {
                req = req.limit(max(0, limit))
            }
            return try req.fetchAll(db)
        }
    }

    /// Fetches all original sources linked to an offer (via `source_ids_json` and `evidence_json`).
    public func fetchSources(forOfferId offerId: String) throws -> [SourceRecord] {
        try db.read { db in
            guard let offer = try OfferRecord.fetchOne(db, key: offerId) else {
                return []
            }
            var ids = Set(offer.sourceIds)
            for ev in offer.evidence {
                ids.insert(ev.sourceId)
            }
            guard !ids.isEmpty else { return [] }
            return try SourceRecord
                .filter(ids.contains(Column("id")))
                .order(Column("received_at").desc, Column("id").asc)
                .fetchAll(db)
        }
    }

    public func fetchFailedSources(limit: Int = 100) throws -> [SourceRecord] {
        try db.read { db in
            try SourceRecord
                .filter(Column("discover_status") == LaneStatus.failed.rawValue || Column("fact_status") == LaneStatus.failed.rawValue)
                .order(Column("updated_at").desc, Column("received_at").desc)
                .limit(max(0, limit))
                .fetchAll(db)
        }
    }

    /// Resets failed `discover_status` / `fact_status` lanes back to `.pending` and clears `failure_reason`.
    @discardableResult
    public func retryFailedSources(
        ids: [String]? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> Int {
        try db.write { db in
            var req = SourceRecord.filter(
                Column("discover_status") == LaneStatus.failed.rawValue
                    || Column("fact_status") == LaneStatus.failed.rawValue
            )
            if let ids {
                let unique = Array(Set(ids))
                guard !unique.isEmpty else { return 0 }
                req = req.filter(unique.contains(Column("id")))
            }
            let failed = try req.fetchAll(db)
            for var src in failed {
                if src.discoverStatus == .failed { src.discoverStatus = .pending }
                if src.factStatus == .failed { src.factStatus = .pending }
                src.failureReason = nil
                src.updatedAt = now
                try src.update(db)
            }
            return failed.count
        }
    }

    /// Requeues existing sources for reanalysis on the requested lane(s), clearing any prior `failure_reason`.
    @discardableResult
    public func requeueSourcesForReanalysis(
        ids: [String],
        resetDiscover: Bool = true,
        resetFact: Bool = true,
        now: String = ISO8601Timestamp.string()
    ) throws -> Int {
        guard resetDiscover || resetFact else { return 0 }
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return 0 }
        return try db.write { db in
            let sources = try SourceRecord.filter(unique.contains(Column("id"))).fetchAll(db)
            for var src in sources {
                if resetDiscover { src.discoverStatus = .pending }
                if resetFact { src.factStatus = .pending }
                src.failureReason = nil
                src.updatedAt = now
                try src.update(db)
            }
            return sources.count
        }
    }

    public func fetchSourceStats() throws -> SourceHealthStats {
        try db.read { db in
            let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT
                        COUNT(*) AS total_count,
                        SUM(CASE WHEN discover_status = 'pending' THEN 1 ELSE 0 END) AS discover_pending,
                        SUM(CASE WHEN discover_status = 'done' THEN 1 ELSE 0 END) AS discover_done,
                        SUM(CASE WHEN discover_status = 'failed' THEN 1 ELSE 0 END) AS discover_failed,
                        SUM(CASE WHEN fact_status = 'pending' THEN 1 ELSE 0 END) AS fact_pending,
                        SUM(CASE WHEN fact_status = 'done' THEN 1 ELSE 0 END) AS fact_done,
                        SUM(CASE WHEN fact_status = 'failed' THEN 1 ELSE 0 END) AS fact_failed,
                        SUM(CASE WHEN attachment_retry_attempts > 0 AND attachment_retry_attempts <= ? THEN 1 ELSE 0 END) AS pending_attach,
                        SUM(CASE WHEN attachment_retry_attempts > ? THEN 1 ELSE 0 END) AS exhausted_attach,
                        MAX(received_at) AS latest_captured_at
                    FROM sources
                """,
                arguments: [Self.maxAttachmentRetryAttempts, Self.maxAttachmentRetryAttempts]
            )
            return SourceHealthStats(
                totalCount: row?["total_count"] ?? 0,
                discoverPending: row?["discover_pending"] ?? 0,
                discoverDone: row?["discover_done"] ?? 0,
                discoverFailed: row?["discover_failed"] ?? 0,
                factPending: row?["fact_pending"] ?? 0,
                factDone: row?["fact_done"] ?? 0,
                factFailed: row?["fact_failed"] ?? 0,
                pendingAttachmentRetryCount: row?["pending_attach"] ?? 0,
                exhaustedAttachmentCount: row?["exhausted_attach"] ?? 0,
                latestCapturedAt: row?["latest_captured_at"]
            )
        }
    }
}
