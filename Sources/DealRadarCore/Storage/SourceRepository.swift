import Foundation
import GRDB

public struct ProposedFieldDiff: Equatable, Hashable, Sendable {
    public let fieldKey: String
    public let currentValue: String?
    public let proposedValue: String?
    public let isProtected: Bool

    public init(fieldKey: String, currentValue: String?, proposedValue: String?, isProtected: Bool) {
        self.fieldKey = fieldKey
        self.currentValue = currentValue
        self.proposedValue = proposedValue
        self.isProtected = isProtected
    }
}

public enum SourceRepositoryError: Error, Equatable, Sendable {
    case sourceNotFound(String)
    case pendingFactNotFound(String)
    case unsupportedCampaignPendingFact(String)
}

/// Manages Mac-local `sources` dual-lane queue, atomic stream cursors in `local_kv`,
/// bounded `.icloud` attachment retries (max 2), ambiguous `pending_facts_json` confirmation flow,
/// and dry-run diff previews for reanalysis & Mac import.
public final class SourceRepository: Sendable {
    public static let maxAttachmentRetryAttempts = 2

    private let db: any DatabaseWriter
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
    /// or attaches newly materialized files and bumps `sources.revision`.
    @discardableResult
    public func updateAttachmentRetry(
        sourceId: String,
        materializedHashes: [String] = [],
        stillMissing: Bool = false,
        now: String = ISO8601Timestamp.string()
    ) throws -> SourceRecord {
        try db.write { db in
            guard var src = try SourceRecord.fetchOne(db, key: sourceId) else {
                throw SourceRepositoryError.sourceNotFound(sourceId)
            }
            if !materializedHashes.isEmpty {
                let merged = Array(Set(src.assetHashes + materializedHashes)).sorted()
                if merged != src.assetHashes {
                    src.assetHashes = merged
                    src.revision += 1
                    src.discoverStatus = .pending
                }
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
            if src.dismissedFactIdsJSON != "[]", src.dismissedFactIds.contains(item.id) {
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

    // MARK: - Shared Dry-Run Diff Preview (D3 Reanalysis & Mac Import)

    public static func previewProposedDiff(
        existing: OfferRecord,
        proposed: DiscoverCard
    ) -> [ProposedFieldDiff] {
        var diffs: [ProposedFieldDiff] = []
        let checks: [(String, String?, String?)] = [
            ("issuer", existing.issuer, proposed.issuer),
            ("title", existing.title, proposed.title),
            ("benefit", existing.benefit, proposed.benefit),
            ("category", existing.category.rawValue, proposed.category.rawValue),
            ("audience", existing.audience.rawValue, proposed.audience.rawValue),
            ("cadence", existing.cadence, proposed.cadence),
            ("deadline", existing.deadline, proposed.deadline),
            ("path", existing.path, proposed.path),
        ]
        for (key, cur, prop) in checks where cur != prop {
            diffs.append(
                ProposedFieldDiff(
                    fieldKey: key,
                    currentValue: cur,
                    proposedValue: prop,
                    isProtected: existing.isFieldProtected(key)
                )
            )
        }
        return diffs
    }
}
