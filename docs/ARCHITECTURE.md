# Rewards Filter — Architecture Specification

**v1 Target Specification · 2026-12-16** · [AI Recognition Pipeline](AI_ARCHITECTURE.md) · [Product Requirements](PRD.md)

Rewards Filter is a local-first personal application for macOS and iOS (one Mac and at most one paired iPhone). This specification defines the finalized v1 Swift 6 target architecture across module boundaries, the 8-table SQLite schema, domain invariants, Mac acquisition and local AI execution, offline in-app search and deduplication recall, CloudKit sync, scheduled notifications, and focused v1 native UI binding.

Companion [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md) defines the `Qwen3.5-4B-8bit` inference contracts, schemas, dual-guarded link-safety gating, optional one-time backfill API override, batch reanalysis, and empirical evaluation benchmarks.

> **Implementation status (2026-12-16):** The three libraries now include the scoped kernel restructuring described in §4.1. The native SwiftUI preview targets use synthetic data; they are not production apps. Signed-device sync, real data ingestion, verified airline fields and notification delivery are separate acceptance gates. Remaining target work includes `change_history_json`, claim fulfillment, the production app targets and retirement of legacy packaging artifacts.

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
  │     Planning (on reminder opt-in) · Summarize (on-demand)           │
  │                                 │                                   │
  │                                 ▼                                   │
  │  AirlineMileage ───► EvidenceGuard ──► Domain Repositories (WAL)    │
  │  (API only, Keychain)                       │                       │
  └─────────────────────────────────────────────┼───────────────────────┘
                                                ▼
                     ┌──────────────────────────────────────┐
                     │  DealRadarCore (macOS + iOS shared)  │
                     │  SQLite (5 synced + 3 local = 8 tbl) │
                     │  Repositories · Fit · LocalSearch    │
                     │  PendingActionPlanner · Reconciler   │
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

| Dimension | Finalized v1 Target Specification |
|---|---|
| **Device roles** | Mac owns source acquisition, local AI inference, flat offer evidence consolidation, airline API balance refresh, on-demand schedule planning, single-item & date-range batch reanalysis, and operations status/logs. iPhone is an offline-first companion for browsing, in-app search, manual actions (including offline photo attachments and offline personal reminder times), lightweight sync/freshness status, and local reminders. |
| **Compile-time isolation** | `DealRadarIOS` links **only** `DealRadarCore`. Zero AI, source-reader, or WebKit-capture code enters the iOS binary. *(Baseline note: `ios/project.yml` still lists retired legacy package products and must be cleaned in Step 4.)* |
| **AI runtime** | Ongoing live inference runs strictly on one externally managed resident `Qwen3.5-4B-8bit` model served via local oMLX (`127.0.0.1`, concurrency = 2). For the **one-time initial full history scan** only, the user may optionally configure a fast remote OpenAI-compatible HTTP endpoint (stored temporarily in Keychain with concurrency 4–16) executing the exact same prompts, schemas, and `EvidenceGuard` rules before returning to local oMLX. |
| **Auto-tracking & enrichment boundaries** | **Campaign progress:** recorded automatically only from personal official notices explicitly naming a campaign (`FactRead.campaignName != nil`) with unambiguous offer and period/occurrence; intermediate spend is an optional manual memo. **Airline miles:** refreshed exclusively via Mac official airline API replay (with session-reauth state strictly separated from balance checkpoints). **Entitlement usage & balance:** explicit official debit and remaining-count SMS update embedded `logs_json` only on a unique pool match, with deterministic Swift sign enforcement. **External links (A9.2):** OpenGraph card preview auto-fetched at ingestion only after passing **both** a deterministic Swift personal-token/SSRF URL guard and a local AI one-time-link safety gate (`LinkSafetyCodec`), falling back to the raw link otherwise. **Posters:** Apple Vision decodes square `QR#` codes and full-resolution originals are preserved and referenced on synced entities. **Reanalysis (D3):** single-item and date-range batch reanalysis preview diffs before applying and respect user locks, splits, and `originKey` idempotency. |
| **Discovery relevance & search** | **Automatic relevance only** (no manual interest-rule configuration, no `Following` / `All` / `Not Followed` peer scopes). Discovery exposes two peer scopes—**Discovery (`发现`)** and **Favorites (`收藏`)**—plus persistent per-offer dismissal (`不感兴趣`, single-offer only, reversible via secondary entry). **8 SQLite tables** (5 synced + 3 device-local). In-app search runs offline in memory via `LocalSearchEngine` (`NLTokenizer`, Pinyin, aliases, synonyms) paired with SwiftUI `.searchable(tokens:)` and **temporary filters only** (no saved/named queries; `CoreSpotlight` & AI Q&A defer to v1.1). Internal dedup/attribution recall is decoupled via `entity_keys` intersection and 5-signal ranking. |
| **Write & sync model** | Four focused domain repositories (`OfferRepository`, `WalletRepository`, `SourceRepository`, `SyncApplier`) sharing GRDB SQLite WAL write serialization, guarded by deterministic `EvidenceGuard`, uniform `scale = 2` `ScaledQuantity`, deterministic `participations.id` and `originKey` idempotency, flat offer evidence absorption (preserving personal fields & official precedence, no parent-pointer chains), race-free `local_revision`-checked `sync_dirty` acks, and per-field `user_field_ts_json` LWW conflict resolution. |
| **Sync, pending summary & notifications** | Native **`CKSyncEngine`** over one Private Database custom zone (`RewardsFilterZone`) or **Off**, with selective/lazy `CKAsset` attachments. **Pending Actions summary** (7-day window + Mac receipt confirmations) is derived directly from business records, independent of reminder toggles, mute, permissions, or primary device. **Notifications are scheduled-only** (no instant achievement/claim/payout alerts): 3 normal triggers (wallet expiry, tracked deadline/signup, timed drop) plus bounded overdue payout checks (D+1, D+8 only when an official latest payout deadline exists), **Off / On** reminder levels (`must_grab` only for timed drops; no `priority` tier), date-only daytime reminders, quiet-hour pre-alerts for ordinary timed drops, offline iPhone personal reminder times, static primary device (**C8**), **Q2** dual-device redundancy for `must_grab`, and iOS 60-cap foreground reconciliation. |
| **Backup policy** | **No built-in backup or full-library restore workflow in v1.** Single-user archival is handled outside the app (e.g., Time Machine). CloudKit sync, offline pending writes, permanent Mac business originals, short-lived Toast undo, and 30-day trash remain independent. |
| **App Groups** | **None.** No new Apple App Group is provisioned, and no existing App Group is assumed. Features requiring a shared extension/widget container (such as a Share Extension) are excluded. All workflows run directly inside the main app bundles (`dev.moooyo.rewardsfilter`). |

---

## 2. Package & Target Graph

The SwiftPM workspace currently provides **3 library targets** and **3 unit test targets** (`Package.swift`). The two native SwiftUI app targets are planned for **Step 4** as Xcode targets with automatic signing; offline AI evaluation runs via `scripts/eval_ai_pipeline_4b.py` (no Swift CLI target exists in `Package.swift`).

```text
Package.swift (swift-tools-version: 6.2 · macOS 26 / iOS 26 · GRDB 7)
│
├── DealRadarCore  [macOS + iOS — depends ONLY on GRDB + Apple system frameworks]
│   ├── Resources/
│   │   └── IssuerLogos/               # Bundled verified issuer artwork assets
│   ├── Domain/
│   │   ├── ValueTypes.swift           # Uniform scale=2 ScaledQuantity, CivilDate, DropSchedule, AttachmentRef, enums
│   │   ├── OfferModels.swift          # OfferRecord, OfferEntry, FitPredicate, OfferPlanningRules, OfferEvidence (+ target OfferFieldChange)
│   │   ├── ParticipationModels.swift  # HoldingRecord, ParticipationRecord, ProgressSnapshot (+ target OccurrenceState, PersonalReminderTime)
│   │   ├── EntitlementModels.swift    # EntitlementRecord, EntitlementBucket, AirlineMetadata, EntitlementLogEntry
│   │   ├── SourceModels.swift         # SourceRecord, SourceBlock (B1/B2), VisionCodeRegion (QR1/QR2), PendingFactItem
│   │   └── AIContracts.swift          # DiscoverCard, MatchChoice, FactReadItem(18 fields), PosterCodeAttribution, LinkSafetyDecision
│   ├── Rules/
│   │   ├── IssuerRegistry.swift       # Canonical bank/payment/merchant alias normalization & entity_keys extraction
│   │   ├── EvidenceGuard.swift        # Deterministic validation gate (campaignName != nil, unique pool/period, category sign, no airline SMS, originKey)
│   │   ├── EntryNormalizer.swift      # URL normalization, text+QR deduplication & primary-entry ordering
│   │   ├── FitEvaluator.swift         # Kleene 3-valued flat-DNF eligibility engine (Target: structured FitEvaluation with matched cards & reasons)
│   │   ├── OfferVisibility.swift      # Current providers, scoped search and reversible dismissal
│   │   ├── BalanceCalculator.swift    # Progress snapshot headline selector & signed-sum shared pool balances
│   │   ├── PendingActionPlanner.swift # Seven-day action summary and badge, independent of OS notification limits
│   │   └── CalendarPlanner*.swift     # Calendar, occurrences, airline validity and scheduled reminders share typed event identities
│   ├── Search/
│   │   └── LocalSearchEngine.swift    # Offline in-memory NLTokenizer + CFStringTransform Pinyin + alias + domain synonym scorer (temporary filters only)
│   ├── Storage/
│   │   ├── DatabaseContainer.swift    # Private GRDB DatabasePool (WAL, 8-table schema)
│   │   ├── OfferRepository.swift      # Offers CRUD, Mac-only flat merge, evidence split, per-offer dismissal, 30-day trash & Toast undo
│   │   ├── WalletRepository.swift     # Holdings, participations (deterministic ID), progress snapshots, entitlements, atomic voucher undo & airline refresh
│   │   ├── SourceRepository.swift     # Mac sources dual-lane queue, stream cursors, delayed attachment retry, pending review projection
│   │   ├── ReceiptFact.swift          # Mac-local receipt ownership, review decisions and effect references
│   │   ├── SyncApplier.swift          # Topological CloudKit inbound import, scope-aware participation upsert & local_revision-guarded sync_dirty ack
│   │   └── AttachmentStore.swift      # Content-addressed attachments/<sha256>.<ext> (atomic write, selective/lazy remote fetch & local cache)
│   ├── Sync/
│   │   ├── CloudKitSyncEngine.swift   # Native CKSyncEngine wrapper (RewardsFilterZone, per-field LWW merge, sync_dirty replay, CKAsset)
│   │   └── CloudKitRecordCodec.swift  # Bidirectional CKRecord mapping for 5 synced entities + Attachment CKAsset
│   ├── Notifications/
│   │   └── NotificationReconciler.swift # Stable-ID UNUserNotificationCenter diff (primary device, Q1/Q2, quiet hours, iOS 60-cap)
│   ├── UI/
│   │   └── QRCodeRenderer.swift       # Native QR code rendering for voucher/entry inspection
│   └── Stores/
│       └── WorkspaceStores.swift      # [Planned Step 4 — not yet in repo] @MainActor @Observable stores driven by GRDB ValueObservation
│
├── DealRadarAI  [macOS only — depends on DealRadarCore domain contracts, zero DB handles]
│   ├── OMLXClient.swift               # OpenAI-compatible HTTP client (local oMLX + optional one-time backfill remote override), /v1/models check, <think> strip
│   ├── VisionPosterAnalyzer.swift     # Apple Vision square QR decoding (QR# via VNDetectBarcodesRequest)
│   ├── DiscoverCodec.swift            # Pure single-task Pass 1 UI-first 8-field Discover
│   ├── MatchCodec.swift               # Strict per-request {"match":"A"|...|"NONE"} enum codec
│   ├── FactAndExtractCodec.swift      # Unified high-recall FactGate(off) + 18-field FactRead(b512) + Fit(DNF) / Planning / Visual QR
│   ├── LinkSafetyCodec.swift          # Fast local AI one-time / personal-link gate before OpenGraph fetch
│   └── SummarizeCodec.swift           # On-demand read-only Markdown summary of an offer's raw evidence
│
├── DealRadarMacEngine  [macOS only — depends on DealRadarCore + DealRadarAI]
│   ├── Sources/
│   │   ├── SourceAdapter.swift        # Dual-cursor incremental + backfill paging contract with selectionGeneration guard
│   │   ├── MessagesAdapter.swift      # Read-only inbound chat.db reader (guid dedup, live/backfill cursors, attributedBody decode, delayed .icloud retry)
│   │   ├── WxDBAdapter.swift          # Placeholder port reserved for future wx-db pull integration (no direct WeChat access)
│   │   ├── LinkMetadataAdapter.swift  # Dual-guarded OG preview: Swift token/SSRF guard + LinkSafetyCodec -> LPMetadataProvider / 64 KB HTTPS GET
│   │   └── AirlineMileage/            # Mac-only airline balance refresh (WKWebView login + URLSession JSON replay, Keychain creds)
│   └── Processing/
│       ├── HardCandidateFilter.swift  # Decoupled dedup/attribution recall: entity_keys intersection + <=8 full pass + 5-signal Top-8
│       ├── PipelineOrchestrator.swift # Coordinates Discover -> FactGate/FactRead ordering, Match, Fit, Visual, LinkMeta -> EvidenceGuard & batch reanalysis
│       └── InferenceQueue.swift       # Actor queue: live priority ahead of backfill; concurrency 2 (local oMLX) or 4-16 (one-time fast API)
│
├── DealRadar       [Planned Step 4 macOS App + MenuBarExtra (Xcode target)] -> DealRadarCore, DealRadarAI, DealRadarMacEngine
├── DealRadarIOS    [Step 4 iPhone App (Xcode target, ios/project.yml)]      -> DealRadarCore ONLY (clean legacy deps)
└── scripts/eval_ai_pipeline_4b.py + EvalFixtures/ai_pipeline/               # Offline Python 4B evaluation harness (non-production)
```

---

## 3. Data Model & Storage

Each device maintains one private GRDB `DatabasePool` with `PRAGMA journal_mode = WAL`. Synced tables omit hard SQLite `FOREIGN KEY` constraints so out-of-order CloudKit batches import directly in a single transaction; repositories enforce referential invariants and cascade cleanup, and UI queries join safely.

The database has **five synced entity tables** (`offers`, `holdings`, `participations`, `entitlements`, `user_profile`) and **four local tables** (`sources`, `discovery_results`, `receipt_facts`, `local_kv`). The source tables are populated on Mac only. Progress snapshots and entitlement ledgers remain embedded on their parent records.

The `discovery_results` table addresses a reproduced replay failure: after a merge, split or purge, a delayed poster must follow the individual discovery result, not its original draft ID or a second model guess. A source can have several independent outputs. A result stores its current owner, not a chain of aliases. Retiring an output keeps only the local result key and source association until the source is removed. No new cloud record, general audit journal or permanent `purged_at` is introduced.

The ninth table, `receipt_facts`, is the Mac-local source of truth for receipt decisions, not a second balance ledger or a synchronized action log. Each row keeps the original source, anchor and optional verified action offset, current decision and version, reviewed evidence, owner scope and concrete effect references. A captured source does not persist pending, dismissed or applied arrays. The pending list is a read-only query projection, never a way to seed decisions at capture time. Filter pending candidates by offer in SQL before decoding review payloads. Source, offer, participation, log and entitlement lookups support correction in both directions. If the last association candidate disappears, end the local review without deleting a separately owned voucher. Purge retains a minimal replay guard without deleting independent grants. No additional CloudKit record type is required.

Receipt identity is independent of campaign assignment and posting. A confirmed item points at the actual stored participation, progress or pool log, and/or granted entitlement IDs. A pending association may already point at an independently valid coded voucher. Selecting the period binds that asset instead of granting it again. A review undo checks the database session and the decision version; a material change also invalidates an outstanding enrollment or dismissal undo. An attachment-only retry does not invalidate the original text evidence.

Progress supplementation and peer merge preserve known amounts and cutoff dates for the same official posting, while retaining tombstones. All receipt periods pass the same validity check whether proposed or entered manually. A correction to automatic attribution must not issue a second enrollment or reverse an explicit user choice. The Mac action badge is the kernel count; non-actionable progress reviews remain browsable without contributing to that count.

Use one matching policy for the first read and supplementation. Index exact identities and codes within a batch, then compare verified action scope. One verb may cover two periods; one use may be described twice next to a balance. Treat interchangeable units as a count only while assignments have identical consequences. Only validated personal deliveries can propose codes. Collect candidates before writing. One stable member of the original group stores the candidate set and the current assignment map in `metadata_json`. The map merges as one decision; it never shrinks to just the last two members. Only a complete group can project a code. Supplemental dates are evidence keyed by code on that same member, not another assignment decision. A single unambiguous date fills a missing expiry only after pairing; a known unit date or personal edit (including a clear) takes precedence. Wallet queries and command results use the same projection. Neither the projected code nor its date is merged or written to individual CloudKit fields. Directly issued codes bypass group lookup.

**Deletion boundary:** A trashed member can be restored. A missing member is not proof of a permanent deletion. Hard-deleting the sole mapping holder can leave a fresh replica with no evidence of the surviving assignments. This remains a release blocker for individual purge; neither partial delivery nor replaying a deleted record is a recovery mechanism. No new table or sync type is introduced.

A receipt matching multiple existing vouchers and a late code conflicting with another voucher use the same voucher review command. The latter can retain an independent unit or fold an untouched provisional unit into the selected voucher. Revalidate live scope, usage and edits at confirmation. Never remove a used unit to resolve a duplicate.

The local review payload identifies which scope dimensions were chosen; candidate lists do not establish authority. Recompute eligibility from current records. An inbound partial replica is not a command: it must not create a new stop, widen a limited pool, or turn link cleanup into a newer scope choice. Persist genuine decisions and their causal context, not a second history or an independent schedule state machine.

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
    public let weekdays: [Int]?     // 1=Mon...7=Sun when cadence == .weekly (Target: nil must NOT expand daily)
    public let dayOfMonth: Int?     // 1...31 when cadence == .monthly (Target: nil must NOT fabricate day 1)
    public let oneTimeDate: CivilDate? // when cadence == .oneTime
}

public struct AttachmentRef: Codable, Hashable, Sendable {
    public let sha256: String       // Content-addressed key matching AttachmentStore & CloudKit CKAsset
    public let ext: String          // Normalized file extension, e.g. "png", "jpg", "pdf"
    public let role: AttachmentRole // .poster | .manualPhoto | .credential | .document
    public let sourceId: String?    // Optional originating Mac sources.id (nil for iPhone manual photos)
    public let caption: String?
}

/// Target v1 reminder level (C3/C4 — merges normal & important, retiring baseline `.priority`):
///   - Ordinary tracked activities: `.off` | `.on`
///   - Timed drops only: `.off` | `.on` | `.mustGrab` (Q2 dual-device redundancy)
public enum ReminderLevel: String, Codable, Hashable, CaseIterable, Sendable {
    case off
    case normal                     // On for ordinary reminders
    case mustGrab = "must_grab"     // Valid for timed drops only
}
```

### 3.2 SQLite Schema (5 Synced + 4 Local = 9 Tables)

The SQL below describes the clean, unreleased schema (`v1_receipt_facts`). Use fresh test libraries. Pending additions are commented out; the authoritative DDL is in [DatabaseContainer.swift](../Sources/DealRadarCore/Storage/DatabaseContainer.swift).

```sql
-- 1. [Mac local] Authorized inputs, host-assigned B#/QR# anchors, revisioning, bounded attachment retries & dual-lane status
CREATE TABLE sources (
    id                        TEXT PRIMARY KEY,
    kind                      TEXT NOT NULL,     -- messages | wx_group | wx_official | manual | poster
    stream_key                TEXT NOT NULL,     -- account/group/chat namespace for cursors & revocation
    upstream_id               TEXT,              -- stable upstream ID (message.guid for chat.db, never ROWID)
    sender_id                 TEXT,              -- optional sender identifier (per-group per-sender rolling window for future wx-db)
    revision                  INTEGER NOT NULL DEFAULT 1, -- incremented when late/retried attachments or article body arrive
    discovered_revision       INTEGER NOT NULL DEFAULT 0, -- last committed discovery input; same-revision replay cannot promote terms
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
    created_at                TEXT NOT NULL,
    updated_at                TEXT NOT NULL,
    UNIQUE(stream_key, upstream_id)
);
CREATE INDEX idx_sources_pending
    ON sources(received_at DESC)
    WHERE discover_status = 'pending' OR fact_status = 'pending';

-- 9. [Mac local] Current decisions and result references, in the same transaction as their effects.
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
    -- Pass 1 UI-first 8 fields (populated by Discover)
    issuer                     TEXT NOT NULL,
    canonical_issuer           TEXT NOT NULL, -- Normalized via IssuerRegistry for indexing & grouping
    entity_keys_json           TEXT NOT NULL DEFAULT '[]', -- Historical aliases for deduplication and attribution recall only
    provider_keys_json         TEXT NOT NULL DEFAULT '[]', -- Explicit current providers, independent of text-derived matches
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
    planning_json              TEXT,          -- nullable OfferPlanningRules (pre-filled on reminder opt-in -> user_field_ts_json["planning_json"])
    -- Enrichment, synced attachments, chronological evidence timeline & user notes
    entries_json               TEXT NOT NULL DEFAULT '[]', -- [OfferEntry], deduplicated with primary action first; merged by normalized value union
    attachments_json           TEXT NOT NULL DEFAULT '[]', -- [AttachmentRef]: synced poster/photo refs for Mac & iPhone
    evidence_json              TEXT NOT NULL DEFAULT '[]', -- [OfferEvidence]: bounded raw official excerpts & community reports (<= 2 KB/note)
    user_notes                 TEXT,                       -- user's own freeform notes (never touched by AI)
    ai_summary_markdown        TEXT,                       -- optional read-only summary generated on explicit Mac user tap
    -- Split constraints, per-offer dismissal & lifecycle
    split_from_ids_json        TEXT NOT NULL DEFAULT '[]', -- Offer IDs explicitly split from this offer
    split_from_source_ids_json TEXT NOT NULL DEFAULT '[]', -- Source IDs explicitly split out (never re-merged)
    source_ids_json            TEXT NOT NULL DEFAULT '[]', -- Contributing sources.id list
    is_dismissed               INTEGER NOT NULL DEFAULT 0, -- suppress only this offer, preserve favorite
    is_favorite                INTEGER NOT NULL DEFAULT 0, -- Preserved even while dismissed; restored dismissal returns to Favorites
    published_at               TEXT NOT NULL, -- Pinned to original publication time (never bumped by material updates, reposts, or reanalysis)
    deleted_at                 TEXT,          -- non-null => 30-day trash; hard-deleted on expiry/manual purge
    ck_system_fields           BLOB,          -- encoded CKRecord system fields for CKSyncEngine
    sync_dirty                 INTEGER NOT NULL DEFAULT 1, -- set to 1 in write tx, cleared only when local_revision matches ack
    local_revision             INTEGER NOT NULL DEFAULT 0, -- device-local monotonic counter (never synced)
    created_at                 TEXT NOT NULL,
    ai_updated_at              TEXT NOT NULL, -- Advanced by Mac AI enrichment only
    user_field_ts_json         TEXT NOT NULL DEFAULT '{}',  -- [fieldKey: ISO-8601 UTC]: unified AI-overwrite lock & per-field CloudKit LWW
    tracked_at              TEXT           -- First-added-to-Tracking UTC instant for stable newest-first Tracking sort (G7)
    -- Target: change_history_json     TEXT NOT NULL DEFAULT '[]' -- [OfferFieldChange]: in-place material-change date & before/after values (G4)
);
CREATE INDEX idx_offers_feed ON offers(deleted_at, category, published_at DESC);
CREATE INDEX idx_offers_issuer ON offers(deleted_at, canonical_issuer);

-- Local discovery ownership. No original text, personal edits or cloud metadata here.
CREATE TABLE discovery_results (
    result_id TEXT PRIMARY KEY NOT NULL,
    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
    offer_id TEXT REFERENCES offers(id) ON DELETE SET NULL
);
CREATE INDEX idx_discovery_owner ON discovery_results(offer_id, source_id);

-- 3. [Synced] Personal catalog (cards, accounts, memberships & regions — managed inside unified Benefits wallet)
CREATE TABLE holdings (
    id                    TEXT PRIMARY KEY,
    kind                  TEXT NOT NULL, -- card | account | membership | region
    institution           TEXT NOT NULL,
    canonical_institution TEXT NOT NULL, -- Normalized via IssuerRegistry for FitEvaluator, relevance & wallet grouping
    name                  TEXT NOT NULL,
    network               TEXT,          -- unionpay | visa | mastercard | amex | jcb
    tier                  TEXT,          -- classic | gold | platinum | infinite
    card_type             TEXT,          -- credit | debit
    last4                 TEXT,
    region                TEXT,          -- card-issuing region (distinct from kind='region' user residence rows)
    metadata_json         TEXT NOT NULL DEFAULT '{}', -- e.g. supplementary-card flag, aliases, notes
    active                INTEGER NOT NULL DEFAULT 1,
    ck_system_fields      BLOB,
    sync_dirty            INTEGER NOT NULL DEFAULT 1,
    local_revision        INTEGER NOT NULL DEFAULT 0,
    created_at            TEXT NOT NULL,
    updated_at            TEXT NOT NULL,
    user_field_ts_json TEXT NOT NULL DEFAULT '{}' -- Per-field LWW so concurrent cross-device holding edits never clobber
);

-- 4. [Synced] Scoped participation per (offer, period, optional holding) with deterministic UUIDv5 scope ID & embedded progress snapshots
CREATE TABLE participations (
    id                 TEXT PRIMARY KEY, -- Deterministic UUIDv5 from (offer_id, period_key, COALESCE(subject_holding_id, ''))
    offer_id           TEXT NOT NULL,    -- logical ref to offers.id
    period_key         TEXT NOT NULL,    -- e.g. "2026-12", "2026-Q4", "one_time"
    subject_holding_id TEXT,             -- optional logical ref to holdings.id
    enrollment_state   TEXT NOT NULL DEFAULT 'not_enrolled', -- not_enrolled | enrolled | skipped
    tracking_enabled   INTEGER NOT NULL DEFAULT 0,           -- one-tap Track sets 1 immediately (reminders stay off)
    reminder_level     TEXT NOT NULL DEFAULT 'off',          -- off|normal|must_grab (drops only)
    quota_use_ids_json TEXT NOT NULL DEFAULT '[]',           -- Unique actions; YYYY-MM-DD::action for date-scoped quota use
    logs_json          TEXT NOT NULL DEFAULT '[]',           -- [ProgressSnapshot], soft-deletable by deletedAt
    source_ids_json    TEXT NOT NULL DEFAULT '[]',
    ck_system_fields   BLOB,
    sync_dirty         INTEGER NOT NULL DEFAULT 1,
    local_revision     INTEGER NOT NULL DEFAULT 0,
    created_at         TEXT NOT NULL,
    ai_updated_at      TEXT NOT NULL,
    user_field_ts_json TEXT NOT NULL DEFAULT '{}',            -- Per-field user edit timestamps for conflict-free CloudKit LWW
    occurrence_states_json  TEXT NOT NULL DEFAULT '{}',    -- [occurrenceKey: OccurrenceState] independent confirm/skip per occurrence in period
    personal_reminders_json TEXT NOT NULL DEFAULT '[]'    -- [PersonalReminderTime] optional offline iPhone reminder instants (C3)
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
    linked_holding_ids_json TEXT NOT NULL DEFAULT '[]', -- shared pool referenced once by multiple cards (Target sync: LWW via user_field_ts_json)
    linked_offer_id         TEXT,          -- optional logical ref to offers.id (UI tolerates deleted parent offers)
    linked_participation_id TEXT,          -- optional logical ref to participations.id (ties delayed award to earned period)
    period_key              TEXT,          -- e.g. "2026-12" earned period even when delivered in Jan
    issuance_batch_id       TEXT,          -- groups multi-voucher grants from one official notice (R1)
    expires_at              TEXT,          -- nullable civil date or ISO-8601 instant
    buckets_json            TEXT NOT NULL DEFAULT '[]', -- [EntitlementBucket]: official airline expiry batches from API
    metadata_json           TEXT NOT NULL DEFAULT '{}', -- AirlineMetadata (qualifying miles/segments, tier, FF#, lastRefreshedAt, sessionNeedsReauth)
    logs_json               TEXT NOT NULL DEFAULT '[]', -- [EntitlementLogEntry], soft-deletable by deletedAt
    state                   TEXT NOT NULL DEFAULT 'available', -- promised | claimable | available | used | expired | credited | fulfilled
    muted                   INTEGER NOT NULL DEFAULT 0,        -- independent alert mute (Q1; does NOT hide from 7-day Pending Actions)
    source_ids_json         TEXT NOT NULL DEFAULT '[]',
    deleted_at              TEXT,          -- non-null => 30-day trash; hard-deleted on expiry/manual purge
    ck_system_fields        BLOB,
    sync_dirty              INTEGER NOT NULL DEFAULT 1,
    local_revision          INTEGER NOT NULL DEFAULT 0,
    created_at              TEXT NOT NULL,
    system_updated_at       TEXT NOT NULL, -- Advanced by Mac AI / airline API refresh
    user_field_ts_json      TEXT NOT NULL DEFAULT '{}',  -- Per-field user edit timestamps for conflict-free CloudKit LWW
    expected_payout_deadline        TEXT -- Official latest payout date for state='promised' (bounded D+1/D+8 checks; estimates excluded)
    -- Reward metadata stores fulfilledByIds / fulfillsIds for scoped, multi-voucher settlement.
);
CREATE INDEX idx_entitlements_active ON entitlements(deleted_at, state, expires_at);

-- 6. [Synced] Personal profile, quiet hours & reminder routing preferences (single row id = 'default')
CREATE TABLE user_profile (
    id                      TEXT PRIMARY KEY, -- 'default'
    catalog_initialized     INTEGER NOT NULL DEFAULT 0,   -- 0 => missing bank is 待定; 1 => missing bank is 不适用
    primary_reminder_device TEXT NOT NULL DEFAULT 'auto', -- auto (iPhone if paired, else Mac) | iphone | mac | both
    quiet_start_hour        INTEGER NOT NULL DEFAULT 23,  -- 0...23 local reminder quiet-hours start
    quiet_end_hour          INTEGER NOT NULL DEFAULT 8,   -- 0...23 local reminder quiet-hours end
    ck_system_fields        BLOB,
    sync_dirty              INTEGER NOT NULL DEFAULT 1,
    local_revision          INTEGER NOT NULL DEFAULT 0,
    user_field_ts_json      TEXT NOT NULL DEFAULT '{}',   -- Per-field LWW so concurrent settings edits never clobber
    updated_at              TEXT NOT NULL,
    daytime_reminder_hour INTEGER NOT NULL DEFAULT 10  -- Designated daytime reminder hour for date-only deadlines (C3/C5)
);

-- 7. [Device local] Atomic control state (stream cursors, selectionGeneration, pending_ck_deletes, pending_asset_uploads, CKSyncEngine state, UI restore)
CREATE TABLE local_kv (
    key        TEXT PRIMARY KEY,
    value_blob BLOB NOT NULL,
    updated_at TEXT NOT NULL
);
```

#### Schema Alignment

| Table | Change Type | Purpose |
|---|---|---|
| `offers` | Implemented `tracked_at`, `is_dismissed`; pending `change_history_json` | Stable newest-first Tracking sort (G7); in-place material-change annotations with date & before/after values (G4); per-offer dismissal only (no manual follow states). |
| `holdings` | Implemented `user_field_ts_json` | Field-level CloudKit LWW for concurrent holding profile edits instead of whole-row `updated_at` overwrite. |
| `participations` | Implemented `occurrence_states_json`, `personal_reminders_json`; narrowed `reminder_level` | Independent per-occurrence confirm/skip within a period; offline iPhone personal reminder instants (C3); retired `priority` tier (C3/C4). |
| `entitlements` | Implemented `expected_payout_deadline`, reward metadata and per-link stamps | Bounded D+1/D+8 overdue payout checks on official latest deadlines (C6); close matched claim and payout tasks; prevent unlinked cards from resurrecting on sync. |
| `user_profile` | Implemented `daytime_reminder_hour` | Remove manual interest rules (2026-12-16 decision); designate daytime reminder hour for date-only deadlines (C3/C5). |

### 3.3 Typed JSON Column Contracts

Contracts below reflect the actual Step 1 baseline structs in `DealRadarCore/Domain/`, with **Target extensions** explicitly annotated.

```swift
public struct OfferEntry: Codable, Hashable, Sendable {
    public let kind: EntryKind           // .url | .passphrase
    public let value: String             // normalized destination; preserves query params & case
    // The following read-only properties project the ranked source contributions.
    public var label: String { get }
    public var purpose: QRPurpose { get }
    public var fromPoster: Bool { get }
    public var sourceId: String? { get }      // primary contribution, not the ownership set
    public var sourceIDs: Set<String> { get } // all identified sources; unattributed manual entries stay local to the original offer
    public var previewTitle: String? { get }
    public var previewDescription: String? { get }
    public var previewImageHash: String? { get }
}

public struct OfferEvidence: Codable, Hashable, Sendable {
    public let sourceId: String
    public let blockId: String?          // host-assigned "B1" or "QR1"
    public let kind: EvidenceKind        // .official | .community | .personal
    public let speaker: String?
    public let note: String              // bounded raw excerpt / community report (capped at 2 KB for CKRecord safety)
    public let assetHash: String?        // optional synced AttachmentRef.sha256 for poster/image inspection
    public let regionBBox: [Double]?     // optional normalized [x, y, w, h] poster crop region
    public let observedAt: String        // ISO-8601 UTC instant
}

/// [Target extension] Stored in `offers.change_history_json` for in-place change annotations (G4).
public struct OfferFieldChange: Codable, Hashable, Sendable {
    public let field: String             // e.g. "deadline", "benefit", "cadence", "path"
    public let beforeValue: String?      // nil when not reliably comparable (render named condition + detail explanation)
    public let afterValue: String?
    public let changedAt: String         // ISO-8601 UTC instant (source observation time, never reanalysis time)
    public let sourceId: String?
}

/// Stored in `offers.fit_json` (AI-owned -> merges strictly by `ai_updated_at`).
public struct FitPredicate: Codable, Hashable, Sendable {
    public let clauses: [SingleCardClause] // Flat DNF: OR of single-card AND clauses over bank/cardType/network/minTier/specificProduct/region/audience
    public let exclusions: [String]        // Explicit exclusions (e.g. supplementary cards)
    public let hasUnmodeledCondition: Bool // True when rule contains constraints not captured by structured clauses
    public let unknownNotes: [String]      // Unverifiable terms surfaced as "待定" (e.g. "限受邀客户")
}

/// [Target extension] Returned by `FitEvaluator` so UI can display matched card names (+ count) or key pending/ineligible reason (G4).
public struct FitEvaluation: Equatable, Sendable {
    public let status: FitStatus           // .eligible | .pending | .ineligible
    public let matchedHoldingIds: [String] // Active holding IDs satisfying at least one clause
    public let primaryReason: String?      // Concise explanation for .pending or .ineligible
}

/// Stored in `offers.planning_json` (pre-filled on reminder opt-in -> merges by `user_field_ts_json["planning_json"]`).
public struct OfferPlanningRules: Codable, Hashable, Sendable {
    public var enrollmentMode: EnrollmentMode? // .manual | .auto | .none | .unknown
    public var enrollmentCycle: EnrollmentCycle? // Verified signup frequency; never inferred from reward quota
    public var additionalEnrollmentDeadlines: [String]? // Explicit additional windows; no speculative recurrence
    public var enrollmentDeadline: String?     // ISO civil date ("YYYY-MM-DD") or UTC instant (preserve date-only vs. timed!)
    public var paymentChannel: String?         // e.g. "BoC Pay 扫码支付"
    public var validWeekdays: [Int]?           // 1=Mon ... 7=Sun
    public var periodQuota: PeriodQuota?       // {count: 2, period: .monthly, resetDay: 1}
    public var dropSchedule: DropSchedule?
    public var tiers: [SpendTier]?             // [{threshold: ScaledQuantity, reward: String, highestOnly: Bool}]
}

/// Stored per participation under a kind-qualified slot key (e.g. "drop:2026-12-18@10:00").
public struct OccurrenceState: Codable, Hashable, Sendable {
    public var status: EnrollmentState         // .notEnrolled | .enrolled | .skipped
    public var updatedAt: String
}

/// Stored in `participations.personal_reminders_json` for offline iPhone reminder setup (C3).
public struct PersonalReminderTime: Codable, Hashable, Sendable {
    public let id: String
    public var fireAt: String
    public var timeZone: String
    public var enabled: Bool
    public var label: String?
    public var target: PersonalReminderTarget? // specific occurrence, independent memo or unbound
    public var updatedAt: String
    public var label: String?
    public var deletedAt: String?              // soft-delete tombstone for sync convergence
}

public struct ProgressSnapshot: Codable, Hashable, Sendable {
    public let id: String                // UUID (manual) or deterministic UUID from originKey (AI)
    public let originKey: String?        // e.g. "<sourceId>:<blockId>:progress" for idempotent AI replay
    public let label: String             // concise display text, e.g. "已消费 ¥2,400", "还差 ¥600", "已达标"
    public let value: ScaledQuantity?    // optional explicit numeric value (scale = 2); nil when achieved without exact spend
    public let progressKind: ProgressKind // .total | .delta | .remainingGap | .achieved
    public var isRemainingGap: Bool { progressKind == .remainingGap }
    public var isAchieved: Bool { progressKind == .achieved }
    public let cutoffDate: CivilDate?    // optional stated data-as-of date ("截至12月12日"); nil if undated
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
    public let quantity: ScaledQuantity  // [Target extension: optional nil when kind == .qualifyingEvaluationCutoff]
    public let expiresAt: CivilDate?
    public let batchID: String?
    public let kind: AirlineValidityKind // .redeemableExpiry | .qualifyingMilesRolloff | .qualifyingSegmentsRolloff | .qualifyingEvaluationCutoff
}

public struct AirlineMetadata: Codable, Hashable, Sendable {
    public var programName: String?
    public var memberNumber: String?
    public var eliteTier: String?
    public var qualifyingMiles: ScaledQuantity?    // unit: .miles, scale = 2
    public var qualifyingSegments: ScaledQuantity? // unit: .count, scale = 2 (e.g. 12.5 segments => 1250)
    public var lastRefreshedAt: String?            // ISO-8601 UTC instant (preserved when sessionNeedsReauth flips true)
    public var sessionNeedsReauth: Bool
    public var accountTimeZone: String?
    public var qualifyingEvaluationCutoff: CivilDate?   // explicit unified cycle cutoff (never auto-zeros progress)
    public var tierExpiresAt: CivilDate?                // elite membership tier expiry (strictly distinct from evaluation cutoff)
    public var redeemableBatchesPendingVerification: Bool // stale or contradicted batches are not actionable
    public var redeemableInvalidatedAt: String? // an older peer snapshot cannot revalidate them
}

public struct PendingFactItem: Codable, Hashable, Sendable {
    public let id: String                  // deterministic originKey for the ambiguous receipt
    public let fact: FactReadItem          // validated FactReadItem awaiting Mac confirmation
    public let candidateOfferIds: [String] // candidate campaigns only
    public let candidatePeriodKeys: [String]
    public let candidateHoldingIds: [String]
    public let candidateSlots: [String]

    public let candidateEntitlementIds: [String] // distinct pool targets, never offer IDs
    // public let candidatePeriodKeys: [String]     // >= 2 plausible periods for cross-month receipts without stated period
    public let createdAt: String
}
```


### 3.4 Content-Addressed Attachment Storage (`AttachmentStore`)

- Files live at `<LibraryRoot>/attachments/<sha256>.<ext>`.
- Writes stream to `<LibraryRoot>/attachments/.tmp-<uuid>`, call `fsync`, and atomically `rename()` into place.
- Identical media deduplicates automatically by SHA-256; SQLite stores `AttachmentRef` entries on `offers.attachments_json` and `entitlements.attachments_json` (plus optional `assetHash` / `regionBBox` on `OfferEvidence`).
- **Mac permanent originals (B4):** Original-quality copies of all business-relevant attachments (including expired offers and materials supplied by `wx-db`) are retained permanently on Mac, excluding unrelated chat media and disposable processing artifacts. Thumbnails/previews are stored separately from originals.
- **iPhone selective download & offline photos (B5, A7):** Structured business records always sync in full. iPhone automatically downloads active vouchers and benefit credentials, current enrollment entries, tracked activity posters and key terms, and favorited activity attachments; ordinary discoveries display thumbnails first, while other originals, historical/unmatched materials, large PDFs, and card onboarding screenshots fetch on demand. Evicting local iPhone cache never deletes Mac or CloudKit originals. Offline-created iPhone manual photo attachments write locally to `AttachmentStore`, append their `AttachmentRef` to `offers.attachments_json` or `entitlements.attachments_json`, record their hash in `local_kv` (`pending_asset_uploads`) until CloudKit acknowledges upload, and never enqueue Mac AI analysis.

---

## 4. Core Domain Services & Write Invariants

### 4.1 Domain Repositories (GRDB WAL Serialized)

**Command boundaries.** Business writes and sync imports share a serialized GRDB writer but do not call each other as user actions. A command re-reads its targets, validates lifecycle and editor expectations, then commits the affected rows, embedded effects and dirty markers together. Async inference, I/O and UI drafts stay outside that transaction. Use transaction-scoped helpers, not nested `write` calls.

- Discovery builds transient plans. Only preview collects per-field differences and blocked changes. It returns the previous and proposed rows using the same owner resolution, field protection and absorption rules as commit, without writing the lane, rows or upload queue. Commit all cards for one source revision, any matched-target changes and the lane completion flag atomically. Revalidate match inputs and source revision. Favorites and upload acknowledgments alone do not invalidate a plan. Commit result ownership and pending attachment uploads in the same transaction. An interruption at the last write rolls back the entire lane. The captured source ID plus canonical card content produces a deterministic draft ID, independent of array order. This is not a promise that differently worded extractions are identical.
- The discovery commit records the processed revision on its source. Only a newer revision of the latest unambiguous official source can revise unlocked official terms at the same publication instant. A community-only record can accept a delayed poster from the same source and speaker, without upgrading its authority. Replace only clear placeholder titles or categories. Issuer correction, absorption and replica merge persist a consistent eligibility predicate, retaining independently supported partner banks. Reading or unlocking it does not reconstruct an earlier predicate.
- `SourceRepository.commitFacts` revalidates the source revision and proposed matches, then writes all effects, pending items, applied identities and lane completion together. Resolve progress kind, amount, expiry and payout evidence before matching a source-local identity. The fingerprint is a first-pass lookup, not an immutable description of the action. Combine compatible proposals in a source before posting, route conflicting candidate selections to one review, and assign each interchangeable issued voucher one stable unit. Do not count an enumerated set of codes on top of the same quantity. A named period-specific reward can establish a personal owner without creating a tracked participation. Match compatible enrichments back to the original receipt row; a new period, card or code must not silently reassign a prior decision. Distinct verifiable actions within a block remain distinct even if their amounts are equal. The ledger, pending review and replay decision use that same identity, independent of wording or the selected offer. Only the fact transaction may apply official enrollment and progress; a single candidate does not turn an abstention into a match. Reanalysis may resolve a pending item but cannot apply the same decision to another campaign. Plan explicit enrollment stubs before dependent facts, independent of extraction order. `confirmPendingCampaignFact` resolves progress or awards without asserting enrollment. `confirmPendingEnrollment` validates the reviewed offer, card, period and occurrence; its undo reopens only that decision.
- Pool receipts use a dedicated resolver within that transaction. A receipt-only fact batch skips offer loading; mixed batches load candidates once. The local evidence and choice are not a cloud action log. Use stable receipt identity and persist the chosen debit only once; an undo marks that exact log entry deleted. Never use expiry order to guess a pool. A conflicting card, service or unit is not positive evidence. Re-evaluate membership when the choice is committed, not only when the list was produced. A named but unmatched service cannot fall back to an unrelated advertised pool. A network benefit may be linked to a card issued by a different institution. Dismissing the receipt excludes that fact from automatic replay, even if another candidate later expires.
- An allowance pool explicitly restricted to linked holdings stays restricted after the last unlink. An unlink of a nonmember is a no-op, and an explicit scope change overrides older membership. Removing a card does not erase its historical credential scope. A zero or reduced verified airline balance that contradicts the known redeemable expiry batches suspends their reminders pending verification, without erasing qualification history.
- Local photo creation and attachment commands always enqueue the file within the same transaction. Pausing sync delays delivery rather than suppressing the outbox. Cloud imports and cache downloads do not use these commands.
- Ordinary offer edits require an active record. A deletion undo carries the library session, offer ID, deletion stamp and expiry, not an arbitrary callback. It can run through a different repository over the same container but not across sessions or after another deletion.
- Compare version instants consistently for field selection and the resulting record clocks. Equivalent representations of one instant must not make a subsequent older update appear newer.
- Use a single evidence merge for incoming source material, offer absorption and peer synchronization. Resolve the same evidence key by observation time with a deterministic tie break. The manual use command accepts only manual entries; calibration requires the original account or pool snapshot. Official usage goes through receipt validation. Official enrollment has a separate entry point and never doubles as a manual rejoin.
- Compare edits against the original fields and protection decisions or ledger, not `local_revision`. Unlock requires the exact current field stamp. Independent changes are retained; a stale same-field edit requires review. `local_revision` protects outgoing acknowledgments only. Stopping is not an enrollment state. Stopping tracking clears the future plan and unexecuted personal times but does not erase participation history. An explicit rejoin records `explicit_join` on the participation so an older stopped parent cannot suppress a newer period arriving first. An enrollment receipt does not set this intent.
- `OccurrenceIdentity` and `AirlineEventIdentity` identify the action, not a list position or notification time. Calendar, pending and scheduling select from identified actions independently. A muted item remains countable. Scheduled notifications derive their target and route from the event identity; delivery offsets are not separate business actions. Device selection, quiet hours, timing and OS request caps apply only to scheduling.

**Repository responsibilities and remaining v1 target behavior:**

- **`OfferRepository`:** `previewDiscovery`, `commitDiscovery`, `appendOfferEvidence`, `mergeOffers` (**Mac-only** flat evidence absorption + downstream reconciliation), `splitEvidence` (extracts selected `sourceId`s into a new offer and records split constraints), `updateOfferFields` (sets per-field timestamp in `user_field_ts_json`, locking edited fields against AI overwrite), `unlockOfferField` (replaces the lock timestamp with an explicit `unlock:<field>` stamp), `updateUserNotes`, `saveOnDemandSummary`, `setDismissed` (preserves the favorite and personal records), `attachMedia`, `softDeleteOffer`, `restoreOffer` (clears `deleted_at`, advances `user_field_ts_json["deleted_at"]`, and triggers plan/reminder recomputation), `purgeExpiredTrash` (hard-deletes 30-day expired trash offers together with linked `participations` while preserving independent owned `entitlements`, shared attachments), and short-lived in-memory field-scoped Toast undo (5–10 s reversal of only the fields mutated by recent delete/use/skip actions—never rolling back unrelated settings or altering peer navigation).
  - **Material updates:** A newer official source may change unlocked terms. Preview and commit report proposed and protected field changes. Community evidence cannot fill official conditions. Source ownership tolerates title punctuation changes; publication order uses instants, not timestamp spelling. Expired offers stay searchable outside the default feed.
  - **Persistent material-change history (Target, G4):** When verified new evidence updates a material field (e.g., `deadline`, `benefit`, `cadence`), `OfferRepository` records an `OfferFieldChange` entry in `change_history_json` with the observation date and before/after values while keeping `published_at` fixed at original publication time (never replaced by repost or reanalysis timestamps).
- **`WalletRepository`:** Holdings CRUD; **one-tap `enableTrackingAndReminders`** *(Target alignment for G7: immediately enables tracking with `reminderLevel = .off`, no confirmation sheet, defaulting recurring activities to remaining explicitly scheduled occurrences of the current period without extending past `offer.deadline` or into a new period, recording campaign-level `tracked_at` once, and never overwriting an existing reminder choice on repeated taps)*; `stopTracking` *(Ends future plans and clears unexecuted `personal_reminders_json` while keeping unsettled prior periods and history actionable)*; per-occurrence `changeOccurrence` *( re-validating record, period/occurrence and current state before commit so stale cross-device dialogs cannot regress state or create conflicting `skipped`+`enrolled` entries)*; `setReminderLevel` (`off | on`, plus `must_grab` for timed drops only); `recordPeriodQuotaUse`; `recordManualProgress` (requires the editor baseline; includes confirmed screenshots), `softDeleteProgressSnapshot` (keyed by deterministic `ParticipationID`); `grantEntitlements` (idempotent by `entitlements.origin_key`, closing linked `claimable` entitlements when `award_delivered` fulfills them, and recording cashback/rebate settlements without creating usable vouchers); `recordEntitlementUse` / `recordBalanceCheckpoint` *(Target: enforce uniform `scale = 2` precision across calibration and deduction, rejecting >2 decimal values so rounded-zero contradictory states are never saved)*; **atomic `softDeleteEntitlementLog`** *( soft-deletes the use log entry AND restores `entitlement.state` from `.used` back to `.available` and remaining count in one transaction without affecting sibling vouchers in the same `issuance_batch_id`)*; **session-separated `recordAirlineRefresh`** *( updates `metadata_json.sessionNeedsReauth` without writing a `0` or duplicate stale balance log when login has expired, and flags `redeemableBatchesPendingVerification` on manual calibration)*; `attachEntitlementMedia`.
- **`SourceRepository` (Mac):** Initialize live and history cursors together, never treating a missing history start as completion. `captureSource` advances the stream cursor in the same transaction. Use `updateAttachmentRetry` for late attachments. `ReceiptConfirmationService` records dismissals on the source for both pools and campaigns. Campaign dismissal undo restores the reviewed item only in its original workspace and source revision. Pool confirmations and reprocessing remain separate ledger commands.
- **`SyncApplier`:** `applyCloudKitBatch` (topological parent-before-child import in one transaction, keeping `sync_dirty = 0` for clean remote updates, with logical-scope participation upsert fallback that absorbs duplicate-scope rows and enqueues orphan deletion) and `fetchDirtyRecords` / `markSyncedIfRevisionMatches` (`UPDATE ... SET sync_dirty = 0 WHERE id = ? AND local_revision = ?`).

**Flat offer consolidation invariants (no parent-pointer chains):**
1. **Flat evidence absorption (`mergeOffers(source: B, into: A)` — Mac-only):**
   - **Pre-merge provenance & personal-state reconciliation:** Evaluate whether A and B carry official evidence *before* unioning `evidence_json` so official-over-community field precedence remains accurate. Reconcile personal fields (`is_favorite`, dismissal state, `user_notes`, `user_field_ts_json`, `tracked_at`) across both records before deleting B. Conflicting notes require an explicit `userNotes` resolution; generic field choices cannot override them. Otherwise abort the merge. Preserve both rows on failure so non-conflicting user decisions are preserved and dismissed offers cannot resurface on replay or sync.
   - Unions B's `evidence_json`, `entries_json` (deduplicated via `EntryNormalizer`), `attachments_json`, `source_ids_json`, and `entity_keys_json` into A.
   - Promotes richer non-user-locked fields (e.g., filling `nil` `deadline`/`cadence`/`path` or replacing informal community summaries with official article fields whenever the field key is absent from merged `user_field_ts_json`).
   - Re-points `entitlements.linked_offer_id` from B to A (keeping `linked_holding_ids_json` consistent). For each `participation` on B, computes the deterministic ID under A: if absent on A, moves it under A's deterministic ID; if already present on A, absorbs B's `logs_json`, `occurrence_states_json`, `personal_reminders_json`, and `quota_use_ids_json` via soft-delete-aware union before removing B's row (and recording B's old participation ID in `pending_ck_deletes`).
   - Hard-deletes B and records B's ID in `pending_ck_deletes`.
2. **Evidence split (`splitEvidence(from: A, sourceIds: S)`):**
   - Moves evidence, entries, and attachments tagged with `sourceId ∈ S` out of A into a newly created Offer C (seeded from the extracted source material or re-discovered card), records `A` ↔ `C` in `split_from_ids_json` and `S` in `A.split_from_source_ids_json`, so neither `Match` nor reanalysis ever re-merges them.
   - Move uniquely sourced participations (remapping deterministic IDs), grants and local receipt references atomically. Reject an empty remainder, mixed personal ownership or a settlement spanning both sides before changing either offer. Recompute current provider association separately from historical match keys.
3. **Zero read-path recursion:** Every feed query, detail view, and `LocalSearchEngine` index reads active `offers` directly (`deleted_at IS NULL`) with no root-chain traversal, no zombie children on deletion, and always-current display fields.

**Transaction & durable sync contract:** No network I/O, Vision processing, or file copying runs inside a GRDB write transaction. Every local mutation to a synced table sets `sync_dirty = 1` and increments `local_revision = local_revision + 1` (and appends hard-delete IDs to `local_kv` `pending_ck_deletes`) **inside the same SQLite transaction**. After commit, callers notify `CloudKitSyncEngine`. On launch, `CloudKitSyncEngine` scans `sync_dirty = 1` and `pending_ck_deletes` to guarantee delivery across unexpected termination.

### 4.2 Deterministic `EvidenceGuard`

Every AI-originated proposal passes `EvidenceGuard.validate(proposal, source, existingState)` before persistence:

1. **Source authority:** `wx_group` sources may emit only public `Discover` offers or `community_report` (`attributed_other`) entries in `offers.evidence_json`; personal `confirmed` mutations are rejected.
2. **Explicit-campaign gate (`campaignName != nil`) & stub participation:** Automatic `enrollment`, `progress`, and `achievement` mutations require an unambiguous personal official notice with a non-empty `FactRead.campaignName`. Generic spending nudges, ordinary spend/refund/bill/OTP alerts, and bank-only notices (`campaignName == nil`) are deterministically rejected. When a confirmed personal enrollment receipt names a campaign not yet present in `offers`, create a minimal stub offer and participation (enabling tracking with reminders OFF) so official rules can backfill later. Per-offer public dismissal (`不感兴趣`) never blocks personal receipts or owned entitlements, whereas explicitly stopped tracking preserves evidence without restarting reminders.
3. **Ambiguous offer, period, or bank-pool safety (R3/R13/D5):**
   - When an explicit-campaign receipt plausibly matches ≥ 2 active offers, queue it in `commitFacts`; a model abstention does not authorize the first candidate.
   - **Cross-month period safety:** A unique offer match does not imply a unique period; verify period, occurrence, and card, and route ambiguous receipts (e.g., a January notice for a December campaign with no stated period) to `receipt_facts` rather than blindly defaulting to the receipt month.
   - **Unique allowance-pool safety:** When an institution holds multiple active allowance pools (e.g., lounge visits and airport transfers at the same bank), auto-debit `entitlements.logs_json` only on a unique match; otherwise preserve evidence and route to `receipt_facts` for Mac confirmation.
4. **Airline mileage boundary:** Flight mileage credit, redemption, or balance SMS never mutate `entitlements(family = 'points_miles_account')`; Mac official airline API refresh is the sole automatic source.
5. **Deterministic sign enforcement & `originKey` idempotency:** Swift never relies on the LLM for arithmetic sign. `EvidenceGuard` takes `abs(amount)` from `FactRead` and assigns the sign strictly from `category` (`usage` → `-abs`, `grant`/`award_delivered` → `+abs`, `balance_checkpoint` → absolute balance). Every AI-generated entitlement grant (`<sourceId>:<blockId>:grant:<credentialCode|index>`) and embedded log entry (`<sourceId>:<blockId>:<category>:<index>`) carries a deterministic `originKey`, preventing duplicate vouchers or double-debits across reanalysis or late-attachment `sources.revision` reruns.
6. **Negation, failure & future-expectation safety:** Items with `polarity == .negatedOrFailed` or `polarity == .expectedFuture` cannot confirm enrollment, set `isAchieved = true`, grant usable entitlements, or cancel reminders. `ProgressSnapshot` preserves `progressKind` (`total | delta | remaining_gap | achieved`) so incremental deltas (`+500`) are never stored or displayed as cumulative totals (`500`).
7. **Payout stage separation, claim closure & future-cutoff clamp:** `award_promised` records `state = 'promised'` (recording `expected_payout_deadline` only when an explicit official latest deadline is stated, never an estimate); `claim_unlocked` records `state = 'claimable'`; `award_delivered` links back to its originating period/claimable right to close fulfilled claim tasks, while cashback/rebate settlements record historical payout results without spawning usable vouchers (distinct voucher credentials remain independently usable). Use the same quantity-limited allocation for normal and reverse delivery order. Recompute only affected campaign periods, recording `fulfilledFrom` on automatic closures so new evidence can reopen ambiguous matches without guessing from IDs or display text. Use structured values and units, never a parsed display label. Service reservations (`预约确认` / `邀请评价`) never debit `logs_json`. Any `FactRead.cutoffDate` later than `source.receivedAt` is clamped to `nil`.
8. **Anchor & code ownership check:** Every proposal must cite a valid host-assigned `B#` or `QR#` anchor belonging to `source` with a valid unit. Codes classified as `follow`, `support`, `referral`, `reference`, or ambiguous (`ownerOffer == "NONE"`) are blocked from `entries_json`.
9. **Per-field user protection & split integrity:** Any field present in `user_field_ts_json` and `user_notes` are never overwritten by AI; AI writes never touch `user_field_ts_json`; explicit splits (`split_from_ids_json`, `split_from_source_ids_json`) are never auto-merged; dismissed offers (`不感兴趣`) stay hidden in Discovery even after reposts or updates, while independent personal participation and owned grants continue honoring their own lifecycle.

<a id="43-deterministic-rules-in-app-search--3-trigger-notifications"></a>
### 4.3 Deterministic Rules, In-App Search, Pending Summary & Scheduled Notifications

Discovery and backfill share an exclusive expiry cutoff. Apply day-only deadlines in the campaign time zone. Recheck personal reminders after quiet-hour deferral. Unknown enrollment modes prompt verification, not a definite signup alarm. Daily and ISO-week periods constrain occurrence expansion; exhausted caps suppress both enrollment and timed drops and reject stale occurrence commands. Aggregate quota actions once per plan, by campaign, holding and reset period. The action ID, not the date prefix, identifies a use. An explicit date wins over an undated retry; conflicting dates converge to the earliest date within that participation, both locally and on sync. A shared pool counts once in available totals; redeemed vouchers are not negative pool balances. Undoing the last manual airline calibration re-evaluates verified expiry batches.

- **`IssuerRegistry`:** Normalizes issuer, payment-app, and major co-brand merchant aliases (`招商银行`, `招行信用卡`, `掌上生活` → `cmb`; `中石化` → `sinopec`) to populate `offers.canonical_issuer`, `offers.entity_keys_json`, `holdings.canonical_institution`, and `entitlements.canonical_issuer`.
- **`EntryNormalizer`:** Trims whitespace and trailing slashes, lowercases scheme and host, preserves case-sensitive paths and query parameters, merges identical URLs across text links and Vision-decoded poster `QR#` codes into one `OfferEntry` (`fromPoster = true` when corroborated by a poster QR), and orders `.enrollment`/`.claim` entries ahead of `.lookup`/`.reference`. Deduplication preserves source contributions, so a split can independently recover each label, purpose, poster flag and preview metadata.
- **`FitEvaluator`:** Evaluates effective eligibility as `offers.fit_override ?? evaluate(fit_json, holdings)`. When `fit_override` is `NULL`, evaluates flat DNF `FitPredicate` clauses (`offers.fit_json`) using Kleene 3-valued logic (`true` → `适用`, `false` → `不适用`, `unknown` → **`待定`**) against normalized `holdings.canonical_institution`. Conjunctive card requirements must hold on one single active `holdings` row. Before `user_profile.catalog_initialized == 1`, missing holdings evaluate to `.unknown` (`待定`); afterward, holding no card at a required bank evaluates to `.false`, while holding another card at that bank evaluates unverified tier/network/product checks to `.unknown` (`待定`). Missing catalog history never proves `new_customer`. Setting `fit_override` (`'eligible'` | `'ineligible'`) lets the user confirm or dismiss a `待定` offer without mutating AI-owned `fit_json`.
  - **Target alignment (A2/G4):** Return structured `FitEvaluation` (`status`, `matchedHoldingIds`, `primaryReason`) so UI displays matched card name (or one name + total matching card count—never a payment recommendation) and states the key reason for `待定`/`不适用`; strictly separate card-issuing `holdings.region` from personal `kind == .region` rows, evaluate primary vs. supplementary card exclusions, and avoid falsely marking a held bank with unrecorded/different networks as `.ineligible` when another card could qualify.
- **Automatic relevance and search scope (`OfferVisibility`):**
  - The shared policy takes the current holdings, not a persistent interest list. Discovery, favorites, global search and dismissal review share the same dismissal boundary; only the first two are peer browsing scopes.
  - Historical `entity_keys_json` does not drive visibility. The index combines explicit `provider_keys_json` with providers derived from current terms, eligibility and planning. Relevance is computed automatically from the user's active `holdings` (banks, cards, accounts, payment platforms, memberships, regions) and potentially relevant providers:
    - **Relevant & (`适用` or `待定`):** appears in the default **Discovery (`发现`)** list.
    - **Relevant & definitely `不适用` (G4):** excluded from the default `发现` list, accessible via the temporary **`查看不适用`** toggle (not a new tab).
    - **Unmatched genuine offer (G10):** excluded from the default `发现` feed; preserved in `offers` with its sources and exposed in global search labeled **`尚未关联`**.
    - **Per-offer `不感兴趣` (G4):** persists only on that individual offer (surviving reposts and updates, never generalizing to the issuer, category, or other campaigns). Hidden from ordinary browsing, searches, favorite counts, and expansion counts, with a secondary review/restore entry. Preserves `is_favorite` while hidden so restoring a dismissed favorite returns it to **Favorites (`收藏`)**.
- **`BalanceCalculator`:**
  - *Progress snapshots (`participations.logs_json`, excluding `deletedAt != nil`):* Progress is stored as a chronological snapshot timeline. Headline selection picks the latest active snapshot by `cutoffDate` (falling back to `createdAt`), while enforcing that an older official `cutoffDate` or an undated official snapshot (`cutoffDate == nil`) never displaces a newer manual correction. `isRemainingGap` displays directly without fabricating attained totals; `isAchieved` leaves `value` nil unless an exact amount was observed; `progressKind` keeps incremental `delta` separate from cumulative `total`. Add independent, later, dated increments with comparable units only once. A covering total replaces them; incomparable increments stay separate.
  - *Entitlement balances (`entitlements.logs_json`, excluding `deletedAt != nil`):* All `deltaMinorUnits` are **signed** (`grant > 0`, `use < 0`, `balanceCheckpoint`/`calibration` = absolute balance) at uniform `scale = 2` (enforced identically across balance calibration and usage deduction so inputs exceeding two decimal places cannot save a rounded-zero available balance; supports `3.5`-point shared pool balances). Remaining balance sorts active entries by `(effectiveAt, createdAt, id)`, picks the latest `balanceCheckpoint`/`calibration` baseline, ignores any `use`/`grant` sharing that baseline's non-nil `sourceId` (**same-source dominance**), and adds signed `deltaMinorUnits` of strictly subsequent entries from other sources. Multi-card shared pools share one `entitlement_id` referenced via `linked_holding_ids_json`, display the same balance under every linked card (labeled with the count of sharing cards), and count once. Ordinary allowance pools store current balance and optional manual `expires_at` (no auto-reset/carryover math); airline accounts keep **redeemable miles**, **qualifying miles**, and **qualifying segments** independent and share one verified `buckets_json` / `metadata_json` dataset between Wallet and the airline Member Account panel (separating redeemable expiry batches, qualifying rolling roll-offs, explicit unified evaluation cutoffs, and elite tier validity—never implying whole-account expiry, never deducting qualifying changes from redeemable miles, never auto-zeroing on an evaluation cutoff, and never guessing dates when validity data is missing, login is expired, or the balance was manually calibrated).
- **In-App Search (`LocalSearchEngine`):**
  - Runs entirely offline in memory on both Mac and iPhone in 1–3 ms across personal library sizes (1,000–5,000 records), indexing current user-edited visible values and combining Apple `NLTokenizer`, `CFStringTransform` (Pinyin full/initial and Simplified/Traditional normalization), `IssuerRegistry` aliases, and a compact domain synonym table, paired with SwiftUI `.searchable(tokens:suggestedTokens:)`.
  - **Temporary filters only (G10):** No saving, naming, or managing persistent queries. Preserve active temporary filters across time/institution mode switches, scope expansion (`收藏` → `发现`), and return from global search; start independent searches fresh.
  - **Unified scope boundaries (Target alignment over Step 1 offers-only baseline):** One search field starts in the current scope (`发现` or `收藏`, strictly enforcing institution scope across profiles, offers, and entitlements inside an institution view); from `收藏`, show the deduplicated count of additional visible matches in `发现` with one-step expansion (never counting or expanding to dismissed offers). Explicitly switching to global (or pressing `⌘K` on Mac) carries the query across Discovery, Tracking, Benefits, Holdings, and unmatched (`尚未关联`) offers. Dismissed offers stay excluded from ordinary search results while their independent participation and entitlement facts remain searchable.
  - *(System `CoreSpotlight` / `⌘Space` indexing and natural-language AI Q&A **A6** defer to v1.1.)*
- **Pending Action Summary (`PendingActionPlanner`, Target — decoupled from OS notifications):**
  - Derived directly from business records (independent of `reminder_level`, `entitlement.muted`, OS notification permission, `primary_reminder_device`, and the iOS 60-request cap).
  - Covers a **7-day lookahead window**: tracked enrollment deadlines and timed openings (excluding offers explicitly overridden to `不适用`, while prompting verification for `待定` without altering owned entitlements), explicitly dated wallet expiries and claim deadlines, verified airline redeemable mile expiry batches, **reliable airline qualifying rolling roll-offs and explicit unified qualification evaluation cutoffs** (Target, Decision D), plus unresolved Mac receipt confirmations (`receipt_facts`, **Mac only**). Progress snapshots, ordinary waiting for payout, and operational/sync errors do **not** count as business pending items.
  - **Airline consolidation & no-false-alarm guard (Target, Decision D):** When reliable qualifying miles and qualifying segments for the **same airline account** fall on the **same local calendar date** (rolling roll-offs or unified evaluation cutoff), merge them into **1 pending item** and **1 badge count**; count redeemable mile expiry **separately**, even on the same date. Exclude missing validity data, stale expired-login snapshots (`sessionNeedsReauth == true`), and manually calibrated accounts (`redeemableBatchesPendingVerification == true`) from guessing or generating false pending items.
  - The entry badge counts every distinct actionable item in that window, deduplicated by action and occurrence across sections, shared cards, devices, and reminder times.
- **Scheduled-Only Notifications (`CalendarPlanner` & `NotificationReconciler`):**
  - **No instant alerts (C1/C6):** Achievement, claim opening, and payout updates mutate underlying records without firing instant notifications; dated claim rights alert through normal wallet expiry rules.
  - **Reminder levels (C3/C4):** Ordinary tracked activities offer **Off / On** only; only timed drops add **`must_grab` (`必抢`)**. One-tap Tracking always defaults reminders to **Off**; opting in later does not alter enrollment status.
  - **Three normal scheduled triggers + bounded overdue payout checks:**
    1. **Wallet expiry & airline validity (automatic, Q1 / C5):** Dated `entitlements` (`expires_at`), `claim_unlocked` deadlines, verified airline redeemable mile expiry batches, and (Target, Decision D) **reliable airline qualifying rolling roll-offs and explicit unified qualification evaluation cutoffs** at **7 days and 1 day before** (skipping leads already in the past, honoring date-only daytime rules and `entitlement.muted == true`). Merge same-account same-local-calendar-date qualifying miles and segments into **1 merged 7d/1d reminder plan** while scheduling redeemable mile expiry **separately**. Never guess or schedule alerts from missing validity data, stale expired-login snapshots, or manually calibrated balances, and never conflate evaluation cutoffs with membership tier expiry or automatic zeroing. Shared pools alert once.
    2. **Tracked campaign signup / deadline (opt-in after Track):** Editable confirmation pre-filled by `Extract(Planning)`, default **1 day and 1 hour before** for exact timed deadlines; remaining prompts cancel once enrolled, completed, or skipped (evaluating enrollment windows independently from future timed drops so skipping a future drop never closes an open enrollment window). **Date-only deadlines (C3/C5):** use the activity's local calendar date and a designated daytime reminder hour (`user_profile.daytime_reminder_hour`, default 10:00)—**never fabricate a cutoff hour (such as 18:00) or a 1-hour lead**.
    3. **Timed drop (opt-in after Track):** **10 minutes before** opening (`DropSchedule` in its governing timezone), bounded strictly by current period end, `offer.deadline`, remaining `periodQuota`, and per-occurrence skip/confirm state, and never fabricating occurrences when `weekdays` or `dayOfMonth` is nil. `reminder_level == .mustGrab` schedules redundant offline reminders on both Mac and iPhone (**Q2**).
    4. **Bounded overdue payout checks (C6 target):** Only when an explicit **official latest payout deadline** (`expected_payout_deadline`; an estimate is never a deadline) exists for an unconfirmed `state == 'promised'` reward, schedule at most **2 checks: D+1 and D+8** (next day and 7 days after the first check), canceling immediately once resolved.
  - **Offline iPhone personal reminder times (C3 target):** When iPhone enables tracking offline before Mac `planning_json` arrives, save tracking immediately and allow an optional future personal reminder instant (`participations.personal_reminders_json`), validated in the activity's governing timezone, keeping saved vs. enabled state distinct, cleared when tracking stops, stored separately from official terms, and deduplicated once the Mac plan syncs. Bound times close with their occurrence; independent memos survive. Charge a quota use to the actual action date in the governing zone, not the start of the tracking period. Suppress new ineligible actions without hiding confirmed history.
  - **Quiet hours & routing (C7/C8):** Configurable quiet hours (`user_profile.quiet_start_hour`–`quiet_end_hour`, default 23:00–08:00; `must_grab` exempt). For ordinary enabled timed drops inside quiet hours that cannot defer before opening, notify **once before quiet hours** when known in advance; skip if that moment has already passed. Normal reminders route to `user_profile.primary_reminder_device` (`auto` = iPhone when paired / Mac when sync is Off, or explicit `iphone` / `mac` / `both`).
  - **Tap-to-open & iOS 60-cap:** Reconciles `UNUserNotificationCenter` pending requests by stable ID `"\(slotID):\(offset)"`, never delivering expired tasks. Tapping opens the exact target record/period/occurrence directly (no lock-screen progress-entry forms, no offline morning/evening digest notifications, no notification-history table). On iOS, sort within the next 14–30 days preserving `must_grab` first and cap at `.prefix(60)` (below Apple's 64-request limit); run full reconciliation on foreground launch, sync commit, and background refresh.

---

## 5. Mac Acquisition, AI Pipeline & Account Refresh

All inference contracts, schemas, dual-guarded link-safety gating, batch reanalysis, and 4B benchmark results are defined in [AI_ARCHITECTURE.md](AI_ARCHITECTURE.md). `DealRadarMacEngine` coordinates Mac-side ingestion across the **AI offer/fact pipeline** and **airline mileage API refresh**.

### 5.1 Acquisition

- **`MessagesAdapter`:** Read-only pager over all authorized inbound `chat.db` rows (no sender whitelist; includes unknown senders and filtered folders, decoding `message.attributedBody` `typedstream` payloads when `message.text` is empty):
  - **Dual cursors in `local_kv`:** Tracks `live_high_water_rowid` (advancing forward for new messages) independently from `backfill_floor_rowid` (stepping backward to `0` during the one-time full history scan).
  - **Stable `guid` identity:** Persists `message.guid` as `sources.upstream_id`.
  - **Attachment tolerance & bounded delayed retry:** Records missing/evicted `.icloud` or still-downloading attachment placeholders without blocking text capture, increments `sources.attachment_retry_attempts` up to a hard cap of **2** (30 seconds later + on next app launch), converts `.heic`, copies newly materialized files to `AttachmentStore`, bumps `sources.revision`, and resets the counter to `0` once materialized (stopping cleanly after attempt 2 if permanently evicted).
- **`WxDBAdapter`:** Minimal placeholder port reserved for pulling future user-selected WeChat groups and official-account subscriptions from `wx-db` (no direct WeChat reads, monitoring, or article fetching; `wx-db` owns full official-account article bodies and original WeChat retention; `sources.sender_id` supports per-group, per-sender rolling windows without cross-sender offer reconstruction).
- **`LinkMetadataAdapter` (dual-guarded auto-fetch at ingestion — retained in v1, A9.2):** Automatically fetches OpenGraph card preview metadata (`og:title`, `og:description`, `og:image`, `<title>`) via Apple `LPMetadataProvider` (or a minimal read-only HTTPS GET capped at ~64 KB) for non-action URLs during ingestion **only after passing two mandatory pre-fetch safety guards**, falling back to the raw link whenever either check rejects or fails:
  1. **Deterministic personal-token & SSRF URL guard (Swift, before any network I/O):** Rejects loopback/private hosts (`localhost`, `127.0.0.1`, `::1`, RFC1918), embedded `@` userinfo, `wx-db` official-account redirects, known enrollment/claim/redemption action URLs, and **any URL carrying personal/tracking tokens** (query parameter names or path keys matching `token`, `access_token`, `auth`, `ticket`, `code`, `openid`, `unionid`, `uid`, `user_id`, `phone`, `mobile`, `sig`, `sign`, `signature`, `session`, `sid`, `key`, `secret`, `invite`, `share_id`, `utm_user`, or high-entropy opaque token query values ≥ 24 chars).
  2. **Local AI one-time-link gate (`LinkSafetyCodec`, `thinking: off`):** Inspects the URL and surrounding message context to classify one-time / single-use / personalized links. Any `true` result or decode error fails closed and skips network fetch.
- **`AirlineMileage` (Mac-only):** Uses interactive `WKWebView` login capture and direct `URLSession` JSON replay (`AirlineMileageAPIClient` + `AirlineMileageAdapters`) to refresh `entitlements(family = 'points_miles_account')` (updating verified balances, redeemable expiry batches, and `metadata_json` qualifying metrics/tier/status). **No assumed upstream validity schema:** per-airline API availability for rolling qualifying batches or explicit unified evaluation cutoffs is not assumed until verified against real airline endpoints—adapters populate only explicitly confirmed fields and leave missing validity unknown rather than guessing. **Session-reauth & calibration separation (Target requirement):** when login expires and no new balance is returned, update `metadata_json.sessionNeedsReauth = true` only, preserving the previous `lastRefreshedAt`, balance, and `buckets_json` as a stale snapshot (suppressing false pending/reminder alarms and never writing a `0` or duplicate stale checkpoint); manual calibration marks redeemable batches pending verification without guessing dates. Airline cookies and tokens reside strictly in the Mac Keychain and never enter SQLite or CloudKit; iPhone displays synced balances and supports offline manual calibration.

### 5.2 Material Preparation, Inference Queue & Operations

- **`VisionPosterAnalyzer`:** Decodes literal square QR payloads (`QR#`) via `VNDetectBarcodesRequest` and passes region locations (withholding semantic URL strings) to the VLM. Full-resolution original posters are always retained in `AttachmentStore` and linked via `offers.attachments_json` + `OfferEvidence.assetHash`/`regionBBox`.
- **`InferenceQueue` (local oMLX + optional one-time fast backfill API):**
  - **Steady-state live engine:** External resident **`Qwen3.5-4B-8bit`** served by local oMLX (`127.0.0.1`). `OMLXClient` verifies both HTTP health and model presence via `/v1/models`, pausing inference cleanly when unavailable while `sources` continues capturing. Fixed concurrency = **2**.
  - **One-time initial full backfill override:** Because initial `chat.db` history scans cover all available authorized history without a fixed lookback, Onboarding / Settings exposes an optional **temporary remote OpenAI-compatible API endpoint** (`baseURL`, Keychain `apiKey`, `model`, concurrency `4–16`) dedicated exclusively to completing the one-time initial backfill quickly. Both backends execute the exact same prompts, strict JSON schemas, and `EvidenceGuard` validations. After backfill completes, the override is disabled/cleared and ongoing work runs strictly on local oMLX.
  - **Priority & retry:** Live incoming messages and interactive Mac actions ("AI Summarize", opt-in schedule pre-fill, and single-item / date-range batch reanalysis) jump ahead of backfill (skipping `Fit` extraction for already-expired offers). Transient HTTP errors retry briefly (1–2×) and otherwise leave `sources` `pending` to resume naturally on wake or restart.
- **Mac Operations Center & Lightweight iPhone Status (A10):**
  - Mac exposes operational health (source authorization, oMLX availability, running/pending queue, pause/resume/cancel, retries, error localization, and necessary operational logs) plus single-item and date-range batch reanalysis controls.
  - iPhone exposes only freshness, sync status, and relevant local errors.
  - Both devices render **collapsible inline issue notices** only in affected locations, linking to cause and recovery; operational errors never enter the business Pending Actions badge. **No in-app per-inference raw prompt/output debugger** ships in production UI.

### 5.3 Same-Source Ordering & Decoupled Dedup/Attribution Recall

1. **Same-source `Discover → FactGate/FactRead` ordering:** `Discover` and `Fact` stay decoupled at the prompt level. Both live incoming messages and historical backfill pass through one unified high-recall `FactGate(off) → FactRead(b512)` lane. On any single `sources` row, `FactRead`'s `Match` and persistence wait for same-source `Discover` to commit so mixed "receipt + new offer" messages resolve cleanly.
2. **Decoupled 3-stage dedup/attribution recall (`HardCandidateFilter`):**
   - **Stage 1 — Deterministic entity-set pool:** Query non-deleted offers whose `entity_keys_json` intersects the target's normalized bank/payment/merchant keys (bridging co-brand labels such as `北京银行` vs. `中石化`), excluding explicit debit vs. credit conflicts, conflicting regional branches, `split_from_ids_json`, and `split_from_source_ids_json`. `offerDedup` scopes to overlapping campaign windows / recent 60 days; `factAttribution` widens to recent 120 days and keeps still-active long-running campaigns. A corrected issuer takes precedence over old recall keys.
   - **Stage 2 — Small-pool full pass / Large-pool 5-signal Top-8:** If the pool has **≤ 8 candidates**, send all candidates to `Match` (100% recall). When > 8 candidates exist, rank by 5 independent signals and take Top 8: exact normalized URL/passphrase match (+100), shared numeric fingerprints (`5000`, `200`, `25`, `5%`, +25), same `category` (+15), `NLTokenizer` + CJK 2-gram overlap (+0–30), and deadline/time proximity (+10).
   - **Stage 3 — Strict enum selection (`MatchCodec`):** Invoke `MatchCodec` (`{"match": "A"|"B"|...|"NONE"}`, `thinking: off`). Confirmed discovery matches absorb evidence via `commitDiscovery`; manual consolidation uses `mergeOffers`.
3. `Extract(Fit)` (flat DNF), `VisualPoster` (`QR#`), and dual-guarded `LinkMetadataAdapter` enrich active offers automatically. **`Extract(Planning)`** runs on-demand when the user opts into reminders or edits a tracked schedule on Mac (decoupled from instant one-tap Track). **`SummarizeCodec`** runs only when the user taps "AI Summarize" on a Mac offer detail view. **Batch reanalysis (D3, target UI)** re-runs these codecs over a selected offer or date range in dry-run preview mode (`OfferRepository.previewDiscovery`), requiring confirmation before overwriting non-locked fields.

---

## 6. CloudKit Sync & Backup Policy

### 6.1 CloudKit Sync (`CloudKitSyncEngine`)

Explicit join, stop, automatic tracking and its reversal use separate clocks (`tracking_joined_at`, `tracking_stopped_at`, `auto_tracked_at`, `auto_track_cleared_at`) within existing synchronized field timestamps. Stop wins an exact tie. A later explicit join reopens the chosen period, not stopped history. Adding periods to an active campaign does not advance its recovery boundary. Merge and split preserve the distinction between explicit and automatic tracking. Undoing automatic tracking is not an explicit stop. A retracted enrollment proof has a per-source membership clock so a stale replica cannot restore it; independently supported progress links survive.

Joining tracking does not stamp enrollment; a local balance calibration does not advance unrelated system fields. For colliding logical identities, prefer the deterministic record ID, otherwise the same ordered winner on both peers. Only the loser may be queued for deletion. An immutable asset conflict acknowledges the exact pending file only after the identity and content match; disagreement stays unresolved. Successful and verified duplicate uploads remove only their exact filenames in one queue update. A missing-zone pause leaves this batch queued.

Sync operates in two modes: **CloudKit** (same-account Apple CloudKit Private Database, container `iCloud.com.dealradar.sync`) or **Off** (Mac-only local mode).

- **Native `CKSyncEngine` over one fixed private zone (`RewardsFilterZone`):**
  - Stores `CKSyncEngine.State.Serialization` in `local_kv`.
  - Uses durable **`sync_dirty = 1`** flags paired with device-local **`local_revision`** counters on all 5 synced tables (plus `pending_ck_deletes` in `local_kv`) as a crash-safe, race-free outbox: local transactions set `sync_dirty = 1, local_revision += 1`; `nextRecordZoneChangeBatch` captures the sent `local_revision`; `sentRecordZoneChanges` clears `sync_dirty = 0` **only when `local_revision` still matches**, so edits made while a batch is in flight are never lost. Startup replays any remaining dirty rows.
  - Mutable entity saves carry a fresh opaque `write_attempt` string. Only an echoed record ID, type and attempt identify the sent revision; the local revision check then protects the outbox. Duplicate or unrecognized responses never advance the queue. Verify field provisioning and echo behavior in the signed CloudKit environment. Missing queued media stays queued and reports a failure. Recheck durable remote-delete conflicts before reporting success, even on an otherwise empty cycle.
  - Uses Apple's change tokens, incremental delta fetches, rate-limit backoff, network-recovery retries, and best-effort `CKDatabaseSubscription` silent pushes (`UIBackgroundModes: [remote-notification]` and `aps-environment` on iOS), complemented by full foreground reconciliation.
- **6-Type Record Model & Field-Level LWW Conflict Merge:**
  - **5 entity record types (`Offer`, `Holding`, `Participation`, `Entitlement`, `UserProfile`):** Each row maps 1:1 to a `CKRecord` storing its `ck_system_fields`. `Participation` uses its deterministic UUIDv5 scope `id` (and AI-granted `Entitlement` rows use a deterministic UUIDv5 derived from `origin_key`) as `CKRecord.ID.recordName`, ensuring concurrent Mac/iPhone enrollments or re-scanned AI grants converge on the exact same `CKRecord` instead of colliding on SQLite unique indexes. On `serverRecordChanged` conflicts, all entities follow one deterministic merge policy:
    1. **Per-field user LWW (`user_field_ts_json`):** Compare each field independently, including holding profile fields and campaign tracking. Break equal stamps by canonical serialized field bytes, not local-device preference. `unlock:<field>` records an explicit release; an older lock cannot return. `link:<holdingID>` versions one membership, including removal; removal wins a membership tie.
    2. **Embedded records:** Merge logs by origin or action ID and personal reminders by ID, preserving `deletedAt` over active copies. Merge occurrence states per kind-qualified slot and `updatedAt`. Union append-only identifiers; subtract explicit split exclusions from sources, evidence, entries and attachments before returning the merged offer. Do not replay business commands during import. A voucher can have several independent observations of the same use. Retain all action IDs for scoped undo, but project at most one effective use. Recompute availability after the last observation is withdrawn. Counted pools retain each distinct debit.
    3. **AI / system-owned fields** resolve by `ai_updated_at` / `system_updated_at` unless explicitly protected. Airline status, qualification and batches follow the official observation clock, not the time of a manual balance correction. Compare calibration time against confirmed batch verification separately. A failed status observation does not rewrite the last successful timestamp.
  - **1 content-addressed `Attachment` record type (`CKAsset`, keyed by `sha256`):** Uploaded once and immutable; iPhone downloads remote assets selectively/lazily per Section 3.4 and uploads offline manual photos via `pending_asset_uploads`.
  - **Sync scope:** Device-local `sources`, `discovery_results`, `receipt_facts`, `local_revision`, Mac operational logs, and Keychain credentials never enter CloudKit. Limiting each evidence note to 2 KiB does **not** bound the aggregate. A synthetic 500-note sample exceeded 1 MiB in `evidence_json` alone. The codec checks a local 900 KiB non-asset payload budget with headroom, not an exact CloudKit wire size. Never silently truncate a ledger or acknowledge unsent data. Partition growing history separately if real workloads require it.
- **Topological import:** Incoming `fetchedRecordZoneChanges` batches commit inside one `SyncApplier` transaction ordered `user_profile` → `holdings` → `offers` → `participations` → `entitlements`. For `participations`, `SyncApplier` also checks logical scope `(offer_id, period_key, subject_holding_id)` as a safety net, absorbing any mismatched-ID duplicate and enqueueing its orphan `CKRecord` deletion.
- **Outage resilience & pause/unpair:** Transient network outages, CloudKit throttling, or switching sync to **Off** / unpairing never delete local data or trigger a zone wipe. Pending local edits (`sync_dirty = 1`, `pending_ck_deletes`, `pending_asset_uploads`) remain durable offline and replay when connectivity resumes. Unexpected zone loss is different from a transient outage: suspend sync durably without erasing local rows. A remote deletion that conflicts with a dirty local record blocks that record until explicitly resolved. The current kernel exposes paused status and conflict details, not a destructive recovery path. User-directed resolution remains a separate release gate.
- **30-day trash expiry & hard-delete propagation (B6):** Soft-deletion and restoration sync across devices via `deleted_at` LWW. When 30-day trash expires or is manually purged, Mac hard-deletes expired `offers` along with linked `participations` (preserving independent owned `entitlements` and shared attachments), and enqueues `CKRecord` deletions via `pending_ck_deletes`.
- **Xcode target & signing alignment:** Both the macOS app (non-sandboxed for Full Disk Access to `chat.db`) and iOS app are managed as standard Xcode targets with automatic signing carrying `iCloud.com.dealradar.sync`, `aps-environment`, and `UIBackgroundModes: [remote-notification]`, with **zero App Group entitlements**.

### 6.2 Backup & Recovery Policy (No In-App Backup or Restore)

Under the finalized v1 product scope (2026-12-16), **Rewards Filter includes no built-in backup or full-library restore workflow**:

- **Excluded from v1:** No scheduled 7-day SQLite snapshots, no app-managed manual backup or archive export, no backup onboarding or backup settings UI, no pre-restore safety snapshot, no full-library replacement, and no restore-driven `RewardsFilterZone` reset workflow.
- **What remains independent:** CloudKit synchronization (`CKSyncEngine`), offline pending writes, permanent Mac originals (`AttachmentStore`), short-lived in-memory Toast undo (5–10 s), and 30-day trash recovery remain fully supported. If full-library archival is desired, the single user handles it externally (e.g., macOS Time Machine or filesystem backup of `<LibraryRoot>`).

---

## 7. Focused v1 UI Binding & Implementation Plan

Step 4 ships a clean, focused native Liquid Glass SwiftUI core with legible opaque content surfaces and zero decorative headers:

- **Three primary spaces on both devices:** **Discovery (`发现`)**, **Tracking (`跟踪`)**, and **Benefits (`卡包`)**. There is **no** primary Today home page / tab and **no** separate Holdings destination.
- **macOS workspace (`DealRadar`):**
  - Standard 3-column `NavigationSplitView` with fixed sidebar (**Discovery / Tracking / Benefits**, institution quick-jump groups without in-page pins, plus Settings and Mac Operations Center).
  - **Pending Actions** lives in a temporary toolbar popover (plus persistent menu bar companion for scan/sync health, pause/resume, pending count, and quick import); dismissing returns to the exact prior position.
  - Toolbar keeps **Import** (focused v1 Mac Import sheet: paste text, URL, image, or PDF) separate from **`+` manual creation**.
  - **No separate trailing Evidence Inspector:** inspect provenance inline within the detail view (clicking a field locates the source passage in place while preserving full-resolution poster zoom and annotations).
  - First use opens **Discovery**; subsequent launches restore the last workspace, selected record, and list position.
- **iOS companion (`DealRadarIOS`):**
  - Fixed **3-tab bar** (**Discovery / Tracking / Benefits**); cold launches in **Discovery**, returning from background preserves the current page, and explicit notification taps take precedence.
  - **Pending Actions** lives in an expandable bottom sheet (dismissing returns to the original position).
  - Consistent **`+` menu** in all three spaces offering the same complete ordered list (**Offer, Tracking, Benefit, Card, Account/Membership**; contextual creation from a specific card prefills ownership).
  - Swipe actions reveal **Save (`收藏`)** and **Track (`跟踪`)**; **Not Interested (`不感兴趣`)** is available by long press and through accessible detail actions, never a destructive swipe.
  - Supports offline browsing, direct voucher use / atomic undo, offline manual photo attachments (`attachments_json`, never enqueuing Mac AI), offline personal reminder times, lightweight freshness/sync/error status, and local reminders.
- **Focused v1 views & cross-device behaviors:**
  - **Discovery:** 1 clean standard list density; chronological (primary) and institution modes (remembered per device), plus institution overview opening on that institution's discoveries—non-airline institutions switch in place to Tracking and Cards & Benefits, while **airline institutions** keep only **Offers / Tracking** in the switcher and place a **Member Account** entry beside the institution name (Mac popover anchored cleanly without arrow clipping or toolbar masking / iPhone bottom sheet updating filter content in place; direct to account for a single account, in-panel switcher for multiple accounts; caller context preserved on close). **Exactly two peer scopes (`发现` default, `收藏`)** with automatic relevance, temporary `查看不适用` toggle for relevant-but-ineligible offers, and hidden per-offer `不感兴趣` with secondary review/restore entry. Light tappable new-offer banner at the top (non-occluding, acknowledged per device, ID-anchored scroll so peer actions never displace the reading row; jump only on tap; no auto-scroll; no pending badge). Compact rows show institution, concrete benefit (preserving qualifiers and shared caps), one condition or key `待定`/`不适用` reason and any imminent action deadline. Keep matched card name and total match count in detail, not a separate row in the feed. Annotate material changes in place with date and before/after values without bumping `published_at`.
  - **Tracking:** One-tap `加入跟踪` adds immediately with **no confirmation sheet** and **reminders OFF**, defaulting recurring activities to remaining explicitly scheduled occurrences of the current period. Sorted by **time added to Tracking (newest first)** (manual tracking uses the user title as headline); one row per campaign with unsettled periods, rewards, and status inline alongside current progress; stopping future tracking keeps unsettled prior periods actionable; multi-select status filters match any selected status and deduplicate by campaign; Calendar adds month navigation, date-named occurrence actions, and explicit status-filter behavior. Opting into reminders afterward opens pre-filled editable times (`Off / On`, plus `必抢` for timed drops only).
  - **Unified Benefits Wallet (`卡包`):** 2 core views (**By Card / Account** default on first use, selecting the first visible item without unwanted mid-list scroll, and **By Expiry**; last view remembered per device). Manages card, account, and membership profiles alongside linked and independent benefits (unlinked benefits grouped under **Independent Benefits**); cards without recorded benefits render inline in their usual position as compact editable rows opening real profile forms (By Expiry lists benefits only and shares one verified batch source with the airline Member Account panel). Shared pools appear under every linked card (labeled with sharing card count), count once, enforce `scale = 2` precision parity across calibration and deduction, and show the latest change by default with full ledger on demand. Airline accounts separate **redeemable miles**, **qualifying miles**, and **qualifying segments** with same-date event-type separation, dated freshness labels, and honest unknown/stale/calibrated states (distinct from tier expiry, never auto-zeroing).
  - **Pending Actions Summary (Mac popover / iPhone bottom sheet):** Fixed priority order (**Needs Confirmation** for `receipt_facts` on Mac only → **Expiring Wallet Items, Claim Deadlines & Verified Airline Validity Cutoffs** → **Tracked Deadlines & Drops** within 7 days → **Active Progress** for reference). Includes reliable airline qualifying rolling roll-offs and explicit unified evaluation cutoffs (merging same-account same-local-date qualifying miles & segments into 1 item/badge while keeping redeemable expiry separate, and excluding missing data, stale logins, manual calibrations, and `不适用`-overridden offers). Badge counts all distinct actionable items in the 7-day window even when muted or reminders are off; progress snapshots, ordinary payout waiting, and operational errors do not count.
  - **In-app search & cross-device interaction integrity:** One search field starting in the current scope (enforcing institution scope strictly, indexing user-edited visible values, showing additional visible match count from `收藏` with one-step expansion to `发现`, never to dismissed offers); explicit global switch (plus Mac `⌘K`) searches Discovery, Tracking, Benefits, Holdings, and unmatched (`尚未关联`) offers. **Temporary `.searchable(tokens:)` filters only** (no saved/named queries; returning restores scope, query, filters, and scroll anchor). Isolate open drafts per device against peer updates, scope Toast undo strictly to mutated fields, re-validate state on confirmation dialogs (hiding live codes immediately when a voucher is used on the peer), keep cross-space links to hidden/deleted targets safe (read-only or explicit notice, never silently picking row 1), enforce 44 × 44 pt iPhone touch targets, single open swipe row, modal focus trapping / `Esc` step-back (including Settings subpages), Dynamic Type label wrapping, and a light-styled close button on dark-mode white QR sheets.
  - **Detail views:** Rules explained first with original official text collapsed until requested; official evidence, community reports, and personal notes kept separate; deduplicated `OfferEntry` rows (with dual-guarded OpenGraph preview & QR popover); synced full-resolution posters; in-place **"I Enrolled (`我已报名`)"** confirmation for currently open tracked occurrences after checking the exact period/occurrence; `ProgressSnapshot` timeline; Mac-only **"AI Summarize"** and single-item/date-range batch reanalysis.
  - **Inline error notices (A10):** Collapsible inline notices only where affected, linking to cause and recovery; never mixed into business pending badges.
- **Not in v1:** No institution pins, wallet entitlement favorites or saved/named queries. Deferred capabilities include extra list densities (G4), `CoreSpotlight` & AI Q&A (A6/G10), natural-language correction (A5), circular WeChat Mini-Program code auto-cropping (`MP#`), customizable pending layouts (G6), extra wallet views (G8), multi-batch import regrouping & draft recovery (G13), independent comparison windows, continuous single-key review mode, and global clipboard shortcuts (G2/G15).

See the [interactive design reference](design/index.html) and [walkthrough](design/README.md) for the browser simulation. These are not native release evidence.

### Existing Codebase Reuse vs. Retirement

- **Reuse in v1:** `AirlineMileageAPIClient` + `AirlineMileageAdapters` + `AirlineWebScraper`, `MessagesAdapter` `attributedBody` decoder, `IssuerLogos` asset bundle, `QRCodeRenderer`, and `EvalFixtures/ai_pipeline/` + `scripts/eval_ai_pipeline_4b.py`.
- **Retire before Step 4 release:** Legacy product dependencies in `ios/project.yml` and its obsolete WebDAV usage description.

### Preflight + 4-Step Build Plan

| Step | Status (2026-12-16) | Target Scope | Exit Verification |
|---|---|---|---|
| **Step 0 · Platform Smoke Preflight** | **Pending** | Configure `DealRadar` (macOS) and clean `DealRadarIOS` (iOS, linking `DealRadarCore` only) as Xcode targets with automatic signing, `iCloud.com.dealradar.sync`, `aps-environment`, `UIBackgroundModes: [remote-notification]`, and **no App Group** | Minimal Mac ↔ iPhone `CKSyncEngine` round-trip succeeds on real devices; `DealRadarIOS` links zero Mac/AI/legacy targets |
| **Step 1 · `DealRadarCore` Kernel** | **Scoped restructuring implemented** | Nine tables, field-guarded writes, receipt decisions, card links, campaign and occurrence identity, targeted undo, typed validity events, independent pending and scheduling projections. Remaining: material change history, claim fulfillment, structured eligibility, progress-kind/period attribution, multi-entity search and legacy cleanup. | Unit tests pass for all baseline invariants plus: two occurrences in one month confirm/skip independently within validity & quota; ambiguous multi-pool bank debit & cross-month receipt route to `receipt_facts`; claim delivery closes `claimable` right and cashback creates no voucher; atomic single-voucher undo restores `.available`; `scale = 2` rejects >2-decimal calibrations; `FitEvaluation` returns matched cards & reasons and separates card vs. user region; `PendingActionPlanner` & `CalendarPlanner` pass Decision D airline consolidation (same-account same-date qualifying miles+segments = 1 item/plan, redeemable expiry separate, zero false alarms on missing/stale/calibrated) and ignore mute/reminder/device/60-cap for badges; `LocalSearchEngine` covers all spaces, enforces institution scope & excludes dismissed offers while preserving independent facts |
| **Step 2 · `DealRadarAI` & `DealRadarMacEngine`** | **Scoped restructuring implemented** | Discovery plans commit with their lane marker; ambiguous shared-pool facts require confirmation. Missing airline observations do not create balance checkpoints. Remaining: real upstream data verification, batch reanalysis UI, and ambiguous cross-month periods. | Passes `EvalFixtures/ai_pipeline/` via `scripts/eval_ai_pipeline_4b.py` with 0 safety violations, 0 wrong primary QR actions, and verified dual-guarded OG fallback; airline expired-session test preserves prior balance & timestamp; batch reanalysis diff preview honors `user_field_ts_json`, splits, and `originKey` idempotency |
| **Step 3 · CloudKit Sync & Scheduled Notifications** | **Offline integration; device checks pending** | Guard missing zones and dirty deletes, unify import and conflict merge, retain revision-guarded uploads, and derive scheduled alerts from identified events. Signed CloudKit exchange and actual notification delivery remain separate tests. | Two-replica merge tests pass (concurrent cross-field edits on offers/holdings survive; unlinked card never resurrects; dismissed offer stays hidden across replay/sync; soft-deleted logs never resurrect; `sync_dirty` survives in-flight edits & crashes); outage/unpair never wipes local data; date-only, quiet-hour pre-alert, D+1/D+8 overdue check, offline personal reminder dedup, and iOS 60-cap tests pass |
| **Step 4 · Focused Native macOS & iOS UI** | **Synthetic [preview](../native-preview/README.md) only** | Build `WorkspaceStores`, macOS `DealRadar` app + `MenuBarExtra`, and iOS `DealRadarIOS` app (linking `DealRadarCore` only) implementing the 3 primary spaces (Discovery / Tracking / Benefits), unified `卡包` (with Independent Benefits & shared airline batch source), airline institution **Member Account** popover/sheet (single-account direct / multi-account switcher), Pending Actions popover/bottom sheet, automatic relevance + `发现`/`收藏`, newest-first Tracking with one-tap add, inline evidence detail (no trailing inspector), focused Mac Import sheet, Mac Operations Center (no per-inference debugger), temporary search filters, cross-device draft/stale-confirmation/accessibility polish, and zero backup/restore or App Group dependencies | Both `DealRadar` (macOS) and `DealRadarIOS` (iPhone) build cleanly via Xcode targets and pass end-to-end live scan, optional one-time fast backfill, CloudKit sync (posters & offline iPhone photos), airline API refresh (against verified upstream endpoints), scheduled reminders, Pending Actions badge/popover/sheet, batch reanalysis, and manual workflow checks |
