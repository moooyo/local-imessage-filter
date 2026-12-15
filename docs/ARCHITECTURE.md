# Rewards Filter — Architecture Specification

**Version 2.5 · 2026-12-16** · [AI Recognition Pipeline](AI_ARCHITECTURE.md) · [Product Requirements](PRD.md)

Rewards Filter is a local-first personal application for macOS and iOS (one Mac and at most one paired iPhone). This document defines the complete clean-slate v1 architecture for Swift 6 implementation, covering module boundaries, SQLite storage, domain invariants, Mac acquisition and AI scheduling, search and deduplication recall, CloudKit sync, snapshot backups, and UI binding.

Companion [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md) specifies the local `Qwen3.5-4B-8bit` inference contracts, prompt policies, and evaluation benchmarks. Historical design studies under `docs/architecture/` are archived reference material.

---

## 1. System Overview & Architectural Boundaries

Rewards Filter separates **Mac-side acquisition and reasoning** from a **shared offline-first domain kernel** that powers both macOS and iPhone.

```text
                    Mac (DealRadar + DealRadarMacEngine)
  ┌─────────────────────────────────────────────────────────────────────┐
  │ Messages (chat.db) ───┐                                             │
  │ wx-db (future port)───┼─► SourceAdapter ─► sources (dual-lane queue)│
  │ LinkMeta / Import ────┘         │                                   │
  │                                 ▼                                   │
  │              DealRadarAI (single resident Qwen3.5-4B-8bit, oMLX)    │
  │              Discover · Unified FactGate -> FactRead                │
  │              Match · Fit (DNF) · Planning (opt-in) · Summarize      │
  │                                 │                                   │
  │                                 ▼                                   │
  │  AirlineMileage ───► EvidenceGuard ──► Repositories (GRDB WAL)      │
  │  (API only, Keychain)                       │                       │
  └─────────────────────────────────────────────┼───────────────────────┘
                                                ▼
                     ┌──────────────────────────────────────┐
                     │  DealRadarCore (macOS + iOS shared)  │
                     │  SQLite (5 synced + 2 local = 7 tbl) │
                     │  Repositories · Fit · LocalSearch    │
                     │  Spotlight(write-only) · Notify · UI │
                     └──────────────────┬───────────────────┘
                                        │
                    CloudKitSyncEngine (native CKSyncEngine)
                    Private DB custom zone (RewardsFilterZone) | Off
                                        │
                                        ▼
                       iPhone (DealRadarIOS -> DealRadarCore)
                      Offline browse · LocalSearch · actions · reminders
```

### Core Decisions

| Dimension | Design Choice |
|---|---|
| **Scope** | Single-user personal app built clean-slate for v1 (no legacy migration layer, enterprise HA, or distributed consensus). |
| **Device authority** | Mac owns source acquisition, local AI inference, offer merging (`canonical_offer_id`), airline API balance refresh, planning, and snapshot backups. iPhone is an offline-first companion for browsing, search, manual actions, and local reminders. |
| **Compile-time isolation** | `DealRadarIOS` links only `DealRadarCore`. Zero AI, source-reader, or WebKit-capture code exists in the iOS binary. |
| **AI runtime** | One externally managed resident local `Qwen3.5-4B-8bit` model served via oMLX (the Mac app probes HTTP health without managing child processes; when oMLX is offline, acquired items safely queue in `sources`). `Discover` and `FactRead` stay strictly decoupled. **Both live incoming items and historical backfill share one unified high-recall `FactGate(off) → FactRead(b512)` path** (avoiding GPU stalls during SMS bursts and keeping one pipeline to maintain). No background Wiki rewriting—details show raw chronological evidence + user notes, with an explicit on-demand "AI Summarize" button. Natural-language correction (**A5**) and AI Q&A (**A6**) are deferred to v1.1. |
| **Auto-tracking boundaries** | **Progress:** auto-updates only from personal official notices explicitly naming a specific campaign (`FactRead.campaignName != nil`) stored as simple timeline snapshots; intermediate spend is optional manual memo. **Airline miles:** Mac official API replay only (no mileage SMS parsing). **Entitlement usage/balance:** clear official debit/remaining-count SMS updates embedded `logs_json` directly alongside manual edits (no Q4 auto-corroboration state machine). **External links:** OpenGraph link-card preview via Apple `LPMetadataProvider` (or minimal read-only HTTPS blocking loopback). **Poster codes:** v1 decodes standard square `QR#` via Apple Vision and retains full-resolution original posters; circular WeChat Mini-Program auto-cropping (`MP#`) defers to v1.1. |
| **Storage & search** | **7 SQLite tables** (5 synced entity tables with embedded soft-deletable `logs_json` + `sync_dirty` flag, plus Mac `sources` and `local_kv`). No SQLite FTS5 virtual table: in-app search uses pure in-memory `LocalSearchEngine` (`NLTokenizer`/Pinyin/alias/synonym scorer, 1–3 ms) paired with SwiftUI `.searchable(tokens:)`; `SpotlightIndexer` is **write-only** to `CSSearchableIndex` for system `⌘Space` voucher/offer lookup (no in-app `CSUserQuery` dual-engine merge). Internal dedup/attribution recall is decoupled via `entity_keys` intersection + 5-signal scoring. |
| **Write & sync invariants** | Lightweight domain repositories (`OfferRepository`, `WalletRepository`, `SourceRepository`, `SyncApplier`) sharing GRDB SQLite WAL's native write serialization, backed by deterministic `EvidenceGuard`, uniform `scale = 2` `ScaledQuantity`, deterministic `originKey` AI idempotency, `sync_dirty` durable outbox flags, and split `user_updated_at` vs. `ai_updated_at` timestamps so background Mac AI updates never overwrite offline iPhone user actions. |
| **Sync, notifications & backup** | Native Apple **`CKSyncEngine`** over one fixed Private Database zone (`RewardsFilterZone`) or **Off** (WebDAV dropped), with one uniform conflict-merge rule and lazy-cached `CKAsset` attachments (no eviction state machine). macOS app signing uses an Xcode target (`project.yml`) for frictionless non-sandboxed CloudKit development. Static primary reminder device setting plus mandatory dual-device offline redundancy for `must_grab` (**Q2**); iOS silent push is best-effort alongside full foreground reconciliation. Backups use Mac GRDB `backup(to:)` + incremental content-addressed attachment mirroring with read-only preview and **full-replace** restore. |
| **App Groups** | None. All macOS and iOS workflows run directly inside the main app bundles (`dev.moooyo.rewardsfilter`). |

---

## 2. Package & Target Graph

The workspace consists of **3 SwiftPM libraries**, **2 SwiftUI app targets**, and **1 macOS CLI evaluation runner**.

```text
Package.swift (swift-tools-version: 6.2 · macOS 26 / iOS 26 · GRDB 7)
│
├── DealRadarCore  [macOS + iOS — depends ONLY on GRDB + Apple system frameworks]
│   ├── Resources/
│   │   └── IssuerLogos/              # Bundled verified issuer artwork assets
│   ├── Domain/
│   │   ├── ValueTypes.swift          # Uniform scale=2 ScaledQuantity, CivilDate, DropSchedule, OfferCategory(5), AudienceScope(5), WalletFamily(6)
│   │   ├── OfferModels.swift         # OfferRecord, OfferEntry, OfferRules, OfferEvidence
│   │   ├── ParticipationModels.swift # HoldingRecord, ParticipationRecord, ProgressSnapshot (embedded in logs_json, soft-deletable)
│   │   ├── EntitlementModels.swift   # EntitlementRecord, EntitlementBucket, AirlineMetadata, EntitlementLogEntry (embedded in logs_json, soft-deletable)
│   │   ├── SourceModels.swift        # SourceRecord, SourceBlock (B1/B2), VisionCodeRegion (QR1/QR2)
│   │   └── AIContracts.swift         # Value contracts for DiscoverCard, MatchChoice, FactReadItem(15 fields), PosterCodeAttribution
│   ├── Rules/
│   │   ├── IssuerRegistry.swift      # Canonical bank/payment/merchant alias normalization & entity_keys extraction
│   │   ├── EvidenceGuard.swift       # Deterministic validation gate (campaignName != nil, no airline SMS, future cutoffDate clamp, originKey)
│   │   ├── EntryNormalizer.swift     # URL normalization, text+QR deduplication & primary-entry ordering
│   │   ├── FitEvaluator.swift        # Kleene 3-valued (true/false/unknown -> "待定") single-card flat-DNF eligibility engine
│   │   ├── InterestEvaluator.swift   # Dynamic evaluation of user_profile.interest_rules_json + per-offer follow_override
│   │   ├── BalanceCalculator.swift   # Latest progress snapshot selector & signed-sum shared pool balances (same-source checkpoint dominance)
│   │   └── CalendarPlanner.swift     # Wallet auto-expiry scheduling + user-confirmed campaign occurrence expansion
│   ├── Search/
│   │   ├── LocalSearchEngine.swift   # In-memory NLTokenizer + CFStringTransform Pinyin + IssuerRegistry alias + domain synonym scorer (sole in-app search)
│   │   └── SpotlightIndexer.swift    # Write-only CSSearchableIndex publisher for system ⌘Space voucher/offer lookup (no in-app CSUserQuery)
│   ├── Storage/
│   │   ├── DatabaseContainer.swift   # Private GRDB DatabasePool (WAL, v1 7-table schema)
│   │   ├── OfferRepository.swift     # Offers CRUD, Mac-only canonical merge + root-chain lookup, split, trash & in-memory Toast undo
│   │   ├── WalletRepository.swift    # Holdings, participations, progress snapshots, entitlements & balance checkpoints
│   │   ├── SourceRepository.swift    # Mac sources dual-lane queue, stream cursors & dry-run preview helpers
│   │   ├── SyncApplier.swift         # Topological CloudKit inbound import & sync_dirty reconciliation
│   │   └── AttachmentStore.swift     # Content-addressed attachments/<sha256>.<ext> (atomic temp + rename, lazy remote fetch & local cache)
│   ├── Sync/
│   │   ├── CloudKitSyncEngine.swift  # Native CKSyncEngine wrapper (single fixed private zone, uniform merge rule, sync_dirty replay, lazy CKAsset)
│   │   └── CloudKitRecordCodec.swift # Bidirectional CKRecord mapping for 5 synced entities + Attachment CKAsset
│   ├── Notifications/
│   │   └── NotificationReconciler.swift # Stable-ID UNUserNotificationCenter diff (static primary device, Q1/Q2, iOS 60-request window)
│   └── Stores/
│       └── WorkspaceStores.swift     # @MainActor @Observable stores driven by GRDB ValueObservation
│
├── DealRadarAI  [macOS only — depends on DealRadarCore domain contracts, zero DB handles]
│   ├── OMLXClient.swift              # Local HTTP client + lightweight health probe: off + strict json_schema, b512 + off fallback
│   ├── VisionPosterAnalyzer.swift    # Apple Vision square QR decoding (QR# via VNDetectBarcodesRequest); MP# crop deferred to v1.1
│   ├── DiscoverCodec.swift           # Pure single-task Pass 1 UI-first 8-field Discover
│   ├── MatchCodec.swift              # Strict per-request {"match":"A"|...|"NONE"} codec
│   ├── FactAndExtractCodec.swift     # Unified high-recall FactGate(off) + 15-field FactRead(b512) + Fit(DNF) / Planning(on-demand) / Visual QR
│   └── SummarizeCodec.swift          # Explicit user-triggered read-only AI summary (never runs automatically in background)
│
├── DealRadarMacEngine  [macOS only — depends on DealRadarCore + DealRadarAI]
│   ├── Sources/
│   │   ├── SourceAdapter.swift       # Dual-cursor incremental + backfill paging contract with selectionGeneration guard
│   │   ├── MessagesAdapter.swift     # Read-only inbound chat.db reader (guid dedup, live/backfill cursors, attributedBody decode, missing-attachment tolerance)
│   │   ├── WxDBAdapter.swift         # Minimal placeholder port until wx-db upstream contract exists (group rolling window deferred)
│   │   ├── LinkMetadataAdapter.swift # OpenGraph preview via Apple LPMetadataProvider (or minimal read-only HTTPS blocking localhost/loopback)
│   │   └── AirlineMileage/           # Mac-only airline balance refresh (WKWebView login + URLSession JSON replay, Keychain creds)
│   ├── Processing/
│   │   ├── HardCandidateFilter.swift # Decoupled dedup/attribution recall: entity_keys intersection + <=8 full pass + 5-signal Top-8 ranking
│   │   ├── PipelineOrchestrator.swift# Orchestrates same-source Discover -> FactGate/FactRead ordering, Match, Fit, Visual -> EvidenceGuard -> Repositories
│   │   └── InferenceQueue.swift      # Minimal actor queue (live items jump ahead of backfill; fixed concurrency = 2; pending rows retry naturally on wake)
│   └── Backup/
│       └── SnapshotBackupManager.swift # GRDB dbPool.backup(to:) SQLite snapshots + incremental attachment copy + read-only preview & full-replace restore
│
├── DealRadar       [macOS App + MenuBarExtra via Xcode target] -> DealRadarCore, DealRadarAI, DealRadarMacEngine
├── DealRadarIOS    [iPhone App]                                -> DealRadarCore ONLY
└── DealRadarEval   [macOS CLI Runner]                          -> DealRadarCore, DealRadarAI, DealRadarMacEngine
```

---

## 3. Data Model & Storage

Each device maintains one private GRDB `DatabasePool` with `PRAGMA journal_mode = WAL`. Synced domain tables omit hard SQLite `FOREIGN KEY` constraints so out-of-order CloudKit pages never need a deferred retry queue; the domain repositories handle topological writes and explicit cascade cleanup on delete, while UI queries join safely.

The schema consists of **7 total tables**: **5 synced business entity tables** (`offers`, `holdings`, `participations`, `entitlements`, `user_profile`, each carrying a local `sync_dirty` flag for crash-safe CloudKit delivery) and **2 device-local tables** (`sources` on Mac, `local_kv` on both). Progress snapshots and entitlement ledgers are embedded directly as soft-deletable `logs_json` arrays on their parent `participations` and `entitlements` rows—eliminating 2 extra tables, 2 CloudKit record types, cross-table ordering hazards, and orphaned logs after offer consolidation.

### 3.1 Core Value Types

```swift
public struct ScaledQuantity: Codable, Hashable, Sendable {
    /// Uniform fixed scale = 2 (hundredths) across all units:
    ///   1245050 (.cny)     => ¥12,450.50
    ///   350     (.points)  => 3.5 points (supports 0.5-point shared pool deductions)
    ///   150     (.percent) => 1.5% cashback
    ///   10000000 (.miles)  => 100,000 miles (Int64 holds up to 9e16 whole units)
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
```

### 3.2 SQLite Schema (5 Synced + 2 Local = 7 Tables)

```sql
-- 1. [Mac local] Authorized inputs, host-assigned B#/QR# anchors, revisioning & independent Discover/Fact status
CREATE TABLE sources (
    id                 TEXT PRIMARY KEY,
    kind               TEXT NOT NULL,     -- messages | wx_group | wx_official | manual | poster
    stream_key         TEXT NOT NULL,     -- account/group/chat namespace for cursors & revocation
    upstream_id        TEXT,              -- stable upstream ID (message.guid for chat.db, never ROWID)
    sender_id          TEXT,              -- lightweight placeholder for future wx-db sender isolation
    revision           INTEGER NOT NULL DEFAULT 1, -- incremented when late attachments/article body arrive
    received_at        TEXT NOT NULL,     -- ISO-8601 UTC instant
    source_timezone    TEXT NOT NULL,     -- IANA zone, e.g. Asia/Shanghai
    discover_status    TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed | skipped
    fact_status        TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed | skipped
    failure_reason     TEXT,
    raw_text           TEXT NOT NULL DEFAULT '',
    blocks_json        TEXT NOT NULL DEFAULT '[]', -- [{"id":"B1","author":"...","quoted":false,"text":"..."}]
    vision_codes_json  TEXT NOT NULL DEFAULT '[]', -- [{"id":"QR1","kind":"qr","payload":"...","bbox":[x,y,w,h]}]
    asset_hashes_json  TEXT NOT NULL DEFAULT '[]', -- ["<sha256>.png"]
    pending_facts_json TEXT NOT NULL DEFAULT '[]', -- Ambiguous multi-candidate explicit campaign receipts only
    created_at         TEXT NOT NULL,
    updated_at         TEXT NOT NULL,
    UNIQUE(stream_key, upstream_id)
);
CREATE INDEX idx_sources_pending ON sources(discover_status, fact_status, received_at DESC);

-- 2. [Synced] Discoverable offers (Pass 1 UI-first fields, raw evidence timeline, user notes & split AI/user timestamps)
CREATE TABLE offers (
    id                    TEXT PRIMARY KEY,
    -- Pass 1 UI-first 8 fields (populated directly by Discover)
    issuer                TEXT NOT NULL,
    canonical_issuer      TEXT NOT NULL, -- Normalized via IssuerRegistry for indexing & grouping
    entity_keys_json      TEXT NOT NULL DEFAULT '[]', -- All normalized bank/payment/merchant keys for dedup recall
    title                 TEXT NOT NULL,
    benefit               TEXT NOT NULL,
    category              TEXT NOT NULL, -- task_campaign | timed_drop | direct_discount | card_apply | points_bonus
    audience              TEXT NOT NULL, -- all | new_customer | existing_customer | invited | unknown
    cadence               TEXT,          -- nullable, e.g. "每月2次 · 周五至日 · 1日刷新"
    deadline              TEXT,          -- nullable civil date "2026-12-31" or "长期"
    path                  TEXT,          -- nullable concise participation summary
    -- Enrichment, chronological evidence timeline & user notes
    entries_json          TEXT NOT NULL DEFAULT '[]', -- [OfferEntry], deduplicated with primary action first
    rules_json            TEXT NOT NULL DEFAULT '{}', -- OfferRules (Fit DNF + optional user-confirmed planning rules)
    evidence_json         TEXT NOT NULL DEFAULT '[]', -- [OfferEvidence]: raw official excerpts & attributed community tips
    user_notes            TEXT,                       -- user's own freeform notes (never touched by AI)
    ai_summary_markdown   TEXT,                       -- optional on-demand summary generated only when user taps "AI Summarize"
    -- Consolidation (Mac-only canonical ID), user protections, dynamic follow override & trash lifecycle
    canonical_offer_id    TEXT,          -- Mac-only link to canonical offers.id (UI resolves root chain defensively)
    split_from_ids_json   TEXT NOT NULL DEFAULT '[]', -- Explicit user split constraints
    protected_fields_json TEXT NOT NULL DEFAULT '[]', -- Fields locked against AI overwrite
    source_ids_json       TEXT NOT NULL DEFAULT '[]', -- Contributing sources.id list
    follow_override       TEXT,          -- NULL => dynamic user_profile.interest_rules_json; else 'following' | 'not_followed'
    is_favorite           INTEGER NOT NULL DEFAULT 0,
    published_at          TEXT NOT NULL,
    deleted_at            TEXT,          -- non-null => 30-day trash; hard-deleted on expiry/manual purge
    ck_system_fields      BLOB,          -- encoded CKRecord system fields for CKSyncEngine
    sync_dirty            INTEGER NOT NULL DEFAULT 1, -- set to 1 inside write tx, cleared on CKSyncEngine send ack
    created_at            TEXT NOT NULL,
    ai_updated_at         TEXT NOT NULL, -- Advanced by Mac AI enrichment only (never overwrites user state)
    user_updated_at       TEXT           -- Advanced ONLY by explicit user mutations on Mac/iPhone
);
CREATE INDEX idx_offers_feed ON offers(deleted_at, canonical_offer_id, category, published_at DESC);
CREATE INDEX idx_offers_issuer ON offers(deleted_at, canonical_offer_id, canonical_issuer);

-- 3. [Synced] Personal catalog (cards, accounts, memberships & regions only)
CREATE TABLE holdings (
    id               TEXT PRIMARY KEY,
    kind             TEXT NOT NULL, -- card | account | membership | region
    institution      TEXT NOT NULL,
    name             TEXT NOT NULL,
    network          TEXT,          -- unionpay | visa | mastercard | amex | jcb
    tier             TEXT,          -- classic | gold | platinum | infinite
    card_type        TEXT,          -- credit | debit
    last4            TEXT,
    region           TEXT,
    metadata_json    TEXT NOT NULL DEFAULT '{}',
    active           INTEGER NOT NULL DEFAULT 1,
    ck_system_fields BLOB,
    sync_dirty       INTEGER NOT NULL DEFAULT 1,
    created_at       TEXT NOT NULL,
    updated_at       TEXT NOT NULL
);

-- 4. [Synced] Scoped participation per (offer, period, optional holding) with embedded progress snapshots
CREATE TABLE participations (
    id                 TEXT PRIMARY KEY,
    offer_id           TEXT NOT NULL, -- logical ref to offers.id (merged offers resolve to root canonical ID)
    period_key         TEXT NOT NULL, -- e.g. "2026-12", "2026-Q4", "one_time"
    subject_holding_id TEXT,          -- optional logical ref to holdings.id
    enrollment_state   TEXT NOT NULL DEFAULT 'not_enrolled', -- not_enrolled | enrolled | skipped | stopped
    tracking_enabled   INTEGER NOT NULL DEFAULT 0,           -- user opt-in for reminders & tracking list
    reminder_level     TEXT NOT NULL DEFAULT 'off',          -- off | normal | priority | must_grab (opt-in on Track)
    quota_use_ids_json TEXT NOT NULL DEFAULT '[]',           -- Set of unique use action IDs (count = array length)
    logs_json          TEXT NOT NULL DEFAULT '[]',           -- [ProgressSnapshot], soft-deletable set union by id/originKey
    source_ids_json    TEXT NOT NULL DEFAULT '[]',
    ck_system_fields   BLOB,
    sync_dirty         INTEGER NOT NULL DEFAULT 1,
    ai_updated_at      TEXT NOT NULL,
    user_updated_at    TEXT
);
CREATE UNIQUE INDEX idx_participations_scope
    ON participations(offer_id, period_key, COALESCE(subject_holding_id, ''));

-- 5. [Synced] Benefits wallet (6 independent families) with embedded balance/usage ledger & AI origin idempotency
CREATE TABLE entitlements (
    id                      TEXT PRIMARY KEY,
    origin_key              TEXT UNIQUE,   -- deterministic AI idempotency key (null for manual creations)
    family                  TEXT NOT NULL, -- voucher_instance | allowance_pool | points_miles_account | membership_status | standing_privilege | recurring_claim_right
    issuer                  TEXT NOT NULL,
    title                   TEXT NOT NULL,
    value_display           TEXT NOT NULL,
    credential_code         TEXT,
    entry_url               TEXT,
    linked_holding_ids_json TEXT NOT NULL DEFAULT '[]', -- shared pool referenced by multiple cards once
    linked_offer_id         TEXT,          -- optional logical ref to offers.id (UI tolerates deleted parent offers)
    linked_participation_id TEXT,          -- optional logical ref to participations.id (ties delayed award to earned participation)
    period_key              TEXT,          -- e.g. "2026-12" earned period even when delivered in Jan
    issuance_batch_id       TEXT,          -- groups multi-voucher grants from one official notice (R1)
    expires_at              TEXT,          -- nullable civil date or ISO-8601 instant (manual or official)
    buckets_json            TEXT NOT NULL DEFAULT '[]', -- [EntitlementBucket]: official airline expiry batches from API
    metadata_json           TEXT NOT NULL DEFAULT '{}', -- AirlineMetadata (qualifying miles/segments, tier, FF#, lastRefreshedAt)
    logs_json               TEXT NOT NULL DEFAULT '[]', -- [EntitlementLogEntry], soft-deletable set union by id/originKey
    state                   TEXT NOT NULL DEFAULT 'available', -- promised | claimable | available | used | expired
    muted                   INTEGER NOT NULL DEFAULT 0,        -- independent alert mute (Q1)
    source_ids_json         TEXT NOT NULL DEFAULT '[]',
    deleted_at              TEXT,          -- non-null => 30-day trash; hard-deleted on expiry/manual purge
    ck_system_fields        BLOB,
    sync_dirty              INTEGER NOT NULL DEFAULT 1,
    created_at              TEXT NOT NULL,
    system_updated_at       TEXT NOT NULL, -- Advanced by Mac AI / airline API refresh
    user_updated_at         TEXT           -- Advanced ONLY by explicit user edits/uses/calibrations
);
CREATE INDEX idx_entitlements_active ON entitlements(deleted_at, state, expires_at);

-- 6. [Synced] Personal profile, interest rules & reminder routing preferences (single row id = 'default')
CREATE TABLE user_profile (
    id                      TEXT PRIMARY KEY, -- 'default'
    catalog_initialized     INTEGER NOT NULL DEFAULT 0, -- 0 => missing bank is 待定; 1 => missing bank is 不适用
    interest_rules_json     TEXT NOT NULL DEFAULT '[]', -- [InterestRule] evaluated dynamically against offers
    primary_reminder_device TEXT NOT NULL DEFAULT 'auto', -- auto (iPhone if paired, else Mac) | iphone | mac | both
    ck_system_fields        BLOB,
    sync_dirty              INTEGER NOT NULL DEFAULT 1,
    updated_at              TEXT NOT NULL
);

-- 7. [Device local] Atomic control state (dual stream cursors, selectionGeneration, pending_ck_deletes, CKSyncEngine state)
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
    public let kind: EntryKind           // .url | .passphrase (v1.1 adds .miniProgramCrop)
    public let value: String             // exact URL or passphrase (preserves query params & case)
    public let purpose: QRPurpose        // .enrollment | .claim | .redemption | .lookup | .reference
    public let fromPoster: Bool
    public let previewTitle: String?     // optional OpenGraph title from LinkMetadataAdapter
    public let previewDescription: String?
}

public struct OfferEvidence: Codable, Hashable, Sendable {
    public let sourceId: String
    public let blockId: String?          // host-assigned "B1" or "QR1"
    public let kind: EvidenceKind        // .official | .community | .personal
    public let speaker: String?
    public let note: String              // raw attributed excerpt / community report text
    public let observedAt: String        // ISO-8601 UTC instant
}

public struct OfferRules: Codable, Hashable, Sendable {
    public var enrollmentMode: EnrollmentMode? // .manual | .auto | .none | .unknown
    public var paymentChannel: String?         // e.g. "BoC Pay 扫码支付"
    public var validWeekdays: [Int]?           // 1=Mon ... 7=Sun
    public var periodQuota: PeriodQuota?       // {count: 2, period: .monthly, resetDay: 1}
    public var dropSchedule: DropSchedule?
    public var tiers: [SpendTier]?             // [{threshold: ScaledQuantity, reward: String, highestOnly: Bool}]
    public var fitPredicate: FitPredicate?     // Flat DNF: OR of single-card AND clauses + explicit exclusions
}

/// Simplified chronological progress snapshot (replaces 4-state total/delta ledger + 3-state CutoffPrecision).
public struct ProgressSnapshot: Codable, Hashable, Sendable {
    public let id: String                // UUID (manual) or deterministic UUID from originKey (AI)
    public let originKey: String?        // e.g. "<sourceId>:<blockId>:progress" for idempotent AI replay
    public let label: String             // concise display text, e.g. "已消费 ¥2,400", "还差 ¥600", "已达标"
    public let value: ScaledQuantity?    // optional explicit numeric value (scale = 2); nil when achieved without exact spend
    public let isRemainingGap: Bool      // true for "还差 X" notices so UI never fabricates attained totals
    public let isAchieved: Bool          // true when official notice or user marks goal reached
    public let cutoffDate: CivilDate?    // optional stated data-as-of date ("截至12月12日"); nil if undated
    public let isManualOverride: Bool    // true for user edits/overrides (older or undated official snapshots never displace it)
    public let origin: LogOrigin         // .manualMac | .manualIphone | .official | .screenshot
    public let sourceId: String?
    public let sourceBlock: String?
    public let createdAt: String
    public var deletedAt: String?        // soft-delete tombstone so CloudKit set-union never resurrects deleted/undone entries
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
    public var deletedAt: String?        // soft-delete tombstone so CloudKit set-union never resurrects deleted/undone entries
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
- Identical media is deduplicated automatically by SHA-256; SQLite stores only hash strings, never binary blobs.
- Full-resolution original posters are always preserved on Mac (enabling manual long-press for WeChat Mini-Program codes in v1).
- On iPhone, remote attachments download lazily on first view and stay cached locally (no tiered eager/on-demand scheduler or cache-eviction pin state machine—one person's posters and screenshots total only a few hundred MB per year). Offline-created iPhone attachments record their hash in `local_kv` (`pending_asset_uploads`) until CloudKit acknowledges upload.

---

## 4. Core Domain Services & Write Invariants

### 4.1 Lightweight Domain Repositories (GRDB WAL Serialized)

SQLite WAL via GRDB `DatabasePool` already serializes all write transactions natively. Instead of a single monolithic `LibraryWriter` God Actor, writes are organized into four focused repositories sharing the same `DatabaseWriter`:

- **`OfferRepository`:** `commitDiscoveredOffers`, `appendOfferEvidence`, `linkOffers` (**Mac-only** canonical merge + downstream reconciliation), `splitOffer`, `updateOfferFields` (advances `user_updated_at` and locks edited fields in `protected_fields_json`), `updateUserNotes`, `saveOnDemandSummary`, `setFollowOverride`, `softDeleteOffer`, `restoreOffer`, `purgeExpiredTrash` (hard-deletes expired trash offers **and their linked `participations`**, enqueuing CloudKit record deletions for both while never deleting independent owned `entitlements`), and short-lived in-memory Toast undo (5–10 s reversal of recent delete/use/skip actions by soft-deleting/restoring entries without a persistent `action_log` table).
- **`WalletRepository`:** Holdings CRUD; `enableTrackingAndReminders`, `confirmEnrollment`, `setReminderLevel`, `recordPeriodQuotaUse`, `recordProgressSnapshot` / `softDeleteProgressSnapshot` (idempotent upsert/soft-delete inside `participations.logs_json`); `grantEntitlements` (idempotent by `entitlements.origin_key`), `recordEntitlementUse`, `recordBalanceCheckpoint`, `softDeleteEntitlementLog` (idempotent upsert/soft-delete inside `entitlements.logs_json`; shared by official SMS, manual calibration, and Mac airline API refresh).
- **`SourceRepository` (Mac):** `captureSource` (advances stream cursor in `local_kv` inside the same SQLite transaction), `markSourceLaneStatus`, and `previewProposedDiff` (shared dry-run diff preview for D3 reanalysis and G13 Mac import).
- **`SyncApplier`:** `applyCloudKitBatch` (topological parent-before-child import in one transaction without hard SQLite FK blocking, leaving `sync_dirty = 0` for clean remote updates) and `markSynced` / `fetchDirtyRecords` for crash-safe `sync_dirty` outbox replay.

**Offer consolidation (`canonical_offer_id`) invariants:**
1. **Mac-only merge + defensive root-chain resolution:** Merging Offer B into Offer A (`B.canonical_offer_id = A`) is restricted to Mac (preventing cross-device concurrent merge cycles or two-hop divergence). Merging never copies B's `evidence_json` or `entries_json` into A; `splitOffer` simply clears `B.canonical_offer_id = NULL` losslessly. Feed queries hide rows where `canonical_offer_id IS NOT NULL`, while detail views and search routing resolve the root canonical ID via a small in-memory parent-walk loop (with cycle guard) and aggregate all offers pointing to that root so an accidental two-hop chain can never hide evidence.
2. **Downstream record reconciliation:** On Mac merge, `entitlements.linked_offer_id` re-points from B to A. If B has a `participation` for a `(period_key, subject_holding_id)` that A lacks, B's `offer_id` re-points to A. If both A and B already hold a participation in the same scope, A absorbs B's `logs_json` and `quota_use_ids_json` by soft-delete-aware set union before removing B's duplicate row—because logs are embedded inside `participations`, there are zero orphaned child log rows.
3. **Search routing:** When `LocalSearchEngine` or system `⌘Space` Spotlight matches a merged offer B, UI navigation resolves its root canonical ID automatically.

**Transaction & durable sync contract:** No network I/O, Vision processing, or file copying runs inside a GRDB write transaction. Every local write to a synced table sets `sync_dirty = 1` (and records hard-delete IDs in `local_kv` `pending_ck_deletes`) **inside the same SQLite transaction**. After commit, the caller pokes `CloudKitSyncEngine` and asynchronously updates write-only `SpotlightIndexer`. Because `sync_dirty` lives durably in SQLite, a crash between SQLite commit and `CKSyncEngine` state persistence never drops a pending sync—startup scans `sync_dirty = 1` and re-enqueues them.

### 4.2 Deterministic `EvidenceGuard`

Every AI-originated proposal is validated by `EvidenceGuard.validate(proposal, source, existingState)` before reaching `OfferRepository` or `WalletRepository`:

1. **Source authority:** `wx_group` sources may emit only public `Discover` offers or `community_report` (`attributed_other`) entries in `offers.evidence_json`; all personal `confirmed` mutations (`enrollment`, `achievement`, `progress`, `award_delivered`, `claim_unlocked`, `usage`, `balance_checkpoint`) are rejected.
2. **Explicit-campaign gate (`campaignName != nil`):** Automatic `enrollment`, `progress`, and `achievement` mutations require an unambiguous personal official notice with a non-empty `FactRead.campaignName` naming a specific campaign. Generic spending nudges, ordinary spend/refund/bill/OTP alerts, and vague bank-only progress notices (`campaignName == nil`) are deterministically rejected without creating partial tracking records or `pending_facts` clutter.
3. **No airline mileage SMS mutation:** Flight mileage credit, redemption, or balance SMS notices never mutate `entitlements(family = 'points_miles_account')`; Mac official airline API refresh is the sole automatic source for airline balances.
4. **Deterministic idempotency (`originKey`):** Every AI-generated entitlement grant (`<sourceId>:<blockId>:grant:<credentialCode|index>`) and embedded log entry (`<sourceId>:<blockId>:<category>:<index>`) carries a deterministic `originKey`, guaranteeing that D3 reanalysis or late-attachment `sources.revision` reruns never issue duplicate vouchers or double-debit allowances.
5. **Negation & failure safety:** Items with `polarity == .negatedOrFailed` cannot confirm enrollment, mark goals achieved, grant entitlements, or cancel reminders.
6. **Payout stage separation & future-cutoff clamp:** `award_promised` records `state = 'promised'`; `claim_unlocked` records `state = 'claimable'`. Service reservations (`预约确认` / `邀请评价`) never debit `logs_json`. Any `FactRead.cutoffDate` later than `source.receivedAt` is deterministically clamped to `nil`.
7. **Anchor & code ownership check:** Every proposal must cite a valid host-assigned `B#` or `QR#` anchor belonging to `source` with valid unit. Codes classified as `follow`, `support`, `referral`, `reference`, or ambiguous (`ownerOffer == "NONE"`) are blocked from `entries_json`.
8. **User protection & split integrity:** Protected fields (`protected_fields_json`) and `user_notes` are never overwritten by AI, AI writes never advance `user_updated_at`, explicit splits (`split_from_ids_json`) are never auto-merged, and explicitly stopped participations are never restarted by public promotions.

### 4.3 Deterministic Rules, Search & Notification Engines

- **`IssuerRegistry`:** Normalizes issuer, payment-app, and major co-brand merchant aliases (`招商银行`, `招行信用卡`, `掌上生活` → `cmb`; `中石化` → `sinopec`) to populate both `canonical_issuer` and `entity_keys_json` for grouping, search, and dedup recall.
- **`EntryNormalizer`:** Trims whitespace and trailing slashes, lowercases scheme and host, preserves case-sensitive paths and query parameters, merges identical URLs across text links and Vision-decoded poster `QR#` codes into one `OfferEntry` (`fromPoster = true` when corroborated by a poster QR), and orders `.enrollment`/`.claim` entries ahead of `.lookup`/`.reference`.
- **`FitEvaluator`:** Evaluates flat DNF `FitPredicate` clauses using Kleene 3-valued logic (`true` → 适用, `false` → 不适用, `unknown` → **待定**). Conjunctive card requirements must hold on one single active `holdings` row. Before `user_profile.catalog_initialized == 1`, missing holdings evaluate to `.unknown` (待定); afterward, having no holding at a required bank evaluates to `.false`, while holding another card at that bank evaluates specific tier/network checks to `.unknown` (待定). Missing catalog history never proves `new_customer`.
- **`InterestEvaluator`:** Computes each offer's effective follow state dynamically from `offers.follow_override ?? evaluate(user_profile.interest_rules_json, offer)`. Updating a personal interest rule writes a single `user_profile` row (1 `CKRecord`) instead of bulk-mutating hundreds of `offers` rows.
- **`BalanceCalculator`:**
  - *Progress snapshots (`participations.logs_json`, ignoring entries with `deletedAt != nil`):* Because auto-tracking only accepts explicit-campaign official notices (typically 1–3 messages per campaign month), progress is modeled as a simple chronological snapshot timeline rather than a multi-state `total`/`delta` ledger. Headline selection picks the latest active snapshot by `cutoffDate` (falling back to `createdAt` for dated comparison), with one hard invariant: an older official `cutoffDate` or an undated official snapshot (`cutoffDate == nil`) never displaces a newer `isManualOverride` snapshot (undated official notes remain visible in the timeline below). `isRemainingGap` displays directly without fabricating attained totals; `isAchieved` leaves `value` nil unless an exact amount was observed.
  - *Entitlements (`entitlements.logs_json`, ignoring entries with `deletedAt != nil`):* All `deltaMinorUnits` are **signed** (`grant > 0`, `use < 0`, `balanceCheckpoint`/`calibration` = absolute balance) at uniform `scale = 2` (supporting `3.5`-point shared pool balances seamlessly). To compute remaining balance:
    1. Filter out soft-deleted entries (`deletedAt != nil`) and sort by strict total order `(effectiveAt, createdAt, id)`.
    2. Locate the latest `balanceCheckpoint` or `calibration` entry as the baseline.
    3. **Same-source dominance:** Ignore any `use` or `grant` entry sharing the exact same non-nil `sourceId` as that baseline checkpoint (so a single SMS emitting both `usage(-1)` and `balance_checkpoint(5)` displays the usage event in history without subtracting it a second time from `5`).
    4. **Signed sum:** Add `deltaMinorUnits` of all strictly subsequent `grant` / `use` entries from other sources (`balance + delta`, never subtracting negative deltas).
    5. Multi-card shared pools share one `entitlement_id` referenced by `linked_holding_ids_json` and are counted once. Ordinary allowance pools store current balance and optional manual `expires_at` (no automatic annual reset or carryover math); airline accounts read multi-batch expiry directly from `buckets_json` populated by Mac API refresh.
- **User Search (`LocalSearchEngine` + write-only `SpotlightIndexer`):**
  - **Sole in-app search (`LocalSearchEngine`, no SQLite FTS5, no `CSUserQuery` merge):** For personal library sizes (1,000–5,000 offers), `LocalSearchEngine` runs entirely offline in memory on both Mac and iPhone in 1–3 ms using Apple's `NLTokenizer` (Chinese segmentation), `CFStringTransform` (Pinyin & full/initial matching, Simplified/Traditional normalization), `IssuerRegistry` aliases (searching `招行` or `cmb` hits `掌上生活`), and a compact domain synonym table (`贵宾厅` ↔ `龙腾`/`休息室`, `加油` ↔ `中石化`/`中石油`), paired with SwiftUI `.searchable(tokens:suggestedTokens:)` structured filter chips and dynamic saved queries. Zero index drift and zero async dual-engine merging.
  - **Write-only system Spotlight (`SpotlightIndexer`):** Pushes active offers and usable vouchers/entitlements one-way into Apple `CSSearchableIndex` solely for system-wide `⌘Space` lookup and deep linking back into the app (resolving merged offers to their canonical root). Never queried in-app via `CSUserQuery`.
- **`CalendarPlanner` & `NotificationReconciler`:**
  - **Automatic reminders:** Scheduled automatically for explicitly dated wallet items (`entitlements` with `expires_at`, `claim_unlocked` claim deadlines, and airline `buckets_json` expiry batches) even when the parent offer is unfollowed unless `entitlement.muted == true` (**Q1**).
  - **Opt-in campaign reminders:** Enrollment windows, timed drops, and recurring weekday/quota reminders are scheduled **only after the user opts in** ("Track / Set Reminder" on an offer, where `Extract(Planning)` pre-fills suggested times for one-tap confirmation). Merely following an offer never auto-schedules promotional notifications.
  - **Static primary reminder device + Q2 dual redundancy (C8):** Because pure CloudKit Private DB has no real-time online heartbeat, routing uses `user_profile.primary_reminder_device` (`auto` = iPhone when paired / Mac when sync is Off, or explicit `iphone` / `mac` / `both`) for normal and priority reminders, while `reminder_level == .mustGrab` **always** schedules redundant offline reminders on both Mac and iPhone (**Q2**).
  - **Reconciliation & iOS 60-request window:** Reconciles `UNUserNotificationCenter` pending requests by stable ID `"\(slotID):\(offset)"` honoring quiet hours (23:00–08:00) and optional 08:00/21:00 digests. On iOS, schedules occurrences within the next 14–30 days sorted by urgency/fire date and capped at `.prefix(60)` (safely under Apple's 64-request limit). Silent CloudKit push wakeup is treated as **best-effort**; full reconciliation runs deterministically on every foreground launch and background app refresh.

---

## 5. Mac Acquisition, AI Pipeline & Account Refresh

All inference contracts, schemas, and 4B benchmark results are defined in [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md). `DealRadarMacEngine` orchestrates Mac-side ingestion across two clean paths: the **AI offer/fact pipeline** and **standalone airline mileage API refresh**.

### 5.1 Acquisition

- **`MessagesAdapter`:** Read-only pager over authorized inbound `chat.db` rows (including unknown senders and filtered folders, decoding `message.attributedBody` `typedstream` payloads when `message.text` is empty):
  - **Dual cursors in `local_kv`:** Maintains `live_high_water_rowid` (advancing forward for new messages) independently from `backfill_floor_rowid` (stepping backward to `0` during initial history scan) so live capture and historical backfill never collide.
  - **Stable `guid` identity:** Persists `message.guid` as `sources.upstream_id` (never `ROWID`, which can shift across macOS restores/rebuilds).
  - **Attachment tolerance:** Gracefully records missing/evicted `.icloud` attachment placeholders and converts `.heic` images as needed without blocking text capture.
- **`WxDBAdapter` (minimal placeholder):** Minimal upstream port reserved for future user-selected WeChat groups and official-account subscriptions from `wx-db`. v1 ships end-to-end on Messages + manual/poster import + airline API first; multi-message WeChat group rolling-window assembly (`SenderWindowBuilder`) is intentionally deferred until `wx-db`'s real wire contract exists (keeping `sources.sender_id` as a lightweight placeholder).
- **`LinkMetadataAdapter`:** Fetches **card-level preview metadata only** (`og:title`, `og:description`, `og:image`, `<title>`) using Apple's native `LinkPresentation` (`LPMetadataProvider`)—or a minimal read-only HTTPS GET with a ~64 KB cap and simple host check blocking `localhost`/`127.0.0.1`/`::1` (avoiding local oMLX without building a custom DNS-resolving server-side SSRF firewall). Never scrapes full webpage bodies or PDFs in the background, always skips enrollment/claim/redemption action URLs, and respects the `wx-db` boundary for official-account redirects.
- **`AirlineMileage` (Mac-only, sole automatic mileage source):** Reuses interactive `WKWebView` login capture and direct `URLSession` JSON replay (`AirlineMileageAPIClient` + `AirlineMileageAdapters`) to refresh `entitlements(family = 'points_miles_account')` via `WalletRepository.recordBalanceCheckpoint` (updating balances, `buckets_json` expiry batches, and `metadata_json` qualifying miles/segments/tier/refresh status). Airline cookies and tokens reside strictly in the Mac Keychain and never enter SQLite, sync, or backups; iPhone displays synced balances/expiry batches and supports offline manual calibration.

### 5.2 Material Preparation & Inference Queue

- **`VisionPosterAnalyzer`:** Decodes literal square QR payloads (`QR#`) via `VNDetectBarcodesRequest` and passes region locations (withholding semantic URL strings) to the VLM. Full-resolution original posters are always retained in `AttachmentStore` so users can long-press WeChat Mini-Program codes manually in v1; heuristic circular `MP#` auto-cropping and long-poster vertical tiling defer to v1.1 once `wx-db` provides real-world bank posters.
- **`InferenceQueue` (external resident `Qwen3.5-4B-8bit` via oMLX):**
  - oMLX runs as an externally managed local service on `127.0.0.1`; `OMLXClient` runs a lightweight HTTP health probe so offline oMLX pauses inference cleanly while `sources` keeps capturing without errors.
  - Minimal `actor` queue with fixed concurrency of **2** (relying on oMLX's native continuous batching and KV prefix cache): live incoming messages and explicit user actions ("AI Summarize", "Track → Pre-fill Schedule") jump to the front of the queue ahead of historical backfill (skipping `Fit` extraction for already-expired offers).
  - No custom sleep/socket state machine: failed HTTP calls retry briefly (1–2×) and otherwise leave the `sources` row `pending` so the next poll or wake cycle processes it naturally.

### 5.3 Same-Source Ordering & Decoupled Dedup/Attribution Recall

1. **Same-source `Discover → FactGate/FactRead` ordering:** `Discover` and `FactRead` stay strictly decoupled at the prompt level. **Both live incoming messages and historical backfill share one unified high-recall `FactGate(off) → FactRead(b512)` pipeline** (tuned toward ~100% recall on `FactGate` so SMS bursts of OTPs/delivery notices finish in ~400 ms/msg instead of stalling the GPU with serial `b512` runs, while keeping only one inference path to maintain). On any single `sources` row, `FactRead`'s `Match` and persistence wait for same-source `Discover` to commit so mixed "receipt + new offer" messages always resolve cleanly.
2. **Decoupled 3-stage dedup/attribution recall (`HardCandidateFilter`):** Internal offer deduplication and fact attribution do **not** rely on user full-text search:
   - **Stage 1 — Deterministic entity-set pool:** Query non-deleted canonical offers whose `entity_keys_json` intersects the target's normalized bank/payment/merchant keys (catching co-brand mismatches such as `北京银行` vs. `中石化`), excluding hard conflicts (debit vs. credit when both explicitly stated, conflicting regional branches, and `split_from_ids`). `offerDedup` scopes to overlapping campaign windows / recent 60 days; `factAttribution` widens to recent 120 days (including recently closed campaigns for delayed cross-month payouts).
   - **Stage 2 — Small-pool 100% pass-through / Large-pool 5-signal Top-8 ranking:** If the pool has **≤ 8 candidates** (~90% of single-issuer pools in a personal library), send **all candidates** to 4B `Match` (100% recall). Only when > 8 candidates exist, rank by 5 independent signals and take Top 8: exact normalized URL/passphrase match (+100), shared numeric fingerprints such as `5000`/`200`/`25`/`5%` (+25), same `category` (+15), `NLTokenizer` + CJK 2-gram overlap (+0–30), and deadline/time proximity (+10).
   - **Stage 3 — 4B `Match` strict enum:** Invoke `MatchCodec` (`{"match": "A"|"B"|...|"NONE"}`, `thinking: off`).
3. `Extract(Fit)` (flat DNF) and `VisualPoster` (`QR#`) enrich active offers automatically; `Extract(Planning)` runs **only when the user taps "Track / Set Reminder"**; `SummarizeCodec` runs **only when the user taps "AI Summarize"** on an offer detail view. New evidence appends chronologically to `offers.evidence_json` (no background Wiki rewrite).

---

## 6. CloudKit Sync & Snapshot Backups

### 6.1 CloudKit-Only Sync (`CloudKitSyncEngine`)

Sync supports two modes: **CloudKit** (user's same-account Apple CloudKit Private Database, container `iCloud.com.dealradar.sync`) or **Off** (Mac-only local mode with zero sync overhead). WebDAV, custom file-queue transports, QR pairing, and backend migration are intentionally excluded.

- **Native `CKSyncEngine` over one fixed private zone (`RewardsFilterZone`):**
  - Persists `CKSyncEngine.State.Serialization` inside `local_kv` in the same SQLite database.
  - Uses durable **`sync_dirty = 1`** flags on all 5 synced tables (plus `pending_ck_deletes` in `local_kv`) as a crash-safe outbox: local transactions mark `sync_dirty = 1`, `CloudKitSyncEngine` clears `sync_dirty = 0` upon `sentRecordZoneChanges` acknowledgment, and startup replays any remaining dirty rows.
  - Leverages Apple's change tokens, incremental delta fetches, rate-limit backoff, network-recovery retries, and best-effort `CKDatabaseSubscription` silent pushes (`UIBackgroundModes: [remote-notification]` and `aps-environment` on iOS, supplemented by deterministic full reconciliation on every foreground open).
- **Compact 6-Type Record Model & Uniform Merge Rule:**
  - **5 entity record types (`Offer`, `Holding`, `Participation`, `Entitlement`, `UserProfile`):** Each row maps 1:1 to a `CKRecord` storing its `ck_system_fields`. On `serverRecordChanged` conflicts, all 5 entities follow **one uniform personal-app merge rule** (no per-entity special-case state machines):
    1. **User-owned fields** (`follow_override`, `is_favorite`, `deleted_at`, `user_notes`, `protected_fields_json`-locked fields, `enrollment_state`, `tracking_enabled`, `reminder_level`, `entitlement.state`, `muted`, plus `Holding` and `UserProfile` rows) resolve strictly by newer **`user_updated_at`** (or `updated_at`)—background Mac AI enrichment can **never** overwrite an offline iPhone user action.
    2. **Append/embedded array fields** (`protected_fields_json`, `evidence_json`, `source_ids_json`, `split_from_ids_json`, `quota_use_ids_json`, `participations.logs_json`, `entitlements.logs_json`) merge by **ID / `originKey` set union**; for `logs_json` entries carrying `deletedAt`, a non-nil `deletedAt` wins over an active copy so deleted or undone entries never resurrect on concurrent sync.
    3. **AI / system-owned fields** (unprotected offer fields, airline `buckets_json` and `metadata_json`) resolve by newer **`ai_updated_at`** / **`system_updated_at`**.
  - **1 content-addressed `Attachment` record type (`CKAsset`, keyed by `sha256`):** Uploaded once and immutable; iPhone fetches remote assets lazily on first view and caches them locally (no tiered eager/on-demand priority scheduler or cache-eviction state machine).
  - **Sync scope:** Bulk raw `sources` rows, Mac AI diagnostics, and Keychain credentials never enter CloudKit.
- **Topological import without a deferred retry queue:** Incoming `fetchedRecordZoneChanges` batches commit inside one `SyncApplier` SQLite transaction ordered `user_profile` → `holdings` → `offers` → `participations` → `entitlements`. Because logs are embedded inside their parent records and synced tables omit hard SQLite foreign keys, out-of-order pages persist cleanly with zero deferred retry state machine.
- **Full-replace restore / reset via native zone reset:** When Mac performs a full-replace backup restore or explicit library reset, Mac deletes the remote `RewardsFilterZone`, recreates the empty zone with the same name, clears local `ck_system_fields` and `CKSyncEngine` state, marks all restored rows `sync_dirty = 1`, and pushes cleanly. On next sync, iPhone receives Apple's native `zoneDeleted` / `zoneNotFound` signal, wipes its local synced tables and sync state, and re-pulls from scratch.
- **Hard-delete trash expiry:** When 30-day trash expires or is manually emptied, Mac hard-deletes the expired `offers` rows **along with any linked `participations`** (preserving independent owned `entitlements`, whose UI tolerates a missing `linked_offer_id`), records their IDs in `pending_ck_deletes`, and enqueues `CKRecord` deletions through `CKSyncEngine`.
- **Signing & Xcode target alignment (Preflight requirement):** Manage the **macOS app as a standard Xcode target** (via XcodeGen `project.yml` / `.xcodeproj`, matching iOS) with automatic signing for the non-sandboxed CloudKit profile rather than hand-assembling signed bundles via `build-app.sh`. Both macOS ([DealRadar.macOS.entitlements](../scripts/DealRadar.macOS.entitlements)) and iOS ([DealRadarIOS.entitlements](../ios/DealRadarIOS/DealRadarIOS.entitlements) / [ios/project.yml](../ios/project.yml)) carry `iCloud.com.dealradar.sync`, `aps-environment`, and `UIBackgroundModes: [remote-notification]`.

### 6.2 Snapshot Backups (`SnapshotBackupManager`, Mac)

- **Simple snapshot layout:**
  1. Run GRDB's online WAL-safe `dbPool.backup(to:)` (<50 ms) into `<BackupRoot>/<yyyy-MM-dd>/library.sqlite`.
  2. Atomically write `manifest.json` (schema version, timestamp, record counts) last so incomplete backups are never mistaken for valid restore points. Runtime sync state and Keychain credentials are excluded.
  3. Because `<LibraryRoot>/attachments/` is content-addressed and append-only, optional mirroring to an external folder, drive, or NAS simply copies SQLite snapshots and incrementally copies any missing `<sha256>.<ext>` files.
- **Rotation:** Retains 7 daily + 4 weekly automatic SQLite snapshots plus unlimited manual snapshots.
- **Preview & full-replace restore:** Opens the chosen snapshot read-only to preview record counts, then performs a **full replace**—always taking an automatic pre-restore safety snapshot first, replacing the live DB, relaunching, and performing the native `RewardsFilterZone` delete-and-recreate reset (offline dual-DB merge restore is omitted for personal v1 simplicity).

---

## 7. UI Binding & Implementation Plan

SwiftUI workspaces (macOS 3-column workspace + optional trailing Evidence Inspector + menu bar companion; iOS 4-tab Today / Discovery / Tracking / Benefits) observe `DealRadarCore` `@Observable` stores directly and enforce four core presentation contracts:

- **Unified entry rows:** Deduplicated URL (with optional OpenGraph title/description preview), passphrase, and QR rows with primary enrollment or claim actions sorted first and hover/tap QR popovers (plus full-resolution poster view for manual Mini-Program scanning in v1).
- **Native token search & system Spotlight:** In-app `.searchable(tokens:suggestedTokens:)` backed solely by in-memory `LocalSearchEngine` + dynamic saved filters, alongside write-only `CoreSpotlight` indexing for system `⌘Space` voucher/offer lookup.
- **Chronological evidence & notes:** Detail view displays Pass 1 fields, user's own `user_notes`, and chronological attributed official/community evidence rows—plus an explicit **"AI Summarize"** button on Mac when an offer accumulates many fragments.
- **Honest progress & opt-in reminders:** Chronological progress snapshots with direct `isRemainingGap` display, optional manual progress override/memo (never nagging in Today), and a clean **"Track / Set Reminder"** flow with AI-prefilled editable schedule fields.

### Clean-Slate Reuse vs. Retirement Boundary

- **Carry forward into v1:** `AirlineMileageAPIClient` + `AirlineMileageAdapters` + `AirlineWebScraper`, `MessagesReaderService` `attributedBody` decoder, `IssuerLogos` asset bundle, `QRCodeRenderer`, and `EvalFixtures/ai_pipeline/`.
- **Retire / remove:** `CZstdDecompress`, direct WeChat SQLCipher readers, `WebDAV*`, `HybridLogicalClock`, `EventSourcing`, `TransactionAutoProgress`, and `AppleOnDeviceBackend`.

### Preflight + 4-Step Clean-Slate Build Plan

| Step | Scope | Exit Verification |
|---|---|---|
| **Step 0 · Platform Smoke Preflight (15 min)** | Put macOS app under an Xcode target (`project.yml`) with automatic signing alongside iOS; configure matching `iCloud.com.dealradar.sync` entitlements, `aps-environment`, and `UIBackgroundModes: [remote-notification]`; remove stale WebDAV local-network Info.plist copy | Minimal Mac ↔ iPhone `CKSyncEngine` round-trip succeeds on real devices (with best-effort push delivery observed) before domain coding begins |
| **Step 1 · `DealRadarCore` Kernel** | 7-table schema (5 synced with embedded soft-deletable `logs_json`, `sync_dirty`, & split `user_updated_at`/`ai_updated_at` + `sources` + `local_kv`), uniform `scale = 2` `ScaledQuantity`, `IssuerRegistry` (`entity_keys`), focused repositories (`OfferRepository`, `WalletRepository`, `SourceRepository`, `SyncApplier` incl. `originKey` idempotency, Mac-only `canonical_offer_id` merge + root-chain lookup, cascade participation purge, & in-memory Toast undo), `EvidenceGuard`, `EntryNormalizer`, `FitEvaluator` (flat DNF + Kleene 3-valued), `InterestEvaluator`, `BalanceCalculator` (progress snapshot selector + signed-sum shared pool math with same-source checkpoint dominance), `LocalSearchEngine` (`NLTokenizer` + Pinyin + aliases + synonyms), write-only `SpotlightIndexer`, `CalendarPlanner`, `AttachmentStore` | Pure Swift unit tests pass: customer-level `NULL` uniqueness, 2-char CJK + Pinyin + alias search (`招行`/`cmb`/`返现`), `3.5`-point shared pool math, same-source `usage(-1)` + `checkpoint(5)` non-double-debit, `logs_json` soft-delete non-resurrection, `originKey` rerun idempotency, split-timestamp conflict protection, offer merge/split lossless aggregation + 2-hop root resolution, Dec enrollment + older/undated official snapshot not displacing newer manual override, Jan dual-voucher grant/use with `issuance_batch_id` & `period_key`, BoC Pay Fri–Sun 2/month quota set union, trash purge cascading `participations` while preserving `entitlements`, all `EvidenceGuard` blocks (incl. `campaignName == nil`), and URL deduplication |
| **Step 2 · `DealRadarAI` & `DealRadarMacEngine`** | External oMLX `Qwen3.5-4B-8bit` client + health probe, `VisionPosterAnalyzer` (`QR#`), decoupled `Discover(off)` → unified high-recall `FactGate(off)` → 15-field `FactRead(b512)`, `Match` with `entity_keys` + ≤8 full pass / 5-signal Top-8 `HardCandidateFilter`, `Extract(Fit/Planning)`, `SummarizeCodec` (on-demand), dual-cursor `guid`-keyed `MessagesAdapter`, minimal `WxDBAdapter` placeholder, `LPMetadataProvider` OpenGraph `LinkMetadataAdapter`, Mac-only `AirlineMileage` API refresh, minimal 2-concurrency `InferenceQueue` | Passes `EvalFixtures/ai_pipeline/` (Discover, ~100% recall unified FactGate, 15-field FactRead v2, Match reorder + `entity_keys` co-brand recall, Fit DNF 20/20, QR posters) with 0 safety violations, 0 wrong primary QR actions, and verified live priority ahead of backfill |
| **Step 3 · CloudKit Sync, Notifications & Backups** | Native `CloudKitSyncEngine` (`CKSyncEngine` over fixed `RewardsFilterZone`, `sync_dirty` durable outbox, uniform 3-rule conflict merge + `deletedAt` log merge, topological FK-free import, native zone delete/recreate reset, lazy `CKAsset` cache), `NotificationReconciler` (wallet auto-expiry + opt-in campaign reminders + static primary device + Q1/Q2 + iOS 60-request window + foreground full reconcile), `SnapshotBackupManager` (GRDB `backup(to:)` + incremental attachment copy + read-only preview & full-replace restore) | Two-replica merge tests pass (proving Mac AI update never overwrites offline iPhone favorite/follow/protected edit, deleted/undone logs never resurrect, and `sync_dirty` recovers after simulated crash); out-of-order page import & native zone reset verified; iOS 60-notification cap verified; snapshot backup and full-replace restore with safety snapshot verified into an empty root |
| **Step 4 · Native macOS & iOS UI** | Bind macOS and iPhone SwiftUI workspaces to `DealRadarCore` stores with `.searchable(tokens:)` (`LocalSearchEngine`) and write-only `CoreSpotlight` deep linking; update `ios/project.yml` to link `DealRadarCore` only | Both `DealRadar` (macOS) and `DealRadarIOS` (iPhone) build cleanly via Xcode targets with zero AI/ingestion/WebKit-scraper dependencies on iOS, passing end-to-end live scan, CloudKit sync, system Spotlight lookup, airline API refresh, and manual flow checks |
