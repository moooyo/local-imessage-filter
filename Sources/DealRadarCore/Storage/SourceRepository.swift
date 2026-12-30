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
    public let smsCount: Int
    public let wechatCount: Int
    public let smsFlaggedCount: Int
    public let wechatFlaggedCount: Int
    public let latestSMSReceivedAt: String?
    public let latestWeChatReceivedAt: String?
    public let todayProcessedCount: Int
    public let wechatGroupStreamCount: Int
    public let wechatOfficialStreamCount: Int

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
        latestCapturedAt: String?,
        smsCount: Int = 0,
        wechatCount: Int = 0,
        smsFlaggedCount: Int = 0,
        wechatFlaggedCount: Int = 0,
        latestSMSReceivedAt: String? = nil,
        latestWeChatReceivedAt: String? = nil,
        todayProcessedCount: Int = 0,
        wechatGroupStreamCount: Int = 0,
        wechatOfficialStreamCount: Int = 0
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
        self.smsCount = smsCount
        self.wechatCount = wechatCount
        self.smsFlaggedCount = smsFlaggedCount
        self.wechatFlaggedCount = wechatFlaggedCount
        self.latestSMSReceivedAt = latestSMSReceivedAt
        self.latestWeChatReceivedAt = latestWeChatReceivedAt
        self.todayProcessedCount = todayProcessedCount
        self.wechatGroupStreamCount = wechatGroupStreamCount
        self.wechatOfficialStreamCount = wechatOfficialStreamCount
    }

    public var failedCount: Int { max(discoverFailed, factFailed) }
}

/// Chronological conversation context surrounding a captured `SourceRecord`.
public struct SourceContextWindow: Equatable, Sendable {
    public let target: SourceRecord
    public let messages: [SourceRecord]
    public let hasEarlier: Bool
    public let hasLater: Bool

    public init(target: SourceRecord, messages: [SourceRecord], hasEarlier: Bool, hasLater: Bool) {
        self.target = target
        self.messages = messages
        self.hasEarlier = hasEarlier
        self.hasLater = hasLater
    }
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

    /// Captures a batch of sources and advances the optional stream cursor inside a single SQLite write transaction,
    /// eliminating N+1 write transactions & WAL commits during sleep-wake or burst message polling.
    @discardableResult
    public func captureSourcesBatch(
        _ sources: [SourceRecord],
        cursorKey: String? = nil,
        cursorValue: Int64? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> [SourceRecord] {
        guard !sources.isEmpty || (cursorKey != nil && cursorValue != nil) else { return [] }
        return try db.write { db in
            var savedList: [SourceRecord] = []
            savedList.reserveCapacity(sources.count)
            for source in sources {
                if let uid = source.upstreamId,
                   let existing = try SourceRecord
                    .filter(Column("stream_key") == source.streamKey && Column("upstream_id") == uid)
                    .fetchOne(db) {
                    savedList.append(existing)
                } else {
                    var inserted = source
                    inserted.pendingFacts = []
                    try inserted.insert(db)
                    savedList.append(inserted)
                }
            }
            if let cursorKey, let cursorValue {
                try LocalKVStore.writeCodable(cursorValue, key: cursorKey, in: db, now: now)
            }
            return savedList
        }
    }

    /// Batch-fetches `SourceRecord`s by ID in a single SQLite read transaction.
    public func fetchSources(ids: [String]) throws -> [String: SourceRecord] {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [:] }
        return try db.read { db in
            let rows = try SourceRecord.filter(keys: unique).fetchAll(db)
            return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        }
    }

    /// Lightweight ID-only existence check avoiding hydrating multi-KB `raw_text`/`blocks_json` columns.
    public func fetchExistingSourceIDs(ids: [String]) throws -> Set<String> {
        let unique = Array(Set(ids))
        guard !unique.isEmpty else { return [] }
        return try db.read { db in
            var existing = Set<String>()
            existing.reserveCapacity(unique.count)
            let chunkSize = 400
            for start in stride(from: 0, to: unique.count, by: chunkSize) {
                let chunk = Array(unique[start..<min(start + chunkSize, unique.count)])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let found = try String.fetchAll(
                    db,
                    sql: "SELECT id FROM sources WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(chunk)
                )
                existing.formUnion(found)
            }
            return existing
        }
    }

    /// Fetches a captured `SourceRecord` together with chronological neighboring messages in the same stream
    /// (same WeChat group / official account, or same SMS sender shortcode) for on-demand context inspection.
    public func fetchSourceContext(
        sourceId: String,
        beforeCount: Int = 6,
        afterCount: Int = 6
    ) throws -> SourceContextWindow? {
        try db.read { db in
            guard let target = try SourceRecord.fetchOne(db, key: sourceId) else {
                return nil
            }
            guard target.kind == .wxGroup || target.kind == .wxOfficial || target.kind == .messages else {
                return SourceContextWindow(target: target, messages: [target], hasEarlier: false, hasLater: false)
            }

            let safeBefore = max(0, beforeCount)
            let safeAfter = max(0, afterCount)
            let filterSameSender = (target.kind == .messages && target.senderId != nil)

            let earlierSQL: String
            let earlierArgs: StatementArguments
            if filterSameSender, let sender = target.senderId {
                earlierSQL = """
                    SELECT * FROM sources
                    WHERE stream_key = ? AND sender_id = ? AND id != ?
                      AND (received_at < ? OR (received_at = ? AND id < ?))
                    ORDER BY received_at DESC, id DESC
                    LIMIT ?
                """
                earlierArgs = [target.streamKey, sender, target.id, target.receivedAt, target.receivedAt, target.id, safeBefore + 1]
            } else {
                earlierSQL = """
                    SELECT * FROM sources
                    WHERE stream_key = ? AND id != ?
                      AND (received_at < ? OR (received_at = ? AND id < ?))
                    ORDER BY received_at DESC, id DESC
                    LIMIT ?
                """
                earlierArgs = [target.streamKey, target.id, target.receivedAt, target.receivedAt, target.id, safeBefore + 1]
            }

            let laterSQL: String
            let laterArgs: StatementArguments
            if filterSameSender, let sender = target.senderId {
                laterSQL = """
                    SELECT * FROM sources
                    WHERE stream_key = ? AND sender_id = ? AND id != ?
                      AND (received_at > ? OR (received_at = ? AND id > ?))
                    ORDER BY received_at ASC, id ASC
                    LIMIT ?
                """
                laterArgs = [target.streamKey, sender, target.id, target.receivedAt, target.receivedAt, target.id, safeAfter + 1]
            } else {
                laterSQL = """
                    SELECT * FROM sources
                    WHERE stream_key = ? AND id != ?
                      AND (received_at > ? OR (received_at = ? AND id > ?))
                    ORDER BY received_at ASC, id ASC
                    LIMIT ?
                """
                laterArgs = [target.streamKey, target.id, target.receivedAt, target.receivedAt, target.id, safeAfter + 1]
            }

            let rawEarlier = try SourceRecord.fetchAll(db, sql: earlierSQL, arguments: earlierArgs)
            let rawLater = try SourceRecord.fetchAll(db, sql: laterSQL, arguments: laterArgs)
            let hasEarlier = rawEarlier.count > safeBefore
            let hasLater = rawLater.count > safeAfter
            let earlier = Array(rawEarlier.prefix(safeBefore).reversed())
            let later = Array(rawLater.prefix(safeAfter))
            return SourceContextWindow(
                target: target,
                messages: earlier + [target] + later,
                hasEarlier: hasEarlier,
                hasLater: hasLater
            )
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

    public func readKV<T: Codable>(_ type: T.Type, key: String) throws -> T? {
        try db.read { db in
            try LocalKVStore.readCodable(type, key: key, in: db)
        }
    }

    public func writeKV<T: Codable>(_ value: T, key: String, now: String = ISO8601Timestamp.string()) throws {
        try db.write { db in
            try LocalKVStore.writeCodable(value, key: key, in: db, now: now)
        }
    }

    /// Updates a source's text/blocks/attachments when delayed upstream material (e.g. a wx-db official-account
    /// article body) arrives, incrementing `revision` and re-queuing discovery without duplicating the source row.
    @discardableResult
    public func updateSourceMaterial(
        sourceId: String,
        rawText: String,
        blocks: [SourceBlock],
        assetHashes: [String]? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> SourceRecord {
        try db.write { db in
            guard var src = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw SourceRepositoryError.sourceNotFound(sourceId)
            }
            var changed = false
            if src.rawText != rawText {
                src.rawText = rawText
                changed = true
            }
            if src.blocks != blocks {
                src.blocks = blocks
                changed = true
            }
            if let assetHashes {
                var merged = src.assetHashes
                for hash in assetHashes where !hash.isEmpty && !merged.contains(hash) {
                    merged.append(hash)
                }
                if merged != src.assetHashes {
                    src.assetHashes = merged
                    changed = true
                }
            }
            if changed {
                src.revision += 1
                // Keep pending receipt reviews synchronized with the upgraded source revision so they stay confirmable.
                try db.execute(sql: """
                    UPDATE receipt_facts SET source_revision = ?, version = version + 1
                    WHERE source_id = ? AND decision = 'pending'
                    """, arguments: [src.revision, src.id])
                src.discoverStatus = .pending
                src.failureReason = nil
                src.updatedAt = now
                try src.update(db)
            }
            return src
        }
    }

    /// Atomically initializes a stream's live cursor inside a single write transaction.
    @discardableResult
    public func initializeLiveCursorIfNeeded(
        liveKey: String,
        latestRowID: Int64,
        now: String = ISO8601Timestamp.string()
    ) throws -> Int64 {
        try db.write { db in
            if let existingLive = try LocalKVStore.readCodable(Int64.self, key: liveKey, in: db) {
                return existingLive
            }
            try LocalKVStore.writeCodable(latestRowID, key: liveKey, in: db, now: now)
            return latestRowID
        }
    }

    /// Fast O(1) partial-index existence check (`idx_sources_pending`) before waking AI health probes.
    /// Excludes pure-image sources actively awaiting `.icloud` attachment download (`1...maxAttachmentRetryAttempts`)
    /// so `processPendingQueue` does not busy-loop before `retryPendingAttachments` materializes them.
    public func hasPendingSources() throws -> Bool {
        try db.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT 1 FROM sources
                    WHERE (discover_status = 'pending' OR fact_status = 'pending')
                      AND (discover_status = 'pending' OR discover_status IN ('done', 'skipped'))
                      AND NOT (
                          attachment_retry_attempts > 0
                          AND attachment_retry_attempts <= ?
                          AND asset_hashes_json = '[]'
                          AND TRIM(raw_text) = ''
                      )
                    LIMIT 1
                """,
                arguments: [Self.maxAttachmentRetryAttempts]
            ) != nil
        }
    }

    /// Fast O(1) partial-index check (`idx_sources_retry`) for sources awaiting delayed `.icloud` attachment retries.
    public func hasPendingAttachmentRetries() throws -> Bool {
        try db.read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT 1 FROM sources
                    WHERE attachment_retry_attempts > 0 AND attachment_retry_attempts <= ?
                    LIMIT 1
                """,
                arguments: [Self.maxAttachmentRetryAttempts]
            ) != nil
        }
    }

    public func fetchPendingSources(limit: Int = 50) throws -> [SourceRecord] {
        try db.read { db in
            try SourceRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM sources
                    WHERE (discover_status = 'pending' OR fact_status = 'pending')
                      AND (discover_status = 'pending' OR discover_status IN ('done', 'skipped'))
                      AND NOT (
                          attachment_retry_attempts > 0
                          AND attachment_retry_attempts <= ?
                          AND asset_hashes_json = '[]'
                          AND TRIM(raw_text) = ''
                      )
                    ORDER BY
                        CASE kind
                            WHEN 'manual' THEN 0
                            WHEN 'poster' THEN 0
                            WHEN 'messages' THEN 1
                            WHEN 'wx_official' THEN 2
                            ELSE 3
                        END ASC,
                        received_at DESC
                    LIMIT ?
                """,
                arguments: [Self.maxAttachmentRetryAttempts, limit]
            )
        }
    }

    /// Returns distinct `offer_id` values for applied `.enrollment` `receipt_facts` recorded by `sourceId`.
    public func fetchAppliedEnrollmentOfferIds(forSourceId sourceId: String) throws -> [String] {
        try db.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT offer_id
                    FROM receipt_facts
                    WHERE source_id = ?
                      AND category = ?
                      AND decision = ?
                      AND offer_id IS NOT NULL
                    ORDER BY offer_id ASC
                """,
                arguments: [sourceId, FactCategory.enrollment.rawValue, ReceiptFact.Decision.applied.rawValue]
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
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT revision, discover_status, fact_status FROM sources WHERE id = ?",
                arguments: [sourceId]
            ) else {
                throw SourceRepositoryError.sourceNotFound(sourceId)
            }
            let currentRevision: Int = row["revision"]
            let currentDiscover: String = row["discover_status"]
            let currentFact: String = row["fact_status"]
            if let expectedRevision, currentRevision != expectedRevision { return }
            if discoverStatus == .failed && currentDiscover != LaneStatus.pending.rawValue { return }
            if factStatus == .failed && currentFact != LaneStatus.pending.rawValue { return }
            let nextDiscover = discoverStatus?.rawValue ?? currentDiscover
            let nextFact = factStatus?.rawValue ?? currentFact
            try db.execute(
                sql: """
                    UPDATE sources
                    SET discover_status = ?, fact_status = ?, failure_reason = ?, updated_at = ?
                    WHERE id = ?
                """,
                arguments: [nextDiscover, nextFact, failureReason, now, sourceId]
            )
        }
    }

    /// Atomically marks a batch of pending noise sources as `done` on both lanes in a single SQLite write transaction
    /// using narrow column-only `UPDATE` statements (avoiding fetching/rewriting multi-KB `raw_text` and `blocks_json`).
    @discardableResult
    public func markSourcesDoneBatch(
        _ targets: [(id: String, expectedRevision: Int)],
        now: String = ISO8601Timestamp.string()
    ) throws -> Int {
        guard !targets.isEmpty else { return 0 }
        return try db.write { db in
            var updated = 0
            let sql = """
                UPDATE sources
                SET discover_status = CASE WHEN discover_status = 'pending' THEN 'done' ELSE discover_status END,
                    fact_status = CASE WHEN fact_status = 'pending' THEN 'done' ELSE fact_status END,
                    failure_reason = NULL,
                    updated_at = ?
                WHERE id = ?
                  AND revision = ?
                  AND (discover_status = 'pending' OR fact_status = 'pending')
            """
            for (id, expectedRev) in targets {
                try db.execute(sql: sql, arguments: [now, id, expectedRev])
                updated += db.changesCount
            }
            return updated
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
            req = req.order(sql: "julianday(received_at) DESC, id ASC")
            if let limit {
                req = req.limit(max(0, limit))
            }
            return try req.fetchAll(db)
        }
    }

    /// Fetches personal SMS and official-account bank notices received on or after `startISO`,
    /// ordered chronologically for deterministic spend-progress rescan.
    public func fetchBankNoticeSources(since startISO: String) throws -> [SourceRecord] {
        try db.read { db in
            try SourceRecord
                .filter([SourceKind.messages.rawValue, SourceKind.wxOfficial.rawValue].contains(Column("kind")))
                .filter(sql: "julianday(received_at) >= julianday(?)", arguments: [startISO])
                .order(sql: "julianday(received_at) ASC, id ASC")
                .fetchAll(db)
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

    /// Resets failed `discover_status` / `fact_status` lanes back to `.pending` and clears `failure_reason`
    /// using narrow column-only `UPDATE` statements (avoiding WAL rewrite of multi-KB `raw_text`/`blocks_json`).
    @discardableResult
    public func retryFailedSources(
        ids: [String]? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> Int {
        try db.write { db in
            if let ids {
                let unique = Array(Set(ids))
                guard !unique.isEmpty else { return 0 }
                var total = 0
                let chunkSize = 400
                for start in stride(from: 0, to: unique.count, by: chunkSize) {
                    let chunk = Array(unique[start..<min(start + chunkSize, unique.count)])
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    var args: [any DatabaseValueConvertible] = [now]
                    args.append(contentsOf: chunk)
                    try db.execute(
                        sql: """
                            UPDATE sources
                            SET discover_status = CASE WHEN discover_status = 'failed' THEN 'pending' ELSE discover_status END,
                                fact_status = CASE WHEN fact_status = 'failed' THEN 'pending' ELSE fact_status END,
                                failure_reason = NULL,
                                updated_at = ?
                            WHERE (discover_status = 'failed' OR fact_status = 'failed')
                              AND id IN (\(placeholders))
                        """,
                        arguments: StatementArguments(args)
                    )
                    total += db.changesCount
                }
                return total
            }
            try db.execute(
                sql: """
                    UPDATE sources
                    SET discover_status = CASE WHEN discover_status = 'failed' THEN 'pending' ELSE discover_status END,
                        fact_status = CASE WHEN fact_status = 'failed' THEN 'pending' ELSE fact_status END,
                        failure_reason = NULL,
                        updated_at = ?
                    WHERE discover_status = 'failed' OR fact_status = 'failed'
                """,
                arguments: [now]
            )
            return db.changesCount
        }
    }

    /// Requeues existing sources for reanalysis on the requested lane(s), clearing any prior `failure_reason`
    /// using narrow column-only `UPDATE` statements. When `resetDiscover` is true, increments `sources.revision`
    /// and synchronizes pending `receipt_facts.source_revision` so `OfferRepository.commitDiscovery` applies
    /// corrected non-nil fields as a new source revision.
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
            var setClauses: [String] = []
            if resetDiscover {
                setClauses.append("discover_status = 'pending'")
                setClauses.append("revision = revision + 1")
            }
            if resetFact { setClauses.append("fact_status = 'pending'") }
            setClauses.append("failure_reason = NULL")
            setClauses.append("updated_at = ?")
            let setSQL = setClauses.joined(separator: ", ")

            var total = 0
            let chunkSize = 400
            for start in stride(from: 0, to: unique.count, by: chunkSize) {
                let chunk = Array(unique[start..<min(start + chunkSize, unique.count)])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                var args: [any DatabaseValueConvertible] = [now]
                args.append(contentsOf: chunk)
                try db.execute(
                    sql: "UPDATE sources SET \(setSQL) WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(args)
                )
                total += db.changesCount
                if resetDiscover {
                    try db.execute(
                        sql: """
                            UPDATE receipt_facts
                            SET source_revision = (SELECT revision FROM sources WHERE sources.id = receipt_facts.source_id),
                                version = version + 1
                            WHERE decision = 'pending' AND source_id IN (\(placeholders))
                        """,
                        arguments: StatementArguments(chunk)
                    )
                }
            }
            return total
        }
    }

    public func fetchSourceStats(
        todayRange: (startISO: String, endISO: String)? = nil
    ) throws -> SourceHealthStats {
        let range = todayRange ?? Self.localDayUTCRange()
        return try db.read { db in
            try Self.fetchSourceStats(in: db, todayRange: range)
        }
    }

    public static func fetchSourceStats(
        in db: Database,
        todayRange: (startISO: String, endISO: String)
    ) throws -> SourceHealthStats {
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
                    MAX(received_at) AS latest_captured_at,
                    SUM(CASE WHEN kind = 'messages' THEN 1 ELSE 0 END) AS sms_count,
                    SUM(CASE WHEN kind IN ('wx_group', 'wx_official') THEN 1 ELSE 0 END) AS wechat_count,
                    SUM(CASE WHEN kind = 'messages' AND error_flag = 1 THEN 1 ELSE 0 END) AS sms_flagged,
                    SUM(CASE WHEN kind IN ('wx_group', 'wx_official') AND error_flag = 1 THEN 1 ELSE 0 END) AS wechat_flagged,
                    MAX(CASE WHEN kind = 'messages' THEN received_at END) AS latest_sms_at,
                    MAX(CASE WHEN kind IN ('wx_group', 'wx_official') THEN received_at END) AS latest_wechat_at,
                    SUM(CASE WHEN kind IN ('messages', 'wx_group', 'wx_official')
                              AND (discover_status = 'done' OR fact_status = 'done')
                              AND COALESCE(NULLIF(updated_at, ''), received_at) >= ?
                              AND COALESCE(NULLIF(updated_at, ''), received_at) < ?
                             THEN 1 ELSE 0 END) AS today_processed,
                    COUNT(DISTINCT CASE WHEN kind = 'wx_group' THEN stream_key END) AS wx_group_streams,
                    COUNT(DISTINCT CASE WHEN kind = 'wx_official' THEN stream_key END) AS wx_official_streams
                FROM sources
            """,
            arguments: [Self.maxAttachmentRetryAttempts, Self.maxAttachmentRetryAttempts, todayRange.startISO, todayRange.endISO]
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
            latestCapturedAt: row?["latest_captured_at"],
            smsCount: row?["sms_count"] ?? 0,
            wechatCount: row?["wechat_count"] ?? 0,
            smsFlaggedCount: row?["sms_flagged"] ?? 0,
            wechatFlaggedCount: row?["wechat_flagged"] ?? 0,
            latestSMSReceivedAt: row?["latest_sms_at"],
            latestWeChatReceivedAt: row?["latest_wechat_at"],
            todayProcessedCount: row?["today_processed"] ?? 0,
            wechatGroupStreamCount: row?["wx_group_streams"] ?? 0,
            wechatOfficialStreamCount: row?["wx_official_streams"] ?? 0
        )
    }

    public static func localDayUTCRange(
        for date: CivilDate? = nil,
        timeZoneIdentifier: String = TimeZone.current.identifier
    ) -> (startISO: String, endISO: String) {
        let day = date ?? ISO8601Timestamp.civilDate(from: Date(), timeZoneIdentifier: timeZoneIdentifier)
        let start = day.date(in: timeZoneIdentifier, hour: 0, minute: 0) ?? Date()
        let end = day.addingDays(1).date(in: timeZoneIdentifier, hour: 0, minute: 0) ?? start.addingTimeInterval(86_400)
        return (ISO8601Timestamp.string(from: start), ISO8601Timestamp.string(from: end))
    }

    // MARK: - Consumed Message Log (SMS vs WeChat Separated) & Error-Case Tagging

    private struct FlaggedErrorCaseJSONLRow: Encodable {
        let sourceId: String
        let channel: String
        let kind: String
        let streamKey: String
        let senderId: String?
        let receivedAt: String
        let rawText: String
        let outcome: String
        let linkedOfferIds: [String]
        let linkedReceiptFactIds: [String]
        let errorCategory: String?
        let errorNote: String?
        let flaggedAt: String?

        enum CodingKeys: String, CodingKey {
            case sourceId = "source_id"
            case channel
            case kind
            case streamKey = "stream_key"
            case senderId = "sender_id"
            case receivedAt = "received_at"
            case rawText = "raw_text"
            case outcome
            case linkedOfferIds = "linked_offer_ids"
            case linkedReceiptFactIds = "linked_receipt_fact_ids"
            case errorCategory = "error_category"
            case errorNote = "error_note"
            case flaggedAt = "flagged_at"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(sourceId, forKey: .sourceId)
            try c.encode(channel, forKey: .channel)
            try c.encode(kind, forKey: .kind)
            try c.encode(streamKey, forKey: .streamKey)
            try c.encode(senderId, forKey: .senderId)
            try c.encode(receivedAt, forKey: .receivedAt)
            try c.encode(rawText, forKey: .rawText)
            try c.encode(outcome, forKey: .outcome)
            try c.encode(linkedOfferIds, forKey: .linkedOfferIds)
            try c.encode(linkedReceiptFactIds, forKey: .linkedReceiptFactIds)
            try c.encode(errorCategory, forKey: .errorCategory)
            try c.encode(errorNote, forKey: .errorNote)
            try c.encode(flaggedAt, forKey: .flaggedAt)
        }
    }

    public func fetchConsumedSources(
        channel: ConsumedSourceChannel? = nil,
        outcome: SourceConsumptionOutcome? = nil,
        flaggedOnly: Bool = false,
        limit: Int = 200
    ) throws -> [ConsumedSourceSummary] {
        guard limit > 0 else { return [] }
        return try db.read { db in
            try Self.queryConsumedSources(
                channel: channel,
                outcome: outcome,
                flaggedOnly: flaggedOnly,
                limit: limit,
                in: db
            )
        }
    }

    @discardableResult
    public func flagSourceError(
        id: String,
        category: SourceErrorCategory,
        note: String? = nil,
        now: String = ISO8601Timestamp.string()
    ) throws -> SourceRecord {
        try db.write { db in
            guard var src = try SourceRecord.fetchOne(db, key: id) else {
                throw SourceRepositoryError.sourceNotFound(id)
            }
            src.errorFlag = true
            src.errorCategory = category
            let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
            src.errorNote = (trimmed?.isEmpty == false) ? trimmed : nil
            src.flaggedAt = now
            src.updatedAt = now
            try src.update(db)
            return src
        }
    }

    @discardableResult
    public func clearSourceError(
        id: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> SourceRecord {
        try db.write { db in
            guard var src = try SourceRecord.fetchOne(db, key: id) else {
                throw SourceRepositoryError.sourceNotFound(id)
            }
            src.errorFlag = false
            src.errorCategory = nil
            src.errorNote = nil
            src.flaggedAt = nil
            src.updatedAt = now
            try src.update(db)
            return src
        }
    }

    public func exportFlaggedErrorCasesJSONL(channel: ConsumedSourceChannel? = nil) throws -> String {
        let summaries = try db.read { db in
            try Self.queryConsumedSources(
                channel: channel,
                outcome: nil,
                flaggedOnly: true,
                limit: nil,
                in: db
            )
        }
        guard !summaries.isEmpty else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var lines: [String] = []
        lines.reserveCapacity(summaries.count)
        for item in summaries {
            let payload = FlaggedErrorCaseJSONLRow(
                sourceId: item.source.id,
                channel: item.channel.rawValue,
                kind: item.source.kind.rawValue,
                streamKey: item.source.streamKey,
                senderId: item.source.senderId,
                receivedAt: item.source.receivedAt,
                rawText: item.source.rawText,
                outcome: item.outcome.rawValue,
                linkedOfferIds: item.linkedOfferIds,
                linkedReceiptFactIds: item.linkedReceiptFactIds,
                errorCategory: item.source.errorCategory?.rawValue,
                errorNote: item.source.errorNote,
                flaggedAt: item.source.flaggedAt
            )
            let data = try encoder.encode(payload)
            if let line = String(data: data, encoding: .utf8) {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func queryConsumedSources(
        channel: ConsumedSourceChannel?,
        outcome: SourceConsumptionOutcome?,
        flaggedOnly: Bool,
        limit: Int?,
        in db: Database
    ) throws -> [ConsumedSourceSummary] {
        if let limit, limit <= 0 { return [] }

        struct NarrowRow {
            let id: String
            let kind: SourceKind
            let discoverStatus: LaneStatus
            let factStatus: LaneStatus
            let jd: Double
        }

        struct MatchedMeta {
            let id: String
            let kind: SourceKind
            let outcome: SourceConsumptionOutcome
            let linkedOffers: [String]
            let linkedFacts: [String]
        }

        var staticPredicates: [String] = []
        var staticArgs: [any DatabaseValueConvertible] = []
        if flaggedOnly {
            staticPredicates.append("error_flag = 1")
        }
        let sqlExactOutcome: Bool
        switch outcome {
        case nil:
            sqlExactOutcome = true
        case .failed:
            staticPredicates.append("(discover_status = ? OR fact_status = ?)")
            staticArgs.append(LaneStatus.failed.rawValue)
            staticArgs.append(LaneStatus.failed.rawValue)
            sqlExactOutcome = true
        case .pending:
            staticPredicates.append("discover_status != ? AND fact_status != ? AND (discover_status = ? OR fact_status = ?)")
            staticArgs.append(LaneStatus.failed.rawValue)
            staticArgs.append(LaneStatus.failed.rawValue)
            staticArgs.append(LaneStatus.pending.rawValue)
            staticArgs.append(LaneStatus.pending.rawValue)
            sqlExactOutcome = true
        case .ingested, .merged, .filteredOut:
            staticPredicates.append("discover_status != ? AND fact_status != ? AND discover_status != ? AND fact_status != ?")
            staticArgs.append(LaneStatus.failed.rawValue)
            staticArgs.append(LaneStatus.failed.rawValue)
            staticArgs.append(LaneStatus.pending.rawValue)
            staticArgs.append(LaneStatus.pending.rawValue)
            sqlExactOutcome = false
        }

        // Stream each source kind independently over `idx_sources_kind_received_jd` (or `idx_sources_received_jd` /
        // `idx_sources_flagged_jd` when channel is nil) with keyset pagination so SQLite never builds a temp B-tree
        // for multi-kind channels (`.wechat`, `.manualImport`) and never pays O(N^2) OFFSET costs.
        let streamKinds: [String?] = switch channel {
        case nil: [nil]
        case .sms: [SourceKind.messages.rawValue]
        case .wechat: [SourceKind.wxGroup.rawValue, SourceKind.wxOfficial.rawValue]
        case .manualImport: [SourceKind.manual.rawValue, SourceKind.poster.rawValue]
        }

        final class KindStream {
            let kindFilter: String?
            var buffer: [NarrowRow] = []
            var cursorIndex: Int = 0
            var lastJD: Double?
            var lastID: String?
            var exhausted: Bool = false

            init(kindFilter: String?) {
                self.kindFilter = kindFilter
            }

            func peek(
                batchSize: Int,
                staticPredicates: [String],
                staticArgs: [any DatabaseValueConvertible],
                in db: Database
            ) throws -> NarrowRow? {
                if cursorIndex < buffer.count {
                    return buffer[cursorIndex]
                }
                if exhausted { return nil }
                var preds: [String] = []
                var args: [any DatabaseValueConvertible] = []
                if let kindFilter {
                    preds.append("kind = ?")
                    args.append(kindFilter)
                }
                preds.append(contentsOf: staticPredicates)
                args.append(contentsOf: staticArgs)
                if let lastJD, let lastID {
                    preds.append("(julianday(received_at) < ? OR (julianday(received_at) = ? AND id > ?))")
                    args.append(lastJD)
                    args.append(lastJD)
                    args.append(lastID)
                }
                let whereSQL = preds.isEmpty ? "" : "WHERE " + preds.joined(separator: " AND ")
                let limitSQL = batchSize > 0 ? "LIMIT \(batchSize)" : ""
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT id, kind, discover_status, fact_status, julianday(received_at) AS jd
                        FROM sources
                        \(whereSQL)
                        ORDER BY julianday(received_at) DESC, id ASC
                        \(limitSQL)
                    """,
                    arguments: StatementArguments(args)
                )
                buffer = rows.compactMap { row in
                    guard let id: String = row["id"],
                          let rawKind: String = row["kind"],
                          let kind = SourceKind(rawValue: rawKind),
                          let rawDisc: String = row["discover_status"],
                          let disc = LaneStatus(rawValue: rawDisc),
                          let rawFact: String = row["fact_status"],
                          let fact = LaneStatus(rawValue: rawFact) else {
                        return nil
                    }
                    let jd: Double = row["jd"] ?? 0
                    return NarrowRow(id: id, kind: kind, discoverStatus: disc, factStatus: fact, jd: jd)
                }
                cursorIndex = 0
                if let tail = buffer.last {
                    lastJD = tail.jd
                    lastID = tail.id
                }
                if batchSize <= 0 || rows.count < batchSize {
                    exhausted = true
                }
                return cursorIndex < buffer.count ? buffer[cursorIndex] : nil
            }

            func pop() {
                cursorIndex += 1
            }
        }

        let streams = streamKinds.map { KindStream(kindFilter: $0) }
        let fetchPageSize: Int = {
            if let limit {
                return sqlExactOutcome ? limit : max(limit * 2, 200)
            }
            return 0 // unbounded
        }()

        func nextNarrowBatch(maxCount: Int) throws -> [NarrowRow] {
            var batch: [NarrowRow] = []
            if maxCount > 0 { batch.reserveCapacity(maxCount) }
            while maxCount <= 0 || batch.count < maxCount {
                var bestIdx: Int?
                var bestRow: NarrowRow?
                for idx in streams.indices {
                    guard let cand = try streams[idx].peek(
                        batchSize: fetchPageSize,
                        staticPredicates: staticPredicates,
                        staticArgs: staticArgs,
                        in: db
                    ) else { continue }
                    if let current = bestRow {
                        if cand.jd > current.jd || (cand.jd == current.jd && cand.id < current.id) {
                            bestRow = cand
                            bestIdx = idx
                        }
                    } else {
                        bestRow = cand
                        bestIdx = idx
                    }
                }
                guard let chosenIdx = bestIdx, let chosenRow = bestRow else { break }
                streams[chosenIdx].pop()
                batch.append(chosenRow)
            }
            return batch
        }

        // Build offer -> source_ids map lazily (only when at least one candidate row exists).
        var offerIDsBySourceAll: [String: Set<String>] = [:]
        var primarySourceByOffer: [String: String] = [:]
        var loadedOfferLinks = false
        func ensureOfferLinksLoaded() throws {
            guard !loadedOfferLinks else { return }
            loadedOfferLinks = true
            let offerRows = try Row.fetchAll(
                db,
                sql: "SELECT id, source_ids_json FROM offers WHERE source_ids_json != '[]'"
            )
            for row in offerRows {
                guard let offerId: String = row["id"],
                      let rawJSON: String = row["source_ids_json"] else { continue }
                let srcIDs = CoreJSON.decode([String].self, from: rawJSON, default: [])
                if let primary = srcIDs.first {
                    primarySourceByOffer[offerId] = primary
                }
                for srcId in srcIDs {
                    offerIDsBySourceAll[srcId, default: []].insert(offerId)
                }
            }
        }

        let chunkSize = 400
        var matched: [MatchedMeta] = []
        if let limit { matched.reserveCapacity(limit) }

        func filterBatch(_ page: [NarrowRow]) throws {
            guard !page.isEmpty else { return }
            try ensureOfferLinksLoaded()
            let pageIDs = page.map(\.id)
            var discoveryOffersBySource: [String: Set<String>] = [:]
            var factIDsBySource: [String: Set<String>] = [:]

            for start in stride(from: 0, to: pageIDs.count, by: chunkSize) {
                let chunk = Array(pageIDs[start..<min(start + chunkSize, pageIDs.count)])
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let discoveryRows = try Row.fetchAll(
                    db,
                    sql: "SELECT source_id, offer_id FROM discovery_results WHERE offer_id IS NOT NULL AND source_id IN (\(placeholders))",
                    arguments: StatementArguments(chunk)
                )
                for row in discoveryRows {
                    guard let srcId: String = row["source_id"],
                          let offerId: String = row["offer_id"] else { continue }
                    discoveryOffersBySource[srcId, default: []].insert(offerId)
                }
                let factRows = try Row.fetchAll(
                    db,
                    sql: "SELECT id, source_id FROM receipt_facts WHERE source_id IN (\(placeholders))",
                    arguments: StatementArguments(chunk)
                )
                for row in factRows {
                    guard let factId: String = row["id"],
                          let srcId: String = row["source_id"] else { continue }
                    factIDsBySource[srcId, default: []].insert(factId)
                }
            }

            for src in page {
                var mergedOfferSet = offerIDsBySourceAll[src.id] ?? []
                if let disc = discoveryOffersBySource[src.id] {
                    mergedOfferSet.formUnion(disc)
                }
                let linkedOffers = mergedOfferSet.sorted()
                let linkedFacts = (factIDsBySource[src.id] ?? []).sorted()
                let computedOutcome: SourceConsumptionOutcome
                if src.discoverStatus == .failed || src.factStatus == .failed {
                    computedOutcome = .failed
                } else if src.discoverStatus == .pending || src.factStatus == .pending {
                    computedOutcome = .pending
                } else if !linkedOffers.isEmpty || !linkedFacts.isEmpty {
                    let allMergedIntoExistingOffer = linkedFacts.isEmpty
                        && !linkedOffers.isEmpty
                        && linkedOffers.allSatisfy { offerId in
                            if let primary = primarySourceByOffer[offerId] {
                                return primary != src.id
                            }
                            return false
                        }
                    computedOutcome = allMergedIntoExistingOffer ? .merged : .ingested
                } else {
                    computedOutcome = .filteredOut
                }
                if let outcome, computedOutcome != outcome {
                    continue
                }
                matched.append(
                    MatchedMeta(
                        id: src.id,
                        kind: src.kind,
                        outcome: computedOutcome,
                        linkedOffers: linkedOffers,
                        linkedFacts: linkedFacts
                    )
                )
                if let limit, matched.count >= limit {
                    return
                }
            }
        }

        if sqlExactOutcome || limit == nil {
            let batch = try nextNarrowBatch(maxCount: limit ?? 0)
            try filterBatch(batch)
        } else {
            let targetLimit = limit!
            while matched.count < targetLimit {
                let batch = try nextNarrowBatch(maxCount: fetchPageSize)
                if batch.isEmpty { break }
                try filterBatch(batch)
            }
        }

        guard !matched.isEmpty else { return [] }

        // Hydrate full `SourceRecord` rows ONLY for the final matched IDs.
        var fullByID: [String: SourceRecord] = [:]
        fullByID.reserveCapacity(matched.count)
        let matchedIDs = matched.map(\.id)
        for start in stride(from: 0, to: matchedIDs.count, by: chunkSize) {
            let chunk = Array(matchedIDs[start..<min(start + chunkSize, matchedIDs.count)])
            let rows = try SourceRecord.filter(keys: chunk).fetchAll(db)
            for row in rows {
                fullByID[row.id] = row
            }
        }

        var summaries: [ConsumedSourceSummary] = []
        summaries.reserveCapacity(matched.count)
        for item in matched {
            guard let full = fullByID[item.id] else { continue }
            summaries.append(
                ConsumedSourceSummary(
                    source: full,
                    channel: item.kind.consumedChannel,
                    outcome: item.outcome,
                    linkedOfferIds: item.linkedOffers,
                    linkedReceiptFactIds: item.linkedFacts
                )
            )
        }
        return summaries
    }

    public struct RecentDuplicateSourceMatch: Equatable, Sendable {
        public let matchedSourceId: String
        public let activeOfferIds: [String]

        public init(matchedSourceId: String, activeOfferIds: [String]) {
            self.matchedSourceId = matchedSourceId
            self.activeOfferIds = activeOfferIds
        }
    }

    /// Finds a recently discovered source (`discover_status = 'done'`, `error_flag = 0`, within `±windowDays`)
    /// carrying the exact same non-trivial text (>= 30 normalized chars, no posters) OR the exact same poster
    /// attachment hash set with identical text. Uses the `idx_sources_repost_fingerprint` partial index so
    /// non-duplicate messages short-circuit in O(log N) with zero main-table reads.
    public func findRecentIdenticalDiscoveredSource(
        for source: SourceRecord,
        windowDays: Double = 14.0
    ) throws -> RecentDuplicateSourceMatch? {
        guard source.kind != .manual && source.kind != .poster, source.discoveredRevision == 0 else { return nil }
        let normText = SourceRecord.normalizeTextForExactRepostMatch(source.rawText)
        let targetAssets = Set(source.assetHashes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        guard let fingerprint = source.repostFingerprint
            ?? SourceRecord.computeRepostFingerprint(rawText: source.rawText, assetHashes: Array(targetAssets)) else {
            return nil
        }

        return try db.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, raw_text, asset_hashes_json
                    FROM sources
                    WHERE repost_fingerprint = ?
                      AND discover_status = 'done'
                      AND error_flag = 0
                      AND repost_fingerprint IS NOT NULL
                      AND id != ?
                      AND julianday(received_at) BETWEEN julianday(?) - ? AND julianday(?) + ?
                    ORDER BY julianday(received_at) DESC
                    LIMIT 20
                    """,
                arguments: [fingerprint, source.id, source.receivedAt, windowDays, source.receivedAt, windowDays]
            )
            var matchedSourceID: String?
            for row in rows {
                guard let candID: String = row["id"] else { continue }
                let candRaw: String = row["raw_text"] ?? ""
                guard SourceRecord.normalizeTextForExactRepostMatch(candRaw) == normText else { continue }
                if !targetAssets.isEmpty {
                    let rawAssetsJSON: String = row["asset_hashes_json"] ?? "[]"
                    let candAssets = Set(
                        CoreJSON.decode([String].self, from: rawAssetsJSON, default: [])
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                    )
                    guard candAssets == targetAssets else { continue }
                } else {
                    let rawAssetsJSON: String = row["asset_hashes_json"] ?? "[]"
                    guard rawAssetsJSON == "[]" else { continue }
                }
                matchedSourceID = candID
                break
            }

            guard let matchedSourceID else { return nil }
            let offerRows = try Row.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT dr.offer_id
                    FROM discovery_results dr
                    JOIN offers o ON o.id = dr.offer_id
                    WHERE dr.source_id = ?
                      AND dr.offer_id IS NOT NULL
                      AND o.deleted_at IS NULL
                    """,
                arguments: [matchedSourceID]
            )
            let activeIDs = offerRows.compactMap { $0["offer_id"] as String? }.sorted()
            return RecentDuplicateSourceMatch(matchedSourceId: matchedSourceID, activeOfferIds: activeIDs)
        }
    }
}

public extension SourceRepository.FactPlan {
    var factItem: FactReadItem { fact }
    var targetOffer: OfferRecord? { target }
    var unresolvedOffers: [OfferRecord] { unresolved }
}
