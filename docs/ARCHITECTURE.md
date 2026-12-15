# Rewards Filter — Architecture Specification

**Version 2.0 · 2026-12-16** · [AI Recognition Pipeline](AI_ARCHITECTURE.md) · [Product Requirements](PRD.md)

Rewards Filter is a local-first personal application for macOS and iOS (one Mac and at most one paired iPhone). This document defines the complete clean-slate v1 architecture for Swift 6 implementation, covering module boundaries, SQLite storage, domain invariants, Mac acquisition and AI scheduling, peer sync, snapshot backups, and UI binding.

Companion [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md) specifies the local `Qwen3.5-4B-8bit` inference contracts, prompt policies, and evaluation benchmarks. Historical design studies under `docs/architecture/` are archived reference material.

---

## 1. System Overview & Architectural Boundaries

Rewards Filter separates **Mac-side acquisition and reasoning** from a **shared offline-first domain kernel** that powers both macOS and iPhone.

```text
                    Mac (DealRadar + DealRadarMacEngine)
  ┌─────────────────────────────────────────────────────────────────────┐
  │ Messages (chat.db) ─┐                                               │
  │ wx-db (selected)  ──┼─► SourceAdapter ─► sources (dual-lane queue)  │
  │ PublicDoc / Import ─┘         │                                     │
  │                               ▼                                     │
  │              DealRadarAI (single resident Qwen3.5-4B-8bit)          │
  │              Discover · Match · FactRead/Extract · Compose          │
  │                               │                                     │
  │                               ▼                                     │
  │  AirlineMileage ───► EvidenceGuard ──► LibraryWriter (actor)        │
  │  (Keychain only)                            │                       │
  └─────────────────────────────────────────────┼───────────────────────┘
                                                ▼
                     ┌──────────────────────────────────────┐
                     │  DealRadarCore (macOS + iOS shared)  │
                     │  SQLite (8 tables + FTS5) + Assets   │
                     │  Ledger · Fit · Planner · Notify     │
                     │  @Observable WorkspaceStores         │
                     └──────────────────┬───────────────────┘
                                        │
                    SyncEngine (ops/<role>_<deviceId>_<seq>.json)
                      CloudKit private DB  |  NAS WebDAV  |  Off
                                        │
                                        ▼
                       iPhone (DealRadarIOS -> DealRadarCore)
                      Offline browse · manual actions · reminders
```

### Core Decisions

| Dimension | Design Choice |
|---|---|
| **Scope** | Single-user personal app built clean-slate for v1 (no legacy migration layer or distributed consensus). |
| **Device authority** | Mac owns source acquisition, local AI inference, airline balance refresh, planning, and snapshot backups. iPhone is an offline-first companion for browsing, manual actions, and local reminders. |
| **Compile-time isolation** | `DealRadarIOS` links only `DealRadarCore`. Zero AI, source-reader, or WebKit-capture code exists in the iOS binary. |
| **AI runtime** | One resident local `Qwen3.5-4B-8bit` model served via oMLX. Throughput vs. accuracy is governed by thinking depth (`off` vs. `b512` with `off` fallback) and scheduler slot reservations, never runtime model switching. |
| **Write authority** | A single serialized `LibraryWriter` actor owns every mutation, backed by deterministic `EvidenceGuard` checks and exact scaled-integer ledgers. |
| **Sync & backup** | Per-install append-only JSON batch files over a 3-method `SyncTransport` (CloudKit, WebDAV, or Off), paired with Mac GRDB online `backup()` snapshots and hard-linked attachments. |
| **App Groups** | None. All macOS and iOS workflows run directly inside the main app bundles (`dev.moooyo.rewardsfilter`). |

---

## 2. Package & Target Graph

The workspace consists of **3 SwiftPM libraries**, **2 SwiftUI app targets**, and **1 macOS CLI evaluation runner**.

```text
Package.swift (swift-tools-version: 6.2 · macOS 26 / iOS 26 · GRDB 7)
│
├── DealRadarCore  [macOS + iOS — depends ONLY on GRDB]
│   ├── Domain/
│   │   ├── ValueTypes.swift          # ScaledQuantity, CivilDate, DropSchedule, OfferCategory(5), AudienceScope(5), WalletFamily(6)
│   │   ├── OfferModels.swift         # OfferRecord, OfferEntry, OfferRules, OfferEvidence
│   │   ├── ParticipationModels.swift # HoldingRecord, ParticipationRecord, ProgressLogRecord
│   │   ├── EntitlementModels.swift   # EntitlementRecord, EntitlementBucket, EntitlementLogRecord
│   │   ├── SourceModels.swift        # SourceRecord, SourceBlock (B1/B2), VisionQRRegion (QR1/QR2)
│   │   └── AIContracts.swift         # Value contracts for DiscoverCard, MatchChoice, FactReadItem, PosterQRAttribution
│   ├── Rules/
│   │   ├── EvidenceGuard.swift       # Deterministic validation gate for all AI-originated mutations
│   │   ├── EntryNormalizer.swift     # URL normalization, text+QR deduplication, primary-entry ordering
│   │   ├── FitEvaluator.swift        # Kleene 3-valued (true/false/unknown) single-card eligibility engine
│   │   ├── LedgerCalculator.swift    # Progress cutoff dominance, shared pool balances & Q4 dispute detection
│   │   └── CalendarPlanner.swift     # Finite 14–30 day occurrence expansion (enrollment, drops, weekdays, quota, expiry)
│   ├── Storage/
│   │   ├── DatabaseContainer.swift   # Private GRDB DatabasePool (WAL, FK ON, v1 schema + trigram FTS5)
│   │   ├── LibraryWriter.swift       # Single serialized actor owning typed commands, idempotency & selective undo
│   │   └── AttachmentStore.swift     # Content-addressed attachments/<sha256>.<ext> (atomic temp + rename)
│   ├── Sync/
│   │   ├── SyncTransport.swift       # 3-method protocol: upload / list / download
│   │   ├── SyncEngine.swift          # Per-install append-only ops/<role>_<deviceId>_<seq>.json push/pull
│   │   └── CloudKitTransport.swift / WebDAVTransport.swift
│   ├── Notifications/
│   │   └── NotificationReconciler.swift # Stable-ID UNUserNotificationCenter diff (Q1 & Q2)
│   └── Stores/
│       └── WorkspaceStores.swift     # @MainActor @Observable stores driven by GRDB ValueObservation
│
├── DealRadarAI  [macOS only — depends on DealRadarCore domain contracts, zero DB handles]
│   ├── OMLXClient.swift              # Local HTTP client: off + strict json_schema, b512 + off fallback
│   ├── VisionPosterAnalyzer.swift    # Apple Vision QR decoding (QR1/QR2 + normalized bbox) & OCR
│   ├── DiscoverCodec.swift           # Pass 1 UI-first 8-field Discover + combined SMS initial entry
│   ├── MatchCodec.swift              # Strict per-request {"match":"A"|...|"NONE"} codec
│   ├── FactAndExtractCodec.swift     # 9-category FactRead + Fit / Planning / Progress / Wallet / Visual QR
│   └── ComposeCodec.swift            # On-demand incremental Markdown Wiki generator
│
├── DealRadarMacEngine  [macOS only — depends on DealRadarCore + DealRadarAI]
│   ├── Sources/
│   │   ├── SourceAdapter.swift       # Incremental + backfill paging contract with selectionGeneration guard
│   │   ├── MessagesAdapter.swift     # Full inbound chat.db reader (known, unknown & filtered senders)
│   │   ├── WxDBAdapter.swift         # Future wx-db API port (fixture-backed until upstream contract exists)
│   │   ├── PublicDocAdapter.swift    # Read-only webpage/PDF fetcher (blocks action URLs & WeChat redirects)
│   │   └── AirlineMileage/           # Mac-only airline balance refresh (WKWebView login + URLSession replay, Keychain creds)
│   ├── Processing/
│   │   ├── SenderWindowBuilder.swift # Per-(account, group, sender) rolling window isolation before inference
│   │   ├── HardCandidateFilter.swift # Deterministic issuer/debit-credit/region/period prefilter before Match
│   │   ├── PipelineOrchestrator.swift# Orchestrates Discover, Match, FactRead, Extract, Compose -> EvidenceGuard -> LibraryWriter
│   │   └── MacInferenceScheduler.swift # Concurrency pool with live-reserved slots, b512 cap & KV-cache batching
│   └── Backup/
│       └── SnapshotBackupManager.swift # GRDB dbPool.backup(to:) + hard-linked attachment pool + merge/replace restore
│
├── DealRadar       [macOS App + MenuBarExtra] -> DealRadarCore, DealRadarAI, DealRadarMacEngine
├── DealRadarIOS    [iPhone App]               -> DealRadarCore ONLY
└── DealRadarEval   [macOS CLI Runner]         -> DealRadarCore, DealRadarAI, DealRadarMacEngine
```

---

## 3. Data Model & Storage

Each device maintains one private GRDB `DatabasePool` with `PRAGMA foreign_keys = ON` and `PRAGMA journal_mode = WAL`. The schema consists of **8 normalized tables** and **1 derived FTS5 index**, using typed JSON columns for compact nested structures.

### 3.1 Core Value Types

```swift
public struct ScaledQuantity: Codable, Hashable, Sendable {
    public let minorUnits: Int64   // e.g. 1245050 with scale 2 => 12450.50
    public let scale: Int          // 0 for counts/points/miles, 2 for currencies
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

### 3.2 SQLite Schema (8 Tables + FTS5)

```sql
-- 1. Authorized inputs, host-assigned B#/QR# anchors, and independent Discover/Fact status
CREATE TABLE sources (
    id                 TEXT PRIMARY KEY,
    kind               TEXT NOT NULL,     -- messages | wx_group | wx_official | manual | poster
    stream_key         TEXT NOT NULL,     -- account/group/chat namespace for cursors & revocation
    upstream_id        TEXT,              -- upstream message/article ID for capture deduplication
    sender_id          TEXT,              -- stable sender ID (isolation key for wx_group)
    received_at        TEXT NOT NULL,     -- ISO-8601 UTC instant
    source_timezone    TEXT NOT NULL,     -- IANA zone, e.g. Asia/Shanghai
    discover_status    TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed | skipped
    fact_status        TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed | skipped
    failure_reason     TEXT,
    raw_text           TEXT NOT NULL DEFAULT '',
    blocks_json        TEXT NOT NULL DEFAULT '[]', -- [{"id":"B1","author":"...","quoted":false,"text":"..."}]
    vision_qrs_json    TEXT NOT NULL DEFAULT '[]', -- [{"id":"QR1","payload":"...","bbox":[x,y,w,h]}]
    asset_hashes_json  TEXT NOT NULL DEFAULT '[]', -- ["<sha256>.png"]
    pending_facts_json TEXT NOT NULL DEFAULT '[]', -- Ambiguous personal receipts awaiting resolution
    created_at         TEXT NOT NULL,
    updated_at         TEXT NOT NULL,
    UNIQUE(stream_key, upstream_id)
);
CREATE INDEX idx_sources_pending ON sources(discover_status, fact_status, received_at DESC);

-- 2. Discoverable offers (Pass 1 UI-first fields + structured rules, evidence & on-demand Wiki)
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
    -- Pass 2 & host-managed enrichment
    entries_json          TEXT NOT NULL DEFAULT '[]', -- [OfferEntry], deduplicated with primary action first
    rules_json            TEXT NOT NULL DEFAULT '{}', -- OfferRules
    evidence_json         TEXT NOT NULL DEFAULT '[]', -- [OfferEvidence]: block/QR provenance & community tips
    wiki_markdown         TEXT,
    wiki_stale            INTEGER NOT NULL DEFAULT 0,
    -- Consolidation, user protections, attention & trash lifecycle
    canonical_offer_id    TEXT REFERENCES offers(id) ON DELETE SET NULL,
    split_from_ids_json   TEXT NOT NULL DEFAULT '[]', -- Explicit user split constraints
    protected_fields_json TEXT NOT NULL DEFAULT '[]', -- Fields locked against AI overwrite
    source_ids_json       TEXT NOT NULL DEFAULT '[]', -- Contributing sources.id list
    follow_state          TEXT NOT NULL DEFAULT 'following', -- following | not_followed
    is_favorite           INTEGER NOT NULL DEFAULT 0,
    published_at          TEXT NOT NULL,
    deleted_at            TEXT,          -- non-null => 30-day trash
    purged_at             TEXT,          -- non-null => permanently purged stub (content cleared)
    created_at            TEXT NOT NULL,
    updated_at            TEXT NOT NULL
);
CREATE INDEX idx_offers_feed ON offers(deleted_at, purged_at, follow_state, category, published_at DESC);
CREATE INDEX idx_offers_issuer ON offers(deleted_at, purged_at, issuer);

-- Derived local full-text search index (trigram tokenizer supports CJK substring matching;
-- 1-2 character queries fall back to LIKE on issuer/title; rebuildable from offers)
CREATE VIRTUAL TABLE offers_fts USING fts5(
    offer_id UNINDEXED,
    issuer, title, benefit, path, wiki_markdown,
    tokenize = 'trigram'
);

-- 3. Personal catalog (cards, accounts, memberships, regions, interest rules & profile_state)
CREATE TABLE holdings (
    id            TEXT PRIMARY KEY,
    kind          TEXT NOT NULL, -- card | account | membership | region | interest_rule | profile_state
    institution   TEXT NOT NULL,
    name          TEXT NOT NULL,
    network       TEXT,          -- unionpay | visa | mastercard | amex | jcb
    tier          TEXT,          -- classic | gold | platinum | infinite
    card_type     TEXT,          -- credit | debit
    last4         TEXT,
    region        TEXT,
    metadata_json TEXT NOT NULL DEFAULT '{}',
    active        INTEGER NOT NULL DEFAULT 1,
    created_at    TEXT NOT NULL,
    updated_at    TEXT NOT NULL
);

-- 4. Scoped participation per (offer, period, optional holding)
CREATE TABLE participations (
    id                 TEXT PRIMARY KEY,
    offer_id           TEXT NOT NULL REFERENCES offers(id) ON DELETE CASCADE,
    period_key         TEXT NOT NULL, -- e.g. "2026-12", "2026-Q4", "one_time"
    subject_holding_id TEXT REFERENCES holdings(id) ON DELETE SET NULL,
    enrollment_state   TEXT NOT NULL DEFAULT 'not_enrolled', -- not_enrolled | enrolled | skipped | stopped
    tracking_enabled   INTEGER NOT NULL DEFAULT 0,
    reminder_level     TEXT NOT NULL DEFAULT 'normal',       -- off | normal | priority | must_grab
    quota_use_ids_json TEXT NOT NULL DEFAULT '[]',           -- Set of unique use op_ids (count = array length)
    source_ids_json    TEXT NOT NULL DEFAULT '[]',
    updated_at         TEXT NOT NULL
);
CREATE UNIQUE INDEX idx_participations_scope
    ON participations(offer_id, period_key, COALESCE(subject_holding_id, ''));

-- 5. Exact scaled-integer progress ledger (ordered by business cutoff_at)
CREATE TABLE progress_logs (
    id               TEXT PRIMARY KEY,
    participation_id TEXT NOT NULL REFERENCES participations(id) ON DELETE CASCADE,
    goal_key         TEXT NOT NULL DEFAULT 'default', -- identifies goal/tier within a participation
    kind             TEXT NOT NULL, -- total | delta | remaining_gap | achieved
    minor_units      INTEGER,       -- null when kind = 'achieved' without a known exact spend
    scale            INTEGER NOT NULL DEFAULT 0,
    unit             TEXT NOT NULL, -- cny | usd | hkd | count | points | miles | percent
    cutoff_at        TEXT NOT NULL, -- data-as-of UTC instant
    origin           TEXT NOT NULL, -- manual_mac | manual_iphone | official | screenshot
    source_id        TEXT REFERENCES sources(id) ON DELETE SET NULL,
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
    linked_offer_id         TEXT REFERENCES offers(id) ON DELETE SET NULL,
    expires_at              TEXT,          -- nullable civil date or ISO-8601 instant
    reset_rule_json         TEXT,          -- nullable, e.g. {"period":"yearly","month":1,"day":1,"carryoverMax":1}
    buckets_json            TEXT NOT NULL DEFAULT '[]', -- [EntitlementBucket]: carryover & miles expiry batches
    state                   TEXT NOT NULL DEFAULT 'available', -- promised | claimable | available | used | expired | disputed
    muted                   INTEGER NOT NULL DEFAULT 0,        -- independent alert mute (Q1)
    source_ids_json         TEXT NOT NULL DEFAULT '[]',
    deleted_at              TEXT,
    purged_at               TEXT,          -- non-null => permanently purged stub (content cleared)
    created_at              TEXT NOT NULL,
    updated_at              TEXT NOT NULL
);
CREATE INDEX idx_entitlements_active ON entitlements(deleted_at, purged_at, state, expires_at);

-- 7. Entitlement balance and usage ledger (corroboration + Q4 conflict tracking)
CREATE TABLE entitlement_logs (
    id                  TEXT PRIMARY KEY,
    entitlement_id      TEXT NOT NULL REFERENCES entitlements(id) ON DELETE CASCADE,
    kind                TEXT NOT NULL, -- grant | use | balance_checkpoint | calibration | expiry_batch
    delta_minor_units   INTEGER NOT NULL,
    scale               INTEGER NOT NULL DEFAULT 0,
    unit                TEXT NOT NULL,
    effective_at        TEXT NOT NULL,
    origin              TEXT NOT NULL, -- manual_mac | manual_iphone | official
    source_id           TEXT REFERENCES sources(id) ON DELETE SET NULL,
    source_block        TEXT,
    corroborates_log_id TEXT,          -- links official receipt to manual use without double-debit
    conflict_flag       INTEGER NOT NULL DEFAULT 0, -- Q4 competing offline last-credit dispute
    created_at          TEXT NOT NULL
);
CREATE INDEX idx_ent_logs_ent ON entitlement_logs(entitlement_id, effective_at DESC);

-- 8. Business operation log (idempotency receipts, append-only sync outbox & selective undo)
CREATE TABLE sync_ops (
    op_id            TEXT PRIMARY KEY, -- UUID allocated prior to submission
    origin_device    TEXT NOT NULL,    -- "<role>_<deviceId>", e.g. "mac_a1b2c3" | "iphone_d4e5f6"
    seq              INTEGER NOT NULL, -- monotonic sequence per origin_device
    op_type          TEXT NOT NULL,
    target_id        TEXT NOT NULL,
    payload_json     TEXT NOT NULL,
    undo_before_json TEXT,             -- prior values of touched fields for selective undo
    created_at       TEXT NOT NULL,
    UNIQUE(origin_device, seq)
);
```

### 3.3 Typed JSON Column Contracts

```swift
public struct OfferEntry: Codable, Hashable, Sendable {
    public let label: String             // e.g. "海报报名页链接", "活动口令"
    public let kind: EntryKind           // .url | .passphrase | .miniProgramCrop
    public let value: String             // exact URL or passphrase (preserves query params & case)
    public let purpose: QRPurpose        // .enrollment | .claim | .redemption | .lookup | .reference
    public let fromPoster: Bool
    public let qrAssetHash: String?      // cropped visual image for non-URL mini-program codes
}

public struct OfferEvidence: Codable, Hashable, Sendable {
    public let sourceId: String
    public let blockId: String?          // host-assigned "B1" or "QR1"
    public let kind: EvidenceKind        // .official | .community | .personal
    public let speaker: String?
    public let note: String
    public let observedAt: String        // ISO-8601 UTC instant
}

public struct OfferRules: Codable, Hashable, Sendable {
    public var enrollmentMode: EnrollmentMode? // .manual | .auto | .none | .unknown
    public var paymentChannel: String?         // e.g. "BoC Pay 扫码支付"
    public var validWeekdays: [Int]?           // 1=Mon ... 7=Sun
    public var periodQuota: PeriodQuota?       // {count: 2, period: .monthly, resetDay: 1}
    public var dropSchedule: DropSchedule?
    public var tiers: [SpendTier]?             // [{threshold: ScaledQuantity, reward: String, highestOnly: Bool}]
    public var fitPredicate: FitPredicate?     // AND/OR/NOT over bank, cardType, tier, network, region, invited
}

public struct EntitlementBucket: Codable, Hashable, Sendable {
    public let label: String             // e.g. "2026 结转次数", "2027-03 到期里程"
    public let quantity: ScaledQuantity
    public let expiresAt: CivilDate?
}
```

### 3.4 Content-Addressed Attachment Storage (`AttachmentStore`)

- Files live at `<LibraryRoot>/attachments/<sha256>.<ext>`.
- Writes stream to `<LibraryRoot>/attachments/.tmp-<uuid>`, call `fsync`, and atomically `rename()` into place.
- Identical media is deduplicated automatically by SHA-256; SQLite stores only hash strings, never binary blobs.

---

## 4. Core Domain Services & Write Invariants

### 4.1 Serialized `LibraryWriter` Actor

Every local and remote mutation passes through typed commands on a single `LibraryWriter` actor:

- **Sources & Offers:** `captureSource`, `markSourceLaneStatus`, `commitDiscoveredOffers`, `appendOfferEvidence`, `linkOffers`, `splitOffer`, `updateOfferFields`, `markWikiStale`, `commitWiki`, `setFollowState`, `softDeleteOffer`, `restoreOffer`, `purgeExpiredTrash`.
- **Participation & Progress:** `confirmEnrollment`, `setReminderLevel`, `recordPeriodQuotaUse`, `recordProgressObservation`.
- **Benefits Wallet:** `grantEntitlements`, `recordEntitlementUse`, `recordBalanceCheckpoint`, `resolveQuotaConflict`.
- **Replication & Control:** `applyRemoteSyncOp` (idempotent by `op_id`), `undoOperation(opID)` (compensates only fields whose current values still match what `opID` wrote).

**Transaction contract:** No network I/O, Vision processing, or file copying runs inside a GRDB write transaction. Every business mutation atomically commits its domain table changes, `offers_fts` update, and `sync_ops` row in one transaction. Local-only source capture and processing-lane status updates commit directly to `sources` without emitting `sync_ops`.

### 4.2 Deterministic `EvidenceGuard`

Every AI-originated proposal is validated by `EvidenceGuard.validate(proposal, source, existingState)` before reaching `LibraryWriter`:

1. **Source authority:** `wx_group` sources may emit only public single-sender `Discover` offers or `community_report` (`attributed_other`) entries in `offers.evidence_json`; all personal `confirmed` mutations (`enrollment`, `achievement`, `progress`, `award_delivered`, `claim_unlocked`, `usage`, `balance_checkpoint`) are rejected.
2. **Negation & failure safety:** Items with `polarity == .negatedOrFailed` cannot confirm enrollment, mark goals achieved, grant entitlements, or cancel reminders.
3. **Payout stage separation:** `award_promised` (`expected_future`) records an entitlement in `state = 'promised'`; `claim_unlocked` records a `recurring_claim_right` in `state = 'claimable'`. Neither may mint delivered/available vouchers.
4. **Non-economic notice rejection:** Routine spend alerts, refunds, bills, OTPs, and service reservations (`预约确认` / `邀请评价`) never write `progress_logs` or debit `entitlement_logs`.
5. **Anchor & QR ownership check:** Every proposal must cite a valid host-assigned `B#` or `QR#` anchor belonging to `source` with valid scale/unit. Codes classified as `follow`, `support`, `referral`, `reference`, or ambiguous (`ownerOffer == "NONE"`) are blocked from `entries_json`.
6. **User protection & split integrity:** Protected fields (`protected_fields_json`) are never overwritten by AI, explicit splits (`split_from_ids_json`) are never auto-merged, and explicitly stopped participations are never restarted by public promotions.

### 4.3 Deterministic Rules Engines

- **`EntryNormalizer`:** Trims whitespace and trailing slashes, lowercases scheme and host, and preserves case-sensitive paths and query parameters. Merges identical URLs across text links and Vision-decoded poster QRs into one `OfferEntry` (`fromPoster = true` when corroborated by a poster QR), orders `.enrollment`/`.claim` entries ahead of `.lookup`/`.reference`, and retains non-URL mini-program codes as `.miniProgramCrop`.
- **`FitEvaluator`:** Evaluates `FitPredicate` using Kleene 3-valued logic (`true`, `false`, `unknown`). Conjunctive card requirements (for example, `Bank A` + `Visa` + `Platinum`) must hold on one single active `holdings` row. Catalog initialization state is stored as a `holdings(kind = 'profile_state')` record: before initialization completes, missing holdings evaluate to `.unknown`; once initialized, having no holding at a required bank evaluates to `.false`, while holding another card at that bank evaluates specific tier/network checks to `.unknown`. Missing catalog history never proves `new_customer`.
- **`LedgerCalculator`:**
  - *Progress:* Partitioned by `(participation_id, goal_key)`. Selects the latest non-superseded `total` row by `cutoff_at` and adds only `delta` rows with `cutoff_at > checkpoint.cutoff_at`. Older official totals never displace newer manual totals; `remaining_gap` rows surface directly without fabricating attained totals; `achieved` rows leave `minor_units` null unless an exact total is independently observed.
  - *Entitlements:* Computes remaining balance per `entitlement_id` from grants or the latest `balance_checkpoint` minus distinct non-corroborated uses. Multi-card shared pools share a single `entitlement_id` referenced by `linked_holding_ids_json` and are counted once. Expiry alerts read `buckets_json` when present so carryover and mileage expiry batches report exact lapsing amounts. Competing offline debits on the final remaining credit preserve both rows and set `conflict_flag = 1` and `state = .disputed` (**Q4**).
- **`CalendarPlanner` & `NotificationReconciler`:** Expands active `participations` and `entitlements` over a 14–30 day horizon (honoring `validWeekdays`, `periodQuota` exhaustion via `quota_use_ids_json.count`, `DropSchedule`, quiet hours 23:00–08:00, and optional 08:00/21:00 digests), then reconciles `UNUserNotificationCenter` pending requests by stable ID `"\(slotID):\(offset)"`. Personal entitlement reminders stay active even when a parent offer is unfollowed unless `entitlement.muted == true` (**Q1**). Redundant offline scheduling across both Mac and iPhone applies only when `reminder_level == .mustGrab` (**Q2**).

---

## 5. Mac Acquisition, AI Pipeline & Account Refresh

All inference contracts, schemas, and 4B benchmark results are defined in [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md). `DealRadarMacEngine` orchestrates Mac-side ingestion across two clean paths: the **AI offer/fact pipeline** and **standalone airline mileage refresh**.

### 5.1 Acquisition

- **`MessagesAdapter`:** Incrementally and historically pages authorized inbound `chat.db` rows (including unknown senders and filtered folders), persisting raw inputs into `sources` (`discover_status = 'pending'`, `fact_status = 'pending'`) and advancing the stream cursor atomically.
- **`WxDBAdapter`:** Pulls only user-selected WeChat groups and official-account subscriptions from the future `wx-db` API, tagging queued work with `selectionGeneration` so revoking a source cancels pending jobs immediately.
- **`PublicDocAdapter`:** Fetches explicitly referenced informational webpages and PDFs via read-only requests while blocking enrollment/claim/redemption action URLs and respecting the `wx-db` boundary for official-account redirects.
- **`AirlineMileage` (Mac-only, outside AI):** Reuses interactive `WKWebView` login capture and direct `URLSession` JSON replay to refresh `entitlements(family = 'points_miles_account')` via `LibraryWriter.recordBalanceCheckpoint` (updating balances and `buckets_json` expiry batches). Airline cookies and tokens reside strictly in the Mac Keychain and never enter SQLite, sync, or backups; iPhone displays synced balances/expiry batches and supports offline manual calibration.

### 5.2 Material Preparation & Inference Scheduling

- **`SenderWindowBuilder`:** Groups `wx_group` messages strictly by `(account, group, stable_sender_id)` in Swift before inference, coalescing short bursts while keeping other senders and quoted speakers isolated.
- **`VisionPosterAnalyzer`:** Decodes literal QR payloads and normalized bounding boxes (`QR1`, `QR2`, ...) via native Apple Vision without exposing semantic URL hints to the VLM. Oversized articles split along natural section boundaries with shared opening/closing rule blocks attached as separate context.
- **`MacInferenceScheduler` (single resident `Qwen3.5-4B-8bit`):**
  - Bounded `TaskGroup` pool (4–8 slots plugged in, 2–4 on battery).
  - **Slots 1–2 (live reserved):** Real-time WeChat/SMS `Discover` (`thinking: off`), combined SMS initial read (`off`), and explicit user questions.
  - **Slots 3–4 (bounded thinking):** Personal SMS `FactRead(b512)` (triggered when initial read detects personal-fact cues, with automatic fallback to `off + strict json_schema` on parse failure) and `Extract(Planning)` for followed offers.
  - **Remaining slots (backfill):** Historical backfill and long-article chunks batched by capability/prompt type to sustain ~78–85% oMLX KV prefix-cache hit rates, skipping `Extract` and `Compose` for already-expired offers.

### 5.3 Post-Discover Enrichment

1. Pass 1 `Discover` commits flat 8-field `offers` rows immediately after checking same-source prior discoveries to prevent chunk/window duplicates.
2. `HardCandidateFilter` eliminates incompatible issuers, debit/credit mismatches, regional mismatches, and disjoint periods before invoking `Match` (`{"match": "A"|"B"|...|"NONE"}`, `thinking: off`).
3. `Extract` (Fit, Planning, Visual QR) runs on demand. Whenever new evidence arrives for an offer, provenance is attached and `wiki_stale = 1` is set; `Compose` regenerates Markdown prose only when the offer is followed, imminent, or opened.
4. Ambiguous personal receipts that match multiple candidates are retained in `sources.pending_facts_json` without mutating any candidate until resolved.

---

## 6. Sync & Snapshot Backups

### 6.1 Per-Install Append-Only Sync (`SyncEngine`)

Sync runs over one active user-selected backend (`CloudKit`, `WebDAV`, or `Off`) implementing a 3-method transport protocol:

```swift
public protocol SyncTransport: Sendable {
    func upload(path: String, data: Data) async throws
    func list(prefix: String) async throws -> [String]
    func download(path: String) async throws -> Data
}
```

- **Remote namespace:**
  - `ops/mac_<deviceId>_000001.json`, `ops/mac_<deviceId>_000002.json`, ... (written solely by that Mac install)
  - `ops/iphone_<deviceId>_000001.json`, `ops/iphone_<deviceId>_000002.json`, ... (written solely by that iPhone install)
  - `assets/<sha256>.<ext>` (immutable content-addressed attachments; active credentials and entries upload first, while historical posters download on demand)
- **Sync scope:** Only business-table operations (`offers`, `holdings`, `participations`, `progress_logs`, `entitlements`, `entitlement_logs`) and referenced evidence excerpts/assets enter `sync_ops`; bulk raw `sources` rows remain local to Mac.
- **Push & pull loop:** Triggered on local commit, app foreground, and periodic intervals:
  1. Upload local `sync_ops` batches with `seq > last_uploaded_seq` to `ops/<role>_<deviceId>_<next_seq>.json`.
  2. List peer files under `ops/<peer_role>_`, download any filename absent from the local `applied_peer_files` set, and apply each op via `LibraryWriter.applyRemoteSyncOp` (idempotent on `op_id`).
- **Conflict resolution:**
  - Independent fields, distinct quota uses (`quota_use_ids_json` set union), and distinct operations all combine cleanly.
  - Protected user edits (`protected_fields_json`) win over AI updates.
  - Progress totals resolve by latest `cutoff_at`.
  - Concurrent entitlement uses are both preserved; official usage receipts link via `corroborates_log_id`; competing offline uses on the final remaining credit set `conflict_flag = 1` and `state = .disputed` (**Q4**).
  - Trash deletions (`deleted_at`) and permanent purges (`purged_at`) win over older edits unless explicitly restored.
- **Backend switching:** Take a local Mac snapshot backup, switch transport configuration, upload a fresh Mac baseline, and re-pair the iPhone (replaying any unsent local ops).

### 6.2 Snapshot Backups (`SnapshotBackupManager`, Mac)

- **Snapshot creation:** Runs GRDB's online WAL-safe `dbPool.backup(to:)` (<50 ms) into `<BackupRoot>/<yyyy-MM-dd>/library.sqlite`, hard-links referenced files from `attachments/` into `<BackupRoot>/attachments_pool/`, and writes `manifest.json` (schema version, timestamp, record counts) last. Runtime sync and Keychain credentials are excluded.
- **Rotation & mirroring:** Retains 7 daily + 4 weekly automatic snapshots plus unlimited manual snapshots, with optional best-effort mirroring to an external folder, drive, or NAS outside the sync directory.
- **Restore:** Opens the chosen snapshot read-only to display record counts, then performs either **merge** (importing missing, non-purged records via `LibraryWriter` while preserving newer local actions and `purged_at` deletions per **Q3**) or **full replace** (taking an automatic pre-restore safety snapshot first, then relaunching and refreshing the sync baseline).

---

## 7. UI Binding & Implementation Plan

SwiftUI workspaces (macOS 3-column workspace + optional trailing Evidence Inspector + menu bar companion; iOS 4-tab Today / Discovery / Tracking / Benefits) observe `DealRadarCore` `@Observable` stores directly and enforce four core presentation contracts:

- **Unified entry rows:** Deduplicated URL/passphrase/QR rows with primary enrollment or claim actions sorted first and hover/tap QR popovers.
- **Compact list metadata:** Single-row pills for `category`, short `cadence`, and 3-valued `fit`.
- **Honest empty/gap fallbacks:** Direct `remaining_gap` displays, manual progress entry, and screenshot import prompts without fabricating `0%` bars or unavailable action buttons.
- **Recurring trackers:** Weekday highlight strips (`一..日`) and dot counters (`● ○`) backed by `validWeekdays` and `quota_use_ids_json`.

### 4-Step Clean-Slate Build Plan

| Step | Scope | Exit Verification |
|---|---|---|
| **Step 1 · `DealRadarCore` Kernel** | 8-table GRDB schema + trigram FTS5, value types, `LibraryWriter`, `EvidenceGuard`, `EntryNormalizer`, `FitEvaluator`, `LedgerCalculator`, `CalendarPlanner`, `AttachmentStore` | Pure Swift unit tests pass: customer-level `NULL` uniqueness, CJK trigram search, Dec enrollment + older-cutoff progress protection, Jan dual-voucher grant/use, 3-card shared pool, Q4 offline conflict, BoC Pay Fri–Sun 2/month quota set union, all `EvidenceGuard` blocks, and URL deduplication |
| **Step 2 · `DealRadarAI` & `DealRadarMacEngine`** | oMLX `Qwen3.5-4B-8bit` client, `VisionPosterAnalyzer`, 4-capability codecs, `MessagesAdapter`, fixture `WxDBAdapter`, `PublicDocAdapter`, Mac-only `AirlineMileage`, `SenderWindowBuilder`, `HardCandidateFilter`, `MacInferenceScheduler` | Passes `EvalFixtures/ai_pipeline/` (35 P0 Discover/Fact, 36 Match reorder trials, 8 Vision-verified posters) with 0 safety violations, 0 wrong primary QR actions, and verified live-slot priority during backfill |
| **Step 3 · Sync, Notifications & Backups** | `SyncEngine`, primary `SyncTransport` (CloudKit or WebDAV), `NotificationReconciler` (Q1/Q2), `SnapshotBackupManager` | In-memory two-replica tests pass under out-of-order file listings, duplicates, and offline conflicts; snapshot backup and merge/replace restore verified into an empty root |
| **Step 4 · Native macOS & iOS UI** | Bind macOS and iPhone SwiftUI workspaces to `DealRadarCore` stores; configure `ios/project.yml` to link `DealRadarCore` only | Both `DealRadar` (macOS) and `DealRadarIOS` (iPhone) build cleanly with zero AI/ingestion/WebKit-scraper dependencies on iOS, passing end-to-end live scan and manual flow checks |
