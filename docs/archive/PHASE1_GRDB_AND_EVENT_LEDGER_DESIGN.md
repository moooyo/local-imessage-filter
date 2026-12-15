# DealRadar Phase 1 Technical Design: GRDB Storage, Event-Sourced Progress Ledger & Unified Repository

> **Historical technical reference.** The [Rewards Filter PRD](PRD.md) requires [durable outcomes](product/Records.md#durable-outcomes), not a particular event or storage model.

- **Scope:** `DealRadarCore` (GRDB persistence, normalized schema, external-content FTS5, `DealLifecycle`, `CampaignProgressLedger`, `AttachmentStore`, `DealRepository`), `DealRadarSync` (change-stream integration), `DealRadar` (macOS `DealStore` thinning), `DealRadarIOS` (iOS `IOSDealStore` thinning & container relocation)
- **Target Platforms:** macOS 26+, iOS 26+ (Swift 6.2, strict concurrency enabled)
- **Pre-Release Policy:** Fresh pre-release refactor — zero legacy dual-write shims, zero v5/v6/v7 multi-release compatibility bloat.

---

## 1. Goals & Non-Goals

### 1.1 Current Architectural Defects

An audit of the existing persistence and store layer reveals six root problems that Phase 1 resolves structurally:

| Area | Current Codebase State | Failure Mode |
| :--- | :--- | :--- |
| **Hand-Rolled C SQLite** | `Sources/DealRadarCore/Services/DatabaseService.swift` is 1,767 lines of raw `sqlite3_*` C bindings behind a single serial `DispatchQueue`. | High maintenance cost, no compile-time SQL mapping, readers block behind writers, and manual `ensureColumnExists` migrations lack transactional safety. |
| **JSON Blob & Write-Only Mirrors** | `deals`, `scan_logs`, `remote_inbox_outbox`, `user_cards`, `transaction_events`, and `transaction_matches` all store a `payload BLOB`. Every read decodes JSON (`try? decoder.decode`), while `deal_action_entries`, `deal_progress_entries`, and `deal_campaign_cycles` are write-only mirrors wiped and re-inserted on every `upsertDeal`. | Write amplification, silent JSON-vs-column drift, full `[DealItem]` in-memory loads on both platforms, and silent row loss on decode errors. |
| **O(N) FTS5 Write Scans** | `deals_fts` uses `deal_id UNINDEXED`, so `syncFTSSync` runs `DELETE FROM deals_fts WHERE deal_id = ?` on every deal write. | Full virtual-table scan on every write; `ocr_text` and `conditions` are not indexed. |
| **Broken Progress Merge (`max()`)** | `ProgressEntry` stores mutable running totals (`valueAfter`), and `SyncMergeService.mergeCampaign` merges concurrent updates via `max(p.currentValue, s.currentValue)`. | Refunds/reversals and downward manual corrections are clobbered back upward on sync; excluding a middle entry corrupts subsequent `valueAfter` snapshots; bank App screenshot updates double-count prior SMS deltas. |
| **Dual State Machine & Persisted Expiry** | `DealStatus` (`unused`, `used`, `ignored`, `expired`) coexists with `CampaignStage` (`pendingEnrollment`, `inProgress`, `awaitingPayout`, `completed`), and `refreshExpiredStatuses()` writes `status = .expired` into SQLite. | Impossible state combinations, divergent `isDone` logic across macOS and iOS, and midnight expiration writes triggering synthetic CloudKit sync conflicts. |
| **Duplicated Stores & iOS `0xdead10cc`** | macOS `DealStore` (2,221 lines across 5 files) and iOS `IOSDealStore` (493 lines) duplicate mutation logic, manually invoke `notifySyncDirtyIfEnabled()` (already missed in `convertOfferKind` and `updateCampaignStage`), and mutate in-memory `[DealItem]` separately from SQLite. On iOS, `IOSDealStore.sharedDatabaseURL()` puts WAL-mode `dealradar.sqlite` inside `group.com.dealradar.shared` even though `DealRadarWidgets` and `DealRadarShareExtension` never open SQLite. | Forgotten sync notifications cause silent cross-device drift; memory/disk divergence; iOS terminates the suspended app with `0xdead10cc` when holding a SQLite WAL lock in the shared App Group container. |

### 1.2 Phase 1 Goals

1. **Replace `DatabaseService.swift` with GRDB.swift (`DatabasePool`):** Concurrent WAL reads, serialized writes, type-safe `DatabaseMigrator`, and reactive `ValueObservation`.
2. **Pure Normalized Relational Schema + External-Content FTS5:** Eliminate all `payload BLOB` columns and write-only mirror tables. Maintain `deals_fts` automatically via SQLite triggers keyed by an explicit, `VACUUM`-safe integer `fts_rowid`.
3. **Unified `DealLifecycle` & Pure Derived Expiration:** Replace `DealStatus` + `CampaignStage` with a discriminated union keyed by `OfferKind`. Compute expiration purely at query/render time.
4. **Event-Sourced Campaign Progress Ledger (True CRDT):** Replace `ProgressEntry` with immutable `CampaignProgressEvent` rows (`checkpoint` vs `delta`) and a pure deterministic derivation function supporting exclusions, screenshot reconciliation without double-counting, refunds/downward corrections, concurrent offline convergence, and ISO-8601 lazy cycle rollover.
5. **Single Cross-Platform `DealRepository` Actor:** Centralize all persistence mutations, HLC ticking, and post-commit `AsyncStream<RepositoryChange>` fan-out to `CloudKitSyncCoordinator`, `WidgetSnapshotStore`, and `NotificationService`. Thin both `DealStore` and `IOSDealStore` into pure `@Observable @MainActor` UI state coordinators.
6. **Content-Addressed `AttachmentStore` & Ref-Counted GC:** Normalize images once via ImageIO at ingest, reference only portable SHA-256 keys, and garbage-collect unreferenced files safely across deals, action entries, outbox tasks, and scan logs.
7. **Eliminate iOS `0xdead10cc`:** Relocate iOS `dealradar.sqlite` and `Attachments/` into the app's private `Library/Application Support/DealRadar/` container while keeping only `widget-snapshot.json` and `SharedInboxQueue/` in `group.com.dealradar.shared`.

### 1.3 Non-Goals (Deferred or Explicitly Excluded)

- **No legacy schema compatibility code:** Because DealRadar is pre-release, Phase 1 does **not** maintain `deals_legacy_v5`, dual-write migration bridges, or deprecated `DealStatus`/`DatabaseService` shims. Opening an incompatible prototype SQLite file archives it to `dealradar.pre-grdb.bak.sqlite` and initializes a clean v1 GRDB database.
- **CloudKit codec scope:** `DealRecordCodec` and `RemoteInboxCodec` already completed v2 `encryptedValues` encryption in Phase 0. Phase 1B upgrades `DealRecordCodec` to schema v3 (dropping legacy v1 plaintext compatibility and encoding `DealLifecycle` + `CampaignProgressEvent` directly), while Phase 1C updates `CloudKitSyncCoordinator` to read/write through `DealRepository` and subscribe to `RepositoryChange`.
- **No AI prompt/extraction pipeline redesign or UI visual overhaul:** Existing views bind to the new `DealSummaryRow` / `DealDetailProjection` types with minimal view diff.

### 1.4 Target Phase 1 Architecture

```mermaid
flowchart TB
    subgraph UI["Platform UI Coordinators (@MainActor @Observable)"]
        MacStore["macOS DealStore\n(Selection, Sheets, Scanning)"]
        IOSStore["iOS IOSDealStore\n(Selection, Share Inbox, Toast)"]
    end

    subgraph Core["DealRadarCore — Storage & Domain"]
        Repo["DealRepository (actor)\nSingle Write Chokepoint + HLC"]
        Obs["GRDB ValueObservation\nSQL-Pushed Projections"]
        Ledger["CampaignProgressLedger\nPure CRDT Derivation"]
        Att["AttachmentStore (actor)\nImageIO + SHA-256 + Ref-Count GC"]
        DB[("GRDB DatabasePool\nSQLite WAL + External FTS5\n(Private App Support Dir)")]
    end

    subgraph Subscribers["Post-Commit RepositoryChange Subscribers"]
        Sync["CloudKitSyncCoordinator\n(Auto Dirty Enqueue & Outbox)"]
        Widget["WidgetSnapshotSubscriber\n(Atomic JSON -> App Group)"]
        Notif["NotificationSubscriber\n(Expiry Reminder Reconciler)"]
    end

    MacStore --> Repo
    IOSStore --> Repo
    Obs --> MacStore
    Obs --> IOSStore
    Repo --> Ledger
    Repo --> Att
    Repo --> DB
    Obs --> DB
    Repo -- "AsyncStream<RepositoryChange>" --> Sync
    Repo -- "AsyncStream<RepositoryChange>" --> Widget
    Repo -- "AsyncStream<RepositoryChange>" --> Notif
    Sync <--> Repo
```

---

## 2. Normalized Relational Schema & External-Content FTS5

### 2.1 Entity-Relationship Overview

```mermaid
erDiagram
    deals ||--o| campaign_rules : "1:0..1 (campaign)"
    deals ||--o{ campaign_tiers : "1:N"
    deals ||--o{ campaign_cycles : "1:N archive"
    deals ||--o{ campaign_progress_events : "1:N CRDT ledger"
    deals ||--o{ action_entries : "1:N"
    deals ||--o{ associated_sources : "1:N"
    deals ||--o{ deal_links : "campaign->reward"
    deals ||--o{ deal_attachments : "1:N"
    deals ||--o| deal_sync_state : "1:1 sync meta"
    deals ||--o{ ai_feedback_records : "0:N corrections"
    deals ||--|| deals_fts : "external-content fts_rowid"

    attachments ||--o{ deal_attachments : "GC-checked"
    attachments ||--o{ action_entries : "RESTRICT (NULL on soft-delete)"
    attachments ||--o{ outbox_task_attachments : "RESTRICT"
    attachments ||--o{ scan_log_attachments : "RESTRICT"

    outbox_tasks ||--o{ outbox_task_attachments : "CASCADE"
    scan_logs ||--o{ scan_log_attachments : "CASCADE"

    user_cards ||--o{ transaction_events : "SET NULL"
    transaction_events ||--o{ transaction_matches : "CASCADE"
    deals ||--o{ transaction_matches : "CASCADE"
```

### 2.2 Unified `DealLifecycle` & Derived Expiration

`DealStatus` and `CampaignStage` are removed and replaced by a single type-safe lifecycle model:

```swift
public enum RewardLifecycle: String, Codable, CaseIterable, Hashable, Sendable {
    case available = "available"
    case redeemed  = "redeemed"
    case ignored   = "ignored"
}

public enum CampaignLifecycle: String, Codable, CaseIterable, Hashable, Sendable {
    case pendingEnrollment = "pending_enrollment"
    case inProgress        = "in_progress"
    case awaitingPayout    = "awaiting_payout"
    case completed         = "completed"
    case ignored           = "ignored"

    /// Monotonic rank for active progress within the same `periodKey`.
    public var progressRank: Int {
        switch self {
        case .pendingEnrollment: 0
        case .inProgress: 1
        case .awaitingPayout: 2
        case .completed: 3
        case .ignored: -1
        }
    }
}

public enum DealLifecycle: Hashable, Sendable {
    case reward(RewardLifecycle)
    case campaign(CampaignLifecycle)

    public var rawColumnValue: String {
        switch self {
        case .reward(let r): r.rawValue
        case .campaign(let c): c.rawValue
        }
    }

    public init?(offerKind: OfferKind, rawValue: String) {
        switch offerKind {
        case .reward:
            guard let r = RewardLifecycle(rawValue: rawValue) else { return nil }
            self = .reward(r)
        case .campaign:
            guard let c = CampaignLifecycle(rawValue: rawValue) else { return nil }
            self = .campaign(c)
        }
    }

    public var isTerminalDone: Bool {
        switch self {
        case .reward(.redeemed), .campaign(.completed): true
        default: false
        }
    }

    public var isIgnored: Bool {
        switch self {
        case .reward(.ignored), .campaign(.ignored): true
        default: false
        }
    }

    public var isActionable: Bool {
        !isTerminalDone && !isIgnored
    }
}
```

**Derived Expiration Predicate (Identical in SQL and Swift):**

Expiration is **never persisted** as a lifecycle state. Given reference timestamp `now`:
- A deal is **effectively expired** iff `isActionable == true` AND:
  1. `expire_time IS NOT NULL AND expire_time < :now`, **OR**
  2. `expire_time IS NULL AND user_edited = 0` AND:
     - Recurring campaign (`offer_kind = 'campaign'` AND `campaign_rules.recurrence != 'one_time'`): `discovered_at < :now - 45 * 86400`
     - Reward or one-time campaign: `discovered_at < :now - 30 * 86400`

Because expiration is a pure function of `(lifecycle_state, expire_time, discovered_at, user_edited, recurrence, now)`, midnight rollovers produce zero SQLite writes and zero CloudKit sync traffic.

### 2.3 Complete SQLite DDL (`v1_normalized_schema`)

Every table is created inside GRDB's `DatabaseMigrator` migration `"v1_normalized_schema"`. GRDB 7 `DatabasePool` configuration:
- WAL mode and `PRAGMA foreign_keys = ON` are managed natively by GRDB `DatabasePool` (never run `PRAGMA journal_mode = WAL` inside `prepareDatabase` on read-only reader connections).
- Configure `config.busyMode = .timeout(5.0)` and `config.observesSuspensionNotifications = true` (on iOS).
- Inside `config.prepareDatabase`, apply `PRAGMA synchronous = NORMAL` **only** when `!db.configuration.readonly`.
- **Strict Upsert Rule (Zero `INSERT OR REPLACE`):** Because `deals` uses `fts_rowid INTEGER PRIMARY KEY` with `id TEXT UNIQUE` and 10 child tables reference `deals(id) ON DELETE CASCADE`, **never** use `INSERT OR REPLACE` (`ConflictResolution.replace`) on `deals` (which deletes and recreates the row, wiping child tables and mutating `fts_rowid`). All updates to `deals` must use explicit `exists` + `UPDATE` or `ON CONFLICT(id) DO UPDATE`.

#### Core Tables

```sql
-- ============================================================================
-- 1. Key-Value Metadata Store (settings, HLC state, scan cursors, sync state)
-- ============================================================================
CREATE TABLE kv_store (
    key                 TEXT PRIMARY KEY,
    value               BLOB NOT NULL,
    updated_at          REAL NOT NULL
);

-- ============================================================================
-- 2. Content-Addressed Attachments (must precede referencing tables)
-- ============================================================================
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

-- ============================================================================
-- 3. Core Deals Table (single source of truth; zero JSON payload BLOB)
-- ============================================================================
CREATE TABLE deals (
    -- Explicit INTEGER PRIMARY KEY aliases SQLite rowid and is IMMUTABLE across VACUUM.
    -- Used as content_rowid for external-content FTS5 (`deals_fts`).
    fts_rowid           INTEGER PRIMARY KEY AUTOINCREMENT,
    id                  TEXT NOT NULL UNIQUE,              -- Canonical uppercase UUID
    offer_kind          TEXT NOT NULL CHECK (offer_kind IN ('reward', 'campaign')),
    domain              TEXT NOT NULL CHECK (domain IN ('bank', 'card_network', 'payment', 'airline')),
    issuer_name         TEXT NOT NULL,
    title               TEXT NOT NULL,
    benefit_summary     TEXT NOT NULL DEFAULT '',
    conditions_json     TEXT NOT NULL DEFAULT '[]',        -- Structured JSON [String]
    conditions          TEXT NOT NULL DEFAULT '',          -- Plain newline-joined text for FTS5
    action_values       TEXT NOT NULL DEFAULT '',          -- Trigger-maintained active action_entries.value
    start_time          REAL,
    expire_time         REAL,
    raw_time_text       TEXT NOT NULL DEFAULT '',
    lifecycle_state     TEXT NOT NULL,
    lifecycle_changed_at REAL,
    restore_epoch       INTEGER NOT NULL DEFAULT 0,
    confidence          REAL NOT NULL DEFAULT 0.85,
    needs_review        INTEGER NOT NULL DEFAULT 0 CHECK (needs_review IN (0, 1)),
    ai_reason           TEXT NOT NULL DEFAULT '',
    is_read             INTEGER NOT NULL DEFAULT 0 CHECK (is_read IN (0, 1)),
    user_edited         INTEGER NOT NULL DEFAULT 0 CHECK (user_edited IN (0, 1)),
    source_kind         TEXT NOT NULL DEFAULT 'messages'
                        CHECK (source_kind IN ('messages', 'manualPaste', 'manualImage', 'snippetRescan')),
    sender              TEXT NOT NULL DEFAULT '',
    source_message_id   TEXT,
    content_hash        TEXT NOT NULL DEFAULT '',
    raw_text            TEXT NOT NULL DEFAULT '',
    ocr_text            TEXT NOT NULL DEFAULT '',
    discovered_at       REAL NOT NULL,
    updated_at          REAL NOT NULL,
    hlc_timestamp       TEXT NOT NULL,
    is_deleted          INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
    deleted_at          REAL,
    merged_into_id      TEXT REFERENCES deals(id) ON DELETE SET NULL,
    CHECK (
        (offer_kind = 'reward'   AND lifecycle_state IN ('available', 'redeemed', 'ignored')) OR
        (offer_kind = 'campaign' AND lifecycle_state IN ('pending_enrollment', 'in_progress', 'awaiting_payout', 'completed', 'ignored'))
    )
);

-- ============================================================================
-- 4. Campaign Rules (1:0..1 with deals where offer_kind = 'campaign')
-- ============================================================================
CREATE TABLE campaign_rules (
    deal_id                 TEXT PRIMARY KEY REFERENCES deals(id) ON DELETE CASCADE,
    recurrence              TEXT NOT NULL DEFAULT 'one_time'
                            CHECK (recurrence IN ('one_time', 'daily', 'weekly', 'monthly')),
    recurrence_note         TEXT NOT NULL DEFAULT '',
    timezone_id             TEXT NOT NULL DEFAULT 'Asia/Shanghai',
    progress_unit           TEXT NOT NULL DEFAULT 'checklist'
                            CHECK (progress_unit IN ('cny', 'usd', 'count', 'points', 'checklist')),
    target_value            REAL NOT NULL DEFAULT 0 CHECK (target_value >= 0),
    -- Cached projections recomputed atomically from campaign_progress_events on every ledger write:
    active_period_key       TEXT NOT NULL DEFAULT 'once',
    verified_value          REAL NOT NULL DEFAULT 0 CHECK (verified_value >= 0),
    verified_as_of          REAL,
    estimated_delta         REAL NOT NULL DEFAULT 0,
    current_value           REAL NOT NULL DEFAULT 0 CHECK (current_value >= 0),
    reward_description      TEXT NOT NULL DEFAULT '',
    payout_timing           TEXT NOT NULL DEFAULT '',
    expected_payout_at      REAL,
    auto_match_rules_json   TEXT,                          -- Optional JSON CampaignAutoMatchRules
    hlc_timestamp           TEXT NOT NULL
);

-- ============================================================================
-- 5. Campaign Tiers (1:N with deals)
-- ============================================================================
CREATE TABLE campaign_tiers (
    id                  TEXT PRIMARY KEY,
    deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    target_value        REAL NOT NULL CHECK (target_value > 0),
    reward_description  TEXT NOT NULL,
    sort_order          INTEGER NOT NULL DEFAULT 0,
    is_deleted          INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
    hlc_timestamp       TEXT NOT NULL
);

-- ============================================================================
-- 6. Campaign Cycles Archive (closed recurring periods; CRDT LWW per (deal_id, period_key))
-- ============================================================================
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

-- ============================================================================
-- 7. Event-Sourced Campaign Progress Ledger (True CRDT; see Section 3)
-- ============================================================================
CREATE TABLE campaign_progress_events (
    id                  TEXT PRIMARY KEY,
    deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    period_key          TEXT NOT NULL DEFAULT 'once',
    kind                TEXT NOT NULL CHECK (kind IN ('checkpoint', 'delta')),
    effective_at        REAL NOT NULL,                     -- Spend time (delta) or cutoff time (checkpoint)
    as_of               REAL,                              -- Required iff kind = 'checkpoint'
    signed_delta        REAL,                              -- Required iff kind = 'delta'
    authoritative_value REAL,                              -- Required iff kind = 'checkpoint' (>= 0)
    origin              TEXT NOT NULL CHECK (origin IN (
                            'manual_checkpoint',
                            'manual_delta',
                            'screenshot_checkpoint',
                            'completion_notice_checkpoint',
                            'auto_transaction_delta',
                            'confirmed_transaction_delta',
                            'transaction_reversal_delta',
                            'cycle_seed_checkpoint'
                        )),
    transaction_event_id TEXT,                             -- Local audit UUID (NOT a strict FK so synced events stay portable)
    note                TEXT NOT NULL DEFAULT '',
    source_label        TEXT NOT NULL DEFAULT '',
    is_excluded         INTEGER NOT NULL DEFAULT 0 CHECK (is_excluded IN (0, 1)),
    created_at          REAL NOT NULL,
    hlc_timestamp       TEXT NOT NULL,                     -- LWW clock governing is_excluded transitions
    CHECK (
        (kind = 'checkpoint' AND as_of IS NOT NULL AND authoritative_value IS NOT NULL AND authoritative_value >= 0 AND signed_delta IS NULL) OR
        (kind = 'delta'      AND signed_delta IS NOT NULL AND as_of IS NULL AND authoritative_value IS NULL)
    )
);

-- ============================================================================
-- 8. Action Entries (codes, passphrases, links, QR codes, steps)
-- ============================================================================
CREATE TABLE action_entries (
    id                  TEXT PRIMARY KEY,
    deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    kind                TEXT NOT NULL CHECK (kind IN ('couponCode', 'passphrase', 'link', 'qrCode', 'steps')),
    label               TEXT NOT NULL,
    value               TEXT NOT NULL,
    normalized_key      TEXT NOT NULL,                     -- "<kind>::<lowercased_trimmed_value>"
    is_short_url        INTEGER NOT NULL DEFAULT 0 CHECK (is_short_url IN (0, 1)),
    verified_in_source  INTEGER NOT NULL DEFAULT 1 CHECK (verified_in_source IN (0, 1)),
    attachment_sha256   TEXT REFERENCES attachments(sha256) ON DELETE RESTRICT,
    sort_order          INTEGER NOT NULL DEFAULT 0,
    is_deleted          INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
    hlc_timestamp       TEXT NOT NULL
);

-- ============================================================================
-- 9. Associated Sources (provenance for merged SMS/paste/image captures)
-- ============================================================================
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

-- ============================================================================
-- 10. Campaign <-> Reward Links
-- ============================================================================
CREATE TABLE deal_links (
    campaign_deal_id    TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    reward_deal_id      TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    created_at          REAL NOT NULL,
    hlc_timestamp       TEXT NOT NULL,
    PRIMARY KEY (campaign_deal_id, reward_deal_id),
    CHECK (campaign_deal_id != reward_deal_id)
);

-- ============================================================================
-- 11. Deal Attachments (CRDT-tombstoned join; GC verifies active refs atomically in dbPool.write)
-- ============================================================================
CREATE TABLE deal_attachments (
    deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    attachment_sha256   TEXT NOT NULL,
    sort_order          INTEGER NOT NULL DEFAULT 0,
    is_deleted          INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
    hlc_timestamp       TEXT NOT NULL,
    PRIMARY KEY (deal_id, attachment_sha256)
);

-- ============================================================================
-- 12. Durable Outbox Tasks (iPhone -> Mac CloudKit offload queue)
-- ============================================================================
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

-- ============================================================================
-- 13. Per-Deal CloudKit Sync Metadata
-- ============================================================================
CREATE TABLE deal_sync_state (
    deal_id                 TEXT PRIMARY KEY REFERENCES deals(id) ON DELETE CASCADE,
    sync_dirty              INTEGER NOT NULL DEFAULT 1 CHECK (sync_dirty IN (0, 1)),
    ck_system_fields        BLOB,
    last_synced_manifest    TEXT,                          -- Canonical JSON sorted [sha256]
    dedup_checked_hlc       TEXT
);

-- ============================================================================
-- 14. Strictly Local Wallet & Transaction Auto-Progress Tables (NEVER synced)
-- ============================================================================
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

-- ============================================================================
-- 15. AI Calibration Feedback Records (replaces full-table scans in UserFeedbackMemory)
-- ============================================================================
CREATE TABLE ai_feedback_records (
    id                  TEXT PRIMARY KEY,
    deal_id             TEXT REFERENCES deals(id) ON DELETE SET NULL,
    snippet             TEXT NOT NULL,                     -- Normalized <= 120 char source excerpt
    normalized_text     TEXT NOT NULL,                     -- Lowercased alphanumeric text for bigram scoring
    is_deal             INTEGER NOT NULL CHECK (is_deal IN (0, 1)),
    issuer_name         TEXT NOT NULL,
    domain              TEXT NOT NULL CHECK (domain IN ('bank', 'card_network', 'payment', 'airline')),
    offer_kind          TEXT NOT NULL CHECK (offer_kind IN ('reward', 'campaign')),
    correction_kind     TEXT NOT NULL CHECK (correction_kind IN ('ignored', 'reclassified', 'edited_metadata', 'promoted_from_log')),
    created_at          REAL NOT NULL,
    updated_at          REAL NOT NULL
);

-- ============================================================================
-- 16. Local Scan Logs & Attachments (kept normalized; ref-counted for GC)
-- ============================================================================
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
```

### 2.4 External-Content FTS5 & Zero-Full-Scan Triggers

**Key SQLite FTS5 Invariants:**
1. **`VACUUM`-safe integer rowid:** `deals.fts_rowid` is an explicit `INTEGER PRIMARY KEY AUTOINCREMENT`, which aliases SQLite's internal `rowid` and is **never renumbered** by `VACUUM`.
2. **O(log N) writes:** Every insert/update/delete trigger addresses `deals_fts` by `old.fts_rowid` / `new.fts_rowid`, completely eliminating the legacy `DELETE FROM deals_fts WHERE deal_id = ?` full-table scan.
3. **Zero text duplication:** Because `content='deals'`, FTS5 stores only the inverted trigram index — never a second copy of `raw_text` or `ocr_text`.
4. **1:1 `integrity-check` / `rebuild` consistency:** Triggers mirror every row in `deals` into `deals_fts` (including soft-deleted rows during their 30-day tombstone window; queries always `JOIN deals d ON d.fts_rowid = deals_fts.rowid WHERE d.is_deleted = 0`). Thus `INSERT INTO deals_fts(deals_fts) VALUES('integrity-check')` always passes and `rebuild` always yields an identical index.

```sql
-- External-content FTS5 trigram index backed directly by `deals(fts_rowid)`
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

-- Keep `deals_fts` synchronized on deals INSERT / DELETE / UPDATE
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

-- Keep `deals.action_values` (and transitively `deals_fts`) synchronized when action_entries change.
-- Note: action_entries -> deals is non-recursive, so `deals_fts_au` fires even with recursive_triggers = OFF.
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
```

**Short-Query Trigram Fallback (< 3 characters):** SQLite's `trigram` tokenizer cannot match 1–2 character CJK or ASCII queries (e.g., `"招行"`, `"券"`). `DealRepository` inspects `query.count`:
- `query.count >= 3`: uses `JOIN deals_fts ON deals_fts.rowid = deals.fts_rowid WHERE deals_fts MATCH :escapedPhrase` (double-quoted literal phrase with internal `"` escaped to `""`, preventing FTS5 operator injection).
- `query.count < 3`: falls back to escaped `LIKE '%' || :query || '%' ESCAPE '\'` across `(issuer_name, title, benefit_summary, conditions, action_values)`.

### 2.5 Secondary Indexes

```sql
-- Deals list, sidebar, dedup & tombstone queries
CREATE INDEX idx_deals_active_list      ON deals(is_deleted, offer_kind, lifecycle_state, expire_time, discovered_at DESC);
CREATE INDEX idx_deals_domain_issuer    ON deals(is_deleted, domain, issuer_name, lifecycle_state);
CREATE INDEX idx_deals_source_msg       ON deals(source_message_id) WHERE source_message_id IS NOT NULL;
CREATE INDEX idx_deals_content_hash     ON deals(content_hash) WHERE content_hash != '';
CREATE INDEX idx_deals_merged_into      ON deals(merged_into_id) WHERE merged_into_id IS NOT NULL;
CREATE INDEX idx_deals_tombstone_gc     ON deals(is_deleted, deleted_at) WHERE is_deleted = 1;

-- Campaign ledger & child tables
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

-- Sync, outbox & GC
CREATE INDEX idx_sync_dirty             ON deal_sync_state(sync_dirty) WHERE sync_dirty = 1;
CREATE INDEX idx_outbox_state           ON outbox_tasks(state, created_at ASC);
CREATE INDEX idx_outbox_att_sha         ON outbox_task_attachments(attachment_sha256);
CREATE INDEX idx_attachments_gc         ON attachments(last_accessed_at);

-- Local transactions & wallet
CREATE INDEX idx_txn_dedup_hash         ON transaction_events(dedup_hash);
CREATE INDEX idx_txn_issuer_time        ON transaction_events(issuer_name, transaction_time DESC);
CREATE INDEX idx_txn_matches_deal_state ON transaction_matches(deal_id, status, matched_at DESC);
CREATE INDEX idx_txn_matches_pending    ON transaction_matches(status, matched_at DESC) WHERE status = 'pendingConfirm';

-- AI feedback & scan logs
CREATE INDEX idx_feedback_updated       ON ai_feedback_records(updated_at DESC);
CREATE INDEX idx_feedback_issuer        ON ai_feedback_records(issuer_name, domain);
CREATE INDEX idx_scan_logs_ts           ON scan_logs(timestamp DESC);
CREATE INDEX idx_scan_logs_outcome_ts   ON scan_logs(outcome, timestamp DESC);
CREATE INDEX idx_scan_logs_source_msg   ON scan_logs(source_message_id) WHERE source_message_id IS NOT NULL;
CREATE INDEX idx_scan_log_att_sha       ON scan_log_attachments(attachment_sha256);
```

---

## 3. Event-Sourced Campaign Progress Ledger (True CRDT)

### 3.1 Why Running Totals + `max()` Fail

The legacy model stored `ProgressEntry.valueAfter` and merged offline devices via `max(local.currentValue, remote.currentValue)` (`SyncMergeService.swift:156`). That design violates four user-facing requirements:
1. **Refunds & downward corrections vanish:** If Mac records a `-¥400` refund dropping progress from `¥1,000` to `¥600`, syncing with iPhone (`¥1,000`) restores `¥1,000`.
2. **Middle-entry exclusion is ill-defined:** Excluding entry #2 leaves entry #3's `valueAfter` stale.
3. **Screenshot reconciliation double-counts SMS:** Importing a bank App screenshot showing `¥1,250` on top of earlier `+¥500` and `+¥300` SMS deltas has no way to distinguish "authoritative balance up to timestamp T" from "incremental delta".
4. **Concurrent offline deltas lose one side:** Mac records `+¥200` (`valueAfter: 200`) and iPhone records `+¥80` (`valueAfter: 80`) offline; `max(200, 80) = 200`, silently dropping iPhone's `¥80`.

### 3.2 Immutable Event Model (`CampaignProgressEvent`)

Every progress mutation appends an immutable `CampaignProgressEvent` row into `campaign_progress_events`. Only `isExcluded` (governed by `hlcTimestamp`) can toggle after creation (soft-delete / undo / re-include).

```swift
public enum ProgressEventKind: String, Codable, Hashable, Sendable {
    /// Authoritative cumulative snapshot reported by the bank or explicit user override as of `asOf`.
    /// Supersedes all `.delta` events with `effectiveAt <= asOf`.
    case checkpoint = "checkpoint"
    /// Incremental signed adjustment (`+` spend, `-` refund/reversal/correction) occurring at `effectiveAt`.
    case delta = "delta"
}

public enum ProgressEventOrigin: String, Codable, Hashable, Sendable {
    case manualCheckpoint            = "manual_checkpoint"
    case manualDelta                 = "manual_delta"
    case screenshotCheckpoint        = "screenshot_checkpoint"
    case completionNoticeCheckpoint  = "completion_notice_checkpoint"
    case autoTransactionDelta        = "auto_transaction_delta"
    case confirmedTransactionDelta   = "confirmed_transaction_delta"
    case transactionReversalDelta    = "transaction_reversal_delta"
    case cycleSeedCheckpoint         = "cycle_seed_checkpoint"
}

public struct CampaignProgressEvent: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let dealID: UUID
    public let periodKey: String
    public let kind: ProgressEventKind
    /// Event occurrence time. For `.checkpoint`, always equals `asOf`.
    public let effectiveAt: Date
    /// Cutoff timestamp for `.checkpoint` events (`nil` for `.delta`).
    public let asOf: Date?
    /// Signed change for `.delta` events (`nil` for `.checkpoint`).
    public let signedDelta: Double?
    /// Non-negative authoritative snapshot for `.checkpoint` events (`nil` for `.delta`).
    public let authoritativeValue: Double?
    public let origin: ProgressEventOrigin
    public let transactionEventID: UUID?
    public let note: String
    public let sourceLabel: String
    public var isExcluded: Bool
    public let createdAt: Date
    /// HLC timestamp of the latest state transition (creation or `isExcluded` toggle).
    public var hlcTimestamp: String

    /// Truncate timestamps to whole seconds so in-memory, SQLite, and ISO-8601 CloudKit
    /// payloads compare identically across devices (preventing sub-second checkpoint/delta cutoff drift).
    public static func truncateToWholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
    }

    public static func checkpoint(
        id: UUID = UUID(),
        dealID: UUID,
        periodKey: String,
        authoritativeValue: Double,
        asOf: Date,
        origin: ProgressEventOrigin,
        note: String = "",
        sourceLabel: String = "",
        createdAt: Date = Date(),
        hlcTimestamp: String
    ) -> CampaignProgressEvent {
        let normalizedAsOf = truncateToWholeSecond(asOf)
        return CampaignProgressEvent(
            id: id,
            dealID: dealID,
            periodKey: periodKey,
            kind: .checkpoint,
            effectiveAt: normalizedAsOf,
            asOf: normalizedAsOf,
            signedDelta: nil,
            authoritativeValue: max(0, authoritativeValue),
            origin: origin,
            transactionEventID: nil,
            note: note,
            sourceLabel: sourceLabel,
            isExcluded: false,
            createdAt: truncateToWholeSecond(createdAt),
            hlcTimestamp: hlcTimestamp
        )
    }

    public static func delta(
        id: UUID = UUID(),
        dealID: UUID,
        periodKey: String,
        signedDelta: Double,
        effectiveAt: Date,
        origin: ProgressEventOrigin,
        transactionEventID: UUID? = nil,
        note: String = "",
        sourceLabel: String = "",
        createdAt: Date = Date(),
        hlcTimestamp: String
    ) -> CampaignProgressEvent {
        CampaignProgressEvent(
            id: id,
            dealID: dealID,
            periodKey: periodKey,
            kind: .delta,
            effectiveAt: truncateToWholeSecond(effectiveAt),
            asOf: nil,
            signedDelta: signedDelta,
            authoritativeValue: nil,
            origin: origin,
            transactionEventID: transactionEventID,
            note: note,
            sourceLabel: sourceLabel,
            isExcluded: false,
            createdAt: truncateToWholeSecond(createdAt),
            hlcTimestamp: hlcTimestamp
        )
    }
}
```

### 3.3 Deterministic Pure Derivation Function

`CampaignProgressLedger.derive` is a **pure, total, order-independent** function over a set of `CampaignProgressEvent`s for a single `periodKey`:

```swift
public struct DerivedCampaignProgress: Equatable, Hashable, Sendable {
    public let periodKey: String
    /// Value from the latest active `.checkpoint` (0 if no active checkpoint exists).
    public let verifiedValue: Double
    /// Cutoff timestamp of the latest active `.checkpoint`, if any.
    public let verifiedAsOf: Date?
    /// Sum of all active `.delta` events strictly after `verifiedAsOf` (may be negative after refunds).
    public let estimatedDelta: Double
    /// Clamped total: `max(0, verifiedValue + estimatedDelta)`.
    public let currentValue: Double
    public let activeCheckpointID: UUID?
    public let supersededDeltaIDs: Set<UUID>
    public let postCheckpointDeltaIDs: Set<UUID>
    public let effectiveTarget: Double
    public let reachedTarget: Bool
    public let reachedTierIDs: [UUID]

    /// Dual-component UI breakdown ("银行核对 + 短信估算").
    public func formattedBreakdown(unit: ProgressUnit) -> String {
        guard activeCheckpointID != nil else {
            return estimatedDelta == 0
                ? unit.format(0)
                : "短信/手动估算 \(unit.format(currentValue))"
        }
        if abs(estimatedDelta) < 0.005 {
            return "银行核对 \(unit.format(verifiedValue))"
        }
        let sign = estimatedDelta > 0 ? "+" : "-"
        return "银行核对 \(unit.format(verifiedValue)) \(sign) 短信估算 \(unit.format(abs(estimatedDelta)))"
    }
}

public enum CampaignProgressLedger {
    public static func derive(
        events: [CampaignProgressEvent],
        periodKey: String,
        targetValue: Double,
        tiers: [CampaignTier],
        unit: ProgressUnit
    ) -> DerivedCampaignProgress {
        let periodEvents = events.filter { $0.periodKey == periodKey && !$0.isExcluded }

        // 1. Select latest active checkpoint with deterministic strict total ordering:
        //    (asOf, hlcTimestamp, id.uuidString)
        let latestCheckpoint = periodEvents
            .filter { $0.kind == .checkpoint && $0.asOf != nil && $0.authoritativeValue != nil }
            .max { lhs, rhs in
                let lhsAsOf = lhs.asOf ?? .distantPast
                let rhsAsOf = rhs.asOf ?? .distantPast
                if lhsAsOf != rhsAsOf { return lhsAsOf < rhsAsOf }
                if lhs.hlcTimestamp != rhs.hlcTimestamp {
                    return compareHLC(lhs.hlcTimestamp, rhs.hlcTimestamp)
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        let verifiedValue = normalize(max(0, latestCheckpoint?.authoritativeValue ?? 0), unit: unit)
        let verifiedAsOf = latestCheckpoint?.asOf

        // 2. Partition active deltas against the checkpoint cutoff.
        var supersededIDs = Set<UUID>()
        var postCheckpointIDs = Set<UUID>()
        var rawEstimatedDelta: Double = 0

        for event in periodEvents where event.kind == .delta {
            guard let delta = event.signedDelta else { continue }
            if let cutoff = verifiedAsOf, event.effectiveAt <= cutoff {
                supersededIDs.insert(event.id)
            } else {
                postCheckpointIDs.insert(event.id)
                rawEstimatedDelta += delta
            }
        }

        let estimatedDelta = normalize(rawEstimatedDelta, unit: unit)
        let currentValue = normalize(max(0, verifiedValue + estimatedDelta), unit: unit)

        let effectiveTarget: Double = {
            if targetValue > 0 { return targetValue }
            if let maxTier = tiers.map(\.targetValue).max(), maxTier > 0 { return maxTier }
            return unit == .checklist ? 1 : 0
        }()

        let reachedTierIDs = tiers
            .filter { currentValue + 1e-6 >= $0.targetValue }
            .sorted { $0.targetValue < $1.targetValue }
            .map(\.id)

        return DerivedCampaignProgress(
            periodKey: periodKey,
            verifiedValue: verifiedValue,
            verifiedAsOf: verifiedAsOf,
            estimatedDelta: estimatedDelta,
            currentValue: currentValue,
            activeCheckpointID: latestCheckpoint?.id,
            supersededDeltaIDs: supersededIDs,
            postCheckpointDeltaIDs: postCheckpointIDs,
            effectiveTarget: effectiveTarget,
            reachedTarget: effectiveTarget > 0 && currentValue + 1e-6 >= effectiveTarget,
            reachedTierIDs: reachedTierIDs
        )
    }

    private static func normalize(_ value: Double, unit: ProgressUnit) -> Double {
        let rounded: Double
        switch unit {
        case .cny, .usd:
            rounded = (value * 100.0).rounded() / 100.0
        case .count, .checklist:
            rounded = value.rounded()
        case .points:
            rounded = (value * 100.0).rounded() / 100.0
        }
        return abs(rounded) < 1e-9 ? 0 : rounded // Eliminate IEEE-754 -0.0
    }

    private static func compareHLC(_ a: String, _ b: String) -> Bool {
        if let ha = HybridLogicalClock.parse(a), let hb = HybridLogicalClock.parse(b) {
            return ha < hb
        }
        return a < b
    }
}
```

### 3.4 Event-Set CRDT Merge Rule & Algebraic Properties

Each campaign's progress ledger is modeled as a **LWW-Element-Set** keyed by `event.id`:

```swift
public static func mergeEventSets(
    _ local: [CampaignProgressEvent],
    _ remote: [CampaignProgressEvent]
) -> [CampaignProgressEvent] {
    var byID: [UUID: CampaignProgressEvent] = Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0) })
    for candidate in remote {
        if let existing = byID[candidate.id] {
            // Payload columns are immutable; only (isExcluded, hlcTimestamp) resolves via strict HLC LWW.
            let candidateWins = compareHLC(existing.hlcTimestamp, candidate.hlcTimestamp)
                || (existing.hlcTimestamp == candidate.hlcTimestamp && candidate.isExcluded && !existing.isExcluded)
            if candidateWins {
                byID[candidate.id] = candidate
            }
        } else {
            byID[candidate.id] = candidate
        }
    }
    return Array(byID.values)
}
```

Because `mergeEventSets` is a point-wise join over a strict total order (`HybridLogicalClock` with unique `nodeID` tie-breaker) and `derive()` is a pure function of the resulting set (independent of array order):
- **Commutative:** `derive(merge(A, B)) == derive(merge(B, A))`
- **Associative:** `derive(merge(merge(A, B), C)) == derive(merge(A, merge(B, C)))`
- **Idempotent:** `derive(merge(A, A)) == derive(A)`

### 3.5 Exact Behavioral Specification for All Five Core Scenarios

#### (a) Middle-Entry Deletion / Exclusion (Undo & Re-Include)
1. Suppose period `"2026-08"` holds deltas `E1 (+¥500)`, `E2 (+¥300)`, `E3 (+¥200)` → `currentValue = ¥1,000`.
2. User clicks **Exclude / Undo** on `E2`.
3. Inside a single GRDB write transaction, `DealRepository.setProgressEventExcluded(eventID: E2.id, isExcluded: true)`:
   - Updates `campaign_progress_events SET is_excluded = 1, hlc_timestamp = :tick WHERE id = :E2`.
   - If `E2.transactionEventID != nil`, updates `transaction_matches SET status = 'reverted', updated_at = :now WHERE progress_event_id = :E2`.
   - Re-runs `CampaignProgressLedger.derive(...)` → `currentValue = ¥700`, updates `campaign_rules.{verified_value, estimated_delta, current_value}` and reconciles lifecycle stage.
   - Marks `deal_sync_state.sync_dirty = 1`.
4. **Excluding a checkpoint works identically:** If the user excludes the latest bank screenshot checkpoint `CP2`, `derive()` automatically falls back to `CP1` (or `0`) plus all active deltas after `CP1.asOf`.
5. **Re-including `E2`:** Flips `is_excluded = 0` with a new `hlc_timestamp = tick()`. Both Mac and iPhone converge cleanly because `hlcTimestamp` strictly advances.

#### (b) Bank App Screenshot Reconciliation Without Double-Counting

```mermaid
flowchart LR
    D1["Aug 2 10:00\nSMS Delta +¥500\n(Superseded)"] --> CP
    D2["Aug 5 14:00\nSMS Delta +¥300\n(Superseded)"] --> CP
    P1["Aug 6 09:00\nPending Match +¥200\n(Auto -> superseded)"] -.-> CP
    CP["Aug 7 12:00\nBank Screenshot Checkpoint\nauthoritative = ¥1,250\nasOf = Aug 7 12:00"] --> D3["Aug 8 15:00\nSMS Delta +¥120\n(Post-Checkpoint)"]
    D3 --> OUT["Derived Progress\nverified = ¥1,250\nestimated = +¥120\ncurrent = ¥1,370"]
```

1. When `DealRepository.appendProgressCheckpoint(...)` records a `.screenshotCheckpoint` with `authoritativeValue = 1250`, `asOf = T_cp`:
   - `derive()` ignores all `.delta` events where `effectiveAt <= T_cp` (`D1`, `D2` enter `supersededDeltaIDs` and render dimmed in the history drawer as `"已包含于 08/07 对账快照"`).
   - Within the same transaction, `DealRepository` transitions any pending transaction matches for `(dealID, periodKey)` with `matched_at <= T_cp` from `'pendingConfirm'` to `'superseded'` so the user is not asked to confirm SMS transactions already reflected in the screenshot.
   - Any delta arriving with `effectiveAt > T_cp` (`D3: +¥120`) adds cleanly on top: UI displays `"银行核对 ¥1,250 + 短信估算 ¥120"` (`currentValue = ¥1,370`).
2. **Bank Settlement Lag Handling & Post-Hoc Cutoff Adjustment:** Because some bank Apps lag real-time spend by several hours, the screenshot confirmation sheet defaults `asOf` to the OCR-parsed statement timestamp (if present) or screenshot capture time, and offers an optional toggle `"不含今日未入账交易"` that sets `asOf` to `startOfDay(Asia/Shanghai)` so today's SMS deltas remain in `estimatedDelta`. If the user later adjusts a checkpoint's cutoff time, `DealRepository.replaceCheckpointCutoff(dealID:oldEventID:newAsOf:)` atomically marks the old checkpoint `isExcluded = true` and appends a replacement checkpoint with `newAsOf` inside one write transaction, keeping individual events immutable while giving clean UX.
3. **Cross-Month Completion Notices:** Bank completion SMS ("恭喜您在月月刷活动已达标") frequently arrive on days 1–7 of the following month after lazy rollover has already advanced `active_period_key`. When a completion notice targets a recurring campaign whose current period has `currentValue == 0` within the first 7 days of the new period and the immediately preceding `campaign_cycles` row closed as `in_progress` or `awaiting_payout`, `DealRepository` updates that prior `campaign_cycles` row to `completed` (and links the reward in `deal_links`) rather than prematurely completing the new period.
4. **Cross-Device Dedup Ledger Migration:** When `CrossDeviceDedupService` merges a duplicate loser campaign into the canonical winner, all `campaign_progress_events` and `campaign_cycles` belonging to the loser are re-parented to the winner's `deal_id` and merged via `CampaignProgressLedger.mergeEventSets` before soft-deleting the loser.

#### (c) Refunds, Reversals & Downward Manual Corrections Across CloudKit Sync
- **Refund/Reversal:** Mac ingests a refund SMS and appends `E_refund = .delta(signedDelta: -400, effectiveAt: T_ref, origin: .transactionReversalDelta)`. Local `derive()` yields `¥600`. When syncing with iPhone (which still holds `¥1,000`), iPhone merges `{E_spend} ∪ {E_spend, E_refund}` and runs `derive()` → `¥600`. No `max()` clobbering ever occurs.
- **Downward Manual Correction:** When the user edits progress directly to a lower absolute value (e.g., correcting a typo from `¥5,000` down to `¥500`), `DealRepository` appends `.checkpoint(authoritativeValue: 500, asOf: now, origin: .manualCheckpoint)`. Because its `asOf` and `hlcTimestamp` dominate earlier checkpoints, both devices converge to `¥500`.
- **Lifecycle Reconciliation on Value Drop:**
  - If `lifecycle == .campaign(.inProgress)` and `derived.reachedTarget == true` → advance to `.campaign(.awaitingPayout)`.
  - If `lifecycle == .campaign(.awaitingPayout)` and `derived.reachedTarget == false` (due to refund, exclusion, or downward correction) → roll back to `.campaign(.inProgress)`.
  - If `lifecycle == .campaign(.completed)` (user already received/claimed the reward) → **never** auto-roll back; keep `.completed` and surface a warning banner if a refund arrives.

#### (d) Concurrent Offline Mac + iPhone Updates

```mermaid
sequenceDiagram
    participant Mac as Mac (Offline)
    participant CK as CloudKit Sync
    participant iPhone as iPhone (Offline)

    Note over Mac,iPhone: Initial synced state: Period 2026-08, Checkpoint CP0 = ¥1,000 (asOf Aug 1 00:00)

    Mac->>Mac: Append SMS Delta D_mac1 (+¥200, Aug 5 10:00)
    Mac->>Mac: Append SMS Delta D_mac2 (+¥150, Aug 5 11:00)
    Note over Mac: Local derived = ¥1,350

    iPhone->>iPhone: Append Screenshot CP1 (¥1,500, asOf Aug 5 10:45)
    Note over iPhone: Local derived = ¥1,500

    Mac->>CK: Upload {CP0, D_mac1, D_mac2}
    iPhone->>CK: Upload {CP0, CP1}
    CK-->>Mac: Fetch {CP0, CP1}
    CK-->>iPhone: Fetch {CP0, D_mac1, D_mac2}

    Note over Mac,iPhone: Both merge event set = {CP0, CP1, D_mac1, D_mac2}<br/>CP1 (10:45) supersedes D_mac1 (10:00), keeps D_mac2 (11:00)<br/>Both derive: verified ¥1,500 + estimated ¥150 = ¥1,650!
```

And if instead iPhone added a manual delta `D_ios (+¥80, Aug 5 10:30)` while Mac added `D_mac1 (+¥200, Aug 5 10:00)`, both merge `{CP0, D_mac1, D_ios}` and derive `¥1,000 + ¥200 + ¥80 = ¥1,280` regardless of delivery order.

#### (e) Lazy Automatic Recurring Period Rollover & Calendar Consistency

**Fixing Device-Locale Period Drift (`CampaignCalendar`):**
Previously `CampaignRecurrence.currentPeriodKey(date:)` used `Calendar.current` and allocated a `DateFormatter` on every call, causing Sunday-vs-Monday week mismatches and timezone splits when a user travels with iPhone while Mac stays in Beijing.

Phase 1 introduces a canonical, allocation-free `CampaignCalendar`:

```swift
public enum CampaignCalendar {
    public static let defaultTimeZoneID = "Asia/Shanghai"

    public static func periodKey(
        for recurrence: CampaignRecurrence,
        date: Date,
        timeZoneID: String = defaultTimeZoneID
    ) -> String {
        if recurrence == .oneTime { return "once" }
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(identifier: timeZoneID) ?? TimeZone(secondsFromGMT: 8 * 3600)!
        switch recurrence {
        case .oneTime:
            return "once"
        case .daily:
            let c = cal.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
        case .weekly:
            let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
            return String(format: "%04d-W%02d", c.yearForWeekOfYear!, c.weekOfYear!)
        case .monthly:
            let c = cal.dateComponents([.year, .month], from: date)
            return String(format: "%04d-%02d", c.year!, c.month!)
        }
    }
}
```

All generated period keys (`"2026-08"`, `"2026-W34"`, `"2026-08-15"`) are fixed-width ISO-8601 strings whose lexicographic order equals chronological order.

**Idempotent Lazy Rollover Protocol (`DealRepository.rolloverRecurringCampaignsIfNeeded(now:)`):**
- **Triggers:** App launch/foreground, `NSCalendarDayChanged` notification, and inline inside any `DealRepository` mutation or transaction match touching a recurring campaign.
- **Eligibility:** `is_deleted = 0`, `offer_kind = 'campaign'`, `recurrence != 'one_time'`, `lifecycle_state != 'ignored'`, `(expire_time IS NULL OR expire_time >= :now)`, and `active_period_key < targetPeriodKey(now)`.
- **Atomic Steps (single GRDB write transaction):**
  1. Derive final progress for `oldPeriodKey` from `campaign_progress_events WHERE deal_id = ? AND period_key = oldPeriodKey`.
  2. If `derived.currentValue > 0 || lifecycle_state IN ('awaiting_payout', 'completed')`:
     - Upsert `campaign_cycles` keyed by `UNIQUE(deal_id, period_key)` (using deterministic UUID derived from `SHA256("cycle:\(dealID):\(oldPeriodKey)")` so offline Mac and iPhone rollovers generate the **exact same `id`** and never create duplicate cycle rows!).
  3. Advance `campaign_rules.active_period_key = newPeriodKey`.
  4. Re-derive `verified_value`, `estimated_delta`, `current_value` from any `campaign_progress_events` already present for `newPeriodKey` (typically `0`, or non-zero if a spend in `newPeriodKey` arrived before the rollover ran).
  5. Reset `deals.lifecycle_state`:
     - If previously `'completed'` or `'awaiting_payout'` → transition to `'in_progress'` (or `'awaiting_payout'` if `newPeriodKey` already reached target).
     - **Important CRDT rule:** Period rollover does **not** increment `restore_epoch`. Because `SyncMergeService` scopes lifecycle lattice comparison to the winning (lexicographically newer) `active_period_key`, both devices independently rolling over `2026-08` → `2026-09` converge cleanly to `in_progress` without fighting over `restore_epoch`.
  6. Mark `deal_sync_state.sync_dirty = 1` and emit `.dealsUpserted(ids: rolledIDs, origin: .rollover)`.

---

## 4. Unified Cross-Platform `DealRepository` Actor & Reactive `ValueObservation`

### 4.1 Single Write Chokepoint & `RepositoryChange` Stream

Both macOS (`DealStore`) and iOS (`IOSDealStore`) delegate **all** reads and writes to `DealRepository`. No view or store may touch SQLite directly or mutate `[DealItem]` outside a repository write return value.

```swift
public enum ChangeOrigin: String, Sendable, Hashable {
    case localUser
    case localIngestion
    case localTransaction
    case remoteSync
    case rollover
    case maintenance
}

public enum RepositoryChange: Sendable {
    case dealsUpserted(ids: [UUID], origin: ChangeOrigin)
    case dealsSoftDeleted(ids: [UUID], origin: ChangeOrigin)
    case progressUpdated(dealID: UUID, derived: DerivedCampaignProgress, origin: ChangeOrigin)
    case outboxEnqueued(taskID: UUID)
    case outboxUpdated(taskID: UUID, state: OutboxTaskState)
    case transactionsChanged
    case walletChanged
    case scanLogsChanged
    case settingsChanged(AppSettings)
}

public actor DealRepository {
    public let dbPool: DatabasePool
    public let attachments: AttachmentStore
    private let nodeID: String
    private var lastHLC: HybridLogicalClock?
    private var changeContinuations: [UUID: AsyncStream<RepositoryChange>.Continuation] = [:]

    // MARK: - Change Subscription (Post-Commit Broadcast)

    public func changes() -> AsyncStream<RepositoryChange> {
        let token = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(256)) { continuation in
            changeContinuations[token] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(token) }
            }
        }
    }

    // MARK: - Canonical Write Chokepoints (Always return persisted state + HLC)

    public func upsertLocalDeal(_ deal: DealItem, origin: ChangeOrigin = .localUser) async throws -> (DealItem, HybridLogicalClock)
    public func transitionLifecycle(dealID: UUID, to lifecycle: DealLifecycle, explicitRestore: Bool = false) async throws -> (DealItem, HybridLogicalClock)
    public func convertOfferKind(dealID: UUID, to kind: OfferKind) async throws -> (DealItem, HybridLogicalClock)
    public func markRead(dealID: UUID) async throws
    public func softDeleteDeals(ids: [UUID]) async throws -> HybridLogicalClock
    public func restoreSoftDeletedDeal(id: UUID) async throws -> (DealItem, HybridLogicalClock)

    // MARK: - Event-Sourced Progress Mutations

    public func appendProgressDelta(
        dealID: UUID,
        signedDelta: Double,
        effectiveAt: Date = Date(),
        origin: ProgressEventOrigin,
        transactionEventID: UUID? = nil,
        note: String = "",
        sourceLabel: String = ""
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock)

    public func appendProgressCheckpoint(
        dealID: UUID,
        authoritativeValue: Double,
        asOf: Date = Date(),
        origin: ProgressEventOrigin,
        targetOverride: Double? = nil,
        note: String = "",
        sourceLabel: String = ""
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock)

    public func setProgressEventExcluded(
        dealID: UUID,
        eventID: UUID,
        isExcluded: Bool
    ) async throws -> (DealItem, DerivedCampaignProgress, HybridLogicalClock)

    @discardableResult
    public func rolloverRecurringCampaignsIfNeeded(now: Date = Date()) async throws -> [UUID]

    // MARK: - Remote Sync Merge Chokepoint (Never marks sync_dirty unless local state diverged)

    public func applyRemoteDeal(
        _ remote: DealItem,
        systemFields: Data?,
        syncedManifest: [String]?
    ) async throws -> (merged: DealItem, needsPushBack: Bool)

    // MARK: - Durable Outbox, Wallet, Transactions, Feedback & Settings

    public func enqueueOutboxTask(_ task: OutboxTaskInput) async throws -> OutboxTaskRecord
    public func confirmTransactionMatch(matchID: UUID) async throws -> (DealItem, DerivedCampaignProgress)
    public func rejectTransactionMatch(matchID: UUID) async throws
    public func saveUserCard(_ card: UserCard) async throws
    public func deleteUserCard(id: UUID) async throws
    public func recordAIFeedback(_ record: AIFeedbackRecord) async throws
    public func retrieveFeedbackExamples(for probeText: String, limit: Int = 2) async throws -> [UserFeedbackExample]
    public func loadSettings() async throws -> AppSettings
    public func saveSettings(_ settings: AppSettings) async throws
}
```

**Transactional HLC, Ledger Protection & Post-Commit Guarantee:**
1. Every write executes inside `try await dbPool.write { db in ... }` and never uses `INSERT OR REPLACE` on `deals`.
2. `upsertLocalDeal` updates deal metadata, `campaign_rules` rule fields (target/recurrence/tiers/auto-match rules), and `action_entries`, but **never overwrites `campaign_progress_events` or `campaign_cycles`** — progress mutations must go through dedicated ledger methods (`appendProgressDelta`, `appendProgressCheckpoint`, `setProgressEventExcluded`, `replaceCheckpointCutoff`) and remote sync must go through `applyRemoteDeal` (`mergeEventSets`).
3. Inside the transaction, `tickHLC(in: db)` advances `lastHLC` and persists `kv_store["hlc_last"]` atomically with the deal mutation — if the transaction rolls back, `lastHLC` is reloaded from `kv_store` so memory and disk never diverge.
4. `broadcast(change)` runs **only after** `dbPool.write` returns cleanly, guaranteeing subscribers never observe uncommitted or rolled-back writes. Batch ingestion emits a single `.dealsUpserted(ids: batchIDs, origin:)` event rather than N individual events.

### 4.2 Automatic Post-Commit Subscribers (Zero Missed Side Effects)

At app startup (shared helper `DealRepositorySubscribers.attach(...)`), three lightweight subscribers attach to `repository.changes()`:

| Subscriber | Platforms | Triggered By | Action |
| :--- | :--- | :--- | :--- |
| **`CloudKitSyncCoordinator`** | macOS & iOS | `.dealsUpserted(ids, origin)` / `.dealsSoftDeleted(ids, origin)` / `.progressUpdated(id, _, origin)` where `origin != .remoteSync`; `.outboxEnqueued` | Treats `RepositoryChange` as a wake-up signal and drains `SELECT deal_id FROM deal_sync_state WHERE sync_dirty = 1` into `engine.state.add(pendingRecordZoneChanges:)` (so even if the 256-item stream buffer ever drops an event during a bulk scan, zero dirty records are ever missed), plus uploads durable `outbox_tasks`. |
| **`WidgetSnapshotSubscriber`** | iOS | `.dealsUpserted`, `.dealsSoftDeleted`, `.progressUpdated` | Debounces 250ms, runs a fast SQL projection (`SELECT` top pending reward, top active campaign, expiring-within-48h count, active campaign list), atomically writes `group.com.dealradar.shared/widget-snapshot.json`, and calls `WidgetCenter.shared.reloadAllTimelines()`. |
| **`NotificationSubscriber`** | macOS & iOS | `.dealsUpserted`, `.dealsSoftDeleted`, `.progressUpdated`, `.settingsChanged` | Queries affected deals' `lifecycle_state` + `expire_time` and cancels reminders for completed/redeemed/ignored/deleted deals or reschedules for actionable deals. |

Because every mutation flows through `DealRepository`, forgetting `notifySyncDirtyIfEnabled()` (as previously happened in `DealStore.convertOfferKind` and `DealStore.updateCampaignStage`) becomes **structurally impossible**.

### 4.3 SQL-Pushed Projections & GRDB `ValueObservation`

Instead of loading all `[DealItem]` rows (including multi-kilobyte `raw_text`, `ocr_text`, and full event histories) into `@MainActor` memory and filtering in Swift, UI surfaces observe compact SQL projections via GRDB `ValueObservation.tracking`:

```swift
/// Compact row for list rendering on macOS DealListView & iOS Tab views.
/// Excludes raw_text, ocr_text, full progress ledgers, and associated_sources.
public struct DealSummaryRow: FetchableRecord, Decodable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public let offerKind: OfferKind
    public let domain: DealDomain
    public let issuerName: String
    public let title: String
    public let benefitSummary: String
    public let lifecycleState: String
    public let expireTime: Date?
    public let discoveredAt: Date
    public let updatedAt: Date
    public let isRead: Bool
    public let userEdited: Bool
    public let needsReview: Bool
    public let sourceKind: SourceKind
    // LEFT JOIN campaign_rules (NULL for rewards)
    public let recurrence: CampaignRecurrence?
    public let progressUnit: ProgressUnit?
    public let verifiedValue: Double?
    public let estimatedDelta: Double?
    public let currentValue: Double?
    public let targetValue: Double?
    public let activePeriodKey: String?
    // Aggregated badge count (0 when none)
    public let pendingMatchCount: Int

    public var lifecycle: DealLifecycle {
        DealLifecycle(offerKind: offerKind, rawValue: lifecycleState)
            ?? (offerKind == .reward ? .reward(.available) : .campaign(.inProgress))
    }
}

public struct SidebarIssuerCount: FetchableRecord, Decodable, Identifiable, Hashable, Sendable {
    public let domain: DealDomain
    public let issuerName: String
    public let activeCount: Int
    public let totalCount: Int
    public var id: String { "\(domain.rawValue)::\(issuerName)" }
}

public struct SidebarBucketCounts: Equatable, Hashable, Sendable {
    public let pendingRewards: Int
    public let activeCampaigns: Int
    public let expiringSoon: Int
    public let completed: Int
    public let expired: Int
    public let allDeals: Int
    public let pendingTransactionMatches: Int
}

public struct PendingTransactionMatchProjection: Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID { match.id }
    public let match: TransactionMatchRecord
    public let transaction: TransactionEvent?
}

public struct DealDetailProjection: Equatable, Hashable, Sendable {
    public let deal: DealItem
    public let derivedProgress: DerivedCampaignProgress?
    public let progressEvents: [CampaignProgressEvent]   // Active + excluded (for audit drawer)
    public let pendingMatches: [PendingTransactionMatchProjection]
    public let attachmentURLs: [URL]
}
```

**Observation APIs on `DealRepository`:**

```swift
public struct DealListQuery: Equatable, Hashable, Sendable {
    public var destination: SidebarDestination
    public var searchQuery: String = ""
    public var sortOrder: DealSortOrder = .expiringSoon
    public var sourceFilter: SourceKind? = nil
    public var offerKindFilter: OfferKind? = nil
    public var hideCompletedInOverview: Bool = false
}

extension DealRepository {
    /// SQL-pushed list stream; joins `deals_fts` in-SQL when `searchQuery.count >= 3`.
    /// Evaluates `nowProvider()` inside each GRDB observation fetch so midnight expiry never freezes.
    public nonisolated func observeDealSummaries(
        query: DealListQuery,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) -> AsyncThrowingStream<[DealSummaryRow], Error>

    /// Single `GROUP BY domain, issuer_name` query for dynamic sidebar issuer tabs.
    public nonisolated func observeSidebarIssuerCounts(
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) -> AsyncThrowingStream<[SidebarIssuerCount], Error>

    /// Single conditional-SUM query for all sidebar badge counts.
    public nonisolated func observeBucketCounts(
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) -> AsyncThrowingStream<SidebarBucketCounts, Error>

    /// Full hydration for ONLY the currently inspected deal.
    public nonisolated func observeDealDetail(id: UUID) -> AsyncThrowingStream<DealDetailProjection?, Error>

    /// Reactive queue for pending transaction confirmations.
    public nonisolated func observePendingTransactionMatches() -> AsyncThrowingStream<[PendingTransactionMatchProjection], Error>
}
```

**GRDB Observation Configuration:**
- Uses `.trackingConstantRegion` for fixed-table queries (`observeSidebarIssuerCounts`, `observeBucketCounts`) to minimize change-tracking overhead, and standard `.tracking` for parameterized `observeDealSummaries` / `observeDealDetail`.
- Debounces `searchQuery` input by 120ms in the view model before restarting `observeDealSummaries(query:)`, ensuring smooth typing on both Mac and iPhone without ever running FTS5 on `@MainActor`.
- Platform stores listen to `NSCalendarDayChanged` (and foreground wake) to restart time-sensitive observations so midnight expirations refresh automatically with zero DB writes.

### 4.4 Thinning macOS `DealStore` and iOS `IOSDealStore`

| Responsibility | Before (Duplicated in `DealStore` & `IOSDealStore`) | After (Phase 1) |
| :--- | :--- | :--- |
| **Deal list & search** | Full `[DealItem]` array in `@MainActor`, Swift `.filter`/`.sorted`, synchronous `database.searchDealIDs()` on main thread | Consumes `repository.observeDealSummaries(query:)` |
| **Sidebar counts** | Swift dictionary grouping over full `[DealItem]` on every render | Consumes `repository.observeSidebarIssuerCounts` & `observeBucketCounts` |
| **Detail hydration** | Looks up full `DealItem` in `[DealItem]` | Consumes `repository.observeDealDetail(id: selectedDealID)` |
| **Mutations** | Direct array mutation + `database.upsertDeal` + manual `notifySyncDirtyIfEnabled()` + manual `notifications.*` + manual `refreshWidgetSnapshot()` | Single `try await repository.<mutation>(...)` call + toast feedback |
| **iOS Share Inbox** | Copies raw files to `Attachments/share-<uuid>.jpg`, mutates `[DealItem]`, enqueues memory-only `RemoteInboxTask` | Stores via `AttachmentStore`, inserts durable `outbox_tasks` or runs `DealIngestionPipeline` -> `repository.upsertLocalDeal` |

### 4.5 iOS SQLite Container Relocation (`0xdead10cc` Prevention)

**Why `0xdead10cc` happens today:** `IOSDealStore.sharedDatabaseURL()` places WAL-mode `dealradar.sqlite` inside `group.com.dealradar.shared`. When iOS suspends the main app while SQLite holds a shared file lock (`-shm`/`-wal`) inside an App Group container, the kernel's assertion watchdog terminates the process with exception `0xdead10cc` to avoid deadlocking extensions.

**Why relocation is zero-risk:** Both `DealRadarWidgets` (`ios/DealRadarWidgets/DealRadarWidgets.swift:57`) and `DealRadarShareExtension` (`ios/DealRadarShareExtension/ShareViewController.swift:45`) **already** read `widget-snapshot.json` and write `SharedInboxQueue/` exclusively — neither extension opens `dealradar.sqlite`.

**Target iOS Filesystem Layout:**
- **Private App Container (`Library/Application Support/DealRadar/`):**
  - `dealradar.sqlite`, `dealradar.sqlite-wal`, `dealradar.sqlite-shm`
  - `Attachments/<sha256>.<ext>`
  - File protection: `FileProtectionType.completeUntilFirstUserAuthentication` (encrypted at rest while still accessible to background CloudKit APNs silent pushes after first device unlock).
  - GRDB `Configuration`: `config.observesSuspensionNotifications = true` so GRDB automatically checkpoints/releases locks on `UIApplication.didEnterBackgroundNotification`.
- **Shared App Group Container (`group.com.dealradar.shared/`):**
  - `widget-snapshot.json` (atomic rename writes from `WidgetSnapshotSubscriber`)
  - `SharedInboxQueue/` (atomic task JSON + staged images from Share Extension, deleted immediately after `IOSDealStore` ingests them into `AttachmentStore`)
  - Zero SQLite files in the App Group container.

---

## 5. Content-Addressed `AttachmentStore` & Ref-Counted GC

### 5.1 Design & Portable Addressing

All images (macOS clipboard paste, drag-drop, iOS Photos, iOS Share Extension, CloudKit `CKAsset` downloads) pass through `AttachmentStore` at ingest time. No database table stores absolute filesystem paths.

```swift
public struct StoredAttachment: Hashable, Sendable {
    public let sha256: String
    public let fileExt: String
    public let byteSize: Int64
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let fileURL: URL
}

public actor AttachmentStore {
    public let directoryURL: URL
    private let dbPool: DatabasePool

    public static let maxPixelDimension: Int = 1600
    public static let jpegQuality: CGFloat = 0.78
    public static let gcGraceInterval: TimeInterval = 24 * 3600

    public init(directoryURL: URL, dbPool: DatabasePool) throws

    /// Normalizes raw image bytes via ImageIO (cross-platform macOS/iOS, no AppKit/UIKit),
    /// computes SHA-256, writes atomically to `Attachments/<sha256>.jpg`, and upserts `attachments`.
    public func ingestImageData(_ rawData: Data, now: Date = Date()) async throws -> StoredAttachment

    /// Stores already-normalized bytes (e.g., downloaded CloudKit CKAsset), verifying SHA-256.
    public func ingestNormalizedFile(at sourceURL: URL, expectedSHA256: String? = nil, fileExt: String = "jpg", now: Date = Date()) async throws -> StoredAttachment

    /// Deterministic local file path resolution for a portable SHA-256 key.
    public nonisolated func fileURL(for sha256: String, fileExt: String = "jpg") -> URL

    /// Touches `last_accessed_at` for an attachment before in-flight work (upload/OCR).
    public func touch(sha256: String, now: Date = Date()) async throws

    /// Runs ref-counted garbage collection across all four referencing tables + orphan disk sweep.
    @discardableResult
    public func runGarbageCollection(now: Date = Date(), graceInterval: TimeInterval = AttachmentStore.gcGraceInterval) async throws -> AttachmentGCReport
}
```

### 5.2 ImageIO Ingest Normalization Pipeline

Implemented purely with `ImageIO` (`CGImageSource` + `CGImageDestination`) inside `DealRadarCore` so macOS and iOS produce bit-consistent normalized JPEGs:
1. Create `CGImageSourceCreateWithData(rawData as CFData, nil)`.
2. Extract thumbnail with options:
   - `kCGImageSourceCreateThumbnailFromImageAlways: true`
   - `kCGImageSourceShouldCacheImmediately: true`
   - `kCGImageSourceCreateThumbnailWithTransform: true` (bakes EXIF rotation into pixels)
   - `kCGImageSourceThumbnailMaxPixelSize: 1600`
3. Encode with `CGImageDestinationCreateWithData(..., UTType.jpeg.identifier, 1, nil)` using `kCGImageDestinationLossyCompressionQuality: 0.78` and **empty metadata dictionary** (strips GPS coordinates, camera serial numbers, and original EXIF timestamps for privacy).
4. Compute `SHA256.hash(data: normalizedData)` -> 64-char lowercase hex digest.
5. Write to `directoryURL/<sha256>.jpg` via `.atomic` **only if** the file does not already exist on disk.
6. Upsert into `attachments` (updating `last_accessed_at = :now` on conflict).
7. `CKAsset(fileURL:)` points directly at the immutable content-addressed file `Attachments/<sha256>.jpg`, eliminating temporary staging directories and staging leaks.

### 5.3 Ref-Counted Garbage Collection & Reference Preservation

`outbox_task_attachments`, `scan_log_attachments`, and active `action_entries` carry `FOREIGN KEY (attachment_sha256) REFERENCES attachments(sha256) ON DELETE RESTRICT` (soft-deleting an `action_entries` row clears `attachment_sha256 = NULL` so the tombstone never blocks GC). `deal_attachments` retains CRDT tombstones (`is_deleted = 1`) without a `RESTRICT` FK so soft-deleted deal images can be reclaimed after the 24h grace window while live references are atomically protected inside GRDB's serialized `dbPool.write` transaction.

**Protected Reference Sources (All Four Checked):**
1. **`deal_attachments`:** Preserves attachments for all live deals (`is_deleted = 0`) **and** soft-deleted deals still within their 30-day tombstone window (`deal_attachments.is_deleted = 0`). Once a deal is hard-deleted after 30-day tombstone purge, `ON DELETE CASCADE` drops its `deal_attachments` rows, freeing its images for GC.
2. **`action_entries`:** Preserves QR code / voucher images (`attachment_sha256 IS NOT NULL AND is_deleted = 0`).
3. **`outbox_task_attachments`:** Preserves screenshots queued for iPhone → Mac CloudKit offloading until the task completes and is deleted (`ON DELETE CASCADE`).
4. **`scan_log_attachments`:** Preserves screenshots attached to `scan_logs` (including failed scans so the user can retry/reanalyze them!) until old scan logs are pruned (e.g., > 90-day retention).

**Two-Phase Race-Free GC Algorithm:**

```sql
-- Executed inside a single GRDB write transaction (`dbPool.write`):
-- Step 1: Identify & atomically delete unreferenced rows older than the 24h grace window.
-- Because all 4 FKs use ON DELETE RESTRICT, any concurrent insert referencing a candidate
-- prevents deletion rather than creating a dangling reference.
DELETE FROM attachments
WHERE last_accessed_at < :graceCutoff
  AND NOT EXISTS (
      SELECT 1 FROM deal_attachments da
      WHERE da.attachment_sha256 = attachments.sha256 AND da.is_deleted = 0
  )
  AND NOT EXISTS (
      SELECT 1 FROM action_entries ae
      WHERE ae.attachment_sha256 = attachments.sha256 AND ae.is_deleted = 0
  )
  AND NOT EXISTS (
      SELECT 1 FROM outbox_task_attachments ota
      WHERE ota.attachment_sha256 = attachments.sha256
  )
  AND NOT EXISTS (
      SELECT 1 FROM scan_log_attachments sla
      WHERE sla.attachment_sha256 = attachments.sha256
  )
RETURNING sha256, file_ext;
```

- **Step 2 (Post-Commit Disk Unlink):** After `dbPool.write` commits, unlink each returned `Attachments/<sha256>.<file_ext>` file (ignoring `ENOENT`).
- **Step 3 (Orphan Disk File Sweep):** Scan `Attachments/` for files whose filename stem is not present in `attachments` and whose filesystem `mtime < now - 24h` (reclaims any temp files left behind by an OS crash between atomic file write and DB commit).
- **Schedule:** Throttled via `kv_store["last_attachment_gc_at"]` to run automatically at most once per 24 hours on launch, and immediately after explicit user "Clear Old Scan Logs" or tombstone purge actions.

---

## 6. Clean Cutover & Verification Plan

### 6.1 Concrete PR Breakdown

Phase 1 ships as three tightly scoped, independently reviewable and testable PRs on `main`:

#### PR 1A — GRDB Infrastructure, Normalized Schema & `AttachmentStore`
- **Dependencies:** Add `GRDB.swift` (`from: "7.4.0"`, Swift 6 strict concurrency ready) to `Package.swift` and `ios/` Xcode project.
- **New Files in `Sources/DealRadarCore/Storage/`:**
  - `DatabaseContainer.swift` — `DatabasePool` initialization, WAL/FK pragmas, `observesSuspensionNotifications`, iOS `FileProtectionType.completeUntilFirstUserAuthentication`, and clean pre-release bootstrap (if an existing `dealradar.sqlite` lacks `grdb_migrations`, back it up to `dealradar.pre-grdb.bak.sqlite` and create a fresh normalized database).
  - `SchemaMigrations.swift` — `DatabaseMigrator` registering `"v1_normalized_schema"` with complete DDL, `deals_fts`, triggers, and indexes from Section 2.
  - `Records/*.swift` — GRDB `FetchableRecord` / `PersistableRecord` structs for all 18 tables.
  - `AttachmentStore.swift` — ImageIO normalization, SHA-256 content addressing, and race-free ref-counted GC.
- **Tests:** `SchemaAndFTSTests`, `AttachmentStoreGCTests`.
- **Exit Criteria:** All DDL constraints, FTS5 triggers, `fts5('integrity-check')`, `VACUUM` stability, and 4-table attachment GC invariants pass in CI without touching UI stores yet.

#### PR 1B — Unified `DealLifecycle`, `CampaignCalendar` & Event-Sourced Progress Ledger
- **Domain Model Refactor (`Sources/DealRadarCore/Models/`):**
  - Replace `DealStatus` + `CampaignStage` with `DealLifecycle` (`RewardLifecycle` / `CampaignLifecycle`) and pure `isEffectivelyExpired(now:)`.
  - Replace `ProgressEntry` with `CampaignProgressEvent`, `ProgressEventKind`, `ProgressEventOrigin`, and `DerivedCampaignProgress`.
  - Add `CampaignCalendar` (ISO-8601 `Asia/Shanghai` period key computation).
  - Add `CampaignProgressLedger.derive(...)` and `CampaignProgressLedger.mergeEventSets(...)`.
  - Update `SyncMergeService` to use `DealLifecycle` (with `restoreEpoch` + period-scoped campaign rank) and `CampaignProgressLedger` event-set union instead of `max(currentValue)`.
  - Upgrade `DealRecordCodec` to schema v3 (encoding `DealLifecycle` + `CampaignProgressEvent` inside `encryptedValues` and removing legacy v1 plaintext compatibility).
  - Update `CrossDeviceDedupService` to re-parent and merge loser `campaign_progress_events` and `campaign_cycles` onto the canonical winner.
  - Update `TransactionCampaignMatcher` to emit `.delta` events and handle `.superseded` status on checkpoint reconciliation.
- **Tests:** `ProgressLedgerCRDTTests`, `CampaignRolloverTests`, `DealLifecycleTests`, updated `SyncMergeServiceTests`.
- **Exit Criteria:** 100% pass rate on randomized property-based CRDT convergence, screenshot reconciliation, refund/downward correction, exclusion/re-inclusion, and cross-timezone ISO-8601 rollover tests.

#### PR 1C — Unified `DealRepository` Actor, Reactive `ValueObservation` & Store Thinning
- **Repository & Subscribers (`Sources/DealRadarCore/Storage/` & `Sources/DealRadarSync/`):**
  - Implement `DealRepository` actor with single write chokepoint, transactional HLC ticking, post-commit `AsyncStream<RepositoryChange>`, and all 5 GRDB `ValueObservation` streams.
  - Attach `CloudKitSyncCoordinator`, `WidgetSnapshotSubscriber`, and `NotificationSubscriber` to `repository.changes()`.
  - Migrate `UserFeedbackMemory` to query `ai_feedback_records` via `DealRepository`.
- **Platform Store Thinning & Container Move:**
  - Refactor macOS `DealStore` (`Sources/DealRadar/Store/*`) and iOS `IOSDealStore` (`ios/DealRadarIOS/IOSDealStore.swift`) to observe `DealSummaryRow` / `SidebarIssuerCount` / `SidebarBucketCounts` / `DealDetailProjection` and delegate all writes to `DealRepository`.
  - Relocate iOS `dealradar.sqlite` + `Attachments/` from `group.com.dealradar.shared` to `Library/Application Support/DealRadar/` (moving any existing dev snapshot cleanly or starting fresh).
  - Update detail views to display `DerivedCampaignProgress.formattedBreakdown(unit:)` (`银行核对 + 短信估算`) and excluded/superseded audit badges.
  - Delete legacy `Sources/DealRadarCore/Services/DatabaseService.swift` (1,767 lines).
- **Tests:** `DealRepositoryConcurrencyTests`, `ValueObservationTests`, `IOSStorageIsolationTests`, end-to-end sync subscriber tests.
- **Exit Criteria:** `swift test` green, macOS & iOS builds green, zero references to `DatabaseService`, `DealStatus`, `CampaignStage`, or `payload BLOB`.

### 6.2 Verification & Test Matrix

| Test Suite | Category | Concrete Assertions |
| :--- | :--- | :--- |
| **`SchemaAndFTSTests`** | DDL & FTS5 | 1. CHECK constraints reject mismatched `(offer_kind, lifecycle_state)` and malformed `campaign_progress_events` (e.g., checkpoint without `as_of`).<br>2. Inserting/updating/soft-deleting `action_entries` propagates to `deals.action_values` and `deals_fts` automatically.<br>3. `INSERT INTO deals_fts(deals_fts) VALUES('integrity-check')` passes after 500 mixed writes + deletes.<br>4. Running `VACUUM` preserves every `deals.fts_rowid` and FTS5 search results.<br>5. `EXPLAIN QUERY PLAN` on `UPDATE deals` / `deals_fts` lookup confirms B-tree integer `rowid` search (zero `SCAN deals_fts`).<br>6. 1–2 char CJK queries (`"招行"`, `"券"`) match via LIKE fallback; 3+ char queries (`"招商银行"`, `"立减金"`) match via FTS5 trigram across `issuer_name`, `title`, `benefit_summary`, `conditions`, `raw_text`, `ocr_text`, and `action_values`. |
| **`ProgressLedgerCRDTTests`** | Property-Based CRDT | 1. **Algebraic laws (500 randomized seeds):** Generate random event bags with checkpoints, positive/negative deltas, and concurrent `isExcluded` toggles across 3 simulated nodes; assert `derive(merge(A, B)) == derive(merge(B, A))`, `derive(merge(merge(A, B), C)) == derive(merge(A, merge(B, C)))`, and `derive(merge(A, A)) == derive(A)`.<br>2. **Middle-entry exclusion:** Exclude delta #2 of 3, verify exact recomputed sum; exclude latest checkpoint, verify fallback to prior checkpoint; re-include with newer HLC, verify convergence.<br>3. **Screenshot reconciliation:** Apply SMS `+500` (T1), `+300` (T2), pending `+200` (T3); append checkpoint `1250` asOf T4; verify `verifiedValue == 1250`, `estimatedDelta == 0`, `D1`/`D2` in `supersededDeltaIDs`, pending match transitioned to `superseded`; append `+120` (T5); verify `verifiedValue == 1250`, `estimatedDelta == 120`, `currentValue == 1370`.<br>4. **Refunds & downward corrections:** Verify `-400` refund and manual downward checkpoint `5000 -> 500` survive sync against a peer still holding the higher value, and roll `awaiting_payout -> in_progress` while never rolling back `completed`. |
| **`CampaignRolloverTests`** | Calendar & Rollover | 1. `CampaignCalendar.periodKey` returns identical keys across `en_US` (`America/Los_Angeles`) and `zh_Hans_CN` (`Asia/Shanghai`) host locales for ISO week boundaries (Dec 31 / Jan 1, Sunday vs Monday).<br>2. Lazy rollover `2026-08 -> 2026-09` archives `2026-08` into `campaign_cycles`, resets `completed/awaiting_payout -> in_progress`, preserves already-recorded `2026-09` deltas.<br>3. Independent offline rollovers on Mac and iPhone produce identical deterministic cycle IDs and merge with zero duplicate rows. |
| **`DealLifecycleTests`** | State Machine & Derived Expiry | 1. Derived expiration matches identically between Swift `isEffectivelyExpired(now:)` and SQL `WHERE` clauses for: dated expired, dated future, undated reward (>30d vs <=30d), undated recurring campaign (>45d vs <=45d), and `user_edited = 1` override.<br>2. Advancing clock past midnight emits zero DB writes and zero `RepositoryChange` events.<br>3. Explicit restore increments `restore_epoch` and beats older remote `redeemed`/`completed` states. |
| **`AttachmentStoreGCTests`** | Storage & GC | 1. Identical images ingested twice produce one file and one `attachments` row; EXIF GPS/orientation tags are stripped/applied.<br>2. GC preserves attachments referenced by **any** of: live `deal_attachments`, soft-deleted deal within 30d tombstone window, active `action_entries`, queued `outbox_task_attachments`, or retained `scan_log_attachments`.<br>3. GC deletes unreferenced attachments only after `graceInterval`, removes both SQLite row and disk file, and cleans up orphaned disk files.<br>4. `ON DELETE RESTRICT` prevents deleting an attachment concurrently attached by another task. |
| **`DealRepositoryConcurrencyTests`** | Concurrency & Subscriptions | 1. 64 concurrent tasks performing mixed `appendProgressDelta`, `transitionLifecycle`, `upsertLocalDeal`, `observeDealSummaries`, and `runGarbageCollection` complete with zero `SQLITE_BUSY` failures, strictly monotonic HLCs, and exact final derived progress.<br>2. Every local write emits the expected `RepositoryChange` to `CloudKitSyncCoordinator`, `WidgetSnapshotSubscriber`, and `NotificationSubscriber`; `.remoteSync` writes do **not** re-enqueue dirty records.<br>3. Rolled-back transactions emit zero `RepositoryChange` events and leave `lastHLC` uncorrupted. |
| **`ValueObservationTests`** | Reactive Queries | 1. `observeDealSummaries`, `observeSidebarIssuerCounts`, `observeBucketCounts`, and `observeDealDetail` automatically re-emit within <50ms after repository writes.<br>2. Updating `campaign_progress_events` updates `DealSummaryRow.currentValue` and `DealDetailProjection.derivedProgress` without reloading unrelated deals. |
| **`IOSStorageIsolationTests`** | iOS Safety (`0xdead10cc`) | 1. Asserts iOS `DatabaseContainer.defaultDatabaseURL()` resolves under `Library/Application Support/DealRadar/` and **never** under `group.com.dealradar.shared`.<br>2. Asserts `WidgetSnapshotSubscriber` writes atomically to `group.com.dealradar.shared/widget-snapshot.json` readable by `WidgetSnapshotStore.read(from:)`.<br>3. Asserts clean pre-release bootstrap backs up an unrecognized prototype SQLite file and opens a valid v1 normalized DB without crashing. |
