# Rewards Filter — Architecture Specification

**v1 Specification · 2026-12-16** · [AI Recognition Pipeline](AI_ARCHITECTURE.md) · [Product Requirements](PRD.md)

Rewards Filter is a local-first personal application for macOS and iOS (one Mac and at most one paired iPhone). This specification defines the v1 Swift 6 architecture across module boundaries, SQLite storage, domain invariants, Mac acquisition and local AI execution, in-app search and deduplication recall, CloudKit sync, local snapshot backups, and focused v1 UI binding.

Companion [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md) defines the `Qwen3.5-4B-8bit` inference contracts, schemas, link-safety gating, optional one-time backfill API override, and evaluation benchmarks.

---

## 1. System Overview & Architectural Boundaries

Rewards Filter separates **Mac-side acquisition and reasoning** from a **shared offline-first domain kernel** powering both macOS and iPhone.

```text
                    Mac (DealRadar + DealRadarMacEngine)
  ┌─────────────────────────────────────────────────────────────────────┐
  │ Messages (chat.db) ───┐                                             │
  │ wx-db (future port)───┼─► SourceAdapter ─► sources (dual-lane queue)│
  │ LinkMeta / Import ────┘         │                                   │
  │                                 ▼                                   │
  │     DealRadarAI (resident Qwen3.5-4B-8bit via oMLX; optional fast   │
  │     OpenAI-compatible remote API override for one-time backfill)    │
  │     Discover · FactGate -> FactRead · LinkSafety · Match · Fit      │
  │     Planning (opt-in) · Summarize (on-demand)                       │
  │                                 │                                   │
  │                                 ▼                                   │
  │  AirlineMileage ───► EvidenceGuard ──► Domain Repositories (WAL)    │
  │  (API only, Keychain)                       │                       │
  └─────────────────────────────────────────────┼───────────────────────┘
                                                ▼
                     ┌──────────────────────────────────────┐
                     │  DealRadarCore (macOS + iOS shared)  │
                     │  SQLite (5 synced + 2 local = 7 tbl) │
                     │  Repositories · Fit · LocalSearch    │
                     │  3-Trigger NotificationReconciler    │
                     └──────────────────┬───────────────────┘
                                        │
                    CloudKitSyncEngine (native CKSyncEngine)
                    Private DB custom zone (RewardsFilterZone) | Off
                                        │
                                        ▼
                       iPhone (DealRadarIOS -> DealRadarCore)
                      Offline browse · LocalSearch · actions · reminders
```

### Core Architectural Choices

| Dimension | Specification |
|---|---|
| **Device roles** | Mac owns source acquisition, local AI inference, flat offer evidence consolidation, airline API balance refresh, planning, and local SQLite snapshot backups. iPhone is an offline-first companion for browsing, in-app search, manual actions (including offline photo attachments), and local reminders. |
| **Compile-time isolation** | `DealRadarIOS` links only `DealRadarCore`. Zero AI, source-reader, or WebKit-capture code enters the iOS binary. |
| **AI runtime** | Ongoing live inference runs on one externally managed resident `Qwen3.5-4B-8bit` model served via local oMLX (`127.0.0.1`). For the **one-time initial full history scan**, the user may optionally configure a fast remote OpenAI-compatible HTTP endpoint (stored temporarily in Keychain with higher backfill concurrency) executing the exact same prompts, schemas, and `EvidenceGuard` rules before returning to local oMLX. |
| **Auto-tracking boundaries** | **Campaign progress:** recorded automatically only from personal official notices explicitly naming a campaign (`FactRead.campaignName != nil`) as chronological progress snapshots; intermediate spend is an optional manual memo. **Airline miles:** refreshed exclusively via Mac official airline API replay. **Entitlement usage & balance:** explicit official debit and remaining-count SMS update embedded `logs_json` directly with deterministic Swift sign enforcement. **External links:** OpenGraph card preview auto-fetched at ingestion only after passing **both** a deterministic personal-token URL detector and a local AI one-time-link safety gate. **Posters:** Apple Vision decodes square `QR#` codes and full-resolution originals are preserved and referenced on synced entities. |
| **Storage & search** | **7 SQLite tables** (5 synced entity tables with synced `attachments_json`, embedded soft-deletable `logs_json`, per-field `user_field_ts_json`, `sync_dirty`, and device-local `local_revision`; plus device-local `sources` and `local_kv`). In-app search runs offline in memory via `LocalSearchEngine` (`NLTokenizer`, Pinyin, aliases, synonyms) paired with SwiftUI `.searchable(tokens:)`. *(System `CoreSpotlight` indexing defers to v1.1.)* Internal dedup/attribution recall is decoupled via `entity_keys` intersection and 5-signal ranking. |
| **Write & sync model** | Four focused domain repositories (`OfferRepository`, `WalletRepository`, `SourceRepository`, `SyncApplier`) sharing GRDB SQLite WAL write serialization, guarded by deterministic `EvidenceGuard`, uniform `scale = 2` `ScaledQuantity`, deterministic `participations.id` and `originKey` idempotency, flat offer evidence absorption (no parent-pointer chains), race-free `local_revision`-checked `sync_dirty` acks, and per-field `user_field_ts_json` LWW conflict resolution. |
| **Sync, reminders & backup** | Native **`CKSyncEngine`** over one Private Database zone (`RewardsFilterZone`) or **Off**, with lazy-cached `CKAsset` attachments. Both macOS (non-sandboxed for Full Disk Access) and iOS apps are managed as standard Xcode targets with automatic signing. Reminders use a pragmatic **3-trigger model** (wallet expiry, tracked offer enrollment/deadline, timed drop with **Q2** dual-device redundancy for `must_grab`) plus quiet hours, static primary device (**C8**), and iOS 60-cap foreground reconciliation. Backups keep **7 rolling local daily SQLite snapshots** (`dbPool.backup(to:)`) plus manual export and full-replace restore. |
| **App Groups** | None. All macOS and iOS workflows run directly inside the main app bundles (`dev.moooyo.rewardsfilter`). |

---

## 2. Package & Target Graph

The workspace contains **3 SwiftPM libraries**, **2 SwiftUI app targets** (managed via Xcode targets for automatic signing), and **1 macOS CLI evaluation runner**.

```text
Package.swift (swift-tools-version: 6.2 · macOS 26 / iOS 26 · GRDB 7)
│
├── DealRadarCore  [macOS + iOS — depends ONLY on GRDB + Apple system frameworks]
│   ├── Resources/
│   │   └── IssuerLogos/              # Bundled verified issuer artwork assets
│   ├── Domain/
│   │   ├── ValueTypes.swift          # Uniform scale=2 ScaledQuantity, CivilDate, DropSchedule, AttachmentRef, enums
│   │   ├── OfferModels.swift         # OfferRecord, OfferEntry, FitPredicate, OfferPlanningRules, OfferEvidence (with assetHash & regionBBox)
│   │   ├── ParticipationModels.swift # HoldingRecord, ParticipationRecord (deterministic scope ID), ProgressSnapshot
│   │   ├── EntitlementModels.swift   # EntitlementRecord, EntitlementBucket, AirlineMetadata, EntitlementLogEntry
│   │   ├── SourceModels.swift        # SourceRecord, SourceBlock (B1/B2), VisionCodeRegion (QR1/QR2), PendingFactItem
│   │   └── AIContracts.swift         # DiscoverCard, MatchChoice, FactReadItem(15 fields), PosterCodeAttribution, LinkSafetyDecision
│   ├── Rules/
│   │   ├── IssuerRegistry.swift      # Canonical bank/payment/merchant alias normalization & entity_keys extraction
│   │   ├── EvidenceGuard.swift       # Deterministic validation gate (campaignName != nil, category-enforced sign, no airline SMS, future cutoff clamp, originKey)
│   │   ├── EntryNormalizer.swift     # URL normalization, text+QR deduplication & primary-entry ordering
│   │   ├── FitEvaluator.swift        # Kleene 3-valued (true/false/unknown -> "待定") single-card flat-DNF eligibility engine
│   │   ├── InterestEvaluator.swift   # Dynamic evaluation of user_profile.interest_rules_json + per-offer follow_override
│   │   ├── BalanceCalculator.swift   # Progress snapshot headline selector & signed-sum shared pool balances
│   │   └── CalendarPlanner.swift     # 3-trigger occurrence expansion (wallet expiry, tracked deadline/signup, timed drop)
│   ├── Search/
│   │   └── LocalSearchEngine.swift   # Offline in-memory NLTokenizer + CFStringTransform Pinyin + alias + domain synonym scorer
│   ├── Storage/
│   │   ├── DatabaseContainer.swift   # Private GRDB DatabasePool (WAL, 7-table schema)
│   │   ├── OfferRepository.swift     # Offers CRUD, Mac-only flat merge (evidence absorption), evidence split, trash purge & Toast undo
│   │   ├── WalletRepository.swift    # Holdings, participations (deterministic ID), progress snapshots, entitlements & balance checkpoints
│   │   ├── SourceRepository.swift    # Mac sources dual-lane queue, stream cursors, deferred attachment recheck, pending_facts & dry-run diff preview
│   │   ├── SyncApplier.swift         # Topological CloudKit inbound import, scope-aware participation upsert & local_revision-guarded sync_dirty ack
│   │   └── AttachmentStore.swift     # Content-addressed attachments/<sha256>.<ext> (atomic write, lazy remote fetch & local cache)
│   ├── Sync/
│   │   ├── CloudKitSyncEngine.swift  # Native CKSyncEngine wrapper (RewardsFilterZone, per-field LWW merge, sync_dirty replay, lazy CKAsset)
│   │   └── CloudKitRecordCodec.swift # Bidirectional CKRecord mapping for 5 synced entities + Attachment CKAsset
│   ├── Notifications/
│   │   └── NotificationReconciler.swift # Stable-ID 3-trigger UNUserNotificationCenter diff (primary device, Q1/Q2, quiet hours, iOS 60-cap)
│   └── Stores/
│       └── WorkspaceStores.swift     # @MainActor @Observable stores driven by GRDB ValueObservation
│
├── DealRadarAI  [macOS only — depends on DealRadarCore domain contracts, zero DB handles]
│   ├── OMLXClient.swift              # OpenAI-compatible HTTP client (local oMLX + optional one-time backfill remote override), /v1/models check, <think> strip
│   ├── VisionPosterAnalyzer.swift    # Apple Vision square QR decoding (QR# via VNDetectBarcodesRequest)
│   ├── DiscoverCodec.swift           # Pure single-task Pass 1 UI-first 8-field Discover
│   ├── MatchCodec.swift              # Strict per-request {"match":"A"|...|"NONE"} enum codec
│   ├── FactAndExtractCodec.swift     # Unified high-recall FactGate(off) + 15-field FactRead(b512) + Fit(DNF) / Planning / Visual QR
│   ├── LinkSafetyCodec.swift         # Fast local AI one-time / personal-link gate before OpenGraph fetch
│   └── SummarizeCodec.swift          # On-demand read-only Markdown summary of an offer's raw evidence
│
├── DealRadarMacEngine  [macOS only — depends on DealRadarCore + DealRadarAI]
│   ├── Sources/
│   │   ├── SourceAdapter.swift       # Dual-cursor incremental + backfill paging contract with selectionGeneration guard
│   │   ├── MessagesAdapter.swift     # Read-only inbound chat.db reader (guid dedup, live/backfill cursors, attributedBody decode, delayed .icloud attachment retry)
│   │   ├── WxDBAdapter.swift         # Placeholder port reserved for future wx-db upstream integration
│   │   ├── LinkMetadataAdapter.swift # Deterministic personal-token URL guard + LinkSafetyCodec gate -> LPMetadataProvider / 64 KB HTTPS OG preview
│   │   └── AirlineMileage/           # Mac-only airline balance refresh (WKWebView login + URLSession JSON replay, Keychain creds)
│   ├── Processing/
│   │   ├── HardCandidateFilter.swift # Decoupled dedup/attribution recall: entity_keys intersection + <=8 full pass + 5-signal Top-8
│   │   ├── PipelineOrchestrator.swift# Coordinates same-source Discover -> FactGate/FactRead ordering, Match, Fit, Visual, LinkMeta -> EvidenceGuard
│   │   └── InferenceQueue.swift      # Actor queue: live priority ahead of backfill; concurrency 2 (local oMLX) or configurable (one-time fast API)
│   └── Backup/
│       └── SnapshotBackupManager.swift # Rolling 7-day local GRDB dbPool.backup(to:) + manual export & full-replace restore
│
├── DealRadar       [macOS App + MenuBarExtra (Xcode target)] -> DealRadarCore, DealRadarAI, DealRadarMacEngine
├── DealRadarIOS    [iPhone App (Xcode target)]               -> DealRadarCore ONLY
└── DealRadarEval   [macOS CLI Runner]                        -> DealRadarCore, DealRadarAI, DealRadarMacEngine
```

---

## 3. Data Model & Storage

Each device maintains one private GRDB `DatabasePool` with `PRAGMA journal_mode = WAL`. Synced tables omit hard SQLite `FOREIGN KEY` constraints so out-of-order CloudKit batches import directly in a single transaction; repositories enforce referential invariants and cascade cleanup, and UI queries join safely.

The database consists of **7 tables**: **5 synced entity tables** (`offers`, `holdings`, `participations`, `entitlements`, `user_profile`) and **2 device-local tables** (`sources` on Mac, `local_kv` on both). Progress snapshots and entitlement ledgers are stored directly as soft-deletable `logs_json` arrays on their parent `participations` and `entitlements` rows.

### 3.1 Core Value Types

```swift
public struct ScaledQuantity: Codable, Hashable, Sendable {
    /// Uniform fixed scale = 2 (hundredths) across all units:
    ///   1245050  (.cny)     => ¥12,450.50
    ///   350      (.points)  => 3.5 points (supports 0.5-point shared pool deductions)
    ///   150      (.percent) => 1.5% cashback
    ///   10000000 (.miles)   => 100,000 miles (Int64 holds up to 9e16 whole units)
    public static let scale: Int = 2
    public let minorUnits: Int64
    public let unit: MeasureUnit   // .cny | .usd | .hkd | .count | .points | .miles | .percent
}

public struct CivilDate: Codable, Hashable, Comparable, Sendable {
    public let year: Int           // Stored as ISO "YYYY-MM-DD" in SQLite
    public let month: Int
    public let day: Int
}

public struct DropSchedule: Codable, Hashable, Sendable {
    public let cadence: DropCadence // .daily | .weekly | .monthly | .oneTime
    public let hour: Int            // 0...23 in governing timezone
    public let minute: Int          // 0...59
    public let timezone: String     // IANA identifier, e.g. "Asia/Shanghai"
}

public struct AttachmentRef: Codable, Hashable, Sendable {
    public let sha256: String       // Content-addressed key matching AttachmentStore & CloudKit CKAsset
    public let ext: String          // Normalized file extension, e.g. "png", "jpg", "pdf"
    public let role: AttachmentRole // .poster | .manualPhoto | .credential | .document
    public let sourceId: String?    // Optional originating Mac sources.id (nil for iPhone manual photos)
    public let caption: String?
}
```

### 3.2 SQLite Schema (5 Synced + 2 Local = 7 Tables)

```sql
-- 1. [Mac local] Authorized inputs, host-assigned B#/QR# anchors, revisioning, bounded attachment retries & dual-lane status
CREATE TABLE sources (
    id                        TEXT PRIMARY KEY,
    kind                      TEXT NOT NULL,     -- messages | wx_group | wx_official | manual | poster
    stream_key                TEXT NOT NULL,     -- account/group/chat namespace for cursors & revocation
    upstream_id               TEXT,              -- stable upstream ID (message.guid for chat.db, never ROWID)
    sender_id                 TEXT,              -- optional sender identifier (placeholder for future wx-db)
    revision                  INTEGER NOT NULL DEFAULT 1, -- incremented when late/retried attachments or article body arrive
    received_at               TEXT NOT NULL,     -- ISO-8601 UTC instant
    source_timezone           TEXT NOT NULL,     -- IANA zone, e.g. Asia/Shanghai
    discover_status           TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed | skipped
    fact_status               TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed | skipped
    attachment_retry_attempts INTEGER NOT NULL DEFAULT 0,      -- bounded retry counter (0 = none needed; max 2: 30 s + next launch)
    failure_reason            TEXT,
    raw_text                  TEXT NOT NULL DEFAULT '',
    blocks_json               TEXT NOT NULL DEFAULT '[]', -- [{"id":"B1","author":"...","quoted":false,"text":"..."}]
    vision_codes_json         TEXT NOT NULL DEFAULT '[]', -- [{"id":"QR1","kind":"qr","payload":"...","bbox":[x,y,w,h]}]
    asset_hashes_json         TEXT NOT NULL DEFAULT '[]', -- ["<sha256>.png"]
    pending_facts_json        TEXT NOT NULL DEFAULT '[]', -- [PendingFactItem]: ambiguous multi-candidate explicit campaign receipts
    created_at                TEXT NOT NULL,
    updated_at                TEXT NOT NULL,
    UNIQUE(stream_key, upstream_id)
);
CREATE INDEX idx_sources_pending
    ON sources(received_at DESC)
    WHERE discover_status = 'pending' OR fact_status = 'pending';
CREATE INDEX idx_sources_pending_facts
    ON sources(received_at DESC)
    WHERE pending_facts_json != '[]';

-- 2. [Synced] Discoverable offers (flat evidence absorption, split AI fit vs. user planning, synced attachments, per-field timestamps)
CREATE TABLE offers (
    id                         TEXT PRIMARY KEY,
    -- Pass 1 UI-first 8 fields (populated by Discover)
    issuer                     TEXT NOT NULL,
    canonical_issuer           TEXT NOT NULL, -- Normalized via IssuerRegistry for indexing & grouping
    entity_keys_json           TEXT NOT NULL DEFAULT '[]', -- Normalized bank/payment/merchant keys for dedup recall
    title                      TEXT NOT NULL,
    benefit                    TEXT NOT NULL,
    category                   TEXT NOT NULL, -- task_campaign | timed_drop | direct_discount | card_apply | points_bonus
    audience                   TEXT NOT NULL, -- all | new_customer | existing_customer | invited | unknown
    cadence                    TEXT,          -- nullable, e.g. "每月2次 · 周五至日 · 1日刷新"
    deadline                   TEXT,          -- nullable civil date "2026-12-31" or "长期"
    path                       TEXT,          -- nullable concise participation summary
    -- Split AI eligibility vs. user-confirmed planning & manual eligibility override
    fit_json                   TEXT,          -- nullable FitPredicate (AI-owned -> merges strictly by ai_updated_at)
    fit_override               TEXT,          -- NULL => dynamic FitEvaluator(fit_json, holdings); else 'eligible' | 'ineligible' (user LWW)
    planning_json              TEXT,          -- nullable OfferPlanningRules (user opt-in on Track -> user_field_ts_json["planning_json"])
    -- Enrichment, synced attachments, chronological evidence timeline & user notes
    entries_json               TEXT NOT NULL DEFAULT '[]', -- [OfferEntry], deduplicated with primary action first; merged by normalized value union
    attachments_json           TEXT NOT NULL DEFAULT '[]', -- [AttachmentRef]: synced poster/photo refs for Mac & iPhone
    evidence_json              TEXT NOT NULL DEFAULT '[]', -- [OfferEvidence]: bounded raw official excerpts & community reports (<= 2 KB/note)
    user_notes                 TEXT,                       -- user's own freeform notes (never touched by AI)
    ai_summary_markdown        TEXT,                       -- optional read-only summary generated on explicit user tap
    -- Split constraints, attention & lifecycle
    split_from_ids_json        TEXT NOT NULL DEFAULT '[]', -- Offer IDs explicitly split from this offer
    split_from_source_ids_json TEXT NOT NULL DEFAULT '[]', -- Source IDs explicitly split out (never re-merged)
    source_ids_json            TEXT NOT NULL DEFAULT '[]', -- Contributing sources.id list
    follow_override            TEXT,          -- NULL => dynamic interest_rules_json; else 'following' | 'not_followed' | 'ignored'
    is_favorite                INTEGER NOT NULL DEFAULT 0,
    published_at               TEXT NOT NULL,
    deleted_at                 TEXT,          -- non-null => 30-day trash; hard-deleted on expiry/manual purge
    ck_system_fields           BLOB,          -- encoded CKRecord system fields for CKSyncEngine
    sync_dirty                 INTEGER NOT NULL DEFAULT 1, -- set to 1 in write tx, cleared only when local_revision matches ack
    local_revision             INTEGER NOT NULL DEFAULT 0, -- device-local monotonic counter (never synced)
    created_at                 TEXT NOT NULL,
    ai_updated_at              TEXT NOT NULL, -- Advanced by Mac AI enrichment only
    user_field_ts_json         TEXT NOT NULL DEFAULT '{}'  -- [fieldKey: ISO-8601 UTC]: unified AI-overwrite lock & per-field CloudKit LWW
);
CREATE INDEX idx_offers_feed ON offers(deleted_at, category, published_at DESC);
CREATE INDEX idx_offers_issuer ON offers(deleted_at, canonical_issuer);

-- 3. [Synced] Personal catalog (cards, accounts, memberships & regions)
CREATE TABLE holdings (
    id                    TEXT PRIMARY KEY,
    kind                  TEXT NOT NULL, -- card | account | membership | region
    institution           TEXT NOT NULL,
    canonical_institution TEXT NOT NULL, -- Normalized via IssuerRegistry for FitEvaluator & wallet grouping
    name                  TEXT NOT NULL,
    network               TEXT,          -- unionpay | visa | mastercard | amex | jcb
    tier                  TEXT,          -- classic | gold | platinum | infinite
    card_type             TEXT,          -- credit | debit
    last4                 TEXT,
    region                TEXT,
    metadata_json         TEXT NOT NULL DEFAULT '{}',
    active                INTEGER NOT NULL DEFAULT 1,
    ck_system_fields      BLOB,
    sync_dirty            INTEGER NOT NULL DEFAULT 1,
    local_revision        INTEGER NOT NULL DEFAULT 0,
    created_at            TEXT NOT NULL,
    updated_at            TEXT NOT NULL
);

-- 4. [Synced] Scoped participation per (offer, period, optional holding) with deterministic UUIDv5 scope ID & embedded progress snapshots
CREATE TABLE participations (
    id                 TEXT PRIMARY KEY, -- Deterministic UUIDv5 from (offer_id, period_key, COALESCE(subject_holding_id, ''))
    offer_id           TEXT NOT NULL,    -- logical ref to offers.id
    period_key         TEXT NOT NULL,    -- e.g. "2026-12", "2026-Q4", "one_time"
    subject_holding_id TEXT,             -- optional logical ref to holdings.id
    enrollment_state   TEXT NOT NULL DEFAULT 'not_enrolled', -- not_enrolled | enrolled | skipped | stopped
    tracking_enabled   INTEGER NOT NULL DEFAULT 0,           -- user opt-in for reminders & tracking list
    reminder_level     TEXT NOT NULL DEFAULT 'off',          -- off | normal | priority | must_grab (opt-in on Track)
    quota_use_ids_json TEXT NOT NULL DEFAULT '[]',           -- Set of unique use action IDs (count = array length)
    logs_json          TEXT NOT NULL DEFAULT '[]',           -- [ProgressSnapshot], soft-deletable by deletedAt
    source_ids_json    TEXT NOT NULL DEFAULT '[]',
    ck_system_fields   BLOB,
    sync_dirty         INTEGER NOT NULL DEFAULT 1,
    local_revision     INTEGER NOT NULL DEFAULT 0,
    created_at         TEXT NOT NULL,
    ai_updated_at      TEXT NOT NULL,
    user_field_ts_json TEXT NOT NULL DEFAULT '{}'            -- Per-field user edit timestamps for conflict-free CloudKit LWW
);
CREATE UNIQUE INDEX idx_participations_scope
    ON participations(offer_id, period_key, COALESCE(subject_holding_id, ''));

-- 5. [Synced] Benefits wallet (6 independent families) with deterministic AI UUIDv5 ID, synced attachments & embedded ledger
CREATE TABLE entitlements (
    id                      TEXT PRIMARY KEY, -- Deterministic UUIDv5 from origin_key for AI grants; random UUID for manual items
    origin_key              TEXT UNIQUE,      -- deterministic AI idempotency key (null for manual creations)
    family                  TEXT NOT NULL,    -- voucher_instance | allowance_pool | points_miles_account | membership_status | standing_privilege | recurring_claim_right
    issuer                  TEXT NOT NULL,
    canonical_issuer        TEXT NOT NULL,    -- Normalized via IssuerRegistry for wallet grouping & search
    title                   TEXT NOT NULL,
    value_display           TEXT NOT NULL,
    credential_code         TEXT,
    entry_url               TEXT,
    attachments_json        TEXT NOT NULL DEFAULT '[]', -- [AttachmentRef]: synced voucher images / iPhone manual photos
    linked_holding_ids_json TEXT NOT NULL DEFAULT '[]', -- shared pool referenced once by multiple cards
    linked_offer_id         TEXT,          -- optional logical ref to offers.id (UI tolerates deleted parent offers)
    linked_participation_id TEXT,          -- optional logical ref to participations.id (ties delayed award to earned period)
    period_key              TEXT,          -- e.g. "2026-12" earned period even when delivered in Jan
    issuance_batch_id       TEXT,          -- groups multi-voucher grants from one official notice (R1)
    expires_at              TEXT,          -- nullable civil date or ISO-8601 instant
    buckets_json            TEXT NOT NULL DEFAULT '[]', -- [EntitlementBucket]: official airline expiry batches from API
    metadata_json           TEXT NOT NULL DEFAULT '{}', -- AirlineMetadata (qualifying miles/segments, tier, FF#, lastRefreshedAt)
    logs_json               TEXT NOT NULL DEFAULT '[]', -- [EntitlementLogEntry], soft-deletable by deletedAt
    state                   TEXT NOT NULL DEFAULT 'available', -- promised | claimable | available | used | expired
    muted                   INTEGER NOT NULL DEFAULT 0,        -- independent alert mute (Q1)
    source_ids_json         TEXT NOT NULL DEFAULT '[]',
    deleted_at              TEXT,          -- non-null => 30-day trash; hard-deleted on expiry/manual purge
    ck_system_fields        BLOB,
    sync_dirty              INTEGER NOT NULL DEFAULT 1,
    local_revision          INTEGER NOT NULL DEFAULT 0,
    created_at              TEXT NOT NULL,
    system_updated_at       TEXT NOT NULL, -- Advanced by Mac AI / airline API refresh
    user_field_ts_json      TEXT NOT NULL DEFAULT '{}'  -- Per-field user edit timestamps for conflict-free CloudKit LWW
);
CREATE INDEX idx_entitlements_active ON entitlements(deleted_at, state, expires_at);

-- 6. [Synced] Personal profile, interest rules, quiet hours & reminder routing preferences (single row id = 'default')
CREATE TABLE user_profile (
    id                      TEXT PRIMARY KEY, -- 'default'
    catalog_initialized     INTEGER NOT NULL DEFAULT 0,   -- 0 => missing bank is 待定; 1 => missing bank is 不适用
    interest_rules_json     TEXT NOT NULL DEFAULT '[]',   -- [InterestRule] evaluated dynamically against offers
    primary_reminder_device TEXT NOT NULL DEFAULT 'auto', -- auto (iPhone if paired, else Mac) | iphone | mac | both
    quiet_start_hour        INTEGER NOT NULL DEFAULT 23,  -- 0...23 local reminder quiet-hours start
    quiet_end_hour          INTEGER NOT NULL DEFAULT 8,   -- 0...23 local reminder quiet-hours end
    ck_system_fields        BLOB,
    sync_dirty              INTEGER NOT NULL DEFAULT 1,
    local_revision          INTEGER NOT NULL DEFAULT 0,
    user_field_ts_json      TEXT NOT NULL DEFAULT '{}',   -- Per-field LWW so concurrent settings edits never clobber
    updated_at              TEXT NOT NULL
);

-- 7. [Device local] Atomic control state (stream cursors, selectionGeneration, pending_ck_deletes, pending_asset_uploads, CKSyncEngine state)
CREATE TABLE local_kv (
    key        TEXT PRIMARY KEY,
    value_blob BLOB NOT NULL,
    updated_at TEXT NOT NULL
);
```

### 3.3 Typed JSON Column Contracts

```swift
public struct OfferEntry: Codable, Hashable, Sendable {
    public let label: String             // e.g. "海报报名页链接", "活动口令"
    public let kind: EntryKind           // .url | .passphrase
    public let value: String             // exact URL or passphrase (preserves query params & case)
    public let purpose: QRPurpose        // .enrollment | .claim | .redemption | .lookup | .reference
    public let fromPoster: Bool
    public let sourceId: String?         // originating source for clean evidence splitting
    public let previewTitle: String?     // optional OpenGraph title from LinkMetadataAdapter
    public let previewDescription: String?
    public let previewImageHash: String? // optional content-addressed og:image hash in AttachmentStore
}

public struct OfferEvidence: Codable, Hashable, Sendable {
    public let sourceId: String
    public let blockId: String?          // host-assigned "B1" or "QR1"
    public let kind: EvidenceKind        // .official | .community | .personal
    public let speaker: String?
    public let note: String              // bounded raw excerpt / community report (capped at 2 KB for CKRecord safety)
    public let assetHash: String?        // optional synced AttachmentRef.sha256 for poster/image inspection on iPhone
    public let regionBBox: [Double]?     // optional normalized [x, y, w, h] poster crop region
    public let observedAt: String        // ISO-8601 UTC instant
}

/// Stored in `offers.fit_json` (AI-owned -> merges strictly by `ai_updated_at`).
public struct FitPredicate: Codable, Hashable, Sendable {
    public let clauses: [SingleCardClause] // Flat DNF: OR of single-card AND clauses over bank/cardType/tier/network/region
    public let exclusions: [CardExclusion] // Explicit exclusions (e.g. supplementary cards)
    public let unknownNotes: [String]      // Unverifiable terms surfaced as "待定" (e.g. "限受邀客户")
}

/// Stored in `offers.planning_json` (opt-in user schedule confirmed on Track -> merges by `user_field_ts_json["planning_json"]`).
public struct OfferPlanningRules: Codable, Hashable, Sendable {
    public var enrollmentMode: EnrollmentMode? // .manual | .auto | .none | .unknown
    public var paymentChannel: String?         // e.g. "BoC Pay 扫码支付"
    public var validWeekdays: [Int]?           // 1=Mon ... 7=Sun
    public var periodQuota: PeriodQuota?       // {count: 2, period: .monthly, resetDay: 1}
    public var dropSchedule: DropSchedule?
    public var tiers: [SpendTier]?             // [{threshold: ScaledQuantity, reward: String, highestOnly: Bool}]
}

public struct ProgressSnapshot: Codable, Hashable, Sendable {
    public let id: String                // UUID (manual) or deterministic UUID from originKey (AI)
    public let originKey: String?        // e.g. "<sourceId>:<blockId>:progress" for idempotent AI replay
    public let label: String             // concise display text, e.g. "已消费 ¥2,400", "还差 ¥600", "已达标"
    public let value: ScaledQuantity?    // optional explicit numeric value (scale = 2); nil when achieved without exact spend
    public let isRemainingGap: Bool      // true for "还差 X" notices so UI displays gap directly
    public let isAchieved: Bool          // true when official notice or user marks goal reached
    public let cutoffDate: CivilDate?    // optional stated data-as-of date ("截至12月12日"); nil if undated
    public let isManualOverride: Bool    // true for user edits; older or undated official snapshots never displace it
    public let origin: LogOrigin         // .manualMac | .manualIphone | .official | .screenshot
    public let sourceId: String?
    public let sourceBlock: String?
    public let createdAt: String
    public var deletedAt: String?        // soft-delete tombstone preserved across CloudKit conflict merges
}

public struct EntitlementLogEntry: Codable, Hashable, Sendable {
    public let id: String                // UUID (manual) or deterministic UUID from originKey (AI)
    public let originKey: String?        // e.g. "<sourceId>:<blockId>:<kind>" for idempotent AI replay
    public let kind: EntitlementLogKind  // .grant | .use | .balanceCheckpoint | .calibration
    public let deltaMinorUnits: Int64    // ALWAYS SIGNED at scale=2 (grant > 0, use < 0, checkpoint = absolute balance)
    public let unit: MeasureUnit
    public let effectiveAt: String       // ISO-8601 UTC instant
    public let origin: EntitlementOrigin // .manualMac | .manualIphone | .official | .airlineAPI
    public let sourceId: String?
    public let sourceBlock: String?
    public let createdAt: String
    public var deletedAt: String?        // soft-delete tombstone preserved across CloudKit conflict merges
}

public struct EntitlementBucket: Codable, Hashable, Sendable {
    public let label: String             // e.g. "2027-03 到期里程"
    public let quantity: ScaledQuantity
    public let expiresAt: CivilDate?
}

public struct AirlineMetadata: Codable, Hashable, Sendable {
    public var programName: String?
    public var memberNumber: String?
    public var eliteTier: String?
    public var qualifyingMiles: ScaledQuantity?    // unit: .miles, scale = 2
    public var qualifyingSegments: ScaledQuantity? // unit: .count, scale = 2 (e.g. 12.5 segments => 1250)
    public var lastRefreshedAt: String?            // ISO-8601 UTC instant
    public var sessionNeedsReauth: Bool
}

public struct PendingFactItem: Codable, Hashable, Sendable {
    public let id: String                // deterministic originKey for the ambiguous receipt
    public let fact: FactReadItem        // validated explicit-campaign FactReadItem
    public let candidateOfferIds: [String] // >= 2 plausible target offers for user selection
    public let createdAt: String
}

public struct InterestRule: Codable, Hashable, Sendable {
    public let id: String
    public let mode: RuleMode            // .include | .exclude
    public let dimension: InterestDimension // .issuer | .category | .network | .region | .keyword
    public let value: String
}
```

### 3.4 Content-Addressed Attachment Storage (`AttachmentStore`)

- Files live at `<LibraryRoot>/attachments/<sha256>.<ext>`.
- Writes stream to `<LibraryRoot>/attachments/.tmp-<uuid>`, call `fsync`, and atomically `rename()` into place.
- Identical media deduplicates automatically by SHA-256; SQLite stores `AttachmentRef` entries on `offers.attachments_json` and `entitlements.attachments_json` (plus optional `assetHash` / `regionBBox` on `OfferEvidence`).
- Full-resolution original posters are always preserved on Mac so users can inspect or long-press codes directly.
- On iPhone, remote attachments referenced by `attachments_json` fetch lazily on first view and remain cached locally. Offline-created iPhone manual photo attachments (**A7**) write locally to `AttachmentStore`, append their `AttachmentRef` to `offers.attachments_json` or `entitlements.attachments_json`, and record their hash in `local_kv` (`pending_asset_uploads`) until CloudKit acknowledges upload.

---

## 4. Core Domain Services & Write Invariants

### 4.1 Domain Repositories (GRDB WAL Serialized)

All local and CloudKit-inbound writes execute inside GRDB `DatabasePool` write transactions organized into four focused repositories:

- **`OfferRepository`:** `commitDiscoveredOffers`, `appendOfferEvidence`, `mergeOffers` (**Mac-only** flat evidence absorption + downstream reconciliation), `splitEvidence` (extracts selected `sourceId`s into a new offer and records split constraints), `updateOfferFields` (sets per-field timestamp in `user_field_ts_json`, locking edited fields against AI overwrite), `unlockOfferField` (removes a key from `user_field_ts_json`), `updateUserNotes`, `saveOnDemandSummary`, `setFollowOverride`, `attachMedia`, `softDeleteOffer`, `restoreOffer` (clears `deleted_at` and advances `user_field_ts_json["deleted_at"]`), `purgeExpiredTrash` (hard-deletes expired trash offers together with their linked `participations` while preserving independent owned `entitlements`), and short-lived in-memory Toast undo (5–10 s reversal of recent delete/use/skip actions via soft-delete/restore).
- **`WalletRepository`:** Holdings CRUD; `enableTrackingAndReminders`, `confirmEnrollment`, `setReminderLevel`, `recordPeriodQuotaUse`, `recordProgressSnapshot` / `softDeleteProgressSnapshot` (always keyed by deterministic participation ID `ParticipationID.make(offerId:periodKey:holdingId:)`); `grantEntitlements` (idempotent by `entitlements.origin_key`), `recordEntitlementUse`, `recordBalanceCheckpoint`, `softDeleteEntitlementLog`, `attachEntitlementMedia`.
- **`SourceRepository` (Mac):** `captureSource` (advances stream cursor in `local_kv` inside the same transaction), `markSourceLaneStatus`, `listAttachmentRetrySources` / `bumpSourceRevisionWithAttachments` (for delayed `.icloud` SMS attachments), `recordPendingFact` / `resolvePendingFact` / `dismissPendingFact` (resolving ambiguous multi-candidate explicit receipts surfaced in Mac Today's "Needs Confirmation" block), and `previewProposedDiff` (shared dry-run diff preview for D3 reanalysis and Mac import).
- **`SyncApplier`:** `applyCloudKitBatch` (topological parent-before-child import in one transaction, keeping `sync_dirty = 0` for clean remote updates, with logical-scope participation upsert fallback that absorbs duplicate-scope rows and enqueues orphan deletion) and `fetchDirtyRecords` / `markSyncedIfRevisionMatches` (`UPDATE ... SET sync_dirty = 0 WHERE id = ? AND local_revision = ?`).

**Flat offer consolidation invariants (no parent-pointer chains):**
1. **Flat evidence absorption (`mergeOffers(source: B, into: A)` — Mac-only):**
   - Unions B's `evidence_json`, `entries_json` (deduplicated via `EntryNormalizer`), `attachments_json`, `source_ids_json`, and `entity_keys_json` into A.
   - Promotes richer non-user-locked fields (e.g., filling `nil` `deadline`/`cadence`/`path` or replacing informal community summaries with official article fields whenever the field key is absent from `A.user_field_ts_json`).
   - Re-points `entitlements.linked_offer_id` from B to A. For each `participation` on B, computes the deterministic ID under A: if absent on A, creates/moves it under A's deterministic ID; if already present on A, absorbs B's `logs_json` and `quota_use_ids_json` via soft-delete-aware set union before removing B's row (and recording B's old participation ID in `pending_ck_deletes`).
   - Hard-deletes B and records B's ID in `pending_ck_deletes`.
2. **Evidence split (`splitEvidence(from: A, sourceIds: S)`):**
   - Moves evidence, entries, and attachments tagged with `sourceId ∈ S` out of A into a newly created Offer C (seeded from the extracted source material or re-discovered card), records `A` ↔ `C` in `split_from_ids_json` and `S` in `A.split_from_source_ids_json`, so neither `Match` nor reanalysis ever re-merges them.
3. **Zero read-path recursion:** Every feed query, detail view, and `LocalSearchEngine` index reads active `offers` directly (`deleted_at IS NULL`) with no root-chain traversal, no zombie children on deletion, and always-current display fields.

**Transaction & durable sync contract:** No network I/O, Vision processing, or file copying runs inside a GRDB write transaction. Every local mutation to a synced table sets `sync_dirty = 1` and increments `local_revision = local_revision + 1` (and appends hard-delete IDs to `local_kv` `pending_ck_deletes`) **inside the same SQLite transaction**. After commit, callers notify `CloudKitSyncEngine`. On launch, `CloudKitSyncEngine` scans `sync_dirty = 1` and `pending_ck_deletes` to guarantee delivery across unexpected termination.

### 4.2 Deterministic `EvidenceGuard`

Every AI-originated proposal passes `EvidenceGuard.validate(proposal, source, existingState)` before persistence:

1. **Source authority:** `wx_group` sources may emit only public `Discover` offers or `community_report` (`attributed_other`) entries in `offers.evidence_json`; personal `confirmed` mutations are rejected.
2. **Explicit-campaign gate (`campaignName != nil`):** Automatic `enrollment`, `progress`, and `achievement` mutations require an unambiguous personal official notice with a non-empty `FactRead.campaignName`. Generic spending nudges, ordinary spend/refund/bill/OTP alerts, and bank-only notices (`campaignName == nil`) are deterministically rejected.
3. **Ambiguous multi-candidate safety (R3/D5):** When an explicit-campaign receipt plausibly matches ≥ 2 active offers and `Match` cannot unambiguously single out one, `EvidenceGuard` blocks automatic mutation and routes it to `SourceRepository.recordPendingFact` for one-tap confirmation on Mac.
4. **Airline mileage boundary:** Flight mileage credit, redemption, or balance SMS never mutate `entitlements(family = 'points_miles_account')`; Mac official airline API refresh is the sole automatic source.
5. **Deterministic sign enforcement & `originKey` idempotency:** Swift never relies on the LLM for arithmetic sign. `EvidenceGuard` takes `abs(amount)` from `FactRead` and assigns the sign strictly from `category` (`usage` → `-abs`, `grant`/`award_delivered` → `+abs`, `balance_checkpoint` → absolute balance). Every AI-generated entitlement grant (`<sourceId>:<blockId>:grant:<credentialCode|index>`) and embedded log entry (`<sourceId>:<blockId>:<category>:<index>`) carries a deterministic `originKey`, preventing duplicate vouchers or double-debits across reanalysis or late-attachment `sources.revision` reruns.
6. **Negation & failure safety:** Items with `polarity == .negatedOrFailed` cannot confirm enrollment, mark goals achieved, grant entitlements, or cancel reminders.
7. **Payout stage separation & future-cutoff clamp:** `award_promised` records `state = 'promised'`; `claim_unlocked` records `state = 'claimable'`. Service reservations (`预约确认` / `邀请评价`) never debit `logs_json`. Any `FactRead.cutoffDate` later than `source.receivedAt` is clamped to `nil`.
8. **Anchor & code ownership check:** Every proposal must cite a valid host-assigned `B#` or `QR#` anchor belonging to `source` with a valid unit. Codes classified as `follow`, `support`, `referral`, `reference`, or ambiguous (`ownerOffer == "NONE"`) are blocked from `entries_json`.
9. **Per-field user protection & split integrity:** Any field present in `user_field_ts_json` and `user_notes` are never overwritten by AI; AI writes never touch `user_field_ts_json`; explicit splits (`split_from_ids_json`, `split_from_source_ids_json`) are never auto-merged; permanently ignored offers (`follow_override == 'ignored'`) and explicitly stopped participations are never restarted by public promotions (while owned personal grants still honor **Q1**).

### 4.3 Deterministic Rules, In-App Search & 3-Trigger Notifications

- **`IssuerRegistry`:** Normalizes issuer, payment-app, and major co-brand merchant aliases (`招商银行`, `招行信用卡`, `掌上生活` → `cmb`; `中石化` → `sinopec`) to populate `offers.canonical_issuer`, `offers.entity_keys_json`, `holdings.canonical_institution`, and `entitlements.canonical_issuer`.
- **`EntryNormalizer`:** Trims whitespace and trailing slashes, lowercases scheme and host, preserves case-sensitive paths and query parameters, merges identical URLs across text links and Vision-decoded poster `QR#` codes into one `OfferEntry` (`fromPoster = true` when corroborated by a poster QR), and orders `.enrollment`/`.claim` entries ahead of `.lookup`/`.reference`.
- **`FitEvaluator`:** Evaluates effective eligibility as `offers.fit_override ?? evaluate(fit_json, holdings)`. When `fit_override` is `NULL`, evaluates flat DNF `FitPredicate` clauses (`offers.fit_json`) using Kleene 3-valued logic (`true` → 适用, `false` → 不适用, `unknown` → **待定**) against normalized `holdings.canonical_institution`. Conjunctive card requirements must hold on one single active `holdings` row. Before `user_profile.catalog_initialized == 1`, missing holdings evaluate to `.unknown` (待定); afterward, holding no card at a required bank evaluates to `.false`, while holding another card at that bank evaluates unverified tier/network checks to `.unknown` (待定). Missing catalog history never proves `new_customer`. Setting `fit_override` (`'eligible'` | `'ineligible'`) lets the user confirm or dismiss a `待定` offer (such as an invited-only campaign) without mutating AI-owned `fit_json`.
- **`InterestEvaluator`:** Computes each offer's effective follow state dynamically from `offers.follow_override ?? evaluate(user_profile.interest_rules_json, offer)`. Changing an interest rule updates only the single `user_profile` row.
- **`BalanceCalculator`:**
  - *Progress snapshots (`participations.logs_json`, excluding `deletedAt != nil`):* Progress is stored as a chronological snapshot timeline. Headline selection picks the latest active snapshot by `cutoffDate` (falling back to `createdAt`), while enforcing that an older official `cutoffDate` or an undated official snapshot (`cutoffDate == nil`) never displaces a newer `isManualOverride` snapshot (undated official notes remain visible in the timeline). `isRemainingGap` displays directly without fabricating attained totals; `isAchieved` leaves `value` nil unless an exact amount was observed.
  - *Entitlement balances (`entitlements.logs_json`, excluding `deletedAt != nil`):* All `deltaMinorUnits` are **signed** (`grant > 0`, `use < 0`, `balanceCheckpoint`/`calibration` = absolute balance) at uniform `scale = 2` (supporting `3.5`-point shared pool balances). Remaining balance is computed by:
    1. Filtering out entries with `deletedAt != nil` and sorting by `(effectiveAt, createdAt, id)`.
    2. Selecting the latest `balanceCheckpoint` or `calibration` entry as baseline.
    3. **Same-source dominance:** Ignoring any `use` or `grant` entry sharing the same non-nil `sourceId` as that baseline checkpoint (so one SMS emitting both `usage(-1)` and `balance_checkpoint(5)` shows the usage event in history while keeping balance at `5`).
    4. **Signed sum:** Adding `deltaMinorUnits` of all strictly subsequent `grant` / `use` entries from other sources.
    5. Multi-card shared pools share one `entitlement_id` referenced via `linked_holding_ids_json` and are counted once. Ordinary allowance pools store current balance and optional manual `expires_at`; airline accounts read multi-batch expiry from `buckets_json` populated by Mac API refresh.
- **In-App Search (`LocalSearchEngine`):**
  - Runs entirely offline in memory on both Mac and iPhone in 1–3 ms across personal library sizes (1,000–5,000 offers), combining Apple `NLTokenizer` (Chinese segmentation), `CFStringTransform` (Pinyin full/initial and Simplified/Traditional normalization), `IssuerRegistry` aliases (`招行`/`cmb` → `掌上生活`), and a compact domain synonym table (`贵宾厅` ↔ `龙腾`/`休息室`, `加油` ↔ `中石化`/`中石油`), paired with SwiftUI `.searchable(tokens:suggestedTokens:)` filter chips and dynamic saved queries.
  - *(System `CoreSpotlight` / `⌘Space` indexing is deferred to v1.1 to avoid cross-lifecycle index synchronization overhead in v1.)*
- **Pragmatic 3-Trigger Notifications (`CalendarPlanner` & `NotificationReconciler`):**
  - **Trigger 1 — Wallet expiry (automatic, Q1):** Scheduled automatically for explicitly dated `entitlements` (`expires_at`), `claim_unlocked` deadlines, and airline `buckets_json` expiry batches at **7 days and 1 day before** (skipping leads already in the past), unless `entitlement.muted == true`. Shared pools alert once.
  - **Trigger 2 — Tracked campaign signup / deadline (opt-in on Track):** Scheduled only after the user taps "Track / Set Reminder" (pre-filled by `Extract(Planning)` for editable confirmation) at **1 day and 1 hour before** (or user-adjusted offsets); remaining prompts cancel once enrolled, completed, or skipped.
  - **Trigger 3 — Timed drop (opt-in on Track):** Scheduled **10 minutes before** opening (`DropSchedule` in its governing timezone).
  - **Device routing & Q2 redundancy (C8):** Triggers 1–2 and ordinary drops route to `user_profile.primary_reminder_device` (`auto` = iPhone when paired / Mac when sync is Off, or explicit `iphone` / `mac` / `both`), while `reminder_level == .mustGrab` always schedules redundant offline reminders on both Mac and iPhone (**Q2**).
  - **Quiet hours, tap-to-open & iOS 60-request window:** Reconciles `UNUserNotificationCenter` pending requests by stable ID `"\(slotID):\(offset)"`, honoring configurable quiet hours (`user_profile.quiet_start_hour`–`quiet_end_hour`, default 23:00–08:00; `must_grab` exempt when configured) and never delivering expired tasks. Tapping a notification opens the target record directly (no lock-screen progress-entry forms, no offline pre-computed morning/evening digest notifications, no separate notification-history table). On iOS, occurrences within the next 14–30 days sort by urgency/fire date and cap at `.prefix(60)` (safely below Apple's 64-request limit). Full reconciliation runs deterministically on every foreground launch, sync commit, and background app refresh.

---

## 5. Mac Acquisition, AI Pipeline & Account Refresh

All inference contracts, schemas, link-safety gating, and 4B benchmark results are defined in [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md). `DealRadarMacEngine` coordinates Mac-side ingestion across the **AI offer/fact pipeline** and **airline mileage API refresh**.

### 5.1 Acquisition

- **`MessagesAdapter`:** Read-only pager over authorized inbound `chat.db` rows (including unknown senders and filtered folders, decoding `message.attributedBody` `typedstream` payloads when `message.text` is empty):
  - **Dual cursors in `local_kv`:** Tracks `live_high_water_rowid` (advancing forward for new messages) independently from `backfill_floor_rowid` (stepping backward to `0` during the one-time full history scan).
  - **Stable `guid` identity:** Persists `message.guid` as `sources.upstream_id`.
  - **Attachment tolerance & bounded delayed retry:** Records missing/evicted `.icloud` or still-downloading attachment placeholders without blocking text capture, increments `sources.attachment_retry_attempts` up to a hard cap of **2** (30 seconds later + on next app launch), converts `.heic`, copies newly materialized files to `AttachmentStore`, bumps `sources.revision`, and resets the counter to `0` once materialized (stopping cleanly after attempt 2 if Apple permanently evicted an old attachment).
- **`WxDBAdapter`:** Minimal placeholder port reserved for future user-selected WeChat groups and official-account subscriptions from `wx-db` (with `sources.sender_id` kept ready for sender isolation once the upstream contract is defined).
- **`LinkMetadataAdapter` (guarded auto-fetch at ingestion):** Automatically fetches OpenGraph card preview metadata (`og:title`, `og:description`, `og:image`, `<title>`) via Apple `LPMetadataProvider` (or a minimal read-only HTTPS GET capped at ~64 KB) for non-action URLs during ingestion **only after passing two mandatory pre-fetch safety guards**:
  1. **Deterministic personal-token & SSRF URL guard (Swift, before any network I/O):** Rejects loopback/private hosts (`localhost`, `127.0.0.1`, `::1`, RFC1918), embedded `@` userinfo, `wx-db` official-account redirects, known enrollment/claim/redemption action URLs, and **any URL carrying personal/tracking tokens** (query parameter names or path keys matching `token`, `access_token`, `auth`, `ticket`, `code`, `openid`, `unionid`, `uid`, `user_id`, `phone`, `mobile`, `sig`, `sign`, `signature`, `session`, `sid`, `key`, `secret`, `invite`, `share_id`, `utm_user`, or high-entropy opaque token query values ≥ 24 chars).
  2. **Local AI one-time-link gate (`LinkSafetyCodec`, `thinking: off`):** Inspects the URL and surrounding message context to determine whether the URL is a one-time / single-use / personalized link (e.g., personal coupon activation, one-time claim shortlink, unsubscribe link). If flagged as one-time or personal, skips network fetch completely and preserves the raw link untouched.
- **`AirlineMileage` (Mac-only):** Uses interactive `WKWebView` login capture and direct `URLSession` JSON replay (`AirlineMileageAPIClient` + `AirlineMileageAdapters`) to refresh `entitlements(family = 'points_miles_account')` via `WalletRepository.recordBalanceCheckpoint` (updating balances, `buckets_json` expiry batches, and `metadata_json` qualifying metrics/tier/status). Airline cookies and tokens reside strictly in the Mac Keychain and never enter SQLite, sync, or backups; iPhone displays synced balances and supports offline manual calibration.

### 5.2 Material Preparation & Inference Queue

- **`VisionPosterAnalyzer`:** Decodes literal square QR payloads (`QR#`) via `VNDetectBarcodesRequest` and passes region locations (withholding semantic URL strings) to the VLM. Full-resolution original posters are always retained in `AttachmentStore` and linked via `offers.attachments_json` + `OfferEvidence.assetHash`/`regionBBox`.
- **`InferenceQueue` (local oMLX + optional one-time fast backfill API):**
  - **Steady-state live engine:** External resident **`Qwen3.5-4B-8bit`** served by local oMLX (`127.0.0.1`). `OMLXClient` verifies both HTTP health and model presence via `/v1/models`, pausing inference cleanly when unavailable while `sources` continues capturing. Fixed concurrency = **2**.
  - **One-time initial full backfill override:** Because initial `chat.db` history scans cover all available authorized history without a fixed lookback, Settings / Onboarding exposes an optional **temporary remote OpenAI-compatible API endpoint** (`baseURL`, Keychain `apiKey`, `model`, concurrency `4–16`) dedicated exclusively to completing the one-time initial backfill quickly. Both backends execute the exact same prompts, strict JSON schemas, and `EvidenceGuard` validations. After backfill completes, the override is disabled/cleared and ongoing work runs strictly on local oMLX.
  - **Priority & retry:** Live incoming messages and interactive Mac actions ("AI Summarize", "Track → Pre-fill Schedule") always jump ahead of backfill (skipping `Fit` extraction for already-expired offers). Transient HTTP errors retry briefly (1–2×) and otherwise leave `sources` `pending` to resume naturally on wake or restart.

### 5.3 Same-Source Ordering & Decoupled Dedup/Attribution Recall

1. **Same-source `Discover → FactGate/FactRead` ordering:** `Discover` and `Fact` stay decoupled at the prompt level. Both live incoming messages and historical backfill pass through one unified high-recall `FactGate(off) → FactRead(b512)` lane. On any single `sources` row, `FactRead`'s `Match` and persistence wait for same-source `Discover` to commit so mixed "receipt + new offer" messages resolve cleanly.
2. **Decoupled 3-stage dedup/attribution recall (`HardCandidateFilter`):**
   - **Stage 1 — Deterministic entity-set pool:** Query non-deleted offers whose `entity_keys_json` intersects the target's normalized bank/payment/merchant keys (bridging co-brand labels such as `北京银行` vs. `中石化`), excluding explicit debit vs. credit conflicts, conflicting regional branches, `split_from_ids_json`, and `split_from_source_ids_json`. `offerDedup` scopes to overlapping campaign windows / recent 60 days; `factAttribution` widens to recent 120 days to cover cross-month delayed payouts.
   - **Stage 2 — Small-pool full pass / Large-pool 5-signal Top-8:** If the pool has **≤ 8 candidates**, send all candidates to `Match` (100% recall). When > 8 candidates exist, rank by 5 independent signals and take Top 8: exact normalized URL/passphrase match (+100), shared numeric fingerprints (`5000`, `200`, `25`, `5%`, +25), same `category` (+15), `NLTokenizer` + CJK 2-gram overlap (+0–30), and deadline/time proximity (+10).
   - **Stage 3 — Strict enum selection (`MatchCodec`):** Invoke `MatchCodec` (`{"match": "A"|"B"|...|"NONE"}`, `thinking: off`). Confirmed offer matches absorb evidence flatly into the matched offer via `OfferRepository.mergeOffers`.
3. `Extract(Fit)` (flat DNF), `VisualPoster` (`QR#`), and guarded `LinkMetadataAdapter` enrich active offers automatically; `Extract(Planning)` runs when the user taps "Track / Set Reminder"; `SummarizeCodec` runs only when the user taps "AI Summarize" on an offer detail view.

---

## 6. CloudKit Sync & Local Snapshot Backups

### 6.1 CloudKit Sync (`CloudKitSyncEngine`)

Sync operates in two modes: **CloudKit** (same-account Apple CloudKit Private Database, container `iCloud.com.dealradar.sync`) or **Off** (Mac-only local mode).

- **Native `CKSyncEngine` over one fixed private zone (`RewardsFilterZone`):**
  - Stores `CKSyncEngine.State.Serialization` in `local_kv`.
  - Uses durable **`sync_dirty = 1`** flags paired with device-local **`local_revision`** counters on all 5 synced tables (plus `pending_ck_deletes` in `local_kv`) as a crash-safe, race-free outbox: local transactions set `sync_dirty = 1, local_revision += 1`; `nextRecordZoneChangeBatch` captures the sent `local_revision`; `sentRecordZoneChanges` clears `sync_dirty = 0` **only when `local_revision` still matches**, so edits made while a batch is in flight are never lost. Startup replays any remaining dirty rows.
  - Uses Apple's change tokens, incremental delta fetches, rate-limit backoff, network-recovery retries, and best-effort `CKDatabaseSubscription` silent pushes (`UIBackgroundModes: [remote-notification]` and `aps-environment` on iOS), complemented by full foreground reconciliation.
- **6-Type Record Model & Field-Level LWW Conflict Merge:**
  - **5 entity record types (`Offer`, `Holding`, `Participation`, `Entitlement`, `UserProfile`):** Each row maps 1:1 to a `CKRecord` storing its `ck_system_fields`. `Participation` uses its deterministic UUIDv5 scope `id` (and AI-granted `Entitlement` rows use a deterministic UUIDv5 derived from `origin_key`) as `CKRecord.ID.recordName`, ensuring concurrent Mac/iPhone enrollments or re-scanned AI grants converge on the exact same `CKRecord` instead of colliding on SQLite unique indexes. On `serverRecordChanged` conflicts, all entities follow one deterministic merge policy:
    1. **Per-field user LWW (`user_field_ts_json`):** For every user-editable field (including `follow_override`, `fit_override`, `planning_json`, `is_favorite`, `deleted_at`, `user_notes`, edited Pass 1 fields, `enrollment_state`, `tracking_enabled`, `reminder_level`, `entitlement.state`, `muted`, and `user_profile` preferences), compare `local.user_field_ts[field]` vs. `remote.user_field_ts[field]` independently; the newer timestamp wins **for that field only**, and `user_field_ts_json` merges by taking the maximum timestamp per key. (`Holding` rows resolve by newer `updated_at`.) Editing `user_notes` on iPhone while toggling `is_favorite` or editing `title` on Mac preserves both changes losslessly.
    2. **Append/embedded array fields** (`entries_json` keyed by normalized `value`, `attachments_json` by `sha256`, `evidence_json` by `(sourceId, blockId)`, `source_ids_json`, `split_from_ids_json`, `split_from_source_ids_json`, `quota_use_ids_json`, `participations.logs_json`, `entitlements.logs_json`) merge by **deterministic set union**. For `logs_json` entries carrying `deletedAt`, a non-nil `deletedAt` wins over an active copy so deleted or undone entries never resurrect.
    3. **AI / system-owned fields** (`fit_json`, `ai_summary_markdown`, any Pass 1 offer field absent from merged `user_field_ts_json`, plus airline `buckets_json` and `metadata_json`) resolve strictly by newer **`ai_updated_at`** / **`system_updated_at`**.
  - **1 content-addressed `Attachment` record type (`CKAsset`, keyed by `sha256`):** Uploaded once and immutable; iPhone downloads remote assets referenced by `attachments_json` lazily on first view and caches them locally.
  - **Sync scope:** Device-local `sources`, `local_revision`, Mac AI diagnostics, and Keychain credentials never enter CloudKit. `OfferEvidence.note` is capped at 2 KB per entry so `CKRecord` payloads remain far below CloudKit's 1 MB limit.
- **Topological import:** Incoming `fetchedRecordZoneChanges` batches commit inside one `SyncApplier` transaction ordered `user_profile` → `holdings` → `offers` → `participations` → `entitlements`. For `participations`, `SyncApplier` also checks logical scope `(offer_id, period_key, subject_holding_id)` as a safety net, absorbing any mismatched-ID duplicate and enqueueing its orphan `CKRecord` deletion.
- **Full-replace restore / reset via native zone reset:** When Mac performs a full-replace backup restore or library reset, Mac deletes remote `RewardsFilterZone`, recreates the empty zone with the same name, clears local `ck_system_fields` and `CKSyncEngine` state, marks all restored rows `sync_dirty = 1`, and pushes cleanly. On next sync, iPhone receives `zoneDeleted` / `zoneNotFound`, wipes its local synced tables and sync state, and re-pulls from scratch.
- **Hard-delete trash expiry:** When 30-day trash expires or is manually emptied, Mac hard-deletes the expired `offers` rows along with any linked `participations` (preserving independent owned `entitlements`), records their IDs in `pending_ck_deletes`, and enqueues `CKRecord` deletions through `CKSyncEngine`.
- **Xcode target & signing alignment:** Both the macOS app (non-sandboxed for Full Disk Access to `chat.db`) and iOS app are managed as standard Xcode targets (`project.yml` / `.xcodeproj`) with automatic signing carrying `iCloud.com.dealradar.sync`, `aps-environment`, and `UIBackgroundModes: [remote-notification]`.

### 6.2 Local Snapshot Backups (`SnapshotBackupManager`, Mac)

- **Rolling 7-day local snapshots:** Once daily (and on manual "Back Up Now"), run GRDB's online WAL-safe `dbPool.backup(to:)` (<50 ms) into `<LibraryRoot>/Backups/library-<yyyy-MM-dd-HHmmss>.sqlite`, retaining the latest **7 automatic snapshots** alongside unlimited user-exported manual backup copies. Runtime sync state and Keychain credentials are excluded.
- **Full-replace restore:** Selecting a backup file (displaying filename, timestamp, and file size) takes an automatic pre-restore safety snapshot of the live DB, replaces the live SQLite file, relaunches, and resets `RewardsFilterZone`. *(Multi-tier 7d+4w calendar rotation, custom external NAS incremental attachment mirroring, and a dedicated read-only preview UI are omitted in v1 — macOS Time Machine or folder copies cover external archival.)*

---

## 7. Focused v1 UI Binding & Implementation Plan

To get v1 into daily personal use quickly without getting bogged down in secondary UI permutations, Step 4 ships a clean, native SwiftUI core (deferring extra list densities, customizable Today module reordering, continuous single-key review mode, side-by-side comparison windows, and global clipboard shortcuts to v1.1):

- **macOS workspace (`DealRadar`):** Standard 3-column `NavigationSplitView` (fixed Sidebar: Today / Discovery / Tracking / Benefits / Holdings + Settings) with an optional trailing Evidence Inspector, persistent menu bar companion (scan/sync health, pause/resume, quick import), and a simple Mac Import sheet (paste text, URL, image, or PDF).
- **iOS companion (`DealRadarIOS`):** Fixed 4-tab bar (Today / Discovery / Tracking / Benefits) with offline browsing, manual record creation + photo attachment (**A7**), direct voucher use / undo, and local reminders.
- **Focused v1 views:**
  - **Discovery:** 1 clean standard list density, chronological or institution grouping, and Following / All / Not Followed / Favorites scopes.
  - **Benefits wallet:** 2 core views (**By Expiry** and **By Card / Account**), counting shared pools once.
  - **Today:** Fixed priority order (Needs Confirmation for ambiguous `pending_facts_json` on Mac → Expiring Wallet Items → Tracked Deadlines & Drops → Active Progress).
  - **In-app search:** Native `.searchable(tokens:suggestedTokens:)` backed by `LocalSearchEngine` and dynamic saved filters.
  - **Detail views:** Pass 1 fields, deduplicated `OfferEntry` rows (with guarded OpenGraph preview & QR popover), synced full-resolution posters (`attachments_json`), `user_notes`, chronological `evidence_json`, honest `ProgressSnapshot` timeline, opt-in **"Track / Set Reminder"**, and Mac-only **"AI Summarize"**.

### Existing Codebase Reuse vs. Retirement

- **Reuse in v1:** `AirlineMileageAPIClient` + `AirlineMileageAdapters` + `AirlineWebScraper`, `MessagesReaderService` `attributedBody` decoder, `IssuerLogos` asset bundle, `QRCodeRenderer`, and `EvalFixtures/ai_pipeline/`.
- **Remove from repo:** `CZstdDecompress`, direct WeChat SQLCipher readers, `WebDAV*`, `HybridLogicalClock`, `EventSourcing`, `TransactionAutoProgress`, and `AppleOnDeviceBackend`.

### Preflight + 4-Step Build Plan

| Step | Scope | Exit Verification |
|---|---|---|
| **Step 0 · Platform Smoke Preflight** | Configure macOS and iOS as Xcode targets (`project.yml`) with automatic signing, matching `iCloud.com.dealradar.sync` entitlements, `aps-environment`, and `UIBackgroundModes: [remote-notification]`; clean stale Info.plist copy | Minimal Mac ↔ iPhone `CKSyncEngine` round-trip succeeds on real devices before domain coding begins |
| **Step 1 · `DealRadarCore` Kernel** | 7-table schema (deterministic `participations.id`, synced `attachments_json`, per-field `user_field_ts_json`, `local_revision` + `sync_dirty`, soft-deletable `logs_json`), `ScaledQuantity`, `IssuerRegistry` (`entity_keys`), focused repositories (`OfferRepository` flat merge & evidence split, `WalletRepository`, `SourceRepository` with `pending_facts`, `SyncApplier`), `EvidenceGuard` (category-enforced sign), `EntryNormalizer`, `FitEvaluator` (flat DNF + Kleene 3-valued), `InterestEvaluator`, `BalanceCalculator`, `LocalSearchEngine`, 3-trigger `CalendarPlanner`, `AttachmentStore` | Unit tests pass: deterministic `participations.id` dual-device convergence, `user_field_ts_json` cross-field non-clobbering & AI-overwrite locking, `local_revision` in-flight `sync_dirty` race protection, 2-char CJK + Pinyin + alias search, `3.5`-point shared pool math, same-source `usage(-1)` + `checkpoint(5)` non-double-debit, `EvidenceGuard` sign enforcement regardless of LLM sign, `logs_json` soft-delete non-resurrection, `originKey` idempotency, flat merge field promotion + evidence split, older/undated official snapshot not displacing manual override, dual-voucher grant/use with `issuance_batch_id` & `period_key`, quota set union, trash purge cascading `participations` while preserving `entitlements`, and URL deduplication |
| **Step 2 · `DealRadarAI` & `DealRadarMacEngine`** | OpenAI-compatible `OMLXClient` (local resident `Qwen3.5-4B-8bit` + `/v1/models` probe + `<think>` extraction + optional one-time backfill remote API override), `VisionPosterAnalyzer` (`QR#`), decoupled `Discover(off)` → unified high-recall `FactGate(off)` → 15-field `FactRead(b512)`, `Match` + `HardCandidateFilter`, `Extract(Fit/Planning)`, `LinkSafetyCodec`, `SummarizeCodec`, dual-cursor `guid`-keyed `MessagesAdapter` with delayed `.icloud` attachment retry, `WxDBAdapter` placeholder, dual-guarded `LinkMetadataAdapter` (deterministic token detector + `LinkSafetyCodec`), Mac-only `AirlineMileage` API refresh, `InferenceQueue` | Passes `EvalFixtures/ai_pipeline/` (Discover, unified FactGate tuned to 19/19 P0 recall, 15-field FactRead, Match reorder + co-brand recall, Fit DNF 20/20, QR posters, personal-token & one-time-link safety rejection) with 0 safety violations, 0 wrong primary QR actions, and verified live priority ahead of backfill |
| **Step 3 · CloudKit Sync, 3-Trigger Notifications & Local Backups** | `CloudKitSyncEngine` (`RewardsFilterZone`, `local_revision`-guarded `sync_dirty` outbox, per-field `user_field_ts_json` LWW merge, topological import + scope-aware participation upsert, native zone reset, lazy `CKAsset` cache + iPhone manual upload), 3-trigger `NotificationReconciler` (wallet expiry, tracked deadline/signup, timed drop + Q1/Q2 + primary device + quiet hours + iOS 60-cap), rolling 7-day `SnapshotBackupManager` (local `dbPool.backup(to:)` + manual export & full-replace restore) | Two-replica merge tests pass (iPhone `user_notes`/`deadline` + Mac `is_favorite`/`title` + Mac AI enrichment all survive simultaneously; offline iPhone enroll + Mac SMS receipt converge without unique constraint error; `attachments_json` syncs posters & iPhone photos; soft-deleted logs never resurrect; `sync_dirty` survives in-flight edits & crashes); out-of-order import & native zone reset verified; iOS 60-cap verified; 7-day backup rotation & full-replace restore with safety copy verified |
| **Step 4 · Focused Native macOS & iOS UI** | Bind focused v1 macOS and iPhone SwiftUI workspaces (1 density, 2 wallet views, fixed Today/Sidebar, simple Mac Import, Mac `pending_facts` confirmation card, `.searchable(tokens:)` via `LocalSearchEngine`); link `DealRadarCore` only in `DealRadarIOS` | Both `DealRadar` (macOS) and `DealRadarIOS` (iPhone) build cleanly via Xcode targets with zero AI/ingestion/WebKit-scraper dependencies on iOS, passing end-to-end live scan, one-time fast API backfill, CloudKit sync (including poster & iPhone photo attachments), airline API refresh, 3-trigger reminders, and manual flow checks |
