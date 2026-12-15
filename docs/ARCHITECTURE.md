# Rewards Filter — Final Clean-Slate Architecture Specification

**Final design 2.0 · 2026-12-15** · [AI Recognition Pipeline](AI_ARCHITECTURE.md) · [Product Requirements](PRD.md)

Rewards Filter is a **personal local-first macOS + iPhone application** for a single user (one Mac and at most one paired iPhone). **No legacy schema migration, dual-write or backward-compatibility layer is required** — this specification defines the complete, clean-slate v1 architecture ready for direct Swift 6 implementation.

Companion [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md) owns local `Qwen3.5-4B-8bit` inference contracts and empirical benchmarks. Earlier enterprise-scale architecture drafts ([State.md](architecture/State.md), [Replication.md](architecture/Replication.md), [Delivery.md](architecture/Delivery.md)) are archived references only.

---

## 1. Architectural Decisions & Hard Boundaries

| Decision | Choice | Rationale |
|---|---|---|
| **Scale & rebuild** | Personal single-user app, clean-slate v1 DB | Eliminates migration code, multi-epoch cutovers, distributed consensus and 40-table normalization |
| **Device split** | Mac owns acquisition, AI, planning & backups; iPhone is offline-first companion | `DealRadarIOS` links **only** `DealRadarCore`; zero AI or source-reader code reachable at compile time |
| **AI runtime** | Single resident local `Qwen3.5-4B-8bit` via oMLX (no 9B/35B, no runtime model switching) | Differentiate WeChat throughput vs SMS accuracy via thinking depth (`off` vs `b512` + `off` fallback) and concurrency slot isolation |
| **UI-first pipeline** | `Discover` emits flat 8-field UI cards directly on Pass 1 (verified 35/35, 0 FP) | Renders complete Discovery cards, institution grouping and `card_apply` (`new/existing/all`) immediately without waiting for Pass 2 |
| **Write authority** | One serialized `LibraryWriter` actor + pure Swift `EvidenceGuard` + exact integer ledgers | Prevents floating-point drift, group-source personal mutations, negated false confirmations and future-grant inflation |
| **Sync & backup** | Per-origin append-only log files over 3-method `SyncTransport` + GRDB `backup()` | Two devices never write the same remote file (zero file-level conflicts); snapshots take <50 ms with hard-linked attachments |
| **App Groups** | None | All core Mac and iOS flows run cleanly inside the main app bundles (`dev.moooyo.rewardsfilter`) |

---

## 2. Package & Target Graph (3 Core Libraries)

Replace the legacy 10-target package layout with **3 cohesive SwiftPM libraries**, **2 SwiftUI app targets**, and **1 CLI evaluation runner**. Remove direct WeChat SQLCipher/zstd decryption (`CZstdDecompress`, `WeChatDatabaseReader`) from the target graph.

```text
Package.swift (swift-tools-version: 6.2 · macOS 26 / iOS 26 · GRDB 7)
│
├── DealRadarCore  [macOS + iOS — shared kernel, depends ONLY on GRDB]
│   ├── Domain/
│   │   ├── ValueTypes.swift          # ScaledQuantity, CivilDate, OfferCategory(5), AudienceScope(5), WalletFamily(6)
│   │   ├── OfferModels.swift         # OfferRecord, OfferEntry, OfferRules (Tiers, ValidWeekdays, PeriodQuota, FitPredicate)
│   │   ├── ParticipationModels.swift # HoldingRecord, ParticipationRecord, ProgressLogRecord
│   │   ├── EntitlementModels.swift   # EntitlementRecord, EntitlementLogRecord
│   │   ├── SourceModels.swift        # SourceRecord, SourceBlock (B1/B2), VisionQRRegion (QR1/QR2)
│   │   └── AIContracts.swift         # Pure value contracts for DiscoverCard, MatchChoice, FactReadItem, PosterQRAttribution
│   ├── Rules/
│   │   ├── EvidenceGuard.swift       # ~150-line deterministic safety guard for all AI-originated writes
│   │   ├── EntryNormalizer.swift     # URL normalization, text+QR deduplication, primary-entry sorting
│   │   ├── FitEvaluator.swift        # Single-card 3-valued (true/false/unknown) eligibility evaluator
│   │   ├── LedgerCalculator.swift    # Progress cutoff dominance + multi-card shared pool balance & Q4 dispute detection
│   │   └── CalendarPlanner.swift     # Finite 14-30 day occurrence expansion (enrollment, drops, weekdays, quota reset, expiry)
│   ├── Storage/
│   │   ├── DatabaseContainer.swift   # Private GRDB DatabasePool (WAL, FK ON, v1 schema + FTS5)
│   │   ├── LibraryWriter.swift       # Single serialized actor owning all typed mutations, idempotency & selective undo
│   │   └── AttachmentStore.swift     # Content-addressed attachments/<sha256>.<ext> (atomic temp+rename)
│   ├── Sync/
│   │   ├── SyncTransport.swift       # 3-method protocol: upload / list / download
│   │   ├── SyncEngine.swift          # Per-origin append-only ops/<role>_<deviceId>_<seq>.json pull/push
│   │   └── CloudKitTransport.swift / WebDAVTransport.swift  # Single active backend (or Off)
│   ├── Notifications/
│   │   └── NotificationReconciler.swift # Stable-ID UNUserNotificationCenter diff (enforces Q1 & Q2)
│   └── Stores/
│       └── WorkspaceStores.swift     # @MainActor @Observable stores fed by GRDB ValueObservation
│
├── DealRadarAI  [macOS only — depends ONLY on DealRadarCore domain contracts, ZERO DB handle]
│   ├── OMLXClient.swift              # Local HTTP client: off+strict json_schema, b512+off fallback, concurrency-safe
│   ├── VisionPosterAnalyzer.swift    # Native Apple Vision QR decoding (QR1/QR2 + bbox) & supplementary OCR
│   ├── DiscoverCodec.swift           # Pass 1 UI-first 8-field Discover + optional combined SMS initial entry
│   ├── MatchCodec.swift              # Strict per-request {"match":"A"|...|"NONE"} codec
│   ├── FactAndExtractCodec.swift     # 9-cat FactRead + Fit / Planning / Progress / Wallet / Visual QR attribution
│   └── ComposeCodec.swift            # On-demand incremental Markdown Wiki generator
│
├── DealRadarMacEngine  [macOS only — depends on DealRadarCore + DealRadarAI]
│   ├── Sources/
│   │   ├── SourceAdapter.swift       # Unified incremental + backfill paging contract + selectionGeneration guard
│   │   ├── MessagesAdapter.swift     # Full inbound chat.db reader (unknown senders & filtered folders included)
│   │   ├── WxDBAdapter.swift         # Future wx-db API port (fixture-backed until upstream contract exists)
│   │   ├── PublicDocAdapter.swift    # Safe informational webpage/PDF fetcher (blocks action URLs)
│   │   └── AirlineMileage/           # Mac-only airline balance refresh (WebKit login + URLSession API replay, Keychain creds)
│   ├── Processing/
│   │   ├── SenderWindowBuilder.swift # Hard per-(account, group, sender) window isolation BEFORE inference
│   │   ├── HardCandidateFilter.swift # Deterministic issuer/debit-credit/region/period prefilter before Match
│   │   ├── PipelineOrchestrator.swift# Wires Discover, Match, FactRead, Extract, Compose -> EvidenceGuard -> LibraryWriter
│   │   └── MacInferenceScheduler.swift # TaskGroup pool: live reserved slots + b512 cap + capability-batched backfill
│   └── Backup/
│       └── SnapshotBackupManager.swift # GRDB dbPool.backup(to:) + hard-linked attachments + preview merge/replace
│
├── DealRadar       [macOS App + MenuBarExtra] -> DealRadarCore, DealRadarAI, DealRadarMacEngine
├── DealRadarIOS    [iPhone App]               -> DealRadarCore ONLY
└── DealRadarEval   [macOS CLI Runner]         -> DealRadarCore, DealRadarAI, DealRadarMacEngine
```

---

## 3. Clean-Slate SQLite Schema (8 Tables + FTS5)

All tables live in one private GRDB `DatabasePool` per device with `PRAGMA foreign_keys = ON` and `PRAGMA journal_mode = WAL`. Small nested collections use typed JSON columns instead of join-table proliferation.

### 3.1 Core Value Types (`DealRadarCore`)

```swift
public struct ScaledQuantity: Codable, Hashable, Sendable {
    public let minorUnits: Int64   // e.g. 1245050 with scale 2 => 12450.50
    public let scale: Int          // 0 for counts/points, 2 for currencies
    public let unit: MeasureUnit   // .cny, .usd, .hkd, .count, .points, .miles, .percent
}

public struct CivilDate: Codable, Hashable, Comparable, Sendable {
    public let year: Int           // Stored as ISO "YYYY-MM-DD" in SQLite
    public let month: Int
    public let day: Int
}
```

### 3.2 DDL for the 8 Tables + FTS5

```sql
-- 1. Authorized inputs, host-assigned B1/QR1 anchors, and dual-lane processing status
CREATE TABLE sources (
    id                 TEXT PRIMARY KEY,
    kind               TEXT NOT NULL,     -- messages | wx_group | wx_official | manual | poster
    stream_key         TEXT NOT NULL,     -- account/group/chat namespace for cursor & revocation
    upstream_id        TEXT,              -- upstream message/article ID for capture dedup
    sender_id          TEXT,              -- stable sender ID (hard isolation key for wx_group)
    received_at        TEXT NOT NULL,     -- ISO-8601 UTC instant
    source_timezone    TEXT NOT NULL,     -- IANA zone e.g. Asia/Shanghai
    discover_status    TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed | skipped
    fact_status        TEXT NOT NULL DEFAULT 'pending', -- pending | done | failed | skipped
    failure_reason     TEXT,
    raw_text           TEXT NOT NULL DEFAULT '',
    blocks_json        TEXT NOT NULL DEFAULT '[]', -- [{"id":"B1","author":"...","quoted":false,"text":"..."}]
    vision_qrs_json    TEXT NOT NULL DEFAULT '[]', -- [{"id":"QR1","payload":"...","bbox":[x,y,w,h]}]
    asset_hashes_json  TEXT NOT NULL DEFAULT '[]', -- ["<sha256>.png"]
    pending_facts_json TEXT NOT NULL DEFAULT '[]', -- Unresolved/ambiguous personal receipts awaiting disambiguation
    created_at         TEXT NOT NULL,
    updated_at         TEXT NOT NULL,
    UNIQUE(stream_key, upstream_id)
);
CREATE INDEX idx_sources_pending ON sources(discover_status, fact_status, received_at DESC);

-- 2. UI-first discoverable offers (5 categories) + structured rules + on-demand Wiki
CREATE TABLE offers (
    id                    TEXT PRIMARY KEY,
    -- Pass 1 UI-First 8 fields (populated directly by Discover)
    issuer                TEXT NOT NULL,
    title                 TEXT NOT NULL,
    benefit               TEXT NOT NULL,
    category              TEXT NOT NULL, -- task_campaign | timed_drop | direct_discount | card_apply | points_bonus
    audience              TEXT NOT NULL, -- all | new_customer | existing_customer | invited | unknown
    cadence               TEXT,          -- nullable e.g. "每月2次 · 周五至日 · 1日刷新"
    deadline              TEXT,          -- nullable civil date "2026-12-31" or "长期"
    path                  TEXT,          -- nullable concise participation summary
    -- Pass 2 & host-managed structured fields
    entries_json          TEXT NOT NULL DEFAULT '[]', -- Deduplicated [OfferEntry]: url/passphrase/qr, primary sorted first
    rules_json            TEXT NOT NULL DEFAULT '{}', -- OfferRules: enrollmentMode, tiers, validWeekdays, periodQuota, fitPredicate
    evidence_json         TEXT NOT NULL DEFAULT '[]', -- Block/QR provenance & attributed community tips [{"sourceId","block","kind","note"}]
    wiki_markdown         TEXT,
    wiki_stale            INTEGER NOT NULL DEFAULT 0,
    -- Identity, user protections, attention & 30-day trash
    canonical_offer_id    TEXT REFERENCES offers(id) ON DELETE SET NULL,
    split_from_ids_json   TEXT NOT NULL DEFAULT '[]', -- Protected user split constraints
    protected_fields_json TEXT NOT NULL DEFAULT '[]', -- Field names locked against AI overwrite
    source_ids_json       TEXT NOT NULL DEFAULT '[]', -- Contributing sources.id list (reversible provenance)
    follow_state          TEXT NOT NULL DEFAULT 'following', -- following | not_followed
    is_favorite           INTEGER NOT NULL DEFAULT 0,
    published_at          TEXT NOT NULL,
    deleted_at            TEXT,          -- non-null => 30-day trash
    purged_at             TEXT,          -- non-null => permanently purged stub (content cleared; blocks stale replay resurrection)
    created_at            TEXT NOT NULL,
    updated_at            TEXT NOT NULL
);
CREATE INDEX idx_offers_feed ON offers(deleted_at, purged_at, follow_state, category, published_at DESC);
CREATE INDEX idx_offers_issuer ON offers(deleted_at, purged_at, issuer);

-- Derived local full-text search index (trigram tokenizer for CJK substring search;
-- 1-2 char queries fall back to LIKE on issuer/title; rebuildable from offers at any time)
CREATE VIRTUAL TABLE offers_fts USING fts5(
    offer_id UNINDEXED,
    issuer, title, benefit, path, wiki_markdown,
    tokenize = 'trigram'
);

-- 3. Personal catalog (cards, accounts, memberships, regions, interest rules)
CREATE TABLE holdings (
    id            TEXT PRIMARY KEY,
    kind          TEXT NOT NULL, -- card | account | membership | region | interest_rule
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

-- 4. Scoped participation per (offer, period, optional card)
CREATE TABLE participations (
    id                 TEXT PRIMARY KEY,
    offer_id           TEXT NOT NULL REFERENCES offers(id) ON DELETE CASCADE,
    period_key         TEXT NOT NULL, -- e.g. "2026-12", "2026-Q4", "one_time"
    subject_holding_id TEXT REFERENCES holdings(id) ON DELETE SET NULL,
    enrollment_state   TEXT NOT NULL DEFAULT 'not_enrolled', -- not_enrolled | enrolled | skipped | stopped
    tracking_enabled   INTEGER NOT NULL DEFAULT 0,
    reminder_level     TEXT NOT NULL DEFAULT 'normal',       -- off | normal | priority | must_grab
    quota_use_ids_json TEXT NOT NULL DEFAULT '[]',           -- Set of unique use op_ids (len = count, e.g. BoC Pay 1/2; safe under offline merge)
    source_ids_json    TEXT NOT NULL DEFAULT '[]',
    updated_at         TEXT NOT NULL
);
-- COALESCE prevents SQLite NULL != NULL from allowing duplicate customer-level participations
CREATE UNIQUE INDEX idx_participations_scope
    ON participations(offer_id, period_key, COALESCE(subject_holding_id, ''));

-- 5. Exact integer progress ledger (cutoff-ordered; never overwritten by older official notices)
CREATE TABLE progress_logs (
    id               TEXT PRIMARY KEY,
    participation_id TEXT NOT NULL REFERENCES participations(id) ON DELETE CASCADE,
    goal_key         TEXT NOT NULL DEFAULT 'default', -- distinguishes multi-tier / multi-goal targets
    kind             TEXT NOT NULL, -- total | delta | remaining_gap | achieved
    minor_units      INTEGER,       -- nullable so kind='achieved' never fabricates a numeric spend
    scale            INTEGER NOT NULL DEFAULT 0,
    unit             TEXT NOT NULL, -- cny | usd | hkd | count | points | miles | percent
    cutoff_at        TEXT NOT NULL, -- data-as-of instant (ISO-8601 UTC)
    origin           TEXT NOT NULL, -- manual_mac | manual_iphone | official | screenshot
    source_id        TEXT REFERENCES sources(id) ON DELETE SET NULL,
    source_block     TEXT,          -- e.g. "B1"
    superseded_by_id TEXT,
    created_at       TEXT NOT NULL
);
CREATE INDEX idx_progress_part ON progress_logs(participation_id, goal_key, cutoff_at DESC);

-- 6. Benefits wallet (6 families; independent of Discovery)
CREATE TABLE entitlements (
    id                      TEXT PRIMARY KEY,
    family                  TEXT NOT NULL, -- voucher_instance | allowance_pool | points_miles_account | membership_status | standing_privilege | recurring_claim_right
    issuer                  TEXT NOT NULL,
    title                   TEXT NOT NULL,
    value_display           TEXT NOT NULL,
    credential_code         TEXT,
    entry_url               TEXT,
    linked_holding_ids_json TEXT NOT NULL DEFAULT '[]', -- multi-card shared pool counted ONCE
    linked_offer_id         TEXT REFERENCES offers(id) ON DELETE SET NULL,
    expires_at              TEXT,          -- nullable civil date or ISO instant
    reset_rule_json         TEXT,          -- nullable e.g. {"period":"yearly","month":1,"day":1,"carryoverMax":1}
    buckets_json            TEXT NOT NULL DEFAULT '[]', -- optional expiry/carryover/miles batches [{"label","minorUnits","scale","unit","expiresAt"}]
    state                   TEXT NOT NULL DEFAULT 'available', -- promised | claimable | available | used | expired | disputed
    muted                   INTEGER NOT NULL DEFAULT 0,        -- independent mute (Q1)
    source_ids_json         TEXT NOT NULL DEFAULT '[]',
    deleted_at              TEXT,
    purged_at               TEXT,          -- non-null => permanently purged stub (blocks stale replay resurrection)
    created_at              TEXT NOT NULL,
    updated_at              TEXT NOT NULL
);
CREATE INDEX idx_entitlements_active ON entitlements(deleted_at, purged_at, state, expires_at);

-- 7. Entitlement balance / usage ledger (corroboration + Q4 conflict tracking)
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
    corroborates_log_id TEXT,          -- links official confirmation to manual use without double-debit
    conflict_flag       INTEGER NOT NULL DEFAULT 0, -- Q4 offline last-visit dispute
    created_at          TEXT NOT NULL
);
CREATE INDEX idx_ent_logs_ent ON entitlement_logs(entitlement_id, effective_at DESC);

-- 8. Unified idempotency receipt, append-only sync log & selective undo snapshot
CREATE TABLE sync_ops (
    op_id            TEXT PRIMARY KEY, -- UUID allocated before submission
    origin_device    TEXT NOT NULL,    -- mac | iphone
    seq              INTEGER NOT NULL, -- monotonic per origin_device
    op_type          TEXT NOT NULL,
    target_id        TEXT NOT NULL,
    payload_json     TEXT NOT NULL,
    undo_before_json TEXT,             -- prior values of touched fields only
    created_at       TEXT NOT NULL,
    UNIQUE(origin_device, seq)
);
```

### 3.3 Key JSON Column Contracts

```swift
public struct OfferEntry: Codable, Hashable, Sendable {
    public let label: String             // e.g. "海报报名页链接", "活动口令"
    public let kind: EntryKind           // .url | .passphrase | .miniProgramCrop
    public let value: String             // exact URL or passphrase (never strips meaningful query params)
    public let purpose: QRPurpose        // .enrollment | .claim | .redemption | .lookup | .reference
    public let fromPoster: Bool
    public let qrAssetHash: String?      // optional cropped visual image for non-URL mini-program codes
}

public struct DropSchedule: Codable, Hashable, Sendable {
    public let cadence: DropCadence      // .daily | .weekly | .monthly | .oneTime
    public let hour: Int                 // 0...23 in governing timezone
    public let minute: Int               // 0...59
    public let timezone: String          // IANA zone e.g. "Asia/Shanghai"
}

public struct OfferRules: Codable, Hashable, Sendable {
    public var enrollmentMode: EnrollmentMode?     // .manual | .auto | .none | .unknown
    public var paymentChannel: String?             // e.g. "BoC Pay 扫码支付"
    public var validWeekdays: [Int]?               // 1=Mon ... 7=Sun, e.g. [5, 6, 7]
    public var periodQuota: PeriodQuota?           // {count: 2, period: .monthly, resetDay: 1}
    public var dropSchedule: DropSchedule?         // structured hour/minute/timezone (avoids freeform string parsing)
    public var tiers: [SpendTier]?                 // [{threshold: ScaledQuantity, reward: String, highestOnly: Bool}]
    public var fitPredicate: FitPredicate?         // AND/OR/NOT over bank, cardType, tier, network, region, invited
}
```

### 3.4 Attachment Storage (`AttachmentStore`)
- Root folder: `<LibraryRoot>/attachments/<sha256>.<ext>`.
- Write path: write bytes to `<LibraryRoot>/attachments/.tmp-<uuid>` → `fsync` → atomic `rename()` to `<sha256>.<ext>`.
- Deduplicated automatically by SHA-256; never store raw image blobs in SQLite.

---

## 4. Core Business Services & Deterministic Invariants (`DealRadarCore`)

### 4.1 Single Serialized `LibraryWriter` Actor
Every local mutation (UI button, AI proposal, notification action, sync import, selective undo) calls one typed method on `LibraryWriter`:

- **Sources & Offers:** `captureSource`, `markSourceLaneStatus` (updates `discover_status` or `fact_status` independently), `commitDiscoveredOffers`, `linkOffers` (reversible merge), `splitOffer` (records protected split), `updateOfferFields` (sets `protected_fields_json`), `markWikiStale`, `commitWiki`, `setFollowState`, `softDeleteOffer` / `restoreOffer` / `purgeExpiredTrash` (clears content and sets `purged_at`).
- **Participation & Progress:** `confirmEnrollment`, `setReminderLevel`, `recordPeriodQuotaUse` (appends unique `op_id` to `quota_use_ids_json`), `recordProgressObservation`.
- **Benefits Wallet:** `grantEntitlements` (creates N distinct instances for quantity N, or `.promised` / `.claimable` pending entries), `recordEntitlementUse` (with optional corroboration), `recordBalanceCheckpoint` (also updates optional expiry `buckets_json` for airline miles/carryover), `resolveQuotaConflict`.
- **Control:** `applyRemoteSyncOp` (idempotent by `op_id`), `undoOperation(opID)` (compensates only fields whose current value still matches what `opID` wrote).

**Transaction rule:** Never hold a GRDB write transaction during HTTP calls, Vision analysis or file I/O. Every business write commits domain tables + `offers_fts` update + `sync_ops` row atomically; local-only source capture/lane status updates do not emit `sync_ops`.

### 4.2 Pure Swift `EvidenceGuard` (~150 Lines)
Every AI-originated mutation passes through `EvidenceGuard.validate(proposal, source, existingState)` before calling `LibraryWriter`:

1. **Source authority:** If `source.kind == .wxGroup`, reject any personal `confirmed` mutation (`enrollment`, `achievement`, `progress`, `award_delivered`, `claim_unlocked`, `usage`, `balance_checkpoint`). Permit only `community_report` (`attributed_other`, appended to `offers.evidence_json`) or public `Discover` offers from a single sender.
2. **Negation / failure safety:** If `polarity == .negatedOrFailed`, forbid confirming enrollment, marking goal achieved, issuing vouchers or cancelling reminders.
3. **Future vs actual payout:** `award_promised` (`expected_future`) and `claim_unlocked` can never grant delivered/available vouchers; `award_promised` records a `state = 'promised'` entry and `claim_unlocked` records a `recurring_claim_right` / `state = 'claimable'` item only.
4. **Non-economic notices:** Ordinary spend alerts, refunds, bills, OTPs and service reservations (`预约确认` / `邀请评价`) never write `progress_logs` or debit `entitlement_logs`.
5. **Anchor & scope check:** Require a valid host-assigned `B1`/`QR1` reference belonging to `source`, non-empty subject, and valid numeric scale/unit; forbid promoting `follow` / `support` / `referral` / `reference` / ambiguous (`ownerOffer == "NONE"`) QRs into `entries_json`.
6. **User protection & split guard:** Never overwrite any field listed in `protected_fields_json`, never auto-merge IDs listed in `split_from_ids_json`, and never resurrect an explicitly stopped participation from a public promo.

### 4.3 Deterministic Rules
- **`EntryNormalizer`:** Normalize URLs (trim whitespace, trailing `/`, lowercase scheme/host while **preserving case-sensitive paths and all query parameters**). Merge identical URLs extracted from text and Vision-decoded poster QRs into one `OfferEntry` (`fromPoster = true` if corroborated by a poster QR). Sort `.enrollment` / `.claim` entries ahead of `.lookup` / `.reference`. Keep non-URL mini-program codes as `.miniProgramCrop`.
- **`FitEvaluator`:** Evaluate `FitPredicate` (`and`, `or`, `not`, `cardRequirement`, `regionRequirement`, `invited`) with Kleene 3-valued logic (`true / false / unknown`). Every conjunctive `cardRequirement` (e.g. `Bank A` + `Visa` + `Platinum`) must match **one single active holding** (never splice attributes across two cards). Before initial catalog setup is marked complete, missing holdings evaluate to `.unknown`; after setup, no holding at a required bank = `.false`, while bank present without matching tier/network = `.unknown`. Missing catalog never proves `new_customer`.
- **`LedgerCalculator`:**
  - *Progress:* Select the latest non-superseded `total` checkpoint by `cutoff_at`, then add only `delta` rows with `cutoff_at > checkpoint.cutoff_at`. An older official total (`12/12: 1800`) never displaces a newer manual total (`12/14: 2400`). A `remaining_gap` row is surfaced directly as an observed gap without synthesizing an attained total.
  - *Entitlements:* Compute remaining balance per `entitlement_id` as `sum(grant) - count(distinct non-corroborated use)` (or latest `balance_checkpoint` + subsequent uncovered uses). A pool referenced by 3 cards in `linked_holding_ids_json` has one `entitlement_id` and is counted once. If two offline devices both debit the final remaining credit, retain both rows, set `conflict_flag = 1` and `state = .disputed` (Q4) rather than clamping to zero.
- **`NotificationReconciler`:** On any commit or app wake, expand active `participations` and `entitlements` over the next 14–30 days (honoring `validWeekdays`, `periodQuota` exhaustion, quiet hours 23:00–08:00, and optional 08:00/21:00 digests), then diff against `UNUserNotificationCenter.pendingNotificationRequests()` by stable identifier `"\(slotID):\(offset)"`. Personal entitlement alerts (claim deadline, voucher/miles expiry) remain enabled even when the parent campaign is ignored unless `entitlement.muted == true` (**Q1**). Only `reminder_level == .mustGrab` schedules redundant offline reminders on both Mac and iPhone (**Q2**).

---

## 5. AI Pipeline Handoff & Mac Scheduler (`DealRadarAI` + `DealRadarMacEngine`)

Full prompt contracts, JSON schemas and benchmark scores live in [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md). Runtime orchestration follows this exact sequence:

1. **Acquisition (`SourceAdapter` & Standalone Account Refresh):**
   - `MessagesAdapter` pages full authorized `chat.db` (unknown senders & filtered folders included), persisting raw records to `sources` (`discover_status = 'pending'`, `fact_status = 'pending'`) and advancing the cursor in the same transaction.
   - `WxDBAdapter` pulls only explicitly selected groups and official accounts, tagging each request with `selectionGeneration`; revoking a stream cancels queued work immediately.
   - `AirlineMileage` (Mac-only, outside the AI offer pipeline) reuses interactive `WKWebView` login capture + direct `URLSession` replay to refresh `entitlements(family = 'points_miles_account')` via `LibraryWriter.recordBalanceCheckpoint` (updating balances and expiry `buckets_json`). Airline session cookies/tokens stay strictly in Mac Keychain and are never written to SQLite, sync or backups; iPhone reads synced balances/expiry batches and supports offline manual calibration.
2. **Material Preparation:**
   - `SenderWindowBuilder` groups `wx_group` messages strictly by `(account, group, stable_sender_id)` in Swift **before** inference (coalescing short bursts with bounded idle/span limits; never mixing interleaved senders or quoted speakers).
   - `VisionPosterAnalyzer` decodes literal QR payloads and normalized boxes (`QR1`, `QR2`, ...) natively; oversized official articles split by natural section with opening/closing general rules passed as separate context.
3. **Inference (`MacInferenceScheduler` on single resident `Qwen3.5-4B-8bit`):**
   - **Concurrency pool** (4–8 slots plugged in, 2–4 on battery):
     - **Slots 1–2 (hard-reserved):** Live WeChat/SMS `Discover` (`off`), combined SMS initial read (`off`, ~198 ms/msg, 0/120 FP), and explicit user questions.
     - **Slots 3–4 (capped):** High-stakes SMS `FactRead(b512)` (triggered only when initial read detects personal-fact cues, automatic fallback to `off + strict json_schema` on decode error) and complex `Extract(Planning)` for followed offers.
     - **Remaining slots:** Backfill & long-article chunks grouped by capability/prompt type to maintain ~78–85% oMLX KV Prefix Cache hit rate; skip `Extract` and `Compose` for already-expired historical offers.
4. **Post-Discover Enrichment:**
   - Commit Pass 1 UI-first 8-field `Offer` immediately (checking same-source prior discoveries locally first to avoid window-revision/chunk-overlap duplicates).
   - `HardCandidateFilter` removes incompatible issuers, debit/credit mismatches, regional mismatches and non-overlapping periods before calling `Match` (`{"match": "A"|"B"|...|"NONE"}`, `off`).
   - Run `Extract` (Fit / Planning / Visual QR) on demand; on any new evidence arrival, attach provenance and set `wiki_stale = 1`, regenerating `Compose` Markdown only for followed, imminent or opened offers.

---

## 6. Lightweight Mac ↔ iPhone Sync & Snapshots

### 6.1 Append-Only Per-Origin Sync (`SyncEngine`)
One minimal transport protocol (`SyncTransport`) implemented by a **single user-selected backend** (private CloudKit or NAS WebDAV; `Off` runs locally with zero sync overhead):

```swift
public protocol SyncTransport: Sendable {
    func upload(path: String, data: Data) async throws
    func list(prefix: String) async throws -> [String]
    func download(path: String) async throws -> Data
}
```

- **Remote namespace layout:**
  - `ops/mac_<deviceId>_000001.json`, `ops/mac_<deviceId>_000002.json`, ... (written **only** by this Mac install; short random `deviceId` prevents filename collisions after reinstall or device replacement)
  - `ops/iphone_<deviceId>_000001.json`, `ops/iphone_<deviceId>_000002.json`, ... (written **only** by this iPhone install)
  - `assets/<sha256>.<ext>` (immutable content-addressed attachments; Mac uploads active credentials/entries first, iPhone fetches historical posters on demand)
- **Business-only sync scope:** Only business-table mutations (`offers`, `holdings`, `participations`, `progress_logs`, `entitlements`, `entitlement_logs`) and referenced source excerpts/assets enter `sync_ops`; bulk raw/noise `sources` rows stay local on Mac.
- **Push & pull loop:** On local commit, foreground or periodic timer:
  1. Upload local `sync_ops` batches with `seq > last_uploaded_seq` as an immutable file `ops/<role>_<deviceId>_<next_seq>.json`.
  2. List peer prefix `ops/<peer_role>_`, download any filename **not yet in the local `applied_peer_files` set** (avoiding skipped files if remote listing is eventually consistent), and pass each operation to `LibraryWriter.applyRemoteSyncOp` (idempotent via `op_id` PK).
- **Deterministic conflict resolution:**
  - Different fields, distinct quota uses (`quota_use_ids_json` set union) or distinct ops: both apply.
  - Protected user edit vs AI update: protected field wins.
  - Concurrent progress totals: newer `cutoff_at` wins.
  - Concurrent voucher/pool uses: both retained; corroborated official receipt links via `corroborates_log_id`; competing last-visit offline uses set `conflict_flag = 1` (Q4).
  - Deletion / purge vs older edit: `deleted_at` and `purged_at` stubs win unless explicitly restored.
- **Switching backend:** Take a local backup, change transport settings, upload a fresh Mac baseline snapshot and re-pair iPhone (replaying any unsent local `sync_ops`).

### 6.2 Snapshot Backups (`SnapshotBackupManager`, Mac)
- **Create:** Call GRDB's online WAL-safe `dbPool.backup(to: snapshotURL)` (<50 ms) into `<BackupRoot>/<yyyy-MM-dd>/library.sqlite`, hard-link referenced `attachments/<sha256>` into `<BackupRoot>/attachments_pool/`, and write `manifest.json` (schema version, timestamp, offer/entitlement counts) last.
- **Rotate:** Keep 7 daily + 4 weekly automatic snapshots (plus unlimited manual snapshots); optionally mirror to an external drive or NAS folder outside the sync namespace.
- **Restore:** Open chosen snapshot read-only to display record counts, then either **merge** missing/non-purged records via `LibraryWriter` (preserving newer phone actions & Q3 permanent deletions) or **replace** (taking an automatic pre-restore safety snapshot first) and relaunch.

---

## 7. UI Binding & 4-Step Clean-Slate Build Plan

The SwiftUI layer (Mac 3-column workspace + optional trailing Evidence Inspector drawer; iPhone 4-tab Today / Discovery / Tracking / Benefits) observes `DealRadarCore` `@Observable` stores directly and renders:
- Unified entry link rows with hover/click QR popover (after deterministic URL deduplication, primary action first);
- Compact single-row list pills (`category`, short `cadence`, `fit`);
- Honest fallback blocks for missing progress (`remaining_gap` / manual input + screenshot import) and missing entry paths (never fabricating `0%` bars or fake buttons);
- Weekday highlight strips (`一..日`) and dot counters (`● ○`) for count-limited recurring offers.

| Step | Scope | Exit Verification |
|---|---|---|
| **Step 1 · `DealRadarCore` Kernel** | 8-table GRDB schema + FTS5, `ScaledQuantity`/`CivilDate`, `LibraryWriter`, `EvidenceGuard`, `EntryNormalizer`, `FitEvaluator`, `LedgerCalculator`, `CalendarPlanner`, `AttachmentStore` | Pure Swift unit tests pass: Dec enrollment + older-cutoff progress protection + Jan dual-voucher grant/use + 3-card shared pool + Q4 offline conflict + BoC Pay Fri–Sun 2/month quota + all `EvidenceGuard` blocks + URL dedup |
| **Step 2 · `DealRadarAI` & `DealRadarMacEngine`** | oMLX `Qwen3.5-4B-8bit` client, `VisionPosterAnalyzer`, 4-capability codecs, `MessagesAdapter`, fixture `WxDBAdapter`, `AirlineMileage` (Mac-only), `SenderWindowBuilder`, `HardCandidateFilter`, `MacInferenceScheduler` | Passes `EvalFixtures/ai_pipeline/` (35 P0 Discover/Fact, 36 Match reorder trials, 8 Vision-verified posters) with 0 safety violations, 0 wrong primary QR actions, and verified live-slot priority under backfill |
| **Step 3 · Sync, Notifications & Backups** | `SyncEngine` + in-memory convergence tests + 1 primary `SyncTransport` (CloudKit or WebDAV) + `NotificationReconciler` (Q1/Q2) + `SnapshotBackupManager` | Two-replica reorder/duplicate/offline-conflict tests converge deterministically; snapshot backup & merge/replace restore verified into empty root |
| **Step 4 · Native macOS & iOS UI** | Wire designer's final macOS & iPhone SwiftUI specs to `DealRadarCore` stores; remove `DealRadarAI` and `DealRadarWebIngestion` from `ios/project.yml` | Both `DealRadar` (macOS) and `DealRadarIOS` (iPhone) build cleanly (`DealRadarIOS` has zero AI/ingestion/WebKit-scraper dependencies) and pass end-to-end manual & live scan checks |
