# DealRadar Stage-2 Technical Design: Storage & CloudKit Sync Refactor

> **Historical technical proposal.** The [record and synchronization requirements](product/Records.md) govern device authority, backend selection and recovery. This proposal does not select the current product architecture.

- **Scope**: `DealRadarCore` (SQLite persistence, domain models, conflict resolution, deduplication) and `DealRadarSync` (`CKSyncEngine` coordinator, record codecs, attachment lifecycle)
- **Target Platforms**: macOS 26+, iOS 26+ (Swift 6.2)

---

## 1. Executive Summary & Current Architecture Audit

Stage 1 delivered an end-to-end local SQLite store (`DatabaseService`, Schema v5) and a private-database `CKSyncEngine` bridge (`CloudKitSyncCoordinator`, `DealRecordCodec`, `RemoteInboxCodec`, `SyncMergeService`) between Mac and iPhone. While functional for initial prototyping, an audit of the current codebase reveals six structural issues that will cause data drift, sync regressions, performance bottlenecks, and privacy exposure as the dataset grows:

| Area | Current Implementation Defect | Impact |
| :--- | :--- | :--- |
| **Storage Dual-Write** | `deals` stores 18 mirrored relational columns **plus** a full JSON `payload BLOB`. Every read (`loadAllDealsSync`, `queryDeals`, `loadDirtyDeals`) decodes `payload BLOB`. Child tables (`deal_action_entries`, `deal_progress_entries`, `deal_campaign_cycles`) are write-only mirrors wiped and re-inserted on every `upsertDealSync`. | Write amplification, silent drift between JSON and relational columns, full `[DealItem]` in-memory scans on UI updates, and silent row loss (`try? decoder.decode`) on schema evolution. |
| **Dual State Machine** | `DealStatus` (`unused`, `used`, `ignored`, `expired`) and `CampaignStage` (`pendingEnrollment`, `inProgress`, `awaitingPayout`, `completed`) coexist independently on `DealItem`. | Impossible state combinations (e.g., `status == .used` with `stage == .inProgress`), ad-hoc reconciliation in `isDone` and `SyncMergeService`, and `status = .expired` writes fighting sync. |
| **Clock-Skewed LWW Sync** | `SyncMergeService` uses raw wall-clock `Date()` (`updatedAt`) at record granularity. `mergeCampaign` also hardcodes `primaryIsNewer: true` (line 76), making its fallback branch dead code. | Skewed Mac/iPhone clocks drop newer edits; concurrent edits to disjoint fields (e.g., Mac edits `expireTime`, iPhone marks `.used`) clobber each other; deleted progress entries cannot be tombstoned. |
| **Post-Sync Duplicates** | `DeduplicationService` runs only at local ingestion. If Mac ingests an SMS (`UUID-A`) and iPhone shares the same offer offline (`UUID-B`), both upload separate `CKRecord`s. | Both devices retain duplicate cards permanently because `CloudKitSyncCoordinator` only merges identical UUIDs. |
| **Plaintext CloudKit & Asset Re-upload Bug** | `DealRecordCodec` and `RemoteInboxCodec` store `payloadJSON` (`rawText`, `ocrText`, coupon codes, passphrases) in unencrypted `record[...]` fields. Furthermore, `encodeSystemFields` does **not** persist custom fields, so `record["imageManifestJSON"]` is always `nil` on `makeBaseRecord`—causing `imageAssets` to be re-uploaded on **every** save. | Sensitive personal financial SMS/codes are unencrypted on CloudKit servers; redundant `CKAsset` uploads waste bandwidth and iCloud quota; staging temp files leak; `RemoteInboxTask` outbound queue is memory-only (`_pendingOutboundInboxTasks`) and lost on crash. |
| **Unbounded Attachment Disk Growth** | `imageFilePaths` stores raw machine-specific absolute paths; downloaded assets are copied into `Attachments/` with no reference counting or garbage collection. | Orphaned screenshots accumulate indefinitely on macOS and iOS. |

### Target Stage-2 Architecture

```mermaid
flowchart TB
    subgraph UI["macOS & iOS UI / Widgets"]
        Views["SwiftUI Views & ViewModels"]
    end

    subgraph Storage["DealRadarCore — Reactive Normalized Storage (GRDB.swift)"]
        Obs["ValueObservation Queries\n(SQL-pushed filters, FTS5, GROUP BY counts)"]
        Repo["DealRepository & OutboxStore"]
        SQLite[("SQLite WAL\nNormalized Tables + FTS5\n(No payload BLOB)")]
        AttStore["Content-Addressed AttachmentStore\n(SHA-256 + Ref-Count GC)"]
    end

    subgraph Sync["DealRadarSync — Convergent Encrypted Sync"]
        HLC["Hybrid Logical Clock (HLC)\n+ Per-Field CRDT Merger"]
        Dedup["Post-Sync Semantic Deduplicator\n(Canonical Winner + Redirect Tombstone)"]
        Coord["CloudKitSyncCoordinator\n(CKSyncEngine + Durable Outbox)"]
        Codec["DealRecordCodec v2\n(record.encryptedValues + Manifest Diff)"]
    end

    CK[("iCloud Private DB\nDealRadarZone")]

    Views <--> Obs
    Views --> Repo
    Obs --> SQLite
    Repo --> SQLite
    Repo --> AttStore
    Repo <--> Coord
    Coord <--> HLC
    Coord <--> Dedup
    Coord --> Codec
    Codec <--> CK
    Codec --> AttStore
```

---

## 2. Normalized Relational Schema & Reactive Storage Layer

### 2.1 Relational Data Model (Eliminating `payload BLOB`)

All domain fields move into first-class relational columns and normalized child tables. `deals.payload` is removed in Schema v7 after non-destructive backfill in v6.

```mermaid
erDiagram
    deals ||--o| campaign_rules : "has (when offer_kind='campaign')"
    deals ||--o{ campaign_tiers : "has"
    deals ||--o{ campaign_cycles : "archives"
    deals ||--o{ progress_entries : "tracks"
    deals ||--o{ action_entries : "exposes"
    deals ||--o{ associated_sources : "provenance"
    deals ||--o{ deal_attachments : "references"
    deals ||--o| deal_sync_state : "sync metadata"
    deals ||--o{ deal_links : "links campaign -> reward"
    attachments ||--o{ deal_attachments : "ref-counted by"
    attachments ||--o{ action_entries : "optional QR/image"
    attachments ||--o{ outbox_task_attachments : "ref-counted by"
    outbox_tasks ||--o{ outbox_task_attachments : "attaches"
```

### 2.2 Concrete SQLite DDL (Schema v6+)

```sql
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;

-- 1. Core Deals Table (single source of truth; no JSON payload BLOB)
CREATE TABLE deals (
    id                  TEXT PRIMARY KEY,              -- UUID string (uppercase canonical)
    offer_kind          TEXT NOT NULL CHECK (offer_kind IN ('reward', 'campaign')),
    domain              TEXT NOT NULL CHECK (domain IN ('bank', 'card_network', 'payment', 'airline')),
    issuer_name         TEXT NOT NULL,
    title               TEXT NOT NULL,
    benefit_summary     TEXT NOT NULL DEFAULT '',
    conditions_json     TEXT NOT NULL DEFAULT '[]',    -- JSON array of short strings
    start_time          REAL,                          -- Unix epoch seconds
    expire_time         REAL,                          -- Unix epoch seconds
    raw_time_text       TEXT NOT NULL DEFAULT '',
    lifecycle_state     TEXT NOT NULL,                 -- Unified state (Section 3)
    lifecycle_changed_at REAL,                         -- Timestamp of redemption/completion
    restore_epoch       INTEGER NOT NULL DEFAULT 0,    -- Incremented on explicit user un-redeem
    confidence          REAL NOT NULL DEFAULT 0.85,
    needs_review        INTEGER NOT NULL DEFAULT 0,
    ai_reason           TEXT NOT NULL DEFAULT '',
    is_read             INTEGER NOT NULL DEFAULT 0,
    user_edited         INTEGER NOT NULL DEFAULT 0,
    source_kind         TEXT NOT NULL DEFAULT 'messages',
    sender              TEXT NOT NULL DEFAULT '',
    source_message_id   TEXT,
    content_hash        TEXT NOT NULL DEFAULT '',
    raw_text            TEXT NOT NULL DEFAULT '',
    ocr_text            TEXT NOT NULL DEFAULT '',
    parent_deal_id      TEXT REFERENCES deals(id) ON DELETE SET NULL,
    discovered_at       REAL NOT NULL,
    -- HLC & Tombstone / Redirect Metadata
    hlc_timestamp       TEXT NOT NULL,                 -- Lexicographic HLC (Section 4.1)
    is_deleted          INTEGER NOT NULL DEFAULT 0,
    deleted_at          REAL,
    merged_into_id      TEXT REFERENCES deals(id) ON DELETE SET NULL, -- Redirect tombstone (Section 5)
    CHECK (
        (offer_kind = 'reward'   AND lifecycle_state IN ('available', 'redeemed', 'ignored')) OR
        (offer_kind = 'campaign' AND lifecycle_state IN ('pending_enrollment', 'in_progress', 'awaiting_payout', 'completed', 'ignored'))
    )
);

-- 2. Campaign Rules (1:0..1 with deals)
CREATE TABLE campaign_rules (
    deal_id             TEXT PRIMARY KEY REFERENCES deals(id) ON DELETE CASCADE,
    recurrence          TEXT NOT NULL CHECK (recurrence IN ('one_time', 'daily', 'weekly', 'monthly')),
    recurrence_note     TEXT NOT NULL DEFAULT '',
    progress_unit       TEXT NOT NULL CHECK (progress_unit IN ('cny', 'usd', 'count', 'points', 'checklist')),
    target_value        REAL NOT NULL DEFAULT 0,
    current_value       REAL NOT NULL DEFAULT 0,       -- Cached active-cycle aggregate
    active_period_key   TEXT NOT NULL DEFAULT 'once',
    reward_description  TEXT NOT NULL DEFAULT '',
    payout_timing       TEXT NOT NULL DEFAULT '',
    expected_payout_at  REAL,
    hlc_timestamp       TEXT NOT NULL
);

-- 3. Campaign Tiers (1:N with campaign_rules)
CREATE TABLE campaign_tiers (
    id                  TEXT PRIMARY KEY,
    deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    target_value        REAL NOT NULL,
    reward_description  TEXT NOT NULL,
    sort_order          INTEGER NOT NULL DEFAULT 0,
    is_deleted          INTEGER NOT NULL DEFAULT 0,
    hlc_timestamp       TEXT NOT NULL
);

-- 4. Campaign Cycles Ledger (append-only + enrichable earnings)
CREATE TABLE campaign_cycles (
    id                  TEXT PRIMARY KEY,
    deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    period_key          TEXT NOT NULL,
    completed_at        REAL NOT NULL,
    final_value         REAL NOT NULL,
    target_value        REAL NOT NULL,
    stage_at_close      TEXT NOT NULL,
    earned_value_cny    REAL,
    earned_summary      TEXT NOT NULL DEFAULT '',
    note                TEXT NOT NULL DEFAULT '',
    is_deleted          INTEGER NOT NULL DEFAULT 0,
    hlc_timestamp       TEXT NOT NULL,
    UNIQUE(deal_id, period_key)
);

-- 5. Progress Entries Ledger (cycle-scoped, append-only with soft-delete)
CREATE TABLE progress_entries (
    id                  TEXT PRIMARY KEY,
    deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    period_key          TEXT NOT NULL DEFAULT 'once',
    timestamp           REAL NOT NULL,
    value_after         REAL NOT NULL,
    delta               REAL,
    note                TEXT NOT NULL DEFAULT '',
    source_label        TEXT NOT NULL DEFAULT '',
    is_deleted          INTEGER NOT NULL DEFAULT 0,
    hlc_timestamp       TEXT NOT NULL
);

-- 6. Action Entries (codes, passphrases, links, QR, steps)
CREATE TABLE action_entries (
    id                  TEXT PRIMARY KEY,
    deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    kind                TEXT NOT NULL CHECK (kind IN ('couponCode', 'passphrase', 'link', 'qrCode', 'steps')),
    label               TEXT NOT NULL,
    value               TEXT NOT NULL,
    normalized_key      TEXT NOT NULL,                 -- "<kind>::<lowercased_trimmed_value>"
    is_short_url        INTEGER NOT NULL DEFAULT 0,
    verified_in_source  INTEGER NOT NULL DEFAULT 1,
    attachment_sha256   TEXT REFERENCES attachments(sha256) ON DELETE SET NULL,
    is_deleted          INTEGER NOT NULL DEFAULT 0,
    hlc_timestamp       TEXT NOT NULL
);

-- 7. Associated Sources (provenance for merged SMS/paste/image captures)
CREATE TABLE associated_sources (
    id                  TEXT PRIMARY KEY,
    deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    source_kind         TEXT NOT NULL,
    sender              TEXT NOT NULL DEFAULT '',
    source_message_id   TEXT,
    content_hash        TEXT NOT NULL DEFAULT '',
    raw_text            TEXT NOT NULL DEFAULT '',
    received_at         REAL NOT NULL,
    hlc_timestamp       TEXT NOT NULL
);

-- 8. Campaign <-> Reward Links (replaces JSON linkedRewardDealIDs)
CREATE TABLE deal_links (
    campaign_deal_id    TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    reward_deal_id      TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    created_at          REAL NOT NULL,
    hlc_timestamp       TEXT NOT NULL,
    PRIMARY KEY (campaign_deal_id, reward_deal_id)
);

-- 9. Content-Addressed Attachments (ref-counted via join tables)
CREATE TABLE attachments (
    sha256              TEXT PRIMARY KEY,              -- Full 64-char hex digest of compressed bytes
    file_ext            TEXT NOT NULL DEFAULT 'jpg',   -- Stored at Attachments/<sha256>.<ext>
    byte_size           INTEGER NOT NULL,
    pixel_width         INTEGER,
    pixel_height        INTEGER,
    created_at          REAL NOT NULL,
    last_accessed_at    REAL NOT NULL,
    ck_uploaded_at      REAL                           -- Non-null once confirmed in CloudKit
);

CREATE TABLE deal_attachments (
    deal_id             TEXT NOT NULL REFERENCES deals(id) ON DELETE CASCADE,
    attachment_sha256   TEXT NOT NULL REFERENCES attachments(sha256) ON DELETE RESTRICT,
    sort_order          INTEGER NOT NULL DEFAULT 0,
    is_deleted          INTEGER NOT NULL DEFAULT 0,
    hlc_timestamp       TEXT NOT NULL,
    PRIMARY KEY (deal_id, attachment_sha256)
);

-- 10. Durable Outbox Tasks (replaces in-memory _pendingOutboundInboxTasks)
CREATE TABLE outbox_tasks (
    id                  TEXT PRIMARY KEY,
    task_kind           TEXT NOT NULL CHECK (task_kind IN ('remote_inbox_upload', 'remote_inbox_delete')),
    intent              TEXT NOT NULL,                 -- 'importDeal' | 'updateProgress'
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

-- 11. Per-Deal Sync Metadata & Field-Level HLC Clocks
CREATE TABLE deal_sync_state (
    deal_id                 TEXT PRIMARY KEY REFERENCES deals(id) ON DELETE CASCADE,
    sync_dirty              INTEGER NOT NULL DEFAULT 1,
    ck_system_fields        BLOB,
    last_synced_manifest    TEXT,                      -- JSON sorted array of synced attachment sha256s
    field_clocks_json       TEXT NOT NULL DEFAULT '{}',-- Map<FieldGroup, HLCTimestamp> (Section 4.2)
    dedup_checked_hlc       TEXT                       -- Watermark for post-sync dedup (Section 5)
);

-- 12. FTS5 Trigram Index (maintained inside repository write transactions)
CREATE VIRTUAL TABLE deals_fts USING fts5(
    deal_id UNINDEXED,
    issuer_name,
    title,
    benefit_summary,
    raw_text,
    ocr_text,
    action_values,
    tokenize='trigram'
);

-- Core Indexes
CREATE INDEX idx_deals_active_list     ON deals(is_deleted, offer_kind, lifecycle_state, expire_time, discovered_at DESC);
CREATE INDEX idx_deals_domain_issuer   ON deals(is_deleted, domain, issuer_name, lifecycle_state);
CREATE INDEX idx_deals_source_msg      ON deals(source_message_id) WHERE source_message_id IS NOT NULL;
CREATE INDEX idx_deals_content_hash    ON deals(content_hash) WHERE content_hash != '';
CREATE INDEX idx_deals_merged_into     ON deals(merged_into_id) WHERE merged_into_id IS NOT NULL;
CREATE INDEX idx_sync_dirty            ON deal_sync_state(sync_dirty) WHERE sync_dirty = 1;
CREATE INDEX idx_action_entries_deal   ON action_entries(deal_id, is_deleted);
CREATE INDEX idx_action_entries_key    ON action_entries(normalized_key) WHERE is_deleted = 0;
CREATE INDEX idx_progress_deal_period  ON progress_entries(deal_id, period_key, timestamp DESC) WHERE is_deleted = 0;
CREATE INDEX idx_cycles_deal           ON campaign_cycles(deal_id, completed_at DESC) WHERE is_deleted = 0;
CREATE INDEX idx_sources_msg           ON associated_sources(source_message_id) WHERE source_message_id IS NOT NULL;
CREATE INDEX idx_outbox_state          ON outbox_tasks(state, created_at ASC);
```

### 2.3 GRDB.swift Adoption & Reactive SQL-Pushed Queries

Replacing raw `sqlite3_*` C calls and the single serial `DispatchQueue` with **GRDB.swift** (`DatabasePool`) provides:

1. **Concurrent WAL Reads + Serialized Writes**: `DatabasePool` allows multiple UI views, WidgetKit extensions, and background search tasks to read concurrently without blocking on a sync write transaction.
2. **Type-Safe `DatabaseMigrator`**: Replaces ad-hoc `ensureColumnExists` and `kv_store["schema_version"]` with deterministic, transaction-wrapped migrations (`v6_normalized_schema`, `v7_drop_legacy_payload`).
3. **Reactive `ValueObservation` (Replacing Full In-Memory `[DealItem]` Arrays)**:
   - Currently, the app loads every non-deleted deal into memory via `loadAllDeals()` and filters/sorts/groups in Swift.
   - Under GRDB, each UI surface subscribes to a minimal SQL projection that automatically re-emits only when affected tables mutate:

```swift
/// Lightweight list-row projection: avoids loading raw_text, ocr_text, or full progress histories.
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
    public let isRead: Bool
    public let userEdited: Bool
    // Joined from campaign_rules (NULL for rewards)
    public let currentValue: Double?
    public let targetValue: Double?
    public let progressUnit: ProgressUnit?
    public let recurrence: CampaignRecurrence?
}
```

- **Sidebar Issuer Counts (`DynamicIssuerTab`)**: Computed directly in SQL via `GROUP BY domain, issuer_name` with conditional `SUM(CASE WHEN ... THEN 1 ELSE 0 END)`—zero Swift-side deserialization.
- **FTS5 + Filter Composition**: `deals_fts MATCH ?` joins directly against `deals` in a single query (`JOIN deals_fts ON deals_fts.deal_id = deals.id WHERE deals.is_deleted = 0 AND ... ORDER BY ... LIMIT ? OFFSET ?`), eliminating the two-step `searchDealIDs()` + in-memory `Set<UUID>` filter.
- **Detail View Hydration**: Only when a user opens a deal detail sheet does `DealRepository.observeDealDetail(id:)` fetch `raw_text`, `ocr_text`, `action_entries`, `progress_entries`, `campaign_cycles`, `associated_sources`, and `deal_attachments`.

---

## 3. Unified Domain State Machine

### 3.1 Eliminating `DealStatus` vs `CampaignStage` Drift

Previously, a campaign carried both `status: DealStatus` and `campaign.stage: CampaignStage`, while expiration was both a stored enum case (`status = .expired`) and a computed predicate (`isExpiredOrStale(now:)`). This created three failure modes:
1. Setting `campaign.stage = .completed` without setting `status = .used` left the item in mismatched buckets.
2. Marking an item `status = .expired` on Mac at midnight triggered a sync write (`sync_dirty = 1`) that could conflict with iPhone marking the same item `.used` offline.
3. Un-ignoring or restoring a campaign had no canonical target state.

### 3.2 Target Domain Modeling

Split lifecycle strictly by `OfferKind`, and make **expiration a pure time-derived view** rather than a persisted state mutation:

```swift
public enum RewardLifecycle: String, Codable, Hashable, Sendable {
    case available = "available"
    case redeemed  = "redeemed"
    case ignored   = "ignored"
}

public enum CampaignLifecycle: String, Codable, Hashable, Sendable {
    case pendingEnrollment = "pending_enrollment"
    case inProgress        = "in_progress"
    case awaitingPayout    = "awaiting_payout"
    case completed         = "completed"
    case ignored           = "ignored"
}

public enum DealLifecycle: Hashable, Sendable {
    case reward(RewardLifecycle)
    case campaign(CampaignLifecycle)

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

### 3.3 State Transitions & Derived Expiration

```mermaid
stateDiagram-v2
    state "RewardLifecycle (offer_kind = 'reward')" as Reward {
        [*] --> available
        available --> redeemed : User redeems
        redeemed --> available : Explicit restore (restore_epoch += 1)
        available --> ignored : User ignores
        ignored --> available : User un-ignores
    }

    state "CampaignLifecycle (offer_kind = 'campaign')" as Campaign {
        [*] --> pending_enrollment
        [*] --> in_progress
        pending_enrollment --> in_progress : Enrolled
        in_progress --> awaiting_payout : Target reached
        awaiting_payout --> completed : Payout received
        in_progress --> completed : One-click complete
        completed --> in_progress : Explicit restore (restore_epoch += 1)\nor Next cycle rollover
        pending_enrollment --> ignored : User ignores
        in_progress --> ignored : User ignores
        ignored --> in_progress : User un-ignores
    }
```

**Derived Expiration Rule (SQL & Swift)**:
- A deal is considered **effectively expired** at time `now` iff `isActionable` is true AND:
  - `expire_time IS NOT NULL AND expire_time < now`, **OR**
  - `expire_time IS NULL AND user_edited = 0` AND:
    - `discovered_at < now - 45 days` (recurring campaigns), or
    - `discovered_at < now - 30 days` (rewards & one-time campaigns).
- Because expiration is derived at query time (`WHERE expire_time IS NULL OR expire_time >= :now`), **midnight clock transitions never generate synthetic sync writes or CloudKit conflicts**.
- The existing "Delete Expired Deals" action becomes a targeted SQL soft-delete (`is_deleted = 1`) over rows matching the derived expiration predicate.

---

## 4. Conflict Resolution & Convergence (HLC + CRDT Merge)

### 4.1 Hybrid Logical Clocks (HLC)

Raw `Date()` comparisons fail when Mac and iPhone clocks drift by even a few seconds (common during offline travel or NTP lag). Stage 2 introduces a deterministic **Hybrid Logical Clock** stored in `kv_store["hlc_last"]` per device:

```swift
public struct HLCTimestamp: Comparable, Codable, Hashable, Sendable {
    /// Physical wall time in milliseconds since Unix epoch (48-bit range).
    public let physicalMs: Int64
    /// Monotonic logical counter for events within the same millisecond.
    public let logical: UInt16
    /// Stable per-device identifier (8-char lowercase hex generated once in Keychain/kv_store).
    public let nodeID: String

    /// Lexicographically sortable fixed-width encoding:
    /// "<13-digit-ms>-<04x-logical>-<8-char-nodeID>"
    /// Example: "1765468800123-0001-a3f9c012"
    public var encoded: String {
        String(format: "%013lld-%04x-%@", physicalMs, logical, nodeID)
    }

    public static func < (lhs: HLCTimestamp, rhs: HLCTimestamp) -> Bool {
        if lhs.physicalMs != rhs.physicalMs { return lhs.physicalMs < rhs.physicalMs }
        if lhs.logical != rhs.logical { return lhs.logical < rhs.logical }
        return lhs.nodeID < rhs.nodeID
    }
}
```

**HLC Update Rules**:
- **Local write (`tick(nowMs:)`)**:
  - `pt = max(last.physicalMs, nowMs)`
  - `logical = (pt == last.physicalMs) ? last.logical + 1 : 0`
  - Return `(pt, logical, self.nodeID)`.
- **Remote receive (`receive(remote:, nowMs:)`)**:
  - Reject pathological future drift > 24 hours by clamping `remote.physicalMs` for local clock advancement (while preserving the remote's original HLC for tie-breaking).
  - `pt = max(last.physicalMs, remote.physicalMs, nowMs)`
  - Advance `logical` strictly past both `last.logical` and `remote.logical` whenever `pt` ties.
- **Total Order Guarantee**: Because `nodeID` is unique per device, `HLCTimestamp` forms a strict total order across all Mac and iPhone mutations—two distinct events never tie.

### 4.2 Per-Field-Group LWW Clocks

Instead of a single `updatedAt` governing all scalar fields, `deal_sync_state.field_clocks_json` tracks HLCs for cohesive **field groups**:

| Field Group Key | Governed Columns | Merge Strategy |
| :--- | :--- | :--- |
| `metadata` | `issuer_name`, `domain`, `title`, `benefit_summary`, `conditions_json` | HLC LWW (with `user_edited` preference only when migrating legacy v5 records without HLCs) |
| `schedule` | `start_time`, `expire_time`, `raw_time_text` | HLC LWW |
| `lifecycle` | `lifecycle_state`, `lifecycle_changed_at`, `restore_epoch` | **Monotonic Lattice + Restore Epoch** (below) |
| `campaign_config` | `recurrence`, `recurrence_note`, `progress_unit`, `target_value`, `reward_description`, `payout_timing`, `expected_payout_at` | HLC LWW |
| `campaign_cycle` | `active_period_key`, `current_value` | Cycle-aware lattice (below) |
| `read_flag` | `is_read` | Boolean OR (`local.isRead \|\| remote.isRead`, monotonic) |
| `tombstone` | `is_deleted`, `deleted_at`, `merged_into_id` | Tombstone / Redirect lattice (below) |

**Result**: If Mac edits `expire_time` (`schedule` group) while iPhone marks the reward `redeemed` (`lifecycle` group) offline, both edits survive the merge deterministically.

### 4.3 Domain-Specific CRDT Merge Rules

1. **Lifecycle Lattice (`lifecycle` group)**:
   - Compare `restore_epoch` first: higher `restore_epoch` always wins (an explicit user "Restore / Mark Unused" increments `restore_epoch` and records a fresh HLC).
   - If `restore_epoch` is equal:
     - **Rewards**: `redeemed` dominates `available`; `ignored` vs `available` uses HLC LWW; `redeemed` dominates `ignored`.
     - **Campaigns**: Rank `pending_enrollment (0) < in_progress (1) < awaiting_payout (2) < completed (3)`. Within the same `active_period_key`, `max(rank)` wins (monotonic forward progress). `ignored` uses HLC LWW against non-completed states.
2. **Append-Only Ledgers with Soft-Delete (`progress_entries`, `campaign_cycles`, `action_entries`, `campaign_tiers`, `deal_attachments`)**:
   - Modeled as **LWW-Element-Set** keyed by row `id` (or `(deal_id, period_key)` for `campaign_cycles`, `normalized_key` for `action_entries`):
     - Each row carries `is_deleted` and `hlc_timestamp`.
     - Merging two sets takes the union of keys; for colliding keys, the row with the higher `hlc_timestamp` wins (with special enrichment for `campaign_cycles`: if one side has `earned_value_cny != nil` and the other is `nil`, preserve the non-nil earnings unless explicitly cleared with a newer HLC).
   - **Active Cycle & `current_value` Derivation**:
     - Compare `active_period_key` lexicographically (`"2026-04" > "2026-03"`, `"2026-W15" > "2026-W14"`). The newer period key wins; any progress entries belonging to the older period key remain intact in `progress_entries` (scoped by `period_key`) and are never lost.
     - For the winning `active_period_key`, `current_value` is derived as `max(max(progress_entries.value_after for active_period_key where is_deleted = 0), stored_current_value if same period)`—eliminating the dead `primaryIsNewer` branch in Stage 1.
3. **Associated Sources (`associated_sources`) & Deal Links (`deal_links`)**:
   - Pure G-Set (Grow-only Set) deduplicated by `(source_message_id)` or `(content_hash)` or `id`.

### 4.4 Tombstone Lifecycle & Two-Phase Garbage Collection

Stage 1 purged local tombstones after 30 days (`purgeSyncedTombstones`), which has two risks: (a) the tombstone record remains in CloudKit forever, and (b) a device offline for 40 days could upload a stale edit that resurrects a purged deal.

Stage 2 solves this with **Two-Phase Tombstone GC + Zone Sync Epoch**:
1. **Phase 1 (Soft-Delete Propagation, Day 0–30)**:
   - Deleting a deal sets `is_deleted = 1, deleted_at = now, hlc_timestamp = tick()`.
   - Synced as a normal `CKRecord` update so all online devices observe the tombstone and delete local FTS/UI entries.
2. **Phase 2 (CloudKit + Local Purge, Day 30+)**:
   - Only when `is_deleted = 1 AND sync_dirty = 0 AND deleted_at < now - 30d`:
     - Enqueue `.deleteRecord(recordID)` with `CKSyncEngine` to physically remove the `CKRecord` from iCloud.
     - Upon `sentRecordZoneChanges` confirmation of deletion, physically `DELETE FROM deals WHERE id = ?` locally (cascading child rows and decrementing attachment ref counts).
   - Record `last_tombstone_purge_at` in a singleton `ZoneMeta` `CKRecord` (`zone-meta`).
3. **Long-Offline Guard**:
   - If a device comes online and its local `last_successful_sync_at < remote.last_tombstone_purge_at`, it performs a full zone reconciliation (comparing local non-dirty IDs against the remote zone's live record set) before pushing local state, preventing zombie resurrections.

---

## 5. Cross-Device Semantic Deduplication After Sync

### 5.1 The Offline Dual-Capture Scenario

Consider a user who receives a China Merchants Bank SMS on Mac at 10:00 (ingested offline as `UUID-A`) and simultaneously shares a screenshot of the same promotion from WeChat on iPhone at 10:01 (ingested offline as `UUID-B`). When both devices reconnect to CloudKit, each device downloads the other's record and holds two distinct `deals` rows representing the same offer.

### 5.2 Deterministic Canonical Winner & Redirect Tombstone Protocol

To guarantee that Mac and iPhone **independently converge to the exact same surviving UUID** without a central coordinator:

```swift
/// Strict total order selecting the canonical surviving deal when two distinct UUIDs
/// match semantically after sync. Must be pure, symmetric, and identical on macOS and iOS.
public func canonicalWinner(_ a: DealSnapshot, _ b: DealSnapshot) -> (winner: DealSnapshot, loser: DealSnapshot) {
    // 1. Prefer deals with explicit user edits or progress/cycle history.
    let aHasUserWork = a.userEdited || a.hasProgressOrCycles || a.lifecycle.isTerminalDone
    let bHasUserWork = b.userEdited || b.hasProgressOrCycles || b.lifecycle.isTerminalDone
    if aHasUserWork != bHasUserWork {
        return aHasUserWork ? (a, b) : (b, a)
    }
    // 2. Prefer earlier discovery timestamp (original capture).
    if a.discoveredAt != b.discoveredAt {
        return a.discoveredAt < b.discoveredAt ? (a, b) : (b, a)
    }
    // 3. Deterministic tie-breaker: lexicographically smallest UUID string.
    return a.id.uuidString < b.id.uuidString ? (a, b) : (b, a)
}
```

### 5.3 Convergence Flow

```mermaid
sequenceDiagram
    participant Mac
    participant CK as CloudKit (DealRadarZone)
    participant iPhone

    Note over Mac,iPhone: Both offline
    Mac->>Mac: Ingest SMS -> Deal UUID-A
    iPhone->>iPhone: Share Screenshot -> Deal UUID-B

    Mac->>CK: Upload UUID-A
    iPhone->>CK: Upload UUID-B
    CK-->>Mac: Fetch UUID-B
    CK-->>iPhone: Fetch UUID-A

    Note over Mac: Post-Sync Dedup detects<br/>UUID-A ≈ UUID-B<br/>canonicalWinner -> UUID-A
    Mac->>Mac: Merge B's sources, actions, attachments, progress -> UUID-A
    Mac->>Mac: Mark UUID-B: is_deleted=1, merged_into_id=UUID-A
    Mac->>CK: Push merged UUID-A + Redirect Tombstone UUID-B

    Note over iPhone: Even if iPhone ran dedup simultaneously,<br/>canonicalWinner ALSO picked UUID-A!
    CK-->>iPhone: Fetch UUID-A & Redirect UUID-B
    iPhone->>iPhone: Apply CRDT merge on UUID-A; confirm UUID-B redirected
```

### 5.4 Safeguards & Invariants

1. **Strict Matching Threshold**: Post-sync automatic merge only fires on **high-confidence** matches from `DeduplicationService`:
   - Exact `source_message_id` or `content_hash` match, **OR**
   - Shared verified coupon code / voucher token, **OR**
   - Same canonical `issuer_name` + `offer_kind` + title bigram Jaccard >= 0.70 + expiry window within 3 days (stricter than local ingestion's 0.55 to avoid false cross-device merges without user review).
   - Distinct non-empty coupon codes are **never** merged.
2. **Idempotent Re-Parenting**:
   - All child rows (`associated_sources`, `action_entries`, `progress_entries`, `campaign_cycles`, `deal_attachments`) from `loser` are copied/merged into `winner` using the same CRDT union rules (Section 4.3) before `loser` is marked `is_deleted = 1, merged_into_id = winner.id`.
   - `parent_deal_id` and `deal_links` pointing to `loser.id` are updated to `winner.id`.
3. **Transitive Redirects & Loop Prevention**:
   - If `C` redirects to `B` and `B` redirects to `A`, `resolveCanonicalID(id)` follows `merged_into_id` up to max depth 8 (cycle-guarded) and applies path compression (`C.merged_into_id = A`).
   - If a late remote edit arrives for a redirected `loser` UUID, `applyRemoteDeal` transparently redirects and CRDT-merges the incoming payload into `winner`, keeping `loser` as a redirect tombstone.
   - `deal_sync_state.dedup_checked_hlc` records the HLC watermark so post-sync dedup only inspects newly arrived or modified deals rather than scanning the entire database on every sync tick.

---

## 6. Privacy, Security & Attachment Lifecycle Hardening

### 6.1 Migrating Sensitive Fields to `CKRecord.encryptedValues`

Apple's CloudKit `record.encryptedValues` encrypts field values on-device before upload using keys derived from the user's iCloud Keychain / Account Security, ensuring Apple servers cannot read plaintext SMS content, coupon codes, or OCR transcripts.

Because `CKSyncEngine` synchronizes `DealRadarZone` via opaque server change tokens (`fetchRecordZoneChanges`) rather than server-side `CKQuery` predicates, **moving user content into `encryptedValues` has zero impact on sync functionality**.

#### CloudKit `DealRecord` v2 Field Classification

| Field Name | Storage Location | Type | Purpose |
| :--- | :--- | :--- | :--- |
| `schemaVersion` | `record[...]` (plaintext) | `Int64` (`2`) | Codec version routing |
| `hlcTimestamp` | `record[...]` (plaintext) | `String` | Diagnostics & sync ordering |
| `isDeleted` | `record[...]` (plaintext) | `Int64` (`0`/`1`) | Fast tombstone detection |
| `deletedAt` | `record[...]` (plaintext) | `Date?` | Tombstone GC eligibility |
| `mergedIntoID` | `record[...]` (plaintext) | `String?` | Redirect tombstone pointer |
| `offerKind` | `record[...]` (plaintext) | `String` | Minimal structural routing |
| `dealPayload` | `record.encryptedValues[...]` | `Data` (compressed JSON) | Encrypted core deal scalars (`issuerName`, `title`, `benefitSummary`, `conditions`, `rawText`, `ocrText`, `sender`, `lifecycleState`, `restoreEpoch`, `fieldClocks`, `campaignRules`, `tiers`) |
| `ledgersPayload` | `record.encryptedValues[...]` | `Data` (compressed JSON) | Encrypted `actionEntries` (codes/passphrases/links), `progressEntries`, `campaignCycles`, `associatedSources`, `dealLinks` |
| `assetManifest` | `record.encryptedValues[...]` | `Data` (JSON `[String]`) | Encrypted list of attachment SHA-256 keys |
| `imageAssets` | `record[...]` (`[CKAsset]`) | `[CKAsset]` | CloudKit automatically encrypts `CKAsset` file contents at rest with per-asset keys stored in the record |

#### CloudKit `RemoteInboxTask` v2 Field Classification

- Plaintext: `schemaVersion`, `createdAt`, `state`, `intent`.
- Encrypted (`record.encryptedValues`): `rawText`, `sourceNote`, `targetCampaignID`, `imageKeys`.
- Assets: `imageAssets` (`[CKAsset]`).

**Note on `encryptedValues` Size Limits**: Each `CKRecord` has a 1 MB limit for non-asset fields. Compressing `dealPayload` and `ledgersPayload` with `LZFSE` (`NSData.compressed(using: .lzfse)`) keeps typical deals under 4 KB. If a long-running campaign's `progressEntries` + `associatedSources` ever exceeds 256 KB compressed, overflow is spilled into a `CKAsset` (`overflowLedgerAsset`) transparently.

### 6.2 Attachment Lifecycle, Fixing the Re-Upload Bug & Cross-Device GC

#### Fixing the Stage-1 Asset Re-Upload Bug
In Stage 1 (`DealRecordCodec.swift:105`), `record["imageManifestJSON"]` was read from a `CKRecord` reconstructed via `encodeSystemFields`, which strips all custom fields—so `previousManifest` was always `nil`, causing `imageAssets` to re-upload on every save.

**Stage-2 Fix**:
1. Persist `deal_sync_state.last_synced_manifest` (canonical JSON array of SHA-256 keys) in SQLite when `sentRecordZoneChanges` confirms a record save.
2. During `DealRecordCodec.encode`, compare `currentManifest` against `last_synced_manifest`:
   - If equal: **do not set** `record["imageAssets"]` or `record.encryptedValues["assetManifest"]` on the `CKRecord` (CloudKit preserves existing server values for untouched keys!).
   - If different: stage only the compressed files from `Attachments/<sha256>.<ext>` (already compressed at ingest time—no redundant ImageIO re-compression!), attach `CKAsset`s, and update `last_synced_manifest` on save confirmation.

#### Content-Addressed Storage & Ref-Counted GC
1. **Ingest-Time Normalization**: Whenever an image enters DealRadar (Mac paste, iOS Share Extension, or CloudKit download), `AttachmentStore.store(imageData:)` compresses it once via ImageIO (max 1600px, JPEG 0.78), computes `SHA-256`, writes atomically to `Attachments/<sha256>.jpg`, and upserts into `attachments`.
2. **Portable References**: Database rows (`deal_attachments`, `action_entries.attachment_sha256`, `outbox_task_attachments`) store **only the `sha256` key**, never machine-specific absolute paths. `AttachmentStore.fileURL(for: sha256)` resolves the local path dynamically.
3. **Garbage Collection (Local & Staging)**:
   - **Staging Cleanup**: Delete temporary staging files (if any) immediately upon `sentRecordZoneChanges` (success or permanent failure). Better yet, point `CKAsset(fileURL:)` directly at the immutable content-addressed file in `Attachments/<sha256>.jpg`—eliminating the staging directory entirely!
   - **Orphan Sweeper**: Runs on app launch (throttled to once per 24h) and after tombstone purge:
     ```sql
     SELECT sha256, file_ext FROM attachments
     WHERE sha256 NOT IN (SELECT attachment_sha256 FROM deal_attachments WHERE is_deleted = 0)
       AND sha256 NOT IN (SELECT attachment_sha256 FROM action_entries WHERE attachment_sha256 IS NOT NULL AND is_deleted = 0)
       AND sha256 NOT IN (SELECT attachment_sha256 FROM outbox_task_attachments)
       AND last_accessed_at < :graceCutoff; -- 24h grace window for in-flight operations
     ```
     Deletes matching files from `Attachments/` and removes their rows from `attachments`.
4. **Durable Outbox for `RemoteInboxTask`**:
   - Replacing `_pendingOutboundInboxTasks` in memory with `outbox_tasks` + `outbox_task_attachments` ensures iPhone shares survive app suspension/termination, retry cleanly on next launch, and release their attachment ref-counts once Mac confirms processing and the CloudKit task record is deleted.

---

## 7. Non-Destructive Migration Plan (Schema v5 -> v7)

### 7.1 Migration Phases

```mermaid
flowchart LR
    V5["Schema v5\n(deals.payload BLOB +\nmirrored columns)"]
    Backup["Pre-Migration Backup\ndealradar.v5.bak.sqlite"]
    V6["Schema v6\n(Normalized tables created +\nbackfilled from v5 payload;\nlegacy payload retained)"]
    Verify["Parity Verification\n(Row counts + sample diff)"]
    V7["Schema v7\n(Drop payload BLOB +\nlegacy mirror tables;\nCK Record v2 encryptedValues)"]

    V5 --> Backup --> V6 --> Verify --> V7
```

### 7.2 Step-by-Step Execution

#### Step 0: Pre-Migration Atomic Backup
Before running the v6 migration, copy `dealradar.sqlite` using SQLite's online backup API (`sqlite3_backup_init` / GRDB `backup(to:)`) to `dealradar.v5.bak.sqlite` in the same Application Support directory. Keep the backup for 14 days (or until v7 stabilizes) so any unexpected migration failure can be recovered without data loss.

#### Step 1: Schema v6 — Additive Normalized Tables & Transactional Backfill
Executed inside a single GRDB `DatabaseMigrator` transaction (`v6_normalized_storage`):
1. Create all new normalized tables (`deals_v2`, `campaign_rules`, `campaign_tiers`, `campaign_cycles`, `progress_entries`, `action_entries`, `associated_sources`, `deal_links`, `attachments`, `deal_attachments`, `outbox_tasks`, `outbox_task_attachments`, `deal_sync_state`) and rebuild `deals_fts` with the `ocr_text` column.
2. Generate and persist a stable 8-char `device_node_id` in `kv_store`.
3. Stream every row from legacy `deals` (including soft-deleted tombstones `is_deleted = 1`):
   - Decode `payload BLOB` into legacy `DealItemV5`.
   - Map `(offerKind, status, campaign?.stage)` -> unified `lifecycle_state`:
     - `reward`: `.used` -> `redeemed`, `.ignored` -> `ignored`, `.unused`/`.expired` -> `available` (with `expire_time` preserved; if `status == .expired` and `expire_time == nil`, set `expire_time = discovered_at + 30d` so it stays in the derived expired bucket!).
     - `campaign`: `.ignored` -> `ignored`; `.used` or `stage == .completed` -> `completed`; otherwise map `pendingEnrollment` / `inProgress` / `awaitingPayout` directly.
   - Synthesize initial `hlc_timestamp` from `Int64(deal.updatedAt.timeIntervalSince1970 * 1000)` + `logical = 0` + `device_node_id`, and seed `field_clocks_json` with this baseline HLC for all field groups.
   - Migrate `imageFilePaths` & `actionEntries.imagePath`:
     - If the local file exists, hash/store via `AttachmentStore` into `Attachments/<sha256>.<ext>` and insert into `attachments` + `deal_attachments`.
     - If the file is missing (broken legacy path), log a warning and skip without aborting migration.
   - Insert child rows into `campaign_rules`, `campaign_tiers`, `campaign_cycles`, `progress_entries`, `action_entries`, `associated_sources`, `deal_links`.
   - Preserve `ck_system_fields` and `sync_dirty` into `deal_sync_state` (with `last_synced_manifest = NULL` so the next sync cleanly reconciles encrypted v2 records).
4. Rename `deals` -> `deals_legacy_v5` and `deals_v2` -> `deals` (keeping `deals_legacy_v5` read-only for rollback safety during the v6 release window).
5. Run an in-transaction parity check: `COUNT(*) FROM deals == COUNT(*) FROM deals_legacy_v5` (minus any undecodable corrupt rows logged to `migration_warnings`).

#### Step 2: Dual-Version CloudKit Compatibility Window (Record v1 <-> v2)
Because a user may update Mac before iPhone (or vice versa):
- `DealRecordCodec.decode` supports **both** `schemaVersion == 1` (legacy plaintext `payloadJSON`) and `schemaVersion == 2` (`encryptedValues["dealPayload"]` + `encryptedValues["ledgersPayload"]`).
- When a v2 device decodes a v1 record, it converts it to the unified model in memory, merges via HLC/CRDT, and—once all devices are upgraded or on the next local edit—re-uploads as v2 (clearing legacy plaintext `payloadJSON = nil` so plaintext data is removed from CloudKit).
- `RemoteInboxCodec` similarly supports decoding v1 plaintext tasks while encoding v2 encrypted tasks.

#### Step 3: Schema v7 — Cleanup & Compaction
In the subsequent minor release after v6 has been verified across Mac & iOS:
1. `DROP TABLE IF EXISTS deals_legacy_v5;` and legacy mirror tables (`deal_action_entries`, `deal_progress_entries`, `deal_campaign_cycles`).
2. Remove `dealradar.v5.bak.sqlite` if older than 14 days.
3. Run `PRAGMA incremental_vacuum;` (or `VACUUM;`) to reclaim disk space freed by removing `payload BLOB`s.

---

## 8. Verification & Test Plan

Before cutting over `DealRadarCore` and `DealRadarSync`, the following automated test suites must pass in `Tests/DealRadarTests`:

| Test Suite | Coverage |
| :--- | :--- |
| **`HLCTests`** | Monotonic `tick()`, `receive()` with local/remote clock skew (including >24h future-clock clamp), strict total ordering, lexicographic string sort equivalence. |
| **`CRDTConvergenceTests`** | Property-based tests verifying **commutativity** (`merge(a, b) == merge(b, a)`), **associativity**, and **idempotency** across: disjoint field-group edits, monotonic redemption vs explicit `restore_epoch` restore, progress entry soft-delete, multi-cycle rollover (`2026-03` vs `2026-04`), and tombstone vs resurrection. |
| **`CrossDeviceDedupTests`** | Simulated offline dual-capture (Mac SMS `UUID-A`, iPhone Share `UUID-B`): verifies both devices independently pick the same `canonicalWinner`, emit identical redirect tombstones, re-parent child rows without duplication, and resolve transitive redirects (`C -> B -> A`). |
| **`SchemaMigrationV5ToV6Tests`** | Fixture SQLite v5 databases containing rewards, multi-tier recurring campaigns, completed cycles, soft-deleted tombstones, expired undated deals, and missing image paths: verifies 100% lossless backfill, unified `lifecycle_state` mapping, and FTS5 parity. |
| **`EncryptedCodecAndAssetTests`** | Round-trip `DealRecordCodec` v2 & `RemoteInboxCodec` v2 asserting sensitive fields reside exclusively in `encryptedValues`, v1 backward-decode compatibility, zero `imageAssets` re-upload when `last_synced_manifest` matches, and `AttachmentStore` orphan GC ref-counting. |
| **`DurableOutboxTests`** | Enqueue `RemoteInboxTask`, tear down and recreate `CloudKitSyncCoordinator` + `DatabasePool`, verify task and attachment references persist and complete upload on restart. |
