import Foundation
import GRDB

/// Private GRDB SQLite container (WAL mode, five synced and four local tables, no App Group).
/// Supports both on-disk `DatabasePool` for production apps and in-memory `DatabaseQueue` for fast unit tests.
public final class DatabaseContainer: Sendable {
    public let writer: any DatabaseWriter
    public let databaseURL: URL?
    let undoScope = UUID()

    public init(databaseURL: URL) throws {
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL;")
            try db.execute(sql: "PRAGMA synchronous = NORMAL;")
            try db.execute(sql: "PRAGMA busy_timeout = 5000;")
        }
        let pool = try DatabasePool(path: databaseURL.path, configuration: config)
        self.writer = pool
        self.databaseURL = databaseURL
        try Self.migrator.migrate(pool)
    }

    public init(inMemory: Bool = true) throws {
        let queue = try DatabaseQueue()
        self.writer = queue
        self.databaseURL = nil
        try Self.migrator.migrate(queue)
    }

    public static func defaultLibraryRoot() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = appSupport.appendingPathComponent("RewardsFilter", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    public static func defaultDatabaseURL() throws -> URL {
        try defaultLibraryRoot().appendingPathComponent("library.sqlite")
    }

    // MARK: - v1 Clean-Slate Schema

    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_receipt_facts") { db in
            try db.execute(sql: """
                -- 1. [Mac local] Authorized inputs, host-assigned B#/QR# anchors, revisioning, bounded attachment retries & dual-lane status
                CREATE TABLE sources (
                    id                        TEXT PRIMARY KEY,
                    kind                      TEXT NOT NULL,
                    stream_key                TEXT NOT NULL,
                    upstream_id               TEXT,
                    sender_id                 TEXT,
                    revision                  INTEGER NOT NULL DEFAULT 1,
                    discovered_revision       INTEGER NOT NULL DEFAULT 0,
                    received_at               TEXT NOT NULL,
                    source_timezone           TEXT NOT NULL,
                    discover_status           TEXT NOT NULL DEFAULT 'pending',
                    fact_status               TEXT NOT NULL DEFAULT 'pending',
                    attachment_retry_attempts INTEGER NOT NULL DEFAULT 0,
                    failure_reason            TEXT,
                    raw_text                  TEXT NOT NULL DEFAULT '',
                    blocks_json               TEXT NOT NULL DEFAULT '[]',
                    vision_codes_json         TEXT NOT NULL DEFAULT '[]',
                    asset_hashes_json         TEXT NOT NULL DEFAULT '[]',
                    created_at                TEXT NOT NULL,
                    updated_at                TEXT NOT NULL,
                    UNIQUE(stream_key, upstream_id)
                );
                CREATE INDEX idx_sources_pending
                    ON sources(received_at DESC)
                    WHERE discover_status = 'pending' OR fact_status = 'pending';
                -- Mac-local current decisions, not a replay journal. Effect IDs refer to synchronized objects.
                CREATE TABLE receipt_facts (
                    id TEXT PRIMARY KEY NOT NULL,
                    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                    source_revision INTEGER NOT NULL,
                    anchor TEXT NOT NULL,
                    category TEXT NOT NULL,
                    evidence_offset INTEGER,
                    decision TEXT NOT NULL CHECK(decision IN ('pending','applied','dismissed','retired')),
                    version INTEGER NOT NULL,
                    review_json TEXT NOT NULL,
                    offer_id TEXT,
                    period_key TEXT,
                    holding_id TEXT,
                    slot TEXT,
                    participation_id TEXT,
                    log_id TEXT,
                    entitlement_ids TEXT NOT NULL DEFAULT '[]'
                );
                CREATE INDEX idx_facts_source ON receipt_facts(source_id, anchor, category);
                CREATE INDEX idx_facts_pending ON receipt_facts(source_id) WHERE decision = 'pending';
                CREATE INDEX idx_facts_offer ON receipt_facts(offer_id, period_key);
                CREATE INDEX idx_facts_part ON receipt_facts(participation_id);
                CREATE INDEX idx_facts_log ON receipt_facts(log_id);

                -- 2. [Synced] Discoverable offers (flat evidence absorption, split AI fit vs. user planning, synced attachments, per-field timestamps)
                CREATE TABLE offers (
                    id                         TEXT PRIMARY KEY,
                    issuer                     TEXT NOT NULL,
                    canonical_issuer           TEXT NOT NULL,
                    entity_keys_json           TEXT NOT NULL DEFAULT '[]',
                    provider_keys_json         TEXT NOT NULL DEFAULT '[]',
                    title                      TEXT NOT NULL,
                    benefit                    TEXT NOT NULL,
                    category                   TEXT NOT NULL,
                    audience                   TEXT NOT NULL,
                    cadence                    TEXT,
                    deadline                   TEXT,
                    path                       TEXT,
                    fit_json                   TEXT,
                    fit_override               TEXT,
                    planning_json              TEXT,
                    entries_json               TEXT NOT NULL DEFAULT '[]',
                    attachments_json           TEXT NOT NULL DEFAULT '[]',
                    evidence_json              TEXT NOT NULL DEFAULT '[]',
                    user_notes                 TEXT,
                    ai_summary_markdown        TEXT,
                    split_from_ids_json        TEXT NOT NULL DEFAULT '[]',
                    split_from_source_ids_json TEXT NOT NULL DEFAULT '[]',
                    source_ids_json            TEXT NOT NULL DEFAULT '[]',
                    is_dismissed               INTEGER NOT NULL DEFAULT 0,
                    is_favorite                INTEGER NOT NULL DEFAULT 0,
                    tracked_at                 TEXT,
                    published_at               TEXT NOT NULL,
                    deleted_at                 TEXT,
                    ck_system_fields           BLOB,
                    sync_dirty                 INTEGER NOT NULL DEFAULT 1,
                    local_revision             INTEGER NOT NULL DEFAULT 0,
                    created_at                 TEXT NOT NULL,
                    ai_updated_at              TEXT NOT NULL,
                    user_field_ts_json         TEXT NOT NULL DEFAULT '{}'
                );
                CREATE INDEX idx_offers_feed ON offers(deleted_at, category, published_at DESC);
                CREATE INDEX idx_offers_issuer ON offers(deleted_at, canonical_issuer);

                -- Local ownership of individual discovery outputs, not a synced deletion journal.
                -- A null owner retires this exact result for the lifetime of its source.
                CREATE TABLE discovery_results (
                    result_id TEXT PRIMARY KEY NOT NULL,
                    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                    offer_id TEXT REFERENCES offers(id) ON DELETE SET NULL
                );
                CREATE INDEX idx_discovery_owner ON discovery_results(offer_id, source_id);

                -- 3. [Synced] Personal catalog (cards, accounts, memberships & regions)
                CREATE TABLE holdings (
                    id                    TEXT PRIMARY KEY,
                    kind                  TEXT NOT NULL,
                    institution           TEXT NOT NULL,
                    canonical_institution TEXT NOT NULL,
                    name                  TEXT NOT NULL,
                    network               TEXT,
                    tier                  TEXT,
                    card_type             TEXT,
                    last4                 TEXT,
                    region                TEXT,
                    metadata_json         TEXT NOT NULL DEFAULT '{}',
                    active                INTEGER NOT NULL DEFAULT 1,
                    user_field_ts_json    TEXT NOT NULL DEFAULT '{}',
                    ck_system_fields      BLOB,
                    sync_dirty            INTEGER NOT NULL DEFAULT 1,
                    local_revision        INTEGER NOT NULL DEFAULT 0,
                    created_at            TEXT NOT NULL,
                    updated_at            TEXT NOT NULL
                );

                -- 4. [Synced] Scoped participation per (offer, period, optional holding) with deterministic UUIDv5 scope ID
                CREATE TABLE participations (
                    id                 TEXT PRIMARY KEY,
                    offer_id           TEXT NOT NULL,
                    period_key         TEXT NOT NULL,
                    subject_holding_id TEXT,
                    enrollment_state   TEXT NOT NULL DEFAULT 'not_enrolled',
                    tracking_enabled   INTEGER NOT NULL DEFAULT 0,
                    reminder_level     TEXT NOT NULL DEFAULT 'off',
                    occurrence_states_json TEXT NOT NULL DEFAULT '{}',
                    personal_reminders_json TEXT NOT NULL DEFAULT '[]',
                    quota_use_ids_json TEXT NOT NULL DEFAULT '[]',
                    logs_json          TEXT NOT NULL DEFAULT '[]',
                    source_ids_json    TEXT NOT NULL DEFAULT '[]',
                    ck_system_fields   BLOB,
                    sync_dirty         INTEGER NOT NULL DEFAULT 1,
                    local_revision     INTEGER NOT NULL DEFAULT 0,
                    created_at         TEXT NOT NULL,
                    ai_updated_at      TEXT NOT NULL,
                    user_field_ts_json TEXT NOT NULL DEFAULT '{}'
                );
                CREATE UNIQUE INDEX idx_participations_scope
                    ON participations(offer_id, period_key, COALESCE(subject_holding_id, ''));

                -- 5. [Synced] Benefits wallet (6 independent families) with deterministic AI UUIDv5 ID & synced attachments
                CREATE TABLE entitlements (
                    id                      TEXT PRIMARY KEY,
                    origin_key              TEXT UNIQUE,
                    family                  TEXT NOT NULL,
                    issuer                  TEXT NOT NULL,
                    canonical_issuer        TEXT NOT NULL,
                    title                   TEXT NOT NULL,
                    value_display           TEXT NOT NULL,
                    credential_code         TEXT,
                    entry_url               TEXT,
                    attachments_json        TEXT NOT NULL DEFAULT '[]',
                    linked_holding_ids_json TEXT NOT NULL DEFAULT '[]',
                    linked_offer_id         TEXT,
                    linked_participation_id TEXT,
                    period_key              TEXT,
                    issuance_batch_id       TEXT,
                    expires_at              TEXT,
                    expected_payout_deadline TEXT,
                    buckets_json            TEXT NOT NULL DEFAULT '[]',
                    metadata_json           TEXT NOT NULL DEFAULT '{}',
                    logs_json               TEXT NOT NULL DEFAULT '[]',
                    state                   TEXT NOT NULL DEFAULT 'available',
                    muted                   INTEGER NOT NULL DEFAULT 0,
                    source_ids_json         TEXT NOT NULL DEFAULT '[]',
                    deleted_at              TEXT,
                    ck_system_fields        BLOB,
                    sync_dirty              INTEGER NOT NULL DEFAULT 1,
                    local_revision          INTEGER NOT NULL DEFAULT 0,
                    created_at              TEXT NOT NULL,
                    system_updated_at       TEXT NOT NULL,
                    user_field_ts_json      TEXT NOT NULL DEFAULT '{}'
                );
                CREATE INDEX idx_entitlements_active ON entitlements(deleted_at, state, expires_at);

                -- 6. [Synced] Personal profile, interest rules, quiet hours & reminder routing preferences
                CREATE TABLE user_profile (
                    id                      TEXT PRIMARY KEY,
                    catalog_initialized     INTEGER NOT NULL DEFAULT 0,
                    primary_reminder_device TEXT NOT NULL DEFAULT 'auto',
                    quiet_start_hour        INTEGER NOT NULL DEFAULT 23,
                    quiet_end_hour          INTEGER NOT NULL DEFAULT 8,
                    daytime_reminder_hour   INTEGER NOT NULL DEFAULT 10,
                    ck_system_fields        BLOB,
                    sync_dirty              INTEGER NOT NULL DEFAULT 1,
                    local_revision          INTEGER NOT NULL DEFAULT 0,
                    user_field_ts_json      TEXT NOT NULL DEFAULT '{}',
                    updated_at              TEXT NOT NULL
                );

                -- 7. [Device local] Atomic control state
                CREATE TABLE local_kv (
                    key        TEXT PRIMARY KEY,
                    value_blob BLOB NOT NULL,
                    updated_at TEXT NOT NULL
                );
            """)

            // Seed singleton default user_profile row cleanly.
            let now = ISO8601Timestamp.string()
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO user_profile (
                        id, catalog_initialized, primary_reminder_device,
                        quiet_start_hour, quiet_end_hour, sync_dirty, local_revision, user_field_ts_json, updated_at
                    ) VALUES ('default', 0, 'auto', 23, 8, 0, 0, '{}', ?)
                """,
                arguments: [now]
            )
        }
        return migrator
    }
}

// MARK: - Local KV Keys & Pending CloudKit Delete Helper

public enum LocalKVKey {
    public static let pendingCKDeletes = "pending_ck_deletes"
    public static let pendingAssetUploads = "pending_asset_uploads"
    public static let ckSyncEngineState = "ck_sync_engine_state"
    public static let selectionGeneration = "selection_generation"

    public static func streamLiveCursor(_ streamKey: String) -> String {
        "cursor:live:\(streamKey)"
    }

    public static func streamBackfillCursor(_ streamKey: String) -> String {
        "cursor:backfill:\(streamKey)"
    }
}

public struct PendingCKDelete: Codable, Hashable, Sendable {
    public let recordType: String
    public let recordID: String

    public init(recordType: String, recordID: String) {
        self.recordType = recordType
        self.recordID = recordID
    }
}

public enum LocalKVStore {
    static func queueAssets(_ refs: [AttachmentRef], in db: Database, now: String) throws {
        guard !refs.isEmpty else { return }
        let existing = try readCodable([String].self, key: LocalKVKey.pendingAssetUploads, in: db) ?? []
        var seen = Set(existing)
        let additions = refs.map(\.filename).filter { seen.insert($0).inserted }
        if !additions.isEmpty {
            try writeCodable(existing + additions, key: LocalKVKey.pendingAssetUploads, in: db, now: now)
        }
    }

    public static func appendPendingCKDeletes(_ deletes: [PendingCKDelete], in db: Database, now: String = ISO8601Timestamp.string()) throws {
        guard !deletes.isEmpty else { return }
        var existing = try readCodable([PendingCKDelete].self, key: LocalKVKey.pendingCKDeletes, in: db) ?? []
        var seen = Set(existing)
        for item in deletes where seen.insert(item).inserted {
            existing.append(item)
        }
        try writeCodable(existing, key: LocalKVKey.pendingCKDeletes, in: db, now: now)
    }

    public static func readCodable<T: Decodable>(_ type: T.Type, key: String, in db: Database) throws -> T? {
        guard let row = try LocalKVRecord.fetchOne(db, key: key) else { return nil }
        return try JSONDecoder().decode(type, from: row.valueBlob)
    }

    public static func writeCodable<T: Encodable>(_ value: T, key: String, in db: Database, now: String = ISO8601Timestamp.string()) throws {
        let data = try JSONEncoder().encode(value)
        let rec = LocalKVRecord(key: key, valueBlob: data, updatedAt: now)
        try rec.save(db)
    }
}
