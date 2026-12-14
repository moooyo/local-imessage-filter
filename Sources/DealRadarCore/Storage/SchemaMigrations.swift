import Foundation
import GRDB

/// Normalized relational schema migrations and FTS5 query builders for DealRadar's GRDB storage layer.
public enum SchemaMigrations {
    public static let v1MigrationID = "v1_normalized_schema"
    public static let v2MigrationID = "v2_airline_mileage_tracker"
    public static let v3MigrationID = "v3_mileage_sync_state"
    public static let v4MigrationID = "v4_mileage_batch_tombstones"
    public static let v5MigrationID = "v5_wechat_source_and_cursors"
    public static let v6MigrationID = "v6_wechat_cursor_baseline"
    public static let v7MigrationID = "v7_wechat_cursor_baseline_backfill"
    public static let v8MigrationID = "v8_deal_region_scope_and_scanlog_index"
    public static let v9MigrationID = "v9_mileage_qualifying_segments"
    public static let v10MigrationID = "v10_transaction_channels_and_window_index"
    public static let v11MigrationID = "v11_feedback_v2_and_scanlog_audit"
    public static let v12MigrationID = "v12_cascade_disagreements"
    public static let v13MigrationID = "v13_domain_event_log"
    public static let v14MigrationID = "v14_offer_rule_spec"

    public static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        #if DEBUG
        migrator.eraseDatabaseOnSchemaChange = false
        #endif

        migrator.registerMigration(v1MigrationID) { db in
            try db.execute(sql: v1SchemaSQL)
        }
        migrator.registerMigration(v2MigrationID) { db in
            try db.execute(sql: v2MileageSchemaSQL)
        }
        migrator.registerMigration(v3MigrationID) { db in
            try db.execute(sql: v3MileageSyncSchemaSQL)
        }
        migrator.registerMigration(v4MigrationID) { db in
            try db.execute(sql: """
            ALTER TABLE mileage_expiry_batches
            ADD COLUMN is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1));
            """)
        }
        migrator.registerMigration(v5MigrationID, foreignKeyChecks: .deferred) { db in
            try db.execute(sql: v5WeChatSchemaSQL)
        }
        migrator.registerMigration(v6MigrationID) { db in
            try db.execute(sql: """
            ALTER TABLE wechat_sync_cursors
            ADD COLUMN baseline_create_time INTEGER NOT NULL DEFAULT 0;
            """)
        }
        migrator.registerMigration(v7MigrationID) { db in
            try db.execute(sql: """
            UPDATE wechat_sync_cursors
            SET baseline_create_time = last_create_time
            WHERE baseline_create_time = 0 AND last_create_time > 0;
            """)
        }
        migrator.registerMigration(v8MigrationID) { db in
            try db.execute(sql: """
            ALTER TABLE deals
            ADD COLUMN region_scope TEXT NOT NULL DEFAULT '全国';
            CREATE INDEX idx_deals_region ON deals(region_scope) WHERE is_deleted = 0;
            CREATE INDEX idx_scan_logs_source_ts ON scan_logs(source_kind, timestamp DESC);
            CREATE INDEX idx_scan_logs_source_outcome_ts ON scan_logs(source_kind, outcome, timestamp DESC);
            """)

            // Backfill canonical regional scopes for all existing deals.
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT id, issuer_name, title, benefit_summary, conditions, raw_text, ocr_text FROM deals"
            )
            for row in rows {
                let id: String = row["id"]
                let issuerName: String = row["issuer_name"]
                let title: String = row["title"]
                let benefitSummary: String = row["benefit_summary"]
                let conditionsRaw: String = row["conditions"]
                let rawText: String = row["raw_text"]
                let ocrText: String = row["ocr_text"]
                let conditions = conditionsRaw.isEmpty ? [] : conditionsRaw.components(separatedBy: "\n")
                let region = RegionExtractor.extract(
                    issuerName: issuerName,
                    title: title,
                    benefitSummary: benefitSummary,
                    conditions: conditions,
                    rawText: rawText,
                    ocrText: ocrText
                )
                if region != RegionExtractor.nationalScope {
                    try db.execute(
                        sql: "UPDATE deals SET region_scope = ? WHERE id = ?",
                        arguments: [region, id]
                    )
                }
            }
        }
        migrator.registerMigration(v9MigrationID) { db in
            try db.execute(sql: """
            ALTER TABLE mileage_accounts
            ADD COLUMN qualifying_segments REAL NOT NULL DEFAULT 0 CHECK (qualifying_segments >= 0);
            ALTER TABLE mileage_accounts
            ADD COLUMN qualifying_miles REAL NOT NULL DEFAULT 0 CHECK (qualifying_miles >= 0);
            """)
        }
        migrator.registerMigration(v10MigrationID, foreignKeyChecks: .deferred) { db in
            try db.execute(sql: v10TransactionChannelsSchemaSQL)
        }
        migrator.registerMigration(v11MigrationID, foreignKeyChecks: .deferred) { db in
            try db.execute(sql: v11FeedbackV2AndScanLogAuditSQL)
        }
        migrator.registerMigration(v12MigrationID) { db in
            try db.execute(sql: v12CascadeDisagreementsSQL)
        }
        migrator.registerMigration(v13MigrationID) { db in
            try db.execute(sql: v13DomainEventLogSQL)
        }
        migrator.registerMigration(v14MigrationID) { db in
            try db.execute(sql: """
            ALTER TABLE deals ADD COLUMN rule_spec_json TEXT;
            ALTER TABLE deals ADD COLUMN enrollment_completed INTEGER NOT NULL DEFAULT 0 CHECK (enrollment_completed IN (0, 1));
            """)
        }
        return migrator
    }

    /// Escapes a user search string as a double-quoted FTS5 literal phrase so FTS5 operators
    /// (`AND`, `OR`, `NOT`, `NEAR`, `:`, `*`, `^`, `-`) cannot inject syntax errors.
    public static func escapedFTS5Phrase(for rawQuery: String) -> String {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let escaped = trimmed.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }

    /// Escapes SQL `LIKE` wildcard characters (`\`, `%`, `_`) using `\` as the escape character.
    public static func escapedLikePattern(for rawQuery: String) -> String {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let escaped = trimmed
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }

    /// Searches active (`is_deleted = 0`) deal IDs using external-content FTS5 trigram matching
    /// for queries of 3+ characters and an escaped `LIKE` fallback for 1-2 character queries
    /// (e.g., `"招行"`, `"券"`).
    public static func searchActiveDealIDs(in db: Database, query: String) throws -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if trimmed.count >= 3 {
            let phrase = escapedFTS5Phrase(for: trimmed)
            return try String.fetchAll(
                db,
                sql: """
                SELECT d.id
                FROM deals_fts
                JOIN deals d ON d.fts_rowid = deals_fts.rowid
                WHERE d.is_deleted = 0
                  AND deals_fts MATCH ?
                ORDER BY bm25(deals_fts), d.discovered_at DESC
                """,
                arguments: [phrase]
            )
        } else {
            let pattern = escapedLikePattern(for: trimmed)
            return try String.fetchAll(
                db,
                sql: """
                SELECT id
                FROM deals
                WHERE is_deleted = 0
                  AND (
                      issuer_name     LIKE ? ESCAPE '\\' OR
                      title           LIKE ? ESCAPE '\\' OR
                      benefit_summary LIKE ? ESCAPE '\\' OR
                      conditions      LIKE ? ESCAPE '\\' OR
                      action_values   LIKE ? ESCAPE '\\' OR
                      raw_text        LIKE ? ESCAPE '\\' OR
                      ocr_text        LIKE ? ESCAPE '\\'
                  )
                ORDER BY discovered_at DESC
                """,
                arguments: [pattern, pattern, pattern, pattern, pattern, pattern, pattern]
            )
        }
    }

    public static let v1SchemaSQL: String = """
    -- ========================================================================
    -- 1. Key-Value Metadata Store (settings, HLC state, scan cursors, sync state)
    -- ========================================================================
    CREATE TABLE kv_store (
        key                 TEXT PRIMARY KEY,
        value               BLOB NOT NULL,
        updated_at          REAL NOT NULL
    );

    -- ========================================================================
    -- 2. Content-Addressed Attachments (must precede referencing tables)
    -- ========================================================================
    CREATE TABLE attachments (
        sha256              TEXT PRIMARY KEY CHECK (length(sha256) = 64),
        file_ext            TEXT NOT NULL DEFAULT 'jpg',
        byte_size           INTEGER NOT NULL CHECK (byte_size >= 0),
        pixel_width         INTEGER,
        pixel_height        INTEGER,
        created_at          REAL NOT NULL,
        last_accessed_at    REAL NOT NULL,
        ck_uploaded_at      REAL
    );

    -- ========================================================================
    -- 3. Core Deals Table (single source of truth; zero JSON payload BLOB)
    -- ========================================================================
    CREATE TABLE deals (
        -- Explicit INTEGER PRIMARY KEY aliases SQLite rowid and is IMMUTABLE across VACUUM.
        -- Used as content_rowid for external-content FTS5 (`deals_fts`).
        -- NEVER use INSERT OR REPLACE on this table (would cascade-delete child tables & mutate fts_rowid).
        fts_rowid            INTEGER PRIMARY KEY AUTOINCREMENT,
        id                   TEXT NOT NULL UNIQUE,
        offer_kind           TEXT NOT NULL CHECK (offer_kind IN ('reward', 'campaign')),
        domain               TEXT NOT NULL CHECK (domain IN ('bank', 'card_network', 'payment', 'airline')),
        issuer_name          TEXT NOT NULL,
        title                TEXT NOT NULL,
        benefit_summary      TEXT NOT NULL DEFAULT '',
        conditions_json      TEXT NOT NULL DEFAULT '[]',
        conditions           TEXT NOT NULL DEFAULT '',
        action_values        TEXT NOT NULL DEFAULT '',
        start_time           REAL,
        expire_time          REAL,
        raw_time_text        TEXT NOT NULL DEFAULT '',
        lifecycle_state      TEXT NOT NULL,
        lifecycle_changed_at REAL,
        restore_epoch        INTEGER NOT NULL DEFAULT 0,
        confidence           REAL NOT NULL DEFAULT 0.85,
        needs_review         INTEGER NOT NULL DEFAULT 0 CHECK (needs_review IN (0, 1)),
        ai_reason            TEXT NOT NULL DEFAULT '',
        is_read              INTEGER NOT NULL DEFAULT 0 CHECK (is_read IN (0, 1)),
        user_edited          INTEGER NOT NULL DEFAULT 0 CHECK (user_edited IN (0, 1)),
        source_kind          TEXT NOT NULL DEFAULT 'messages'
                             CHECK (source_kind IN ('messages', 'manualPaste', 'manualImage', 'snippetRescan')),
        sender               TEXT NOT NULL DEFAULT '',
        source_message_id    TEXT,
        content_hash         TEXT NOT NULL DEFAULT '',
        raw_text             TEXT NOT NULL DEFAULT '',
        ocr_text             TEXT NOT NULL DEFAULT '',
        discovered_at        REAL NOT NULL,
        updated_at           REAL NOT NULL,
        hlc_timestamp        TEXT NOT NULL,
        is_deleted           INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
        deleted_at           REAL,
        merged_into_id       TEXT REFERENCES deals(id) ON DELETE SET NULL,
        CHECK (
            (offer_kind = 'reward'   AND lifecycle_state IN ('available', 'redeemed', 'ignored')) OR
            (offer_kind = 'campaign' AND lifecycle_state IN ('pending_enrollment', 'in_progress', 'awaiting_payout', 'completed', 'ignored'))
        )
    );

    -- ========================================================================
    -- 4. Campaign Rules (1:0..1 with deals where offer_kind = 'campaign')
    -- ========================================================================
    CREATE TABLE campaign_rules (
        deal_id                 TEXT PRIMARY KEY REFERENCES deals(id) ON DELETE CASCADE,
        recurrence              TEXT NOT NULL DEFAULT 'one_time'
                                CHECK (recurrence IN ('one_time', 'daily', 'weekly', 'monthly')),
        recurrence_note         TEXT NOT NULL DEFAULT '',
        timezone_id             TEXT NOT NULL DEFAULT 'Asia/Shanghai',
        progress_unit           TEXT NOT NULL DEFAULT 'checklist'
                                CHECK (progress_unit IN ('cny', 'usd', 'count', 'points', 'checklist')),
        target_value            REAL NOT NULL DEFAULT 0 CHECK (target_value >= 0),
        active_period_key       TEXT NOT NULL DEFAULT 'once',
        verified_value          REAL NOT NULL DEFAULT 0 CHECK (verified_value >= 0),
        verified_as_of          REAL,
        estimated_delta         REAL NOT NULL DEFAULT 0,
        current_value           REAL NOT NULL DEFAULT 0 CHECK (current_value >= 0),
        reward_description      TEXT NOT NULL DEFAULT '',
        payout_timing           TEXT NOT NULL DEFAULT '',
        expected_payout_at      REAL,
        auto_match_rules_json   TEXT,
        hlc_timestamp           TEXT NOT NULL
    );

    -- ========================================================================
    -- 5. Campaign Tiers (1:N with deals)
    -- ========================================================================
    CREATE TABLE campaign_tiers (
        id                  TEXT PRIMARY KEY,
        deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
        target_value        REAL NOT NULL CHECK (target_value > 0),
        reward_description  TEXT NOT NULL,
        sort_order          INTEGER NOT NULL DEFAULT 0,
        is_deleted          INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
        hlc_timestamp       TEXT NOT NULL
    );

    -- ========================================================================
    -- 6. Campaign Cycles Archive (closed recurring periods; CRDT LWW per (deal_id, period_key))
    -- ========================================================================
    CREATE TABLE campaign_cycles (
        id                  TEXT PRIMARY KEY,
        deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
        period_key          TEXT NOT NULL,
        completed_at        REAL NOT NULL,
        final_value         REAL NOT NULL CHECK (final_value >= 0),
        target_value        REAL NOT NULL CHECK (target_value >= 0),
        lifecycle_at_close  TEXT NOT NULL
                            CHECK (lifecycle_at_close IN ('pending_enrollment', 'in_progress', 'awaiting_payout', 'completed', 'ignored')),
        earned_value_cny    REAL,
        earned_summary      TEXT NOT NULL DEFAULT '',
        note                TEXT NOT NULL DEFAULT '',
        is_deleted          INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
        hlc_timestamp       TEXT NOT NULL,
        UNIQUE(deal_id, period_key)
    );

    -- ========================================================================
    -- 7. Event-Sourced Campaign Progress Ledger (True CRDT)
    -- ========================================================================
    CREATE TABLE campaign_progress_events (
        id                   TEXT PRIMARY KEY,
        deal_id              TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
        period_key           TEXT NOT NULL DEFAULT 'once',
        kind                 TEXT NOT NULL CHECK (kind IN ('checkpoint', 'delta')),
        effective_at         REAL NOT NULL,
        as_of                REAL,
        signed_delta         REAL,
        authoritative_value  REAL,
        origin               TEXT NOT NULL CHECK (origin IN (
                                 'manual_checkpoint',
                                 'manual_delta',
                                 'screenshot_checkpoint',
                                 'completion_notice_checkpoint',
                                 'auto_transaction_delta',
                                 'confirmed_transaction_delta',
                                 'transaction_reversal_delta',
                                 'cycle_seed_checkpoint'
                             )),
        transaction_event_id TEXT,
        note                 TEXT NOT NULL DEFAULT '',
        source_label         TEXT NOT NULL DEFAULT '',
        is_excluded          INTEGER NOT NULL DEFAULT 0 CHECK (is_excluded IN (0, 1)),
        created_at           REAL NOT NULL,
        hlc_timestamp        TEXT NOT NULL,
        CHECK (
            (kind = 'checkpoint' AND as_of IS NOT NULL AND authoritative_value IS NOT NULL AND authoritative_value >= 0 AND signed_delta IS NULL) OR
            (kind = 'delta'      AND signed_delta IS NOT NULL AND as_of IS NULL AND authoritative_value IS NULL)
        )
    );

    -- ========================================================================
    -- 8. Action Entries (codes, passphrases, links, QR codes, steps)
    -- ========================================================================
    CREATE TABLE action_entries (
        id                  TEXT PRIMARY KEY,
        deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
        kind                TEXT NOT NULL CHECK (kind IN ('couponCode', 'passphrase', 'link', 'qrCode', 'steps')),
        label               TEXT NOT NULL,
        value               TEXT NOT NULL,
        normalized_key      TEXT NOT NULL,
        is_short_url        INTEGER NOT NULL DEFAULT 0 CHECK (is_short_url IN (0, 1)),
        verified_in_source  INTEGER NOT NULL DEFAULT 1 CHECK (verified_in_source IN (0, 1)),
        attachment_sha256   TEXT REFERENCES attachments(sha256) ON DELETE RESTRICT,
        sort_order          INTEGER NOT NULL DEFAULT 0,
        is_deleted          INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
        hlc_timestamp       TEXT NOT NULL
    );

    -- ========================================================================
    -- 9. Associated Sources (provenance for merged captures)
    -- ========================================================================
    CREATE TABLE associated_sources (
        id                  TEXT PRIMARY KEY,
        deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
        source_kind         TEXT NOT NULL
                            CHECK (source_kind IN ('messages', 'manualPaste', 'manualImage', 'snippetRescan')),
        sender              TEXT NOT NULL DEFAULT '',
        source_message_id   TEXT,
        content_hash        TEXT NOT NULL DEFAULT '',
        raw_text            TEXT NOT NULL DEFAULT '',
        received_at         REAL NOT NULL,
        hlc_timestamp       TEXT NOT NULL
    );

    -- ========================================================================
    -- 10. Campaign <-> Reward Links (single canonical link table)
    -- ========================================================================
    CREATE TABLE deal_links (
        campaign_deal_id    TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
        reward_deal_id      TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
        created_at          REAL NOT NULL,
        hlc_timestamp       TEXT NOT NULL,
        PRIMARY KEY (campaign_deal_id, reward_deal_id),
        CHECK (campaign_deal_id != reward_deal_id)
    );

    -- ========================================================================
    -- 11. Deal Attachments (CRDT-tombstoned join; GC checks active refs atomically)
    -- ========================================================================
    CREATE TABLE deal_attachments (
        deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
        attachment_sha256   TEXT NOT NULL,
        sort_order          INTEGER NOT NULL DEFAULT 0,
        is_deleted          INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
        hlc_timestamp       TEXT NOT NULL,
        PRIMARY KEY (deal_id, attachment_sha256)
    );

    -- ========================================================================
    -- 12. Durable Outbox Tasks (iPhone -> Mac CloudKit offload queue)
    -- ========================================================================
    CREATE TABLE outbox_tasks (
        id                  TEXT PRIMARY KEY,
        intent              TEXT NOT NULL CHECK (intent IN ('import_deal', 'update_campaign_progress')),
        target_campaign_id  TEXT,
        raw_text            TEXT NOT NULL DEFAULT '',
        source_note         TEXT NOT NULL DEFAULT '',
        state               TEXT NOT NULL CHECK (state IN ('queued', 'uploading', 'uploaded', 'failed')),
        retry_count         INTEGER NOT NULL DEFAULT 0,
        last_error          TEXT,
        created_at          REAL NOT NULL,
        updated_at          REAL NOT NULL
    );

    CREATE TABLE outbox_task_attachments (
        task_id             TEXT NOT NULL REFERENCES outbox_tasks(id) ON DELETE CASCADE,
        attachment_sha256   TEXT NOT NULL REFERENCES attachments(sha256) ON DELETE RESTRICT,
        sort_order          INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (task_id, attachment_sha256)
    );

    -- ========================================================================
    -- 13. Per-Deal CloudKit Sync Metadata
    -- ========================================================================
    CREATE TABLE deal_sync_state (
        deal_id                 TEXT PRIMARY KEY REFERENCES deals(id) ON DELETE CASCADE,
        sync_dirty              INTEGER NOT NULL DEFAULT 1 CHECK (sync_dirty IN (0, 1)),
        ck_system_fields        BLOB,
        last_synced_manifest    TEXT,
        dedup_checked_hlc       TEXT
    );

    -- ========================================================================
    -- 14. Strictly Local Wallet & Transaction Auto-Progress Tables (NEVER synced)
    -- ========================================================================
    CREATE TABLE user_cards (
        id                  TEXT PRIMARY KEY,
        issuer_name         TEXT NOT NULL,
        card_last4          TEXT NOT NULL CHECK (length(card_last4) = 4),
        card_kind           TEXT NOT NULL CHECK (card_kind IN ('credit', 'debit', 'unknown')),
        network             TEXT,
        product_name        TEXT NOT NULL DEFAULT '',
        is_active           INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1)),
        created_at          REAL NOT NULL,
        updated_at          REAL NOT NULL,
        UNIQUE(issuer_name, card_last4)
    );

    CREATE TABLE transaction_events (
        id                  TEXT PRIMARY KEY,
        issuer_name         TEXT NOT NULL,
        card_last4          TEXT,
        card_kind           TEXT NOT NULL DEFAULT 'unknown'
                            CHECK (card_kind IN ('credit', 'debit', 'unknown')),
        matched_card_id     TEXT REFERENCES user_cards(id) ON DELETE SET NULL,
        transaction_time    REAL NOT NULL,
        amount              REAL NOT NULL CHECK (amount >= 0),
        currency            TEXT NOT NULL DEFAULT 'CNY',
        direction           TEXT NOT NULL CHECK (direction IN ('debit', 'refund', 'reversal')),
        channel             TEXT NOT NULL DEFAULT 'unknown'
                            CHECK (channel IN ('wechatPay', 'alipay', 'unionPay', 'applePay', 'pos', 'online', 'unknown')),
        merchant_name       TEXT,
        source_message_id   TEXT NOT NULL UNIQUE,
        dedup_hash          TEXT NOT NULL,
        sanitized_snippet   TEXT NOT NULL DEFAULT '',
        confidence          REAL NOT NULL DEFAULT 0.95,
        extraction_method   TEXT NOT NULL DEFAULT 'deterministic'
                            CHECK (extraction_method IN ('deterministic', 'onDeviceLLM', 'manual')),
        created_at          REAL NOT NULL
    );

    CREATE TABLE transaction_matches (
        id                      TEXT PRIMARY KEY,
        transaction_id          TEXT NOT NULL REFERENCES transaction_events(id) ON DELETE CASCADE,
        deal_id                 TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
        period_key              TEXT NOT NULL,
        delta_value             REAL NOT NULL,
        unit                    TEXT NOT NULL CHECK (unit IN ('cny', 'usd', 'count', 'points', 'checklist')),
        status                  TEXT NOT NULL CHECK (status IN ('pendingConfirm', 'applied', 'rejected', 'reverted', 'superseded')),
        progress_event_id       TEXT REFERENCES campaign_progress_events(id) ON DELETE SET NULL,
        matched_at              REAL NOT NULL,
        reason                  TEXT NOT NULL DEFAULT '',
        transaction_dedup_hash  TEXT,
        updated_at              REAL NOT NULL,
        UNIQUE(transaction_id, deal_id, period_key)
    );

    -- ========================================================================
    -- 15. AI Calibration Feedback Records
    -- ========================================================================
    CREATE TABLE ai_feedback_records (
        id                  TEXT PRIMARY KEY,
        deal_id             TEXT REFERENCES deals(id) ON DELETE SET NULL,
        snippet             TEXT NOT NULL,
        normalized_text     TEXT NOT NULL,
        is_deal             INTEGER NOT NULL CHECK (is_deal IN (0, 1)),
        issuer_name         TEXT NOT NULL,
        domain              TEXT NOT NULL CHECK (domain IN ('bank', 'card_network', 'payment', 'airline')),
        offer_kind          TEXT NOT NULL CHECK (offer_kind IN ('reward', 'campaign')),
        correction_kind     TEXT NOT NULL CHECK (correction_kind IN ('ignored', 'reclassified', 'edited_metadata', 'promoted_from_log')),
        created_at          REAL NOT NULL,
        updated_at          REAL NOT NULL
    );

    -- ========================================================================
    -- 16. Local Scan Logs & Attachments
    -- ========================================================================
    CREATE TABLE scan_logs (
        id                  TEXT PRIMARY KEY,
        timestamp           REAL NOT NULL,
        message_date        REAL,
        source_kind         TEXT NOT NULL
                            CHECK (source_kind IN ('messages', 'manualPaste', 'manualImage', 'snippetRescan')),
        sender              TEXT NOT NULL DEFAULT '',
        source_message_id   TEXT,
        content_hash        TEXT NOT NULL DEFAULT '',
        snippet             TEXT NOT NULL DEFAULT '',
        raw_text            TEXT NOT NULL DEFAULT '',
        outcome             TEXT NOT NULL CHECK (outcome IN ('archived', 'notDeal', 'failed')),
        ai_reason           TEXT NOT NULL DEFAULT '',
        error_message       TEXT,
        provider_name       TEXT NOT NULL DEFAULT '',
        linked_deal_id      TEXT REFERENCES deals(id) ON DELETE SET NULL
    );

    CREATE TABLE scan_log_attachments (
        scan_log_id         TEXT NOT NULL REFERENCES scan_logs(id) ON DELETE CASCADE,
        attachment_sha256   TEXT NOT NULL REFERENCES attachments(sha256) ON DELETE RESTRICT,
        sort_order          INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (scan_log_id, attachment_sha256)
    );

    -- ========================================================================
    -- 17. External-Content FTS5 Trigram Index & Triggers
    -- ========================================================================
    CREATE VIRTUAL TABLE deals_fts USING fts5(
        issuer_name,
        title,
        benefit_summary,
        conditions,
        raw_text,
        ocr_text,
        action_values,
        content='deals',
        content_rowid='fts_rowid',
        tokenize='trigram'
    );

    CREATE TRIGGER deals_fts_ai AFTER INSERT ON deals BEGIN
        INSERT INTO deals_fts(
            rowid, issuer_name, title, benefit_summary, conditions, raw_text, ocr_text, action_values
        ) VALUES (
            new.fts_rowid, new.issuer_name, new.title, new.benefit_summary,
            new.conditions, new.raw_text, new.ocr_text, new.action_values
        );
    END;

    CREATE TRIGGER deals_fts_ad AFTER DELETE ON deals BEGIN
        INSERT INTO deals_fts(
            deals_fts, rowid, issuer_name, title, benefit_summary, conditions, raw_text, ocr_text, action_values
        ) VALUES (
            'delete', old.fts_rowid, old.issuer_name, old.title, old.benefit_summary,
            old.conditions, old.raw_text, old.ocr_text, old.action_values
        );
    END;

    CREATE TRIGGER deals_fts_au AFTER UPDATE OF
        issuer_name, title, benefit_summary, conditions, raw_text, ocr_text, action_values
    ON deals BEGIN
        INSERT INTO deals_fts(
            deals_fts, rowid, issuer_name, title, benefit_summary, conditions, raw_text, ocr_text, action_values
        ) VALUES (
            'delete', old.fts_rowid, old.issuer_name, old.title, old.benefit_summary,
            old.conditions, old.raw_text, old.ocr_text, old.action_values
        );
        INSERT INTO deals_fts(
            rowid, issuer_name, title, benefit_summary, conditions, raw_text, ocr_text, action_values
        ) VALUES (
            new.fts_rowid, new.issuer_name, new.title, new.benefit_summary,
            new.conditions, new.raw_text, new.ocr_text, new.action_values
        );
    END;

    CREATE TRIGGER action_entries_fts_ai AFTER INSERT ON action_entries BEGIN
        UPDATE deals
        SET action_values = COALESCE(
            (SELECT group_concat(value, ' ') FROM action_entries WHERE deal_id = new.deal_id AND is_deleted = 0),
            ''
        )
        WHERE id = new.deal_id;
    END;

    CREATE TRIGGER action_entries_fts_au AFTER UPDATE OF value, is_deleted ON action_entries BEGIN
        UPDATE deals
        SET action_values = COALESCE(
            (SELECT group_concat(value, ' ') FROM action_entries WHERE deal_id = new.deal_id AND is_deleted = 0),
            ''
        )
        WHERE id = new.deal_id;
    END;

    CREATE TRIGGER action_entries_fts_ad AFTER DELETE ON action_entries BEGIN
        UPDATE deals
        SET action_values = COALESCE(
            (SELECT group_concat(value, ' ') FROM action_entries WHERE deal_id = old.deal_id AND is_deleted = 0),
            ''
        )
        WHERE id = old.deal_id;
    END;

    -- ========================================================================
    -- 18. Secondary Indexes
    -- ========================================================================
    CREATE INDEX idx_deals_active_list      ON deals(is_deleted, offer_kind, lifecycle_state, expire_time, discovered_at DESC);
    CREATE INDEX idx_deals_domain_issuer    ON deals(is_deleted, domain, issuer_name, lifecycle_state);
    CREATE INDEX idx_deals_source_msg       ON deals(source_message_id) WHERE source_message_id IS NOT NULL;
    CREATE INDEX idx_deals_content_hash     ON deals(content_hash) WHERE content_hash != '';
    CREATE INDEX idx_deals_merged_into      ON deals(merged_into_id) WHERE merged_into_id IS NOT NULL;
    CREATE INDEX idx_deals_tombstone_gc     ON deals(is_deleted, deleted_at) WHERE is_deleted = 1;

    CREATE INDEX idx_progress_events_derive ON campaign_progress_events(deal_id, period_key, is_excluded, kind, effective_at);
    CREATE INDEX idx_progress_events_txn    ON campaign_progress_events(transaction_event_id) WHERE transaction_event_id IS NOT NULL;
    CREATE INDEX idx_campaign_tiers_deal    ON campaign_tiers(deal_id, is_deleted, sort_order);
    CREATE INDEX idx_campaign_cycles_deal   ON campaign_cycles(deal_id, is_deleted, completed_at DESC);
    CREATE INDEX idx_action_entries_deal    ON action_entries(deal_id, is_deleted, sort_order);
    CREATE INDEX idx_action_entries_key     ON action_entries(normalized_key) WHERE is_deleted = 0;
    CREATE INDEX idx_action_entries_att     ON action_entries(attachment_sha256) WHERE attachment_sha256 IS NOT NULL;
    CREATE INDEX idx_sources_deal           ON associated_sources(deal_id, received_at DESC);
    CREATE INDEX idx_sources_msg            ON associated_sources(source_message_id) WHERE source_message_id IS NOT NULL;
    CREATE INDEX idx_deal_links_reward      ON deal_links(reward_deal_id);
    CREATE INDEX idx_deal_att_sha           ON deal_attachments(attachment_sha256, is_deleted);

    CREATE INDEX idx_sync_dirty             ON deal_sync_state(sync_dirty) WHERE sync_dirty = 1;
    CREATE INDEX idx_outbox_state           ON outbox_tasks(state, created_at ASC);
    CREATE INDEX idx_outbox_att_sha         ON outbox_task_attachments(attachment_sha256);
    CREATE INDEX idx_attachments_gc         ON attachments(last_accessed_at);

    CREATE INDEX idx_txn_dedup_hash         ON transaction_events(dedup_hash);
    CREATE INDEX idx_txn_issuer_time        ON transaction_events(issuer_name, transaction_time DESC);
    CREATE INDEX idx_txn_matches_deal_state ON transaction_matches(deal_id, status, matched_at DESC);
    CREATE INDEX idx_txn_matches_pending    ON transaction_matches(status, matched_at DESC) WHERE status = 'pendingConfirm';

    CREATE INDEX idx_feedback_updated       ON ai_feedback_records(updated_at DESC);
    CREATE INDEX idx_feedback_issuer        ON ai_feedback_records(issuer_name, domain);
    CREATE INDEX idx_scan_logs_ts           ON scan_logs(timestamp DESC);
    CREATE INDEX idx_scan_logs_outcome_ts   ON scan_logs(outcome, timestamp DESC);
    CREATE INDEX idx_scan_logs_source_msg   ON scan_logs(source_message_id) WHERE source_message_id IS NOT NULL;
    CREATE INDEX idx_scan_log_att_sha       ON scan_log_attachments(attachment_sha256);
    """

    public static let v2MileageSchemaSQL = """
    -- ========================================================================
    -- 18. Airline Frequent-Flyer Mileage Accounts, Expiry Batches & Events
    -- ========================================================================
    CREATE TABLE mileage_accounts (
        id                   TEXT PRIMARY KEY,
        issuer_name          TEXT NOT NULL,
        program_name         TEXT NOT NULL,
        unit_label           TEXT NOT NULL DEFAULT '里程',
        member_number_masked TEXT NOT NULL DEFAULT '',
        tier_name            TEXT NOT NULL DEFAULT '',
        expiry_policy        TEXT NOT NULL DEFAULT 'fixed_per_batch'
                             CHECK (expiry_policy IN ('fixed_per_batch', 'rolling_activity', 'never')),
        expiry_months        INTEGER NOT NULL DEFAULT 36 CHECK (expiry_months >= 0),
        verified_balance     REAL NOT NULL DEFAULT 0 CHECK (verified_balance >= 0),
        verified_as_of       REAL,
        estimated_delta      REAL NOT NULL DEFAULT 0,
        current_balance      REAL NOT NULL DEFAULT 0 CHECK (current_balance >= 0),
        last_activity_at     REAL,
        last_sync_source     TEXT NOT NULL DEFAULT 'manual'
                             CHECK (last_sync_source IN ('webview', 'screenshot', 'sms', 'manual', 'derived_rolling')),
        session_status       TEXT NOT NULL DEFAULT 'unlinked'
                             CHECK (session_status IN ('unlinked', 'active', 'expired')),
        notes                TEXT NOT NULL DEFAULT '',
        created_at           REAL NOT NULL,
        updated_at           REAL NOT NULL,
        hlc_timestamp        TEXT,
        is_deleted           INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1))
    );

    CREATE TABLE mileage_expiry_batches (
        id                   TEXT PRIMARY KEY,
        account_id           TEXT NOT NULL REFERENCES mileage_accounts(id) ON DELETE CASCADE,
        expire_date          REAL NOT NULL,
        miles_amount         REAL NOT NULL CHECK (miles_amount >= 0),
        source               TEXT NOT NULL DEFAULT 'manual'
                             CHECK (source IN ('webview', 'screenshot', 'sms', 'manual', 'derived_rolling')),
        is_resolved          INTEGER NOT NULL DEFAULT 0 CHECK (is_resolved IN (0, 1)),
        note                 TEXT NOT NULL DEFAULT '',
        updated_at           REAL NOT NULL
    );

    CREATE TABLE mileage_events (
        id                   TEXT PRIMARY KEY,
        account_id           TEXT NOT NULL REFERENCES mileage_accounts(id) ON DELETE CASCADE,
        kind                 TEXT NOT NULL CHECK (kind IN ('checkpoint', 'delta')),
        effective_at         REAL NOT NULL,
        as_of                REAL,
        signed_delta         REAL,
        authoritative_value  REAL,
        source               TEXT NOT NULL DEFAULT 'manual'
                             CHECK (source IN ('webview', 'screenshot', 'sms', 'manual', 'derived_rolling')),
        source_message_id    TEXT,
        source_label         TEXT NOT NULL DEFAULT '',
        note                 TEXT NOT NULL DEFAULT '',
        is_excluded          INTEGER NOT NULL DEFAULT 0 CHECK (is_excluded IN (0, 1)),
        created_at           REAL NOT NULL,
        hlc_timestamp        TEXT NOT NULL,
        CHECK (
            (kind = 'checkpoint' AND as_of IS NOT NULL AND authoritative_value IS NOT NULL AND authoritative_value >= 0 AND signed_delta IS NULL)
            OR
            (kind = 'delta' AND signed_delta IS NOT NULL AND as_of IS NULL AND authoritative_value IS NULL)
        )
    );

    CREATE INDEX idx_mileage_accounts_active   ON mileage_accounts(is_deleted, issuer_name);
    CREATE INDEX idx_mileage_batches_account   ON mileage_expiry_batches(account_id, is_resolved, expire_date ASC);
    CREATE INDEX idx_mileage_events_account    ON mileage_events(account_id, effective_at DESC);
    CREATE UNIQUE INDEX idx_mileage_events_msg ON mileage_events(account_id, source_message_id)
        WHERE source_message_id IS NOT NULL;
    """

    public static let v3MileageSyncSchemaSQL = """
    -- ========================================================================
    -- 19. CloudKit Sync State for Airline Mileage Accounts
    -- ========================================================================
    CREATE TABLE mileage_sync_state (
        account_id          TEXT PRIMARY KEY REFERENCES mileage_accounts(id) ON DELETE CASCADE,
        sync_dirty          INTEGER NOT NULL DEFAULT 1 CHECK (sync_dirty IN (0, 1)),
        ck_system_fields    BLOB
    );

    CREATE INDEX idx_mileage_sync_dirty ON mileage_sync_state(sync_dirty) WHERE sync_dirty = 1;
    """

    public static let v5WeChatSchemaSQL = """
    -- ========================================================================
    -- 20. WeChat Source Kind Support & Persistent Sync Cursors / E2EE State
    -- ========================================================================
    DROP TRIGGER IF EXISTS deals_fts_ai;
    DROP TRIGGER IF EXISTS deals_fts_ad;
    DROP TRIGGER IF EXISTS deals_fts_au;

    CREATE TABLE deals_v5 (
        fts_rowid            INTEGER PRIMARY KEY AUTOINCREMENT,
        id                   TEXT NOT NULL UNIQUE,
        offer_kind           TEXT NOT NULL CHECK (offer_kind IN ('reward', 'campaign')),
        domain               TEXT NOT NULL CHECK (domain IN ('bank', 'card_network', 'payment', 'airline')),
        issuer_name          TEXT NOT NULL,
        title                TEXT NOT NULL,
        benefit_summary      TEXT NOT NULL DEFAULT '',
        conditions_json      TEXT NOT NULL DEFAULT '[]',
        conditions           TEXT NOT NULL DEFAULT '',
        action_values        TEXT NOT NULL DEFAULT '',
        start_time           REAL,
        expire_time          REAL,
        raw_time_text        TEXT NOT NULL DEFAULT '',
        lifecycle_state      TEXT NOT NULL,
        lifecycle_changed_at REAL,
        restore_epoch        INTEGER NOT NULL DEFAULT 0,
        confidence           REAL NOT NULL DEFAULT 0.85,
        needs_review         INTEGER NOT NULL DEFAULT 0 CHECK (needs_review IN (0, 1)),
        ai_reason            TEXT NOT NULL DEFAULT '',
        is_read              INTEGER NOT NULL DEFAULT 0 CHECK (is_read IN (0, 1)),
        user_edited          INTEGER NOT NULL DEFAULT 0 CHECK (user_edited IN (0, 1)),
        source_kind          TEXT NOT NULL DEFAULT 'messages'
                             CHECK (source_kind IN ('messages', 'wechat', 'manualPaste', 'manualImage', 'snippetRescan')),
        sender               TEXT NOT NULL DEFAULT '',
        source_message_id    TEXT,
        content_hash         TEXT NOT NULL DEFAULT '',
        raw_text             TEXT NOT NULL DEFAULT '',
        ocr_text             TEXT NOT NULL DEFAULT '',
        discovered_at        REAL NOT NULL,
        updated_at           REAL NOT NULL,
        hlc_timestamp        TEXT NOT NULL,
        is_deleted           INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
        deleted_at           REAL,
        merged_into_id       TEXT REFERENCES deals(id) ON DELETE SET NULL,
        CHECK (
            (offer_kind = 'reward'   AND lifecycle_state IN ('available', 'redeemed', 'ignored')) OR
            (offer_kind = 'campaign' AND lifecycle_state IN ('pending_enrollment', 'in_progress', 'awaiting_payout', 'completed', 'ignored'))
        )
    );
    INSERT INTO deals_v5 SELECT * FROM deals;
    DROP TABLE deals;
    ALTER TABLE deals_v5 RENAME TO deals;

    CREATE INDEX idx_deals_active_list      ON deals(is_deleted, offer_kind, lifecycle_state, expire_time, discovered_at DESC);
    CREATE INDEX idx_deals_domain_issuer    ON deals(is_deleted, domain, issuer_name, lifecycle_state);
    CREATE INDEX idx_deals_source_msg       ON deals(source_message_id) WHERE source_message_id IS NOT NULL;
    CREATE INDEX idx_deals_content_hash     ON deals(content_hash) WHERE content_hash != '';
    CREATE INDEX idx_deals_merged_into      ON deals(merged_into_id) WHERE merged_into_id IS NOT NULL;
    CREATE INDEX idx_deals_tombstone_gc     ON deals(is_deleted, deleted_at) WHERE is_deleted = 1;

    CREATE TRIGGER deals_fts_ai AFTER INSERT ON deals BEGIN
        INSERT INTO deals_fts(
            rowid, issuer_name, title, benefit_summary, conditions, raw_text, ocr_text, action_values
        ) VALUES (
            new.fts_rowid, new.issuer_name, new.title, new.benefit_summary,
            new.conditions, new.raw_text, new.ocr_text, new.action_values
        );
    END;

    CREATE TRIGGER deals_fts_ad AFTER DELETE ON deals BEGIN
        INSERT INTO deals_fts(
            deals_fts, rowid, issuer_name, title, benefit_summary, conditions, raw_text, ocr_text, action_values
        ) VALUES (
            'delete', old.fts_rowid, old.issuer_name, old.title, old.benefit_summary,
            old.conditions, old.raw_text, old.ocr_text, old.action_values
        );
    END;

    CREATE TRIGGER deals_fts_au AFTER UPDATE OF
        issuer_name, title, benefit_summary, conditions, raw_text, ocr_text, action_values
    ON deals BEGIN
        INSERT INTO deals_fts(
            deals_fts, rowid, issuer_name, title, benefit_summary, conditions, raw_text, ocr_text, action_values
        ) VALUES (
            'delete', old.fts_rowid, old.issuer_name, old.title, old.benefit_summary,
            old.conditions, old.raw_text, old.ocr_text, old.action_values
        );
        INSERT INTO deals_fts(
            rowid, issuer_name, title, benefit_summary, conditions, raw_text, ocr_text, action_values
        ) VALUES (
            new.fts_rowid, new.issuer_name, new.title, new.benefit_summary,
            new.conditions, new.raw_text, new.ocr_text, new.action_values
        );
    END;

    INSERT INTO deals_fts(deals_fts) VALUES('rebuild');

    CREATE TABLE associated_sources_v5 (
        id                  TEXT PRIMARY KEY,
        deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
        source_kind         TEXT NOT NULL
                            CHECK (source_kind IN ('messages', 'wechat', 'manualPaste', 'manualImage', 'snippetRescan')),
        sender              TEXT NOT NULL DEFAULT '',
        source_message_id   TEXT,
        content_hash        TEXT NOT NULL DEFAULT '',
        raw_text            TEXT NOT NULL DEFAULT '',
        received_at         REAL NOT NULL,
        hlc_timestamp       TEXT NOT NULL
    );
    INSERT INTO associated_sources_v5 SELECT * FROM associated_sources;
    DROP TABLE associated_sources;
    ALTER TABLE associated_sources_v5 RENAME TO associated_sources;
    CREATE INDEX idx_sources_deal ON associated_sources(deal_id, received_at DESC);
    CREATE INDEX idx_sources_msg  ON associated_sources(source_message_id) WHERE source_message_id IS NOT NULL;

    CREATE TABLE scan_logs_v5 (
        id                  TEXT PRIMARY KEY,
        timestamp           REAL NOT NULL,
        message_date        REAL,
        source_kind         TEXT NOT NULL
                            CHECK (source_kind IN ('messages', 'wechat', 'manualPaste', 'manualImage', 'snippetRescan')),
        sender              TEXT NOT NULL DEFAULT '',
        source_message_id   TEXT,
        content_hash        TEXT NOT NULL DEFAULT '',
        snippet             TEXT NOT NULL DEFAULT '',
        raw_text            TEXT NOT NULL DEFAULT '',
        outcome             TEXT NOT NULL CHECK (outcome IN ('archived', 'notDeal', 'failed')),
        ai_reason           TEXT NOT NULL DEFAULT '',
        error_message       TEXT,
        provider_name       TEXT NOT NULL DEFAULT '',
        linked_deal_id      TEXT REFERENCES deals(id) ON DELETE SET NULL
    );
    INSERT INTO scan_logs_v5 SELECT * FROM scan_logs;
    DROP TABLE scan_logs;
    ALTER TABLE scan_logs_v5 RENAME TO scan_logs;
    CREATE INDEX idx_scan_logs_ts         ON scan_logs(timestamp DESC);
    CREATE INDEX idx_scan_logs_outcome_ts ON scan_logs(outcome, timestamp DESC);
    CREATE INDEX idx_scan_logs_source_msg ON scan_logs(source_message_id) WHERE source_message_id IS NOT NULL;

    CREATE TABLE wechat_sync_cursors (
        account_id          TEXT NOT NULL,
        talker              TEXT NOT NULL,
        last_sort_seq       INTEGER NOT NULL DEFAULT 0,
        last_create_time    INTEGER NOT NULL DEFAULT 0,
        last_server_id      INTEGER NOT NULL DEFAULT 0,
        updated_at          REAL NOT NULL,
        PRIMARY KEY (account_id, talker)
    );

    CREATE TABLE wechat_sync_state (
        id                  TEXT PRIMARY KEY,
        sync_dirty          INTEGER NOT NULL DEFAULT 0 CHECK (sync_dirty IN (0, 1)),
        ck_system_fields    BLOB,
        updated_at          REAL NOT NULL
    );
    """

    public static let v10TransactionChannelsSchemaSQL = """
    -- ========================================================================
    -- 21. Expanded Retail Payment Channels & Sliding-Window Index
    -- ========================================================================
    CREATE TABLE transaction_events_v10 (
        id                  TEXT PRIMARY KEY,
        issuer_name         TEXT NOT NULL,
        card_last4          TEXT,
        card_kind           TEXT NOT NULL DEFAULT 'unknown'
                            CHECK (card_kind IN ('credit', 'debit', 'unknown')),
        matched_card_id     TEXT REFERENCES user_cards(id) ON DELETE SET NULL,
        transaction_time    REAL NOT NULL,
        amount              REAL NOT NULL CHECK (amount >= 0),
        currency            TEXT NOT NULL DEFAULT 'CNY',
        direction           TEXT NOT NULL CHECK (direction IN ('debit', 'refund', 'reversal')),
        channel             TEXT NOT NULL DEFAULT 'unknown'
                            CHECK (channel IN (
                                'wechatPay', 'alipay', 'unionPay', 'applePay',
                                'jdPay', 'meituanPay', 'douyinPay',
                                'pos', 'online', 'unknown'
                            )),
        merchant_name       TEXT,
        source_message_id   TEXT NOT NULL UNIQUE,
        dedup_hash          TEXT NOT NULL,
        sanitized_snippet   TEXT NOT NULL DEFAULT '',
        confidence          REAL NOT NULL DEFAULT 0.95,
        extraction_method   TEXT NOT NULL DEFAULT 'deterministic'
                            CHECK (extraction_method IN ('deterministic', 'onDeviceLLM', 'manual')),
        created_at          REAL NOT NULL
    );

    INSERT INTO transaction_events_v10 (
        id, issuer_name, card_last4, card_kind, matched_card_id, transaction_time,
        amount, currency, direction, channel, merchant_name, source_message_id,
        dedup_hash, sanitized_snippet, confidence, extraction_method, created_at
    )
    SELECT
        id, issuer_name, card_last4, card_kind, matched_card_id, transaction_time,
        amount, currency, direction, channel, merchant_name, source_message_id,
        dedup_hash, sanitized_snippet, confidence, extraction_method, created_at
    FROM transaction_events;

    DROP TABLE transaction_events;
    ALTER TABLE transaction_events_v10 RENAME TO transaction_events;

    CREATE INDEX idx_txn_dedup_hash     ON transaction_events(dedup_hash);
    CREATE INDEX idx_txn_issuer_time    ON transaction_events(issuer_name, transaction_time DESC);
    CREATE INDEX idx_txn_sliding_window ON transaction_events(direction, currency, transaction_time);
    """

    public static let v11FeedbackV2AndScanLogAuditSQL = """
    -- ========================================================================
    -- 22. AI Feedback Records v2 (FN Rescue Loop) & ScanLog Audit Trace
    -- ========================================================================
    CREATE TABLE ai_feedback_records_v11 (
        id                  TEXT PRIMARY KEY,
        deal_id             TEXT REFERENCES deals(id) ON DELETE SET NULL,
        snippet             TEXT NOT NULL,
        normalized_text     TEXT NOT NULL,
        is_deal             INTEGER NOT NULL CHECK (is_deal IN (0, 1)),
        issuer_name         TEXT NOT NULL DEFAULT '',
        domain              TEXT NOT NULL DEFAULT 'bank',
        offer_kind          TEXT NOT NULL DEFAULT 'reward',
        correction_kind     TEXT NOT NULL CHECK (correction_kind IN (
                                'ignored',
                                'reclassified',
                                'edited_metadata',
                                'promoted_from_log',
                                'rescued_false_negative',
                                'reverted_bad_merge',
                                'corrected_progress'
                            )),
        failed_stage        TEXT CHECK (failed_stage IS NULL OR failed_stage IN ('triage', 'router', 'extractor', 'validation_rule')),
        offending_rule_id   TEXT,
        created_at          REAL NOT NULL,
        updated_at          REAL NOT NULL
    );

    INSERT INTO ai_feedback_records_v11 (
        id, deal_id, snippet, normalized_text, is_deal, issuer_name,
        domain, offer_kind, correction_kind, failed_stage, offending_rule_id,
        created_at, updated_at
    )
    SELECT
        id, deal_id, snippet, normalized_text, is_deal, issuer_name,
        domain, offer_kind, correction_kind, NULL, NULL,
        created_at, updated_at
    FROM ai_feedback_records;

    DROP TABLE ai_feedback_records;
    ALTER TABLE ai_feedback_records_v11 RENAME TO ai_feedback_records;

    CREATE INDEX idx_feedback_updated ON ai_feedback_records(updated_at DESC);
    CREATE INDEX idx_feedback_kind ON ai_feedback_records(correction_kind, updated_at DESC);
    CREATE INDEX idx_feedback_offending_rule ON ai_feedback_records(offending_rule_id) WHERE offending_rule_id IS NOT NULL;

    ALTER TABLE scan_logs ADD COLUMN state_action TEXT;
    ALTER TABLE scan_logs ADD COLUMN routing_tier TEXT;
    ALTER TABLE scan_logs ADD COLUMN audit_trace_json TEXT NOT NULL DEFAULT '[]';
    """

    private static let v12CascadeDisagreementsSQL = """
    CREATE TABLE cascade_disagreements (
        id                  TEXT PRIMARY KEY,
        timestamp           REAL NOT NULL,
        source_snippet      TEXT NOT NULL,
        tier1_action        TEXT NOT NULL,
        tier1_confidence    REAL NOT NULL,
        tier2_action        TEXT NOT NULL,
        tier2_confidence    REAL NOT NULL,
        escalation_reason   TEXT NOT NULL
    );

    CREATE INDEX idx_cascade_disagreements_ts ON cascade_disagreements(timestamp DESC);
    """

    private static let v13DomainEventLogSQL = """
    -- ========================================================================
    -- 24. Append-Only Domain Event Log & Materialized Snapshot Checkpoints (ES Stage 1)
    -- ========================================================================
    CREATE TABLE domain_events (
        event_id            TEXT PRIMARY KEY,
        aggregate_type      TEXT NOT NULL CHECK (aggregate_type IN ('deal', 'mileage_account', 'wechat_config')),
        aggregate_id        TEXT NOT NULL,
        hlc                 TEXT NOT NULL,
        authority           TEXT NOT NULL CHECK (authority IN (
                                'ai_inference',
                                'user_authoritative',
                                'auto_transaction',
                                'system_maintenance'
                            )),
        schema_version      INTEGER NOT NULL DEFAULT 1,
        event_type          TEXT NOT NULL,
        payload_json        BLOB NOT NULL,
        attachment_shas     TEXT NOT NULL DEFAULT '[]',
        created_at          REAL NOT NULL
    );

    CREATE INDEX idx_domain_events_aggregate ON domain_events(aggregate_type, aggregate_id, hlc, event_id);
    CREATE INDEX idx_domain_events_hlc ON domain_events(hlc, event_id);

    CREATE TABLE domain_event_snapshots (
        aggregate_type      TEXT NOT NULL,
        aggregate_id        TEXT NOT NULL,
        snapshot_hlc        TEXT NOT NULL,
        locked_fields_json  TEXT NOT NULL DEFAULT '[]',
        payload_json        BLOB NOT NULL,
        compacted_at        REAL NOT NULL,
        PRIMARY KEY (aggregate_type, aggregate_id)
    );
    """
}
