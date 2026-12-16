import Foundation
import GRDB

public enum SourceRepositoryError: Error, Equatable, Sendable {
    case sourceNotFound(String)
    case pendingFactNotFound(String)
    case unsupportedCampaignPendingFact(String)
}

/// Manages Mac-local `sources` dual-lane queue, atomic stream cursors in `local_kv`,
/// bounded `.icloud` attachment retries (max 2) and ambiguous `pending_facts_json` confirmation flow.
public final class SourceRepository: Sendable {
    public static let maxAttachmentRetryAttempts = 2

    let db: any DatabaseWriter
    public let receipts: ReceiptConfirmationService

    public init(container: DatabaseContainer) {
        self.db = container.writer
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
                try source.insert(db)
                saved = source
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
                let mergedCodes = Self.mergeVisionCodes(existing: src.visionCodes, incoming: visionCodes)
                if mergedCodes != src.visionCodes {
                    src.visionCodes = mergedCodes
                    changedMaterial = true
                }
            }
            if changedMaterial {
                src.revision += 1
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

    private static func mergeVisionCodes(
        existing: [VisionCodeRegion],
        incoming: [VisionCodeRegion]
    ) -> [VisionCodeRegion] {
        var merged = existing
        var usedIDs = Set(existing.map(\.id))
        var nextIndex = max(
            existing.count + 1,
            existing.compactMap { region -> Int? in
                guard region.id.hasPrefix("QR"), let n = Int(region.id.dropFirst(2)) else { return nil }
                return n + 1
            }.max() ?? 1
        )

        for code in incoming {
            let duplicate = merged.contains { current in
                current.kind == code.kind
                    && current.payload == code.payload
                    && current.bbox == code.bbox
                    && current.assetHash?.lowercased() == code.assetHash?.lowercased()
            }
            if duplicate { continue }

            let finalID: String
            if !code.id.isEmpty && !usedIDs.contains(code.id) {
                finalID = code.id
            } else {
                while usedIDs.contains("QR\(nextIndex)") { nextIndex += 1 }
                finalID = "QR\(nextIndex)"
                nextIndex += 1
            }
            usedIDs.insert(finalID)
            merged.append(
                VisionCodeRegion(
                    id: finalID,
                    kind: code.kind,
                    payload: code.payload,
                    bbox: code.bbox,
                    assetHash: code.assetHash
                )
            )
        }
        return merged
    }

    // MARK: - Ambiguous Multi-Candidate Pending Facts (Mac Today "Needs Confirmation")

    public func fetchSourcesWithPendingFacts() throws -> [SourceRecord] {
        try db.read { db in
            try SourceRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM sources
                    WHERE pending_facts_json != '[]'
                    ORDER BY received_at DESC
                """
            )
        }
    }

    private static func isCampaignPendingFact(_ item: PendingFactItem) -> Bool {
        !item.isAmbiguousEntitlementPoolReceipt
            && item.candidateEntitlementIds.isEmpty
            && item.fact.category != .communityReport
    }

    @discardableResult
    public func queueCampaignFact(
        sourceId: String,
        item: PendingFactItem,
        now: String = ISO8601Timestamp.string()
    ) throws -> SourceRecord {
        guard Self.isCampaignPendingFact(item) else {
            throw SourceRepositoryError.unsupportedCampaignPendingFact(item.id)
        }
        return try db.write { db in
            guard var src = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw SourceRepositoryError.sourceNotFound(sourceId)
            }
            if src.appliedFactIds.contains(item.id) || src.dismissedFactIds.contains(item.id) {
                throw SourceRepositoryError.unsupportedCampaignPendingFact(item.id)
            }
            var items = src.pendingFacts
            if !items.contains(where: { $0.id == item.id }) {
                items.append(item)
                src.pendingFacts = items
                src.updatedAt = now
                try src.update(db)
            }
            return src
        }
    }

    @discardableResult
    public func removeCampaignFact(
        sourceId: String,
        pendingFactId: String,
        now: String = ISO8601Timestamp.string()
    ) throws -> PendingFactItem {
        try db.write { db in
            guard var src = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw SourceRepositoryError.sourceNotFound(sourceId)
            }
            var items = src.pendingFacts
            guard let idx = items.firstIndex(where: { $0.id == pendingFactId }) else {
                throw SourceRepositoryError.pendingFactNotFound(pendingFactId)
            }
            guard Self.isCampaignPendingFact(items[idx]) else {
                throw SourceRepositoryError.unsupportedCampaignPendingFact(pendingFactId)
            }
            let removed = items.remove(at: idx)
            src.pendingFacts = items
            src.updatedAt = now
            try src.update(db)
            return removed
        }
    }
}
