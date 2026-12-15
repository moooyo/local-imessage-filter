# Rewards Filter — Architecture Specification

**Version 2.3 · 2026-12-16** · [AI Recognition Pipeline](AI_ARCHITECTURE.md) · [Product Requirements](PRD.md)

Rewards Filter is a local-first personal application for macOS and iOS (one Mac and at most one paired iPhone). This document defines the complete clean-slate v1 architecture for Swift 6 implementation, covering module boundaries, SQLite storage, domain invariants, Mac acquisition and AI scheduling, CloudKit sync, snapshot backups, and UI binding.

Companion [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md) specifies the local `Qwen3.5-4B-8bit` inference contracts, prompt policies, and evaluation benchmarks. Historical design studies under `docs/architecture/` are archived reference material.

---

## 1. System Overview & Architectural Boundaries

Rewards Filter separates **Mac-side acquisition and reasoning** from a **shared offline-first domain kernel** that powers both macOS and iPhone.

```text
                    Mac (DealRadar + DealRadarMacEngine)
  ┌─────────────────────────────────────────────────────────────────────┐
  │ Messages (chat.db) ───┐                                             │
  │ wx-db (selected)  ────┼─► SourceAdapter ─► sources (dual-lane queue)│
  │ LinkMeta / Import ────┘         │                                   │
  │                                 ▼                                   │
  │              DealRadarAI (single resident Qwen3.5-4B-8bit)          │
  │              Discover · FactGate/FactRead · Match · Fit/Plan · Sum  │
  │                                 │                                   │
  │                                 ▼                                   │
  │  AirlineMileage ───► EvidenceGuard ──► LibraryWriter (actor)        │
  │  (API only, Keychain)                       │                       │
  └─────────────────────────────────────────────┼───────────────────────┘
                                                ▼
                     ┌──────────────────────────────────────┐
                     │  DealRadarCore (macOS + iOS shared)  │
                     │  SQLite (8 domain + local_kv + FTS5) │
                     │  Ledger · Fit · Planner · Notify     │
                     │  @Observable WorkspaceStores         │
                     └──────────────────┬───────────────────┘
                                        │
                    CloudKitSyncEngine (native CKSyncEngine)
                    Private DB custom zone (RewardsFilterZone) | Off
                                        │
                                        ▼
                       iPhone (DealRadarIOS -> DealRadarCore)
                      Offline browse · manual actions · reminders
```

### Core Decisions

| Dimension | Design Choice |
|---|---|
| **Scope** | Single-user personal app built clean-slate for v1 (no legacy migration layer or distributed consensus). |
| **Device authority** | Mac owns source acquisition, local AI inference, airline API balance refresh, planning, and snapshot backups. iPhone is an offline-first companion for browsing, manual actions, and local reminders. |
| **Compile-time isolation** | `DealRadarIOS` links only `DealRadarCore`. Zero AI, source-reader, or WebKit-capture code exists in the iOS binary. |
| **AI runtime** | One resident local `Qwen3.5-4B-8bit` model served via oMLX. `Discover` and `FactRead` stay strictly decoupled (`Discover(off)` + `FactGate(off)` → `FactRead(b512)` with `off` fallback). No background Wiki rewriting—details show raw chronological evidence + user notes, with an explicit on-demand "AI Summarize" button. |
| **Auto-tracking boundaries** | **Progress:** auto-updates only from personal official notices naming a specific campaign (`enrollment`, `progress`/`remaining_gap`, `achievement`, `claim_unlocked`, `award_delivered`); intermediate spend is optional manual memo. **Airline miles:** Mac official API replay only (no mileage SMS parsing). **Entitlement usage/balance:** clear official debit/remaining-count SMS updates balance directly alongside manual edits (no automatic manual-vs-SMS corroboration or Q4 conflict state machine). **External links:** OpenGraph link-card metadata preview only (`og:title`/`og:description`/`og:image`). **Notifications:** automatic only for dated wallet items (vouchers, claim rights, airline expiring miles); campaign reminders are opt-in when the user taps "Track / Set Reminder". |
| **Write authority** | A single serialized `LibraryWriter` actor owns every mutation, backed by deterministic `EvidenceGuard` checks (including future-cutoff clamping) and exact scaled-integer ledgers. |
| **Sync & backup** | Native Apple **`CKSyncEngine`** over the user's CloudKit Private Database (or **Off** for Mac-only use; WebDAV dropped), paired with Mac GRDB online `backup()` snapshots and deduplicated attachments. |
| **App Groups** | None. All macOS and iOS workflows run directly inside the main app bundles (`dev.moooyo.rewardsfilter`). |

---

## 2. Package & Target Graph

The workspace consists of **3 SwiftPM libraries**, **2 SwiftUI app targets**, and **1 macOS CLI evaluation runner**.

```text
Package.swift (swift-tools-version: 6.2 · macOS 26 / iOS 26 · GRDB 7)
│
├── DealRadarCore  [macOS + iOS — depends ONLY on GRDB + Apple system frameworks]
│   ├── Domain/
│   │   ├── ValueTypes.swift          # ScaledQuantity, CivilDate, CutoffPrecision, DropSchedule, OfferCategory(5), AudienceScope(5), WalletFamily(6)
│   │   ├── OfferModels.swift         # OfferRecord, OfferEntry, OfferRules, OfferEvidence
│   │   ├── ParticipationModels.swift # HoldingRecord, ParticipationRecord, ProgressLogRecord
│   │   ├── EntitlementModels.swift   # EntitlementRecord, EntitlementBucket, AirlineMetadata, EntitlementLogRecord
│   │   ├── SourceModels.swift        # SourceRecord, SourceBlock (B1/B2), VisionCodeRegion (QR1/MP1)
│   │   └── AIContracts.swift         # Value contracts for DiscoverCard, MatchChoice, FactReadItem(14 fields), PosterCodeAttribution
│   ├── Rules/
│   │   ├── IssuerRegistry.swift      # Lightweight canonical bank/issuer alias normalization
│   │   ├── EvidenceGuard.swift       # Deterministic validation gate (explicit campaign check + future cutoffDate clamp)
│   │   ├── EntryNormalizer.swift     # URL normalization, text+QR deduplication, primary-entry ordering & miniProgramCrop retention
│   │   ├── FitEvaluator.swift        # Kleene 3-valued (true/false/unknown -> "待定") single-card flat-DNF eligibility engine
│   │   ├── LedgerCalculator.swift    # Progress cutoff dominance (unknown-cutoff safe) & shared pool balances
│   │   └── CalendarPlanner.swift     # Wallet expiry scheduling + user-confirmed campaign occurrence expansion
│   ├── Storage/
│   │   ├── DatabaseContainer.swift   # Private GRDB DatabasePool (WAL, v1 schema + local_kv + trigram FTS5)
│   │   ├── LibraryWriter.swift       # Single serialized actor owning typed commands, canonical merge, dry-run diff & in-memory Toast undo
│   │   └── AttachmentStore.swift     # Content-addressed attachments/<sha256>.<ext> (atomic temp + rename, unsynced-origin pin)
│   ├── Sync/
│   │   ├── CloudKitSyncEngine.swift  # Native CKSyncEngine wrapper (single fixed private zone, table merge rules, CKAsset priority)
│   │   └── CloudKitRecordCodec.swift # Bidirectional CKRecord mapping for 5 mutable entities, 2 immutable ledgers & attachments
│   ├── Notifications/
│   │   └── NotificationReconciler.swift # Stable-ID UNUserNotificationCenter diff (Q1, Q2, iOS 60-request priority budget)
│   └── Stores/
│       └── WorkspaceStores.swift     # @MainActor @Observable stores driven by GRDB ValueObservation
│
├── DealRadarAI  [macOS only — depends on DealRadarCore domain contracts, zero DB handles]
│   ├── OMLXClient.swift              # Local HTTP client: off + strict json_schema, b512 + off fallback, sleep/socket retry
│   ├── VisionPosterAnalyzer.swift    # Apple Vision QR decoding (QR#) + OCR/Rect/radial-energy Mini-Program detection (MP#) + long-poster tiling
│   ├── DiscoverCodec.swift           # Pure single-task Pass 1 UI-first 8-field Discover
│   ├── MatchCodec.swift              # Strict per-request {"match":"A"|...|"NONE"} codec
│   ├── FactAndExtractCodec.swift     # Pure FactGate(off) + 14-field FactRead(b512) + Fit(DNF) / Planning(on-demand) / Visual QR+MP
│   └── SummarizeCodec.swift          # Explicit user-triggered read-only AI summary (never runs automatically in background)
│
├── DealRadarMacEngine  [macOS only — depends on DealRadarCore + DealRadarAI]
│   ├── Sources/
│   │   ├── SourceAdapter.swift       # Incremental + backfill paging contract with selectionGeneration guard
│   │   ├── MessagesAdapter.swift     # Read-only inbound chat.db reader (known, unknown & filtered senders + attributedBody typedstream decode)
│   │   ├── WxDBAdapter.swift         # Future wx-db API port (minimal interface until upstream contract exists)
│   │   ├── LinkMetadataAdapter.swift # SSRF-hardened read-only HTTPS OpenGraph card metadata fetcher (title/desc/image only)
│   │   └── AirlineMileage/           # Mac-only airline balance refresh (WKWebView login + URLSession JSON replay, Keychain creds)
│   ├── Processing/
│   │   ├── SenderWindowBuilder.swift # SQLite-backed per-(stream_key, sender_id) rolling window isolation surviving restarts
│   │   ├── HardCandidateFilter.swift # Split deterministic prefilter (offerDedup vs factAttribution) using IssuerRegistry
│   │   ├── PipelineOrchestrator.swift# Orchestrates same-source Discover -> FactRead ordering, Match, Fit, Visual -> EvidenceGuard -> LibraryWriter
│   │   └── MacInferenceScheduler.swift # Lightweight 2-priority actor queue (High: live/interactive, Low: backfill; max 2-4 total, 1 heavy b512/VLM)
│   └── Backup/
│       └── SnapshotBackupManager.swift # GRDB dbPool.backup(to:) SQLite snapshots + incremental content-addressed attachment copy + preview restore
│
├── DealRadar       [macOS App + MenuBarExtra] -> DealRadarCore, DealRadarAI, DealRadarMacEngine
├── DealRadarIOS    [iPhone App]               -> DealRadarCore ONLY
└── DealRadarEval   [macOS CLI Runner]         -> DealRadarCore, DealRadarAI, DealRadarMacEngine
```

---

## 3. Data Model & Storage

Each device maintains one private GRDB `DatabasePool` with `PRAGMA journal_mode = WAL`. Synced domain tables omit hard SQLite `FOREIGN KEY` constraints so out-of-order CloudKit pages never need a deferred retry queue; `LibraryWriter` handles topological writes and explicit cascade cleanup on delete, while UI queries join safely. The schema consists of **8 normalized domain tables**, **1 tiny `local_kv` control table** (for atomic cursors, `unsynced_assets` pins, and `CKSyncEngine` state serialization), and **1 derived FTS5 index**, using typed JSON columns for compact nested structures.

### 3.1 Core Value Types

```swift
public struct ScaledQuantity: Codable, Hashable, Sendable {
    public let minorUnits: Int64   // Fixed precision by unit: currencies scale=2 (1245050 => 12450.50); counts/points/miles/percent scale=0
    public let unit: MeasureUnit   // .cny | .usd | .hkd | .count | .points | .miles | .percent

    public var scale: Int {
        switch unit {
        case .cny, .usd, .hkd: return 2
        case .count, .points, .miles, .percent: return 0
        }
    }
}

public struct CivilDate: Codable, Hashable, Comparable, Sendable {
    public let year: Int           // Stored as ISO "YYYY-MM-DD" in SQLite
    public let month: Int
    public let day: Int
}

public enum CutoffPrecision: String, Codable, Hashable, Sendable {
    case exact      // Explicit ISO-8601 instant stated in source or user input
    case civilDate  // Explicit date ("截至12月12日") without time-of-day
    case unknown    // No data-as-of date stated; never silently overwrites newer manual totals
}

public struct DropSchedule: Codable, Hashable, Sendable {
    public let cadence: DropCadence // .daily | .weekly | .monthly | .oneTime
    public let hour: Int            // 0...23 in governing timezone
    public let minute: Int          // 0...59
    public let timezone: String     // IANA identifier, e.g. "Asia/Shanghai"
}
```

### 3.2 SQLite Schema (8 Domain Tables + `local_kv` + FTS5)

```sql
-- 1. Authorized inputs, host-assigned B#/QR#/MP# anchors, revisioning & independent Discover/Fact status
CREATE TABLE sources (
    id                 TEXT PRIMARY KEY,
    kind               TEXT NOT NULL,     -- messages | wx_group | wx_official | manual | poster
    stream_key         TEXT NOT NULL,     -- account/group/chat namespace for cursors & revocation
    upstream_id        TEXT,              -- upstream message/article ID for capture deduplication
    sender_id          TEXT,              -- stable sender ID (isolation key for wx_group)
    revision           INTEGER NOT NULL DEFAULT 1, -- incremented when late attachments/article body arrive
    received_at        TEXT NOT NULL,     -- ISO-8601 UTC instant
    source_timezone    TEXT NOT NULL,     -- IANA zone, e.g. Asia/Shanghai
    discover_status    TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed | skipped
    fact_status        TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed | skipped
    failure_reason     TEXT,
    raw_text           TEXT NOT NULL DEFAULT '',
    blocks_json        TEXT NOT NULL DEFAULT '[]', -- [{"id":"B1","author":"...","quoted":false,"text":"..."}]
    vision_codes_json  TEXT NOT NULL DEFAULT '[]', -- [{"id":"QR1","kind":"qr","payload":"...","bbox":[x,y,w,h]}, {"id":"MP1","kind":"mini_program","payload":null,"bbox":[...]}]
    asset_hashes_json  TEXT NOT NULL DEFAULT '[]', -- ["<sha256>.png"]
    pending_facts_json TEXT NOT NULL DEFAULT '[]', -- Ambiguous multi-candidate explicit campaign receipts only
    created_at         TEXT NOT NULL,
    updated_at         TEXT NOT NULL,
    UNIQUE(stream_key, upstream_id)
);
CREATE INDEX idx_sources_pending ON sources(discover_status, fact_status, received_at DESC);
CREATE INDEX idx_sources_sender_window ON sources(stream_key, sender_id, received_at DESC);

-- 2. Discoverable offers (Pass 1 UI-first fields + raw evidence timeline, user notes & optional manual AI summary)
CREATE TABLE offers (
    id                    TEXT PRIMARY KEY,
    -- Pass 1 UI-first 8 fields (populated directly by Discover)
    issuer                TEXT NOT NULL,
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
    -- Consolidation (enforced single-hop canonical ID), user protections, attention & trash lifecycle
    canonical_offer_id    TEXT,          -- single-hop link to canonical offers.id (raw evidence/entries stay on original row)
    split_from_ids_json   TEXT NOT NULL DEFAULT '[]', -- Explicit user split constraints
    protected_fields_json TEXT NOT NULL DEFAULT '[]', -- Fields locked against AI overwrite
    source_ids_json       TEXT NOT NULL DEFAULT '[]', -- Contributing sources.id list
    follow_state          TEXT NOT NULL DEFAULT 'following', -- following | not_followed
    is_favorite           INTEGER NOT NULL DEFAULT 0,
    published_at          TEXT NOT NULL,
    deleted_at            TEXT,          -- non-null => 30-day trash; hard-deleted on expiry/manual purge
    ck_system_fields      BLOB,          -- encoded CKRecord system fields for CKSyncEngine
    created_at            TEXT NOT NULL,
    updated_at            TEXT NOT NULL
);
CREATE INDEX idx_offers_feed ON offers(deleted_at, canonical_offer_id, follow_state, category, published_at DESC);
CREATE INDEX idx_offers_issuer ON offers(deleted_at, canonical_offer_id, issuer);

-- Derived local full-text search index (trigram tokenizer supports 3+ char CJK substring matching;
-- 1-2 char Chinese queries such as "招行"/"返现"/"加油" fall back to LIKE across issuer/title/benefit/path/user_notes;
-- rebuildable from offers, paired with LIKE lookup on entitlements and holdings; hits on merged offers redirect to canonical_offer_id)
CREATE VIRTUAL TABLE offers_fts USING fts5(
    offer_id UNINDEXED,
    issuer, title, benefit, path, user_notes, ai_summary_markdown,
    tokenize = 'trigram'
);

-- 3. Personal catalog (cards, accounts, memberships & regions only)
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
    created_at       TEXT NOT NULL,
    updated_at       TEXT NOT NULL
);

-- 4. Scoped participation per (offer, period, optional holding)
CREATE TABLE participations (
    id                 TEXT PRIMARY KEY,
    offer_id           TEXT NOT NULL, -- logical ref to offers.id (merged offers resolve to canonical_offer_id)
    period_key         TEXT NOT NULL, -- e.g. "2026-12", "2026-Q4", "one_time"
    subject_holding_id TEXT,          -- optional logical ref to holdings.id
    enrollment_state   TEXT NOT NULL DEFAULT 'not_enrolled', -- not_enrolled | enrolled | skipped | stopped
    tracking_enabled   INTEGER NOT NULL DEFAULT 0,           -- user opt-in for reminders & tracking list
    reminder_level     TEXT NOT NULL DEFAULT 'off',          -- off | normal | priority | must_grab (opt-in on Track)
    quota_use_ids_json TEXT NOT NULL DEFAULT '[]',           -- Set of unique use action IDs (count = array length)
    source_ids_json    TEXT NOT NULL DEFAULT '[]',
    ck_system_fields   BLOB,
    updated_at         TEXT NOT NULL
);
CREATE UNIQUE INDEX idx_participations_scope
    ON participations(offer_id, period_key, COALESCE(subject_holding_id, ''));

-- 5. Exact scaled-integer progress ledger (optional manual memo + explicit campaign official notices)
CREATE TABLE progress_logs (
    id               TEXT PRIMARY KEY,
    participation_id TEXT NOT NULL,   -- logical ref to participations.id
    goal_key         TEXT NOT NULL DEFAULT 'default', -- identifies goal/tier within a participation
    kind             TEXT NOT NULL, -- total | delta | remaining_gap | achieved
    minor_units      INTEGER,       -- null when kind = 'achieved' without a known exact spend (precision fixed by unit)
    unit             TEXT NOT NULL, -- cny | usd | hkd | count | points | miles | percent
    cutoff_at        TEXT,          -- nullable data-as-of UTC instant or civil date (null when unstated)
    cutoff_precision TEXT NOT NULL DEFAULT 'unknown', -- exact | civil_date | unknown
    origin           TEXT NOT NULL, -- manual_mac | manual_iphone | official | screenshot
    source_id        TEXT,          -- optional local ref to sources.id
    source_block     TEXT,          -- e.g. "B1"
    superseded_by_id TEXT,
    created_at       TEXT NOT NULL
);
CREATE INDEX idx_progress_part ON progress_logs(participation_id, goal_key, cutoff_at DESC);

-- 6. Benefits wallet (6 independent families)
CREATE TABLE entitlements (
    id                      TEXT PRIMARY KEY,
    family                  TEXT NOT NULL, -- voucher_instance | allowance_pool | points_miles_account | membership_status | standing_privilege | recurring_claim_right
    issuer                  TEXT NOT NULL,
    title                   TEXT NOT NULL,
    value_display           TEXT NOT NULL,
    credential_code         TEXT,
    entry_url               TEXT,
    linked_holding_ids_json TEXT NOT NULL DEFAULT '[]', -- shared pool referenced by multiple cards once
    linked_offer_id         TEXT,          -- optional logical ref to offers.id
    linked_participation_id TEXT,          -- optional logical ref to participations.id (ties delayed award to earned participation)
    period_key              TEXT,          -- e.g. "2026-12" earned period even when delivered in Jan
    issuance_batch_id       TEXT,          -- groups multi-voucher grants from one official notice (R1)
    expires_at              TEXT,          -- nullable civil date or ISO-8601 instant (manual or official)
    buckets_json            TEXT NOT NULL DEFAULT '[]', -- [EntitlementBucket]: official airline expiry batches from API
    metadata_json           TEXT NOT NULL DEFAULT '{}', -- structured airline fields (qualifying miles/segments, tier, FF#, lastRefreshAt)
    state                   TEXT NOT NULL DEFAULT 'available', -- promised | claimable | available | used | expired
    muted                   INTEGER NOT NULL DEFAULT 0,        -- independent alert mute (Q1)
    source_ids_json         TEXT NOT NULL DEFAULT '[]',
    deleted_at              TEXT,          -- non-null => 30-day trash; hard-deleted on expiry/manual purge
    ck_system_fields        BLOB,
    created_at              TEXT NOT NULL,
    updated_at              TEXT NOT NULL
);
CREATE INDEX idx_entitlements_active ON entitlements(deleted_at, state, expires_at);

-- 7. Entitlement balance and usage ledger (append-only manual & explicit official SMS / airline API updates)
CREATE TABLE entitlement_logs (
    id                TEXT PRIMARY KEY,
    entitlement_id    TEXT NOT NULL,  -- logical ref to entitlements.id
    kind              TEXT NOT NULL,  -- grant | use | balance_checkpoint | calibration
    delta_minor_units INTEGER NOT NULL, -- precision fixed by unit (currencies=2, counts/points/miles=0)
    unit              TEXT NOT NULL,
    effective_at      TEXT NOT NULL,
    origin            TEXT NOT NULL,  -- manual_mac | manual_iphone | official | airline_api
    source_id         TEXT,           -- optional local ref to sources.id
    source_block      TEXT,
    created_at        TEXT NOT NULL
);
CREATE INDEX idx_ent_logs_ent ON entitlement_logs(entitlement_id, effective_at DESC);

-- 8. Synced personal profile & interest rules (single row id = 'default')
CREATE TABLE user_profile (
    id                  TEXT PRIMARY KEY, -- 'default'
    catalog_initialized INTEGER NOT NULL DEFAULT 0, -- 0 => missing bank evaluates to 待定; 1 => missing bank evaluates to 不适用
    interest_rules_json TEXT NOT NULL DEFAULT '[]', -- personal visibility / follow preference rules
    ck_system_fields    BLOB,
    updated_at          TEXT NOT NULL
);

-- 9. Atomic local control state (stream cursors, selectionGeneration, unsynced_assets, CKSyncEngine.State.Serialization)
CREATE TABLE local_kv (
    key        TEXT PRIMARY KEY,
    value_blob BLOB NOT NULL,
    updated_at TEXT NOT NULL
);
```

### 3.3 Typed JSON Column Contracts

```swift
public struct OfferEntry: Codable, Hashable, Sendable {
    public let label: String             // e.g. "海报报名页链接", "小程序报名码", "活动口令"
    public let kind: EntryKind           // .url | .passphrase | .miniProgramCrop
    public let value: String             // exact URL or passphrase (preserves query params & case)
    public let purpose: QRPurpose        // .enrollment | .claim | .redemption | .lookup | .reference
    public let fromPoster: Bool
    public let qrAssetHash: String?      // cropped original image for circular WeChat Mini-Program codes
    public let previewTitle: String?     // optional OpenGraph title from LinkMetadataAdapter
    public let previewDescription: String?
}

public struct OfferEvidence: Codable, Hashable, Sendable {
    public let sourceId: String          // exact sources.id even for multi-message sender windows
    public let blockId: String?          // host-assigned "B1", "QR1", or "MP1"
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

public struct EntitlementBucket: Codable, Hashable, Sendable {
    public let label: String             // e.g. "2027-03 到期里程"
    public let quantity: ScaledQuantity
    public let expiresAt: CivilDate?
}

public struct AirlineMetadata: Codable, Hashable, Sendable {
    public var programName: String?
    public var memberNumber: String?
    public var eliteTier: String?
    public var qualifyingMiles: Int64?
    public var qualifyingSegments: Double?
    public var lastRefreshedAt: String?  // ISO-8601 UTC instant
    public var sessionNeedsReauth: Bool
}
```

### 3.4 Content-Addressed Attachment Storage (`AttachmentStore`)

- Files live at `<LibraryRoot>/attachments/<sha256>.<ext>`.
- Writes stream to `<LibraryRoot>/attachments/.tmp-<uuid>`, call `fsync`, and atomically `rename()` into place.
- Identical media is deduplicated automatically by SHA-256; SQLite stores only hash strings, never binary blobs.
- On iPhone, attachments created locally while offline carry an `unsynced` pin in `local_kv` until CloudKit acknowledges upload; cache eviction never deletes pinned or active-credential assets.

---

## 4. Core Domain Services & Write Invariants

### 4.1 Serialized `LibraryWriter` Actor

Every local and CloudKit-inbound mutation passes through typed commands on a single `LibraryWriter` actor:

- **Sources & Offers:** `captureSource`, `markSourceLaneStatus`, `commitDiscoveredOffers`, `appendOfferEvidence`, `linkOffers` (enforces single-hop `canonical_offer_id` and reconciles downstream participations/entitlements), `splitOffer`, `updateOfferFields`, `updateUserNotes`, `saveOnDemandSummary`, `setFollowState`, `softDeleteOffer`, `restoreOffer`, `purgeExpiredTrash` (hard-deletes expired trash rows and enqueues CloudKit record deletions; never cascade-deletes independent owned entitlements).
- **Participation & Progress:** `enableTrackingAndReminders` (user opt-in confirming suggested schedule), `confirmEnrollment`, `setReminderLevel`, `recordPeriodQuotaUse`, `recordProgressObservation`.
- **Benefits Wallet:** `grantEntitlements`, `recordEntitlementUse`, `recordBalanceCheckpoint` (used by official SMS, manual calibration, and Mac airline API refresh).
- **Dry-Run Preview, Short-Term Undo & Sync:** `previewProposedDiff` (shared preview path for A5 text corrections, D3 reanalysis rule changes, and G13 Mac import), short-lived in-memory Toast undo (5–10 s reversal of recent delete/use/skip actions without a persistent `action_log` table), and `applyCloudKitBatch` (topological parent-before-child import in one transaction without hard SQLite FK blocking).

**Offer consolidation (`canonical_offer_id`) invariants:**
1. **Evidence & entries stay on their original row:** Merging Offer B into Offer A (`B.canonical_offer_id = A`) never copies B's `evidence_json` or `entries_json` into A. Feed queries hide rows where `canonical_offer_id IS NOT NULL`, while detail views dynamically aggregate `WHERE id = A OR canonical_offer_id = A`. Consequently `splitOffer` simply clears `B.canonical_offer_id = NULL` and restores both offers losslessly.
2. **Downstream record reconciliation:** On Mac merge, if B has existing `participations` or `entitlements.linked_offer_id`, `LibraryWriter` re-points `entitlements.linked_offer_id` to A and re-points B's `participations.offer_id` to A when A has no participation for the same `(period_key, subject_holding_id)`. If both A and B already have a participation in the same scope, B's `progress_logs` re-parent to A's participation, `quota_use_ids_json` merges by set union, and the duplicate row is removed.
3. **Search routing:** When `offers_fts` matches a merged offer B, UI navigation automatically routes to `B.canonical_offer_id ?? B.id`.

**Transaction contract:** No network I/O, Vision processing, or file copying runs inside a GRDB write transaction. Every business mutation atomically commits its domain table changes, `offers_fts` update, and `CKSyncEngine` pending-change enqueue signal in one transaction. Source capture advances its stream cursor in `local_kv` inside the same transaction as inserting into `sources`.

### 4.2 Deterministic `EvidenceGuard`

Every AI-originated proposal is validated by `EvidenceGuard.validate(proposal, source, existingState)` before reaching `LibraryWriter`:

1. **Source authority:** `wx_group` sources may emit only public single-sender `Discover` offers or `community_report` (`attributed_other`) entries in `offers.evidence_json`; all personal `confirmed` mutations (`enrollment`, `achievement`, `progress`, `award_delivered`, `claim_unlocked`, `usage`, `balance_checkpoint`) are rejected.
2. **Explicit-campaign requirement for progress:** Automatic `enrollment`, `progress`, and `achievement` mutations require an unambiguous personal official notice naming a specific campaign. Generic spending nudges, ordinary spend/refund/bill/OTP alerts, and vague progress messages without an identifiable campaign are silently skipped (never creating partial tracking records or `pending_facts` clutter).
3. **No airline mileage SMS mutation:** Flight mileage credit, redemption, or balance SMS notices never mutate `entitlements(family = 'points_miles_account')`; Mac official airline API refresh is the sole automatic source for airline balances.
4. **Negation & failure safety:** Items with `polarity == .negatedOrFailed` cannot confirm enrollment, mark goals achieved, grant entitlements, or cancel reminders.
5. **Payout stage separation & future-cutoff clamp:** `award_promised` records `state = 'promised'`; `claim_unlocked` records `state = 'claimable'`. Service reservations (`预约确认` / `邀请评价`) never debit `entitlement_logs`. Any `FactRead.cutoffDate` later than `source.receivedAt` is deterministically clamped to `nil` (`cutoff_precision = .unknown`).
6. **Anchor & code ownership check:** Every proposal must cite a valid host-assigned `B#`, `QR#`, or `MP#` anchor belonging to `source` with valid scale/unit. Codes classified as `follow`, `support`, `referral`, `reference`, or ambiguous (`ownerOffer == "NONE"`) are blocked from `entries_json`.
7. **User protection & split integrity:** Protected fields (`protected_fields_json`) and `user_notes` are never overwritten by AI, explicit splits (`split_from_ids_json`) are never auto-merged, and explicitly stopped participations are never restarted by public promotions.

### 4.3 Deterministic Rules Engines

- **`IssuerRegistry`:** Normalizes issuer display variants (`招商银行`, `招行信用卡`, `掌上生活` → canonical issuer ID) for `HardCandidateFilter` and institution grouping without requiring a nationwide card-product database.
- **`EntryNormalizer`:** Trims whitespace and trailing slashes, lowercases scheme and host, and preserves case-sensitive paths and query parameters. Merges identical URLs across text links and Vision-decoded poster `QR#` codes into one `OfferEntry` (`fromPoster = true` when corroborated by a poster QR), orders `.enrollment`/`.claim` entries ahead of `.lookup`/`.reference`, and retains confirmed `MP#` circular WeChat Mini-Program codes as cropped `.miniProgramCrop` entries.
- **`FitEvaluator`:** Evaluates flat DNF `FitPredicate` clauses using Kleene 3-valued logic (`true` → 适用, `false` → 不适用, `unknown` → **待定**). Conjunctive card requirements (e.g. `Bank A` + `Visa` + `Platinum`) must hold on one single active `holdings` row. Catalog initialization state lives in `user_profile.catalog_initialized`: before initialization (`0`), missing holdings evaluate to `.unknown` (待定); after initialization (`1`), having no holding at a required bank evaluates to `.false`, while holding another card at that bank evaluates specific tier/network checks to `.unknown` (待定). Missing catalog history never proves `new_customer`.
- **`LedgerCalculator`:**
  - *Progress:* Partitioned by `(participation_id, goal_key)`. Selects the latest non-superseded `total` row with a known `cutoff_at` (`cutoff_precision != .unknown`) and adds only `delta` rows with `cutoff_at > checkpoint.cutoff_at`. Older official totals and undated totals never silently displace newer manual totals—undated totals display as a comparison note. `remaining_gap` rows display directly without fabricating attained totals; `achieved` rows leave `minor_units` null unless an exact total is independently observed.
  - *Entitlements:* Computes remaining balance per `entitlement_id` from the latest `balance_checkpoint` (or `calibration`) plus subsequent `grant` rows minus subsequent `use` rows. Official explicit debit (`已核销 1 次`) and explicit remaining-count (`剩余 5 次`) SMS write directly to `entitlement_logs` alongside manual taps—no automatic SMS-to-manual corroboration matching or conflict state machine; the user can manually calibrate or undo at any time. Multi-card shared pools share a single `entitlement_id` referenced by `linked_holding_ids_json` and are counted once. Ordinary allowance pools store only current balance and optional manual `expires_at` (no automatic annual reset or carryover math engine); airline accounts read multi-batch expiry directly from `buckets_json` populated by Mac API refresh.
- **`CalendarPlanner` & `NotificationReconciler`:**
  - **Automatic reminders:** Scheduled automatically for explicitly dated wallet items (`entitlements` with `expires_at`, `claim_unlocked` claim deadlines, and airline `buckets_json` expiry batches) even when the parent offer is unfollowed unless `entitlement.muted == true` (**Q1**).
  - **Opt-in campaign reminders:** Enrollment windows, timed drops, and recurring weekday/quota reminders are scheduled **only after the user opts in** ("Track / Set Reminder" on an offer, where `Extract(Planning)` pre-fills suggested times for one-tap confirmation). Merely following an offer never auto-schedules promotional notifications.
  - **Reconciliation & iOS budget:** Reconciles `UNUserNotificationCenter` pending requests by stable ID `"\(slotID):\(offset)"` honoring quiet hours (23:00–08:00) and optional 08:00/21:00 digests. On iOS, enforces a **60-request priority budget** (staying safely under Apple's 64-notification limit, prioritizing imminent `must_grab` and actionable deadlines and refilling on foreground, silent CloudKit push, and background refresh). Redundant offline scheduling across both Mac and iPhone applies only when `reminder_level == .mustGrab` (**Q2**).

---

## 5. Mac Acquisition, AI Pipeline & Account Refresh

All inference contracts, schemas, and 4B benchmark results are defined in [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md). `DealRadarMacEngine` orchestrates Mac-side ingestion across two clean paths: the **AI offer/fact pipeline** and **standalone airline mileage API refresh**.

### 5.1 Acquisition

- **`MessagesAdapter`:** Read-only incremental and historical pager over authorized inbound `chat.db` rows (including unknown senders and filtered folders, decoding `message.attributedBody` `typedstream` payloads when `message.text` is empty), persisting raw inputs into `sources` (`discover_status = 'pending'`, `fact_status = 'pending'`) and advancing the stream cursor in `local_kv` inside the same SQLite transaction.
- **`WxDBAdapter`:** Minimal upstream port for user-selected WeChat groups and official-account subscriptions from the future `wx-db` API (kept lightweight until the upstream API contract is finalized; v1 ships end-to-end on Messages + manual/poster import + airline API first).
- **`LinkMetadataAdapter`:** Fetches **card-level preview metadata only** (`og:title`, `og:description`, `og:image`, `<title>` — matching what a WeChat link card displays) via read-only **HTTPS-only** requests with zero cookies/auth headers, tiny response cap (first ~64 KB HTML head), and mandatory **SSRF protection** (resolves DNS and blocks loopback, RFC1918 private, and link-local addresses—including local oMLX `127.0.0.1`—re-validating on every redirect). Never scrapes full webpage bodies or PDFs in the background, always blocks enrollment/claim/redemption action URLs, and respects the `wx-db` boundary for official-account redirects.
- **`AirlineMileage` (Mac-only, sole automatic mileage source):** Reuses interactive `WKWebView` login capture and direct `URLSession` JSON replay (`AirlineMileageAPIClient` + `AirlineMileageAdapters`) to refresh `entitlements(family = 'points_miles_account')` via `LibraryWriter.recordBalanceCheckpoint` (updating balances, `buckets_json` expiry batches, and `metadata_json` qualifying miles/segments/tier/refresh status). Airline cookies and tokens reside strictly in the Mac Keychain and never enter SQLite, sync, or backups; iPhone displays synced balances/expiry batches and supports offline manual calibration.

### 5.2 Material Preparation & Inference Scheduling

- **`SenderWindowBuilder`:** Queries SQLite via `idx_sources_sender_window` to assemble `wx_group` rolling windows strictly by `(stream_key, sender_id)` so multi-part shares survive restarts, mapping every `B#` back to its originating `sources.id` while keeping other senders and quoted speakers isolated.
- **`VisionPosterAnalyzer`:** Decodes literal square QR payloads (`QR#`) via `VNDetectBarcodesRequest` and locates circular WeChat Mini-Program codes (`MP#`) via `VNRecognizeTextRequest` + `VNDetectRectanglesRequest` + 4-quadrant radial-ring gradient energy. Slices tall posters (`height / width > 2.2`) into overlapping vertical tiles for fine-print VLM reading, withholding semantic URL strings from the VLM.
- **`MacInferenceScheduler` (single resident `Qwen3.5-4B-8bit`):**
  - Lightweight 2-priority `actor` queue (no dynamic power-state slot juggling or client-side prefix bucketing—oMLX handles continuous batching and KV prefix caching natively):
    - **High priority:** Live incoming Messages/WeChat (`Discover(off)`, `FactGate(off)`), explicit Mac user Q&A, and user-triggered "AI Summarize" / "Track → Pre-fill Schedule".
    - **Low priority:** Historical backfill and long-article chunks (skipping `Fit` extraction for already-expired offers).
  - Fixed total concurrency of **2–4** requests, with at most **1** concurrent heavy `b512` (`FactRead`) or VLM poster call to keep KV-cache memory bounded.
  - Transient local socket errors during Mac sleep retry automatically without marking sources permanently `failed`.

### 5.3 Same-Source Ordering & Post-Discover Enrichment

1. **Same-source `Discover → FactRead` ordering:** Although `Discover` and `FactRead` stay strictly decoupled at the prompt level, for any single `sources` row `PipelineOrchestrator` runs `Discover(off)` and `FactGate(off)` first and waits for `Discover` to commit before running `FactRead`'s `Match` and persistence. This guarantees that a mixed message containing both a new offer and a personal enrollment receipt always finds the newly discovered offer in `offers` during attribution.
2. Pass 1 `Discover(off)` commits flat 8-field `offers` rows immediately after checking same-source prior discoveries to prevent chunk/window duplicates.
3. `IssuerRegistry` + `HardCandidateFilter` runs in `offerDedup` mode for newly discovered offers and in `factAttribution` mode (allowing cross-month delayed payouts) for `FactRead` items before invoking `Match` (`{"match": "A"|"B"|...|"NONE"}`, `thinking: off`).
4. `Extract(Fit)` (flat DNF) and `VisualPoster` (`QR# + MP#`) enrich active offers automatically; `Extract(Planning)` runs **only when the user taps "Track / Set Reminder"** to pre-fill editable schedule fields; `SummarizeCodec` runs **only when the user taps "AI Summarize"** on an offer detail view.
5. When new evidence or a community report arrives for an offer, it appends directly to `offers.evidence_json` in chronological order (no background Wiki rewrite).

---

## 6. CloudKit Sync & Snapshot Backups

### 6.1 CloudKit-Only Sync (`CloudKitSyncEngine`)

Sync supports two modes: **CloudKit** (user's same-account Apple CloudKit Private Database, container `iCloud.com.dealradar.sync`) or **Off** (Mac-only local mode with zero sync overhead). WebDAV, custom file-queue transports, QR pairing, and backend migration are intentionally excluded for personal-project simplicity.

- **Native `CKSyncEngine` over one fixed private zone (`RewardsFilterZone`):**
  - Persists `CKSyncEngine.State.Serialization` inside `local_kv` in the same SQLite database.
  - Automatically leverages Apple's change tokens, incremental delta fetches, rate-limit backoff, network-recovery retries, and `CKDatabaseSubscription` silent pushes (waking iPhone to cancel completed reminders).
- **Hybrid Record Model:**
  - **5 mutable entity record types (`Offer`, `Holding`, `Participation`, `Entitlement`, `UserProfile`):** Each row maps 1:1 to a `CKRecord` storing its `ck_system_fields`. On `serverRecordChanged` conflicts, `CloudKitSyncEngine` applies concise per-table merge rules before re-saving:
    - `Offer`: newer non-empty `user_notes` wins (AI never overwrites `user_notes`); `protected_fields_json`, `evidence_json`, `source_ids_json`, and `split_from_ids_json` merge by set union; protected fields resolve by newer `updated_at` while unprotected fields accept Mac AI updates; `follow_state`, `is_favorite`, and `deleted_at` resolve by newer `updated_at` (LWW).
    - `Holding` & `UserProfile`: simple LWW by `updated_at`.
    - `Participation`: `quota_use_ids_json` merges by set union; `enrollment_state`, `tracking_enabled`, and `reminder_level` resolve by newer `updated_at` (with newer `stopped` preserved).
    - `Entitlement`: `state`, `muted`, and `deleted_at` resolve by newer `updated_at` (manual `used` takes precedence over automatic state rollback); `buckets_json` and `metadata_json` keep the newer Mac airline API refresh timestamp.
  - **2 append-only immutable ledger record types (`ProgressLog`, `EntitlementLog`):** Keyed by stable UUID `recordID`, written once and never mutated—eliminating concurrent ledger write conflicts. `LedgerCalculator` deterministically derives latest known-cutoff progress and current balances from the merged log set regardless of arrival order.
  - **Content-addressed `Attachment` record type (`CKAsset`, keyed by `sha256`):** Uploaded once and immutable; active voucher credentials, tracked entries, and favorites download eagerly on iPhone while historical posters download on demand.
  - **Sync scope:** Bulk raw `sources` rows, Mac AI diagnostics, and Keychain credentials never enter CloudKit.
- **Topological import without a deferred retry queue:** Incoming `fetchedRecordZoneChanges` batches commit inside one `LibraryWriter` SQLite transaction ordered `user_profile` → `holdings` → `offers` → `participations` → `entitlements` → `progress_logs` / `entitlement_logs`. Because synced tables omit hard SQLite foreign keys, any child arriving one page ahead of its parent still persists cleanly and becomes visible automatically via `JOIN` once the parent page lands—eliminating any deferred retry state machine.
- **Full-replace restore / reset via native zone reset:** When Mac performs a full-replace backup restore or explicit library reset, Mac deletes the remote `RewardsFilterZone`, recreates the empty zone with the same name, clears local `ck_system_fields` and `CKSyncEngine` state, and pushes the restored library cleanly. On next sync, iPhone receives Apple's native `zoneDeleted` / `zoneNotFound` signal, wipes its local synced tables and sync state, and re-pulls from scratch.
- **Hard-delete trash expiry:** When 30-day trash expires or is manually emptied, Mac hard-deletes the rows from SQLite and enqueues `CKRecord` deletions through `CKSyncEngine` (no permanent `purged_at` tombstones).
- **Entitlement alignment:** Both macOS ([DealRadar.macOS.entitlements](../scripts/DealRadar.macOS.entitlements)) and iOS ([DealRadarIOS.entitlements](../ios/DealRadarIOS/DealRadarIOS.entitlements) / [ios/project.yml](../ios/project.yml)) must carry the same CloudKit container (`iCloud.com.dealradar.sync`).

### 6.2 Snapshot Backups (`SnapshotBackupManager`, Mac)

- **Simple snapshot layout:**
  1. Run GRDB's online WAL-safe `dbPool.backup(to:)` (<50 ms) into `<BackupRoot>/<yyyy-MM-dd>/library.sqlite`.
  2. Atomically write `manifest.json` (schema version, timestamp, record counts) last so incomplete backups are never mistaken for valid restore points. Runtime sync state and Keychain credentials are excluded.
  3. Because `<LibraryRoot>/attachments/` is content-addressed and append-only, optional mirroring to an external folder, drive, or NAS simply copies SQLite snapshots and incrementally copies any missing `<sha256>.<ext>` files (no hard-link pool, `clonefile` fallback, or GC lock required).
- **Rotation:** Retains 7 daily + 4 weekly automatic SQLite snapshots plus unlimited manual snapshots.
- **Restore preview:** Opens the chosen snapshot read-only to preview record counts, then performs either **merge** (importing missing records via `LibraryWriter` while preserving newer local actions) or **full replace** (taking an automatic pre-restore safety snapshot first, replacing the live DB, relaunching, and performing the native `RewardsFilterZone` delete-and-recreate reset).

---

## 7. UI Binding & Implementation Plan

SwiftUI workspaces (macOS 3-column workspace + optional trailing Evidence Inspector + menu bar companion; iOS 4-tab Today / Discovery / Tracking / Benefits) observe `DealRadarCore` `@Observable` stores directly and enforce four core presentation contracts:

- **Unified entry rows:** Deduplicated URL (with optional OpenGraph title/description preview), passphrase, QR, and `miniProgramCrop` rows with primary enrollment or claim actions sorted first and hover/tap QR/Mini-Program popovers.
- **Compact list metadata:** Single-row pills for `category`, short `cadence`, and 3-valued `fit` (`适用` / `待定` / `不适用`).
- **Chronological evidence & notes:** Detail view displays Pass 1 fields, user's own `user_notes`, and chronological attributed official/community evidence rows—plus an explicit **"AI Summarize"** button on Mac when an offer accumulates many fragments.
- **Honest progress & opt-in reminders:** Direct `remaining_gap` displays, optional manual progress memo / screenshot import (never nagging in Today), and a clean **"Track / Set Reminder"** flow with AI-prefilled editable schedule fields.

### 4-Step Clean-Slate Build Plan

| Step | Scope | Exit Verification |
|---|---|---|
| **Step 1 · `DealRadarCore` Kernel** | 8 domain tables (incl. `user_profile`) + `local_kv` + trigram FTS5 (with 1–2 char CJK `LIKE` fallback), unit-fixed `ScaledQuantity`, `IssuerRegistry`, `LibraryWriter` (incl. `canonical_offer_id` merge/split reconciliation & in-memory Toast undo), `EvidenceGuard`, `EntryNormalizer`, `FitEvaluator`, `LedgerCalculator`, `CalendarPlanner`, `AttachmentStore` | Pure Swift unit tests pass: customer-level `NULL` uniqueness, 2-char CJK search (`招行`/`返现`), offer merge/split lossless evidence aggregation & participation re-parenting, Dec enrollment + older/undated-cutoff progress protection, Jan dual-voucher grant/use with `issuance_batch_id` & `period_key`, 3-card shared pool, official usage/balance SMS direct update + manual calibration, BoC Pay Fri–Sun 2/month quota set union, all `EvidenceGuard` blocks, and URL deduplication |
| **Step 2 · `DealRadarAI` & `DealRadarMacEngine`** | oMLX `Qwen3.5-4B-8bit` client, `VisionPosterAnalyzer` (`QR#` + `MP#` + long-poster tiling), decoupled `Discover(off)` + `FactGate(off)` → same-source ordered 14-field `FactRead(b512)`, `Match`, `Extract(Fit/Planning)`, `SummarizeCodec` (on-demand), `MessagesAdapter` (incl. `attributedBody` decode), minimal `WxDBAdapter` port, SSRF-hardened OpenGraph `LinkMetadataAdapter`, Mac-only `AirlineMileage` API refresh, SQLite `SenderWindowBuilder`, split `HardCandidateFilter`, 2-priority `MacInferenceScheduler` | Passes `EvalFixtures/ai_pipeline/` (Discover/FactGate/FactRead v2, Match reorder, Fit, QR + adversarial/real Mini-Program & long posters) with 0 safety violations, 0 wrong primary code actions, and verified live priority over backfill |
| **Step 3 · CloudKit Sync, Notifications & Backups** | Native `CloudKitSyncEngine` (`CKSyncEngine` over fixed `RewardsFilterZone`, 5-entity merge rules, topological FK-free import, native zone delete/recreate reset, `CKAsset` priority), `NotificationReconciler` (wallet auto-expiry + user-confirmed campaign reminders + Q1/Q2 + iOS 60-request priority budget), `SnapshotBackupManager` (GRDB `backup(to:)` + incremental attachment copy) | Two-replica merge & out-of-order page import tests pass including native zone delete/recreate reset; iOS 60-notification cap pruning verified; snapshot backup and merge/replace restore verified into an empty root |
| **Step 4 · Native macOS & iOS UI** | Bind macOS and iPhone SwiftUI workspaces to `DealRadarCore` stores; update `ios/project.yml` and `DealRadarIOS.entitlements` to link `DealRadarCore` only and enable `iCloud.com.dealradar.sync` | Both `DealRadar` (macOS) and `DealRadarIOS` (iPhone) build cleanly with zero AI/ingestion/WebKit-scraper dependencies on iOS, passing end-to-end live scan, CloudKit sync, airline API refresh, and manual flow checks |
