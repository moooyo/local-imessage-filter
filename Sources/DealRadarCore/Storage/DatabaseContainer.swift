import Foundation
import GRDB
import os

private final class OffersVersionObserver: TransactionObserver, @unchecked Sendable {
    private let versionLock = OSAllocatedUnfairLock(initialState: UInt64(0))
    private var offersTouchedInTx = false

    var version: UInt64 {
        versionLock.withLock { $0 }
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        eventKind.tableName == "offers"
    }

    func databaseDidChange(with event: DatabaseEvent) {
        offersTouchedInTx = true
    }

    func databaseDidCommit(_ db: Database) {
        if offersTouchedInTx {
            offersTouchedInTx = false
            versionLock.withLock { $0 &+= 1 }
        }
    }

    func databaseDidRollback(_ db: Database) {
        offersTouchedInTx = false
    }
}

/// Private Mac-local GRDB SQLite container (WAL mode, 9 local tables, no App Group, no CloudKit sync).
/// Supports both on-disk `DatabasePool` for production apps and in-memory `DatabaseQueue` for fast unit tests.
public final class DatabaseContainer: Sendable {
    public let writer: any DatabaseWriter
    public let databaseURL: URL?
    let undoScope = UUID()
    private let offersObserver = OffersVersionObserver()

    /// Monotonically incremented on every committed SQLite transaction that mutates the `offers` table.
    public var offersVersion: UInt64 {
        offersObserver.version
    }

    public init(databaseURL: URL) throws {
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var config = Configuration()
        config.busyMode = .timeout(5.0)
        config.prepareDatabase { db in
            if !db.configuration.readonly {
                try db.execute(sql: "PRAGMA synchronous = NORMAL;")
            }
            try db.execute(sql: "PRAGMA cache_size = -16000;")
            try db.execute(sql: "PRAGMA temp_store = MEMORY;")
            try db.execute(sql: "PRAGMA mmap_size = 67108864;")
        }
        let pool = try DatabasePool(path: databaseURL.path, configuration: config)
        self.writer = pool
        self.databaseURL = databaseURL
        try Self.migrator.migrate(pool)
        pool.add(transactionObserver: offersObserver, extent: .observerLifetime)
    }

    public init(inMemory: Bool = true) throws {
        let queue = try DatabaseQueue()
        self.writer = queue
        self.databaseURL = nil
        try Self.migrator.migrate(queue)
        queue.add(transactionObserver: offersObserver, extent: .observerLifetime)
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

    // MARK: - v1 Clean-Slate Local Mac Schema

    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_mac_local") { db in
            try db.execute(sql: """
                -- 1. Authorized inputs, host-assigned B#/QR# anchors, revisioning, bounded attachment retries & dual-lane status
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
                    repost_fingerprint        TEXT,
                    error_flag                INTEGER NOT NULL DEFAULT 0,
                    error_category            TEXT,
                    error_note                TEXT,
                    flagged_at                TEXT,
                    created_at                TEXT NOT NULL,
                    updated_at                TEXT NOT NULL,
                    UNIQUE(stream_key, upstream_id)
                );
                CREATE INDEX idx_sources_pending
                    ON sources(received_at DESC)
                    WHERE discover_status = 'pending' OR fact_status = 'pending';

                -- 2. Current receipt review decisions and applied effect references.
                CREATE TABLE receipt_facts (
                    id              TEXT PRIMARY KEY NOT NULL,
                    source_id       TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                    source_revision INTEGER NOT NULL,
                    anchor          TEXT NOT NULL,
                    category        TEXT NOT NULL,
                    evidence_offset INTEGER,
                    decision        TEXT NOT NULL CHECK(decision IN ('pending','applied','dismissed','retired')),
                    version         INTEGER NOT NULL,
                    review_json     TEXT NOT NULL,
                    offer_id        TEXT,
                    period_key      TEXT,
                    holding_id      TEXT,
                    slot            TEXT,
                    participation_id TEXT,
                    log_id          TEXT,
                    entitlement_ids TEXT NOT NULL DEFAULT '[]'
                );
                CREATE INDEX idx_facts_source ON receipt_facts(source_id, anchor, category);
                CREATE INDEX idx_facts_pending ON receipt_facts(source_id) WHERE decision = 'pending';
                CREATE INDEX idx_facts_offer ON receipt_facts(offer_id, period_key);
                CREATE INDEX idx_facts_part ON receipt_facts(participation_id);
                CREATE INDEX idx_facts_log ON receipt_facts(log_id);

                -- 3. Discoverable offers (flat evidence absorption, split AI fit vs. user planning, local attachments, AI-lock timestamps)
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
                    tracking_state             TEXT NOT NULL DEFAULT 'untracked',
                    published_at               TEXT NOT NULL,
                    deleted_at                 TEXT,
                    created_at                 TEXT NOT NULL,
                    user_field_ts_json         TEXT NOT NULL DEFAULT '{}',
                    series_key                 TEXT,
                    is_manual                  INTEGER NOT NULL DEFAULT 0,
                    change_history_json        TEXT NOT NULL DEFAULT '[]'
                );
                CREATE INDEX idx_offers_feed ON offers(deleted_at, category, published_at DESC);
                CREATE INDEX idx_offers_issuer ON offers(deleted_at, canonical_issuer);

                -- 4. Ownership of individual discovery outputs; a null owner retires this exact result for the lifetime of its source.
                CREATE TABLE discovery_results (
                    result_id TEXT PRIMARY KEY NOT NULL,
                    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                    offer_id  TEXT REFERENCES offers(id) ON DELETE SET NULL
                );
                CREATE INDEX idx_discovery_owner ON discovery_results(offer_id, source_id);

                -- 5. Personal catalog (cards, accounts, memberships & regions)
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
                    created_at            TEXT NOT NULL,
                    updated_at            TEXT NOT NULL
                );

                -- 6. Scoped participation per (offer, period, optional holding) with deterministic UUIDv5 scope ID
                CREATE TABLE participations (
                    id                      TEXT PRIMARY KEY,
                    offer_id                TEXT NOT NULL,
                    period_key              TEXT NOT NULL,
                    subject_holding_id      TEXT,
                    enrollment_state        TEXT NOT NULL DEFAULT 'not_enrolled',
                    enrollment_locked       INTEGER NOT NULL DEFAULT 0,
                    tracking_enabled        INTEGER NOT NULL DEFAULT 0,
                    tracking_source         TEXT NOT NULL DEFAULT 'none',
                    tracking_generation     INTEGER NOT NULL DEFAULT 0,
                    reminder_level          TEXT NOT NULL DEFAULT 'off',
                    occurrence_states_json  TEXT NOT NULL DEFAULT '{}',
                    personal_reminders_json TEXT NOT NULL DEFAULT '[]',
                    quota_use_ids_json      TEXT NOT NULL DEFAULT '[]',
                    logs_json               TEXT NOT NULL DEFAULT '[]',
                    source_ids_json         TEXT NOT NULL DEFAULT '[]',
                    created_at              TEXT NOT NULL
                );
                CREATE UNIQUE INDEX idx_participations_scope
                    ON participations(offer_id, period_key, COALESCE(subject_holding_id, ''));

                -- 7. Benefits wallet (6 independent families) with deterministic AI UUIDv5 ID
                CREATE TABLE entitlements (
                    id                       TEXT PRIMARY KEY,
                    origin_key               TEXT UNIQUE,
                    family                   TEXT NOT NULL,
                    issuer                   TEXT NOT NULL,
                    canonical_issuer         TEXT NOT NULL,
                    title                    TEXT NOT NULL,
                    value_display            TEXT NOT NULL,
                    credential_code          TEXT,
                    entry_url                TEXT,
                    attachments_json         TEXT NOT NULL DEFAULT '[]',
                    linked_holding_ids_json  TEXT NOT NULL DEFAULT '[]',
                    linked_offer_id          TEXT,
                    linked_participation_id  TEXT,
                    period_key               TEXT,
                    issuance_batch_id        TEXT,
                    expires_at               TEXT,
                    expected_payout_deadline TEXT,
                    buckets_json             TEXT NOT NULL DEFAULT '[]',
                    metadata_json            TEXT NOT NULL DEFAULT '{}',
                    logs_json                TEXT NOT NULL DEFAULT '[]',
                    state                    TEXT NOT NULL DEFAULT 'available',
                    muted                    INTEGER NOT NULL DEFAULT 0,
                    source_ids_json          TEXT NOT NULL DEFAULT '[]',
                    deleted_at                TEXT,
                    created_at                TEXT NOT NULL,
                    locked_fields_json        TEXT NOT NULL DEFAULT '[]',
                    unlinked_holding_ids_json TEXT NOT NULL DEFAULT '[]'
                );
                CREATE INDEX idx_entitlements_active ON entitlements(deleted_at, state, expires_at);

                -- 8. Personal profile, quiet hours & reminder preferences
                CREATE TABLE user_profile (
                    id                    TEXT PRIMARY KEY,
                    catalog_initialized   INTEGER NOT NULL DEFAULT 0,
                    quiet_start_hour      INTEGER NOT NULL DEFAULT 23,
                    quiet_end_hour        INTEGER NOT NULL DEFAULT 8,
                    daytime_reminder_hour INTEGER NOT NULL DEFAULT 10,
                    ignored_series_json   TEXT NOT NULL DEFAULT '[]',
                    updated_at            TEXT NOT NULL
                );

                -- 9. Atomic local control state (stream cursors & source selection generation)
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
                        id, catalog_initialized, quiet_start_hour, quiet_end_hour, daytime_reminder_hour, ignored_series_json, updated_at
                    ) VALUES ('default', 0, 23, 8, 10, '[]', ?)
                """,
                arguments: [now]
            )
        }

        migrator.registerMigration("v2_performance_indexes") { db in
            // Repair pre-existing orphaned offer references left by out-of-band deletions
            // (matching discovery_results' ON DELETE SET NULL and OfferRepository's receipt retirement).
            try db.execute(sql: """
                UPDATE discovery_results
                SET offer_id = NULL
                WHERE offer_id IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM offers WHERE offers.id = discovery_results.offer_id);
            """)
            let orphanedFactOfferIDs = Set(try String.fetchAll(db, sql: """
                SELECT DISTINCT rf.offer_id
                FROM receipt_facts rf
                LEFT JOIN offers o ON rf.offer_id = o.id
                WHERE rf.offer_id IS NOT NULL AND o.id IS NULL
            """))
            if !orphanedFactOfferIDs.isEmpty {
                try ReceiptFact.retire(offerIDs: orphanedFactOfferIDs, in: db)
            }

            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_sources_stream_received
                    ON sources(stream_key, received_at DESC, id DESC);
                CREATE INDEX IF NOT EXISTS idx_sources_stream_sender_received
                    ON sources(stream_key, sender_id, received_at DESC, id DESC);
                CREATE INDEX IF NOT EXISTS idx_sources_kind_received
                    ON sources(kind, received_at DESC, id ASC);
                CREATE INDEX IF NOT EXISTS idx_sources_failed
                    ON sources(updated_at DESC, received_at DESC)
                    WHERE discover_status = 'failed' OR fact_status = 'failed';
                CREATE INDEX IF NOT EXISTS idx_sources_retry
                    ON sources(received_at DESC)
                    WHERE attachment_retry_attempts > 0 AND attachment_retry_attempts <= 2;
                CREATE INDEX IF NOT EXISTS idx_discovery_source
                    ON discovery_results(source_id);
                CREATE INDEX IF NOT EXISTS idx_entitlements_offer_period
                    ON entitlements(linked_offer_id, period_key);
                CREATE INDEX IF NOT EXISTS idx_entitlements_participation
                    ON entitlements(linked_participation_id);
                CREATE INDEX IF NOT EXISTS idx_entitlements_batch
                    ON entitlements(issuance_batch_id);
                CREATE INDEX IF NOT EXISTS idx_entitlements_credential
                    ON entitlements(family, canonical_issuer, credential_code);
                CREATE INDEX IF NOT EXISTS idx_offers_active_published
                    ON offers(deleted_at, published_at DESC, id ASC);
            """)
        }

        migrator.registerMigration("v3_sources_stats_covering_index") { db in
            // Narrow covering index for SourceRepository.fetchSourceStats so periodic status refreshes
            // scan compact metadata keys instead of multi-KB raw_text/blocks_json table pages.
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_sources_stats_covering
                    ON sources(kind, discover_status, fact_status, attachment_retry_attempts, error_flag, received_at, updated_at, stream_key);
            """)
        }

        migrator.registerMigration("v4_p1_expression_and_partial_indexes") { db in
            // Expression indexes matching julianday(...) ORDER BY / range queries in OfferRepository & SourceRepository
            // so SQLite avoids full-table scans and temp B-Tree sorts while preserving timezone-offset chronological semantics.
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_offers_active_published_jd
                    ON offers(deleted_at, julianday(published_at) DESC, id ASC);
                CREATE INDEX IF NOT EXISTS idx_sources_kind_received_jd
                    ON sources(kind, julianday(received_at) DESC, id ASC);
                CREATE INDEX IF NOT EXISTS idx_sources_received_jd
                    ON sources(julianday(received_at) DESC, id ASC);
                CREATE INDEX IF NOT EXISTS idx_sources_flagged_jd
                    ON sources(julianday(received_at) DESC, id ASC)
                    WHERE error_flag = 1;
            """)
        }

        migrator.registerMigration("v5_repair_invalid_offer_tracking_state") { db in
            // Normalize any legacy/out-of-band `offers.tracking_state` values (e.g. 'none' on trashed rows)
            // so strict `CampaignTrackingState` decoding never fails a workspace reload snapshot.
            try db.execute(sql: """
                UPDATE offers
                SET tracking_state = CASE
                    WHEN tracked_at IS NOT NULL THEN 'explicit_tracked'
                    ELSE 'untracked'
                END
                WHERE tracking_state NOT IN ('untracked', 'auto_tracked', 'explicit_tracked', 'explicit_stopped');
            """)
        }

        migrator.registerMigration("v6_perf_indexes_and_repost_fingerprint") { db in
            let hasRepostColumn = try db.columns(in: "sources").contains { $0.name == "repost_fingerprint" }
            if !hasRepostColumn {
                try db.execute(sql: "ALTER TABLE sources ADD COLUMN repost_fingerprint TEXT;")
            }

            let cursor = try Row.fetchCursor(
                db,
                sql: "SELECT id, raw_text, asset_hashes_json FROM sources WHERE discover_status = 'done' AND error_flag = 0 AND repost_fingerprint IS NULL"
            )
            var updates: [(id: String, fp: String)] = []
            while let row = try cursor.next() {
                guard let id: String = row["id"] else { continue }
                let rawText: String = row["raw_text"] ?? ""
                let assetHashesJSON: String = row["asset_hashes_json"] ?? "[]"
                if let fp = SourceRecord.computeRepostFingerprint(rawText: rawText, assetHashesJSON: assetHashesJSON) {
                    updates.append((id, fp))
                }
            }
            for item in updates {
                try db.execute(
                    sql: "UPDATE sources SET repost_fingerprint = ? WHERE id = ?",
                    arguments: [item.fp, item.id]
                )
            }

            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_sources_repost_fingerprint
                    ON sources(repost_fingerprint, julianday(received_at) DESC)
                    WHERE discover_status = 'done' AND error_flag = 0 AND repost_fingerprint IS NOT NULL;
                CREATE INDEX IF NOT EXISTS idx_participations_tracked_active
                    ON participations(period_key DESC, created_at DESC)
                    WHERE tracking_enabled = 1 AND enrollment_state != 'skipped';
                CREATE INDEX IF NOT EXISTS idx_entitlements_voucher_group
                    ON entitlements(family, canonical_issuer)
                    WHERE deleted_at IS NULL AND instr(metadata_json, '"voucherGroup"') > 0;
                DROP INDEX IF EXISTS idx_sources_kind_received;
                DROP INDEX IF EXISTS idx_offers_feed;
                DROP INDEX IF EXISTS idx_offers_issuer;
                DROP INDEX IF EXISTS idx_offers_active_published;
            """)
        }

        migrator.registerMigration("v7_travel_benefits_lookup") { db in
            try db.execute(sql: """
                CREATE TABLE travel_programs (
                    id                          TEXT PRIMARY KEY,
                    kind                        TEXT NOT NULL CHECK(kind IN ('transfer', 'lounge')),
                    issuer                      TEXT NOT NULL,
                    canonical_issuer            TEXT NOT NULL,
                    program_name                TEXT NOT NULL,
                    provider                    TEXT,
                    linked_holding_ids_json     TEXT NOT NULL DEFAULT '[]',
                    linked_entitlement_ids_json TEXT NOT NULL DEFAULT '[]',
                    rules_json                  TEXT NOT NULL DEFAULT '{}',
                    source_filename             TEXT,
                    source_notes                TEXT,
                    created_at                  TEXT NOT NULL,
                    updated_at                  TEXT NOT NULL
                );
                CREATE INDEX idx_travel_programs_kind_issuer
                    ON travel_programs(kind, canonical_issuer);

                CREATE TABLE travel_lounge_entries (
                    id                        TEXT PRIMARY KEY,
                    program_id                TEXT NOT NULL REFERENCES travel_programs(id) ON DELETE CASCADE,
                    country_region            TEXT NOT NULL DEFAULT '中国内地',
                    city                      TEXT NOT NULL,
                    station_name              TEXT NOT NULL,
                    station_code              TEXT,
                    station_kind              TEXT NOT NULL DEFAULT 'airport',
                    terminal                  TEXT,
                    lounge_name               TEXT NOT NULL,
                    location_detail           TEXT,
                    security_area             TEXT NOT NULL DEFAULT 'unknown',
                    domestic_or_international TEXT,
                    open_hours                TEXT,
                    features_json             TEXT NOT NULL DEFAULT '[]',
                    guest_rule                TEXT,
                    notes                     TEXT,
                    dedup_key                 TEXT NOT NULL,
                    updated_at                TEXT NOT NULL
                );
                CREATE INDEX idx_travel_lounges_program ON travel_lounge_entries(program_id);
                CREATE INDEX idx_travel_lounges_city ON travel_lounge_entries(city, station_code);

                CREATE TABLE travel_transfer_entries (
                    id                   TEXT PRIMARY KEY,
                    program_id           TEXT NOT NULL REFERENCES travel_programs(id) ON DELETE CASCADE,
                    country_region       TEXT NOT NULL DEFAULT '中国内地',
                    city                 TEXT NOT NULL,
                    station_name         TEXT NOT NULL,
                    station_code         TEXT,
                    station_kind         TEXT NOT NULL DEFAULT 'airport',
                    supported_areas_json TEXT NOT NULL DEFAULT '[]',
                    excluded_areas_json  TEXT NOT NULL DEFAULT '[]',
                    distance_limit_km    INTEGER,
                    vehicle_types_json   TEXT NOT NULL DEFAULT '[]',
                    booking_lead_time    TEXT,
                    surcharge_note       TEXT,
                    notes                TEXT,
                    dedup_key            TEXT NOT NULL,
                    updated_at           TEXT NOT NULL
                );
                CREATE INDEX idx_travel_transfers_program ON travel_transfer_entries(program_id);
                CREATE INDEX idx_travel_transfers_city ON travel_transfer_entries(city, station_code);
            """)
        }
        migrator.registerMigration("v8_enrollment_confirmation_time") { db in
            try db.execute(sql: "ALTER TABLE participations ADD COLUMN enrollment_confirmed_at TEXT")
            try Self.backfillEnrollmentConfirmationTimes(in: db)
        }
        migrator.registerMigration("v9_backfill_enrollment_confirmation_time") { db in
            try Self.backfillEnrollmentConfirmationTimes(in: db)
        }
        return migrator
    }

    private static func backfillEnrollmentConfirmationTimes(in db: Database) throws {
        try db.execute(sql: """
            UPDATE participations
            SET enrollment_confirmed_at = COALESCE(
                NULLIF(created_at, ''),
                CASE WHEN length(period_key) = 7 AND substr(period_key, 5, 1) = '-'
                     THEN period_key || '-01T00:00:00.000Z'
                     ELSE '1970-01-01T00:00:00.000Z'
                END
            )
            WHERE enrollment_state = 'enrolled' AND enrollment_confirmed_at IS NULL
        """)
    }

    /// Collects all normalized lowercase SHA-256 attachment hashes referenced anywhere in SQLite
    /// (`sources`, active or trashed `offers`, and active or trashed `entitlements`) for safe orphan cleanup.
    public func collectReferencedAttachmentHashes() throws -> Set<String> {
        try writer.read { db in
            try Self.collectReferencedAttachmentHashes(in: db)
        }
    }

    /// Collects all normalized lowercase SHA-256 attachment hashes referenced inside `db`.
    public static func collectReferencedAttachmentHashes(in db: Database) throws -> Set<String> {
        var hashes = Set<String>()
        func record(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { return }
            hashes.insert(trimmed)
            if let dot = trimmed.firstIndex(of: ".") {
                let stem = String(trimmed[..<dot])
                if !stem.isEmpty { hashes.insert(stem) }
            }
        }

        let sourceRows = try Row.fetchAll(
            db,
            sql: "SELECT asset_hashes_json, vision_codes_json FROM sources WHERE asset_hashes_json != '[]' OR vision_codes_json != '[]'"
        )
        for row in sourceRows {
            let assetsJSON: String = row["asset_hashes_json"] ?? "[]"
            if assetsJSON != "[]" {
                for hash in CoreJSON.decode([String].self, from: assetsJSON, default: []) {
                    record(hash)
                }
            }
            let codesJSON: String = row["vision_codes_json"] ?? "[]"
            if codesJSON != "[]" {
                for region in CoreJSON.decode([VisionCodeRegion].self, from: codesJSON, default: []) {
                    record(region.assetHash)
                }
            }
        }

        let offerRows = try Row.fetchAll(
            db,
            sql: "SELECT attachments_json, evidence_json, entries_json FROM offers WHERE attachments_json != '[]' OR evidence_json != '[]' OR entries_json != '[]'"
        )
        for row in offerRows {
            let attachJSON: String = row["attachments_json"] ?? "[]"
            if attachJSON != "[]" {
                for ref in CoreJSON.decode([AttachmentRef].self, from: attachJSON, default: []) {
                    record(ref.sha256)
                }
            }
            let evJSON: String = row["evidence_json"] ?? "[]"
            if evJSON != "[]" {
                for ev in CoreJSON.decode([OfferEvidence].self, from: evJSON, default: []) {
                    record(ev.assetHash)
                }
            }
            let entriesJSON: String = row["entries_json"] ?? "[]"
            if entriesJSON != "[]" {
                for entry in CoreJSON.decode([OfferEntry].self, from: entriesJSON, default: []) {
                    for attr in entry.attributions {
                        record(attr.previewImageHash)
                    }
                }
            }
        }

        let entRows = try Row.fetchAll(
            db,
            sql: "SELECT attachments_json FROM entitlements WHERE attachments_json != '[]'"
        )
        for row in entRows {
            let attachJSON: String = row["attachments_json"] ?? "[]"
            if attachJSON != "[]" {
                for ref in CoreJSON.decode([AttachmentRef].self, from: attachJSON, default: []) {
                    record(ref.sha256)
                }
            }
        }

        return hashes
    }
}

// MARK: - Local KV Keys & Helpers

public enum LocalKVKey {
    public static func streamLiveCursor(_ streamKey: String) -> String {
        "cursor:live:\(streamKey)"
    }
}

public enum LocalKVStore {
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
